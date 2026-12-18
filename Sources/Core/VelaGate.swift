import Foundation

/// One instance per live connection. Called serially by the model.
/// Hold a turn until its direction is known. A later turn cannot overtake it.
/// An audio language tag can veto playback, but never authorize it by itself.
final class VelaGate {
    enum Event {
        case source(Int, String)
        case translation(Int, String)
        case audio(Int, Int, Data, String?)
        case done(Int)
        case tick
        case finish

        fileprivate var turn: Int? {
            switch self {
            case .source(let id, _), .translation(let id, _), .audio(let id, _, _, _), .done(let id): return id
            case .tick, .finish: return nil
            }
        }
    }
    enum Output: Equatable {
        case direction(Int, String, String)
        case pcm(Int, Data)
        case warning(Int, String)
        case completed(Int)
    }

    private final class Turn {
        let firstAt: TimeInterval
        var lastAt: TimeInterval
        var doneAt: TimeInterval?
        var source = ""
        var translation = ""
        var from: String?
        var to: String?
        var languageClaim: String?
        var approved = false
        var failed: String?
        var next = 0
        var bytes = 0
        var frames = [Int: Data]()
        init(at now: TimeInterval) { firstAt = now; lastAt = now }
    }

    private let epoch: UUID
    private let locked: Bool
    private let translator: Bool
    private(set) var partner: String
    private var head = 1
    private var pending = [Int: Turn]()
    private var finished = false
    private var bufferedBytes = 0
    private let maxBytes = 24_000 * 2 * 30 // 30s total across all pending turns at 24 kHz PCM16.

    init(epoch: UUID, partner: String, locked: Bool, translator: Bool) {
        self.epoch = epoch
        self.partner = Self.base(partner)
        self.locked = locked
        self.translator = translator
    }

    func ingest(_ event: Event, epoch: UUID, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [Output] {
        guard self.epoch == epoch, !finished else { return [] }
        var out = [Output]()
        // Apply deadlines even if the app was suspended and skipped its periodic tick.
        drain(now, final: false, into: &out)
        if case .finish = event {
            finished = true
            drain(now, final: true, into: &out)
            return out
        }
        guard let id = event.turn, id >= head else { return out }
        guard id < Int.max, id - head < 24 else {
            out.append(.warning(id, "待播句子过多，已拦截异常序号。"))
            return out
        }
        let turn = pending[id] ?? Turn(at: now)
        pending[id] = turn
        switch event {
        case .source(_, let text):
            if text != turn.source {
                turn.source = String(text.prefix(8192))
                turn.lastAt = now
                turn.approved = false
            }
        case .translation(_, let text):
            if text != turn.translation {
                // Recheck when a provider revises an already approved prefix.
                if turn.approved && !text.hasPrefix(turn.translation) { turn.approved = false }
                turn.translation = String(text.prefix(8192))
                turn.lastAt = now
            }
        case .audio(_, let seq, let bytes, let claim):
            guard seq >= turn.next, turn.frames[seq] == nil else { return out }
            guard seq - turn.next < 2048, !bytes.isEmpty, bytes.count.isMultiple(of: 2),
                  bytes.count <= maxBytes - bufferedBytes else {
                turn.failed = "音频无效或等待队列已满，已跳过本句。"
                break
            }
            if translator, let claim {
                let code = Self.base(claim)
                if !["", "auto", "und"].contains(code) {
                    if let previous = turn.languageClaim, previous != code {
                        turn.failed = "同一句收到多种译音语言，已停止播报。"
                    }
                    turn.languageClaim = code
                }
            }
            turn.frames[seq] = bytes
            turn.bytes += bytes.count
            bufferedBytes += bytes.count
            turn.lastAt = now
        case .done:
            if turn.doneAt == nil { turn.doneAt = now }
        case .tick, .finish: break
        }
        drain(now, final: false, into: &out)
        return out
    }

    private func drain(_ now: TimeInterval, final: Bool, into out: inout [Output]) {
        while !pending.isEmpty {
            guard let turn = pending[head] else {
                let earliest = pending.values.map(\.firstAt).min() ?? now
                guard final || now - earliest >= 5 else { return }
                out.append(.warning(head, "上一句未到达，已跳过并继续。"))
                out.append(.completed(head))
                head += 1
                continue
            }
            if translator, turn.failed == nil {
                authorize(turn, id: head, into: &out)
            }
            if turn.failed == nil && (!translator || turn.approved) {
                while let pcm = turn.frames.removeValue(forKey: turn.next) {
                    out.append(.pcm(head, pcm))
                    turn.next += 1
                    turn.bytes -= pcm.count
                    bufferedBytes -= pcm.count
                }
            }
            let complete = turn.doneAt != nil && turn.next > 0 && turn.frames.isEmpty
            let graceExpired = turn.doneAt.map { now - $0 >= 1.5 } ?? false
            let timeout = now - turn.lastAt >= 12 || now - turn.firstAt >= 90
            guard final || complete || graceExpired || timeout || turn.failed != nil else { return }
            if let reason = turn.failed {
                out.append(.warning(head, reason))
            } else if !complete {
                let problem: String
                if translator && !turn.approved {
                    problem = "译文或语言方向尚未确认，已拦截本句译音。"
                } else if turn.frames.isEmpty && turn.next == 0 {
                    problem = "未收到可播放的译音，请查看文字。"
                } else {
                    problem = "译音中断或超时，已停止本句播放。"
                }
                out.append(.warning(head, problem))
            }
            bufferedBytes -= turn.bytes
            pending.removeValue(forKey: head)
            out.append(.completed(head))
            head += 1
        }
    }

    private func authorize(_ turn: Turn, id: Int, into out: inout [Output]) {
        if turn.from == nil && !turn.source.isEmpty {
            guard let from = Self.identify(turn.source, fallback: partner) else { return }
            if !locked && from != "zh" { partner = from }
            let to = from == "zh" ? partner : "zh"
            guard !to.isEmpty && to != from else {
                turn.failed = "请先选定中文回复的目标语言。"
                return
            }
            turn.from = from
            turn.to = to
            out.append(.direction(id, from, to))
        }
        guard let from = turn.from, let to = turn.to else { return }
        if let claim = turn.languageClaim, claim != to {
            turn.failed = "译音语言与目标不符，已拦截本句。"
            return
        }
        guard !turn.approved, !turn.translation.isEmpty else { return }
        guard Self.identify(turn.source, fallback: from) == from else {
            turn.failed = "原文语言发生变化，已停止播报。"
            return
        }
        guard Self.identify(turn.translation, fallback: to) == to else { return }
        // The gateway sends the definitive source once. Cumulative translation
        // deltas may split digits or omit a trailing negation until done.
        if VelaTradeCheck.needsCheck(turn.source) {
            guard turn.doneAt != nil else { return }
            guard VelaTradeCheck.agrees(turn.source, turn.translation) else {
                turn.failed = "价格、币种或运费条款待核对，已暂停本句播报。"
                return
            }
        }
        turn.approved = true
    }

    private static func base(_ code: String) -> String {
        let code = code.lowercased().prefix(while: { $0 != "-" && $0 != "_" })
        switch code {
        case "cmn", "zho": return "zh"
        case "ara": return "ar"
        case "eng": return "en"
        default: return String(code)
        }
    }

    // Conservative hints, not acoustic language identification. Ambiguous
    // acronyms/numbers leave the previous customer's language unchanged.
    static func identify(_ raw: String, fallback: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty, !["noise", "backgroundnoise", "silence", "ok", "okay", "music", "噪声", "音乐", "静音", "杂音"].contains(words.joined()) else { return nil }
        func count(_ block: ClosedRange<UInt32>) -> Int {
            letters.filter { block.contains($0.value) }.count
        }
        if count(0x3040...0x30ff) > 0 { return "ja" }
        let han = count(0x3400...0x9fff)
        let arabic = count(0x600...0x6ff) + count(0x750...0x77f) + count(0x8a0...0x8ff)
        if han > 0 && han >= arabic && (han >= 2 || han * 2 >= letters.count) { return "zh" }
        if arabic >= 2 && arabic * 2 >= letters.count {
            if text.contains(where: { "ٹڈڑںھہےگپچکی".contains($0) }) {
                return "ur"
            }
            // A short generic Arabic-script prefix is not reliable evidence
            // that an Urdu conversation has changed languages.
            if fallback == "ur" && !text.contains("ال") { return "ur" }
            return "ar"
        }
        if letters.count >= 2 {
            let ranges: [(ClosedRange<UInt32>, String)] = [
                (0x400...0x52f, "ru"), (0xac00...0xd7af, "ko"), (0xe00...0xe7f, "th"), (0x900...0x97f, "hi")
            ]
            for (script, code) in ranges {
                if count(script) * 2 > letters.count { return code }
            }
        }
        guard letters.count >= 3, !(text == text.uppercased() && words.count == 1 && letters.count <= 4) else { return nil }
        let tokens = Set(words)
        if text.contains("¿") || text.contains("¡") || !tokens.isDisjoint(with: ["cuánto", "cuanto", "cuesta", "cuestan", "precio", "gracias", "hola", "plazo", "días", "envío"]) { return "es" }
        if !tokens.isDisjoint(with: ["quanto", "custa", "custam", "preço", "obrigado", "olá", "prazo", "frete", "não"]) { return "pt" }
        if !tokens.isDisjoint(with: ["price", "how", "delivery", "much", "each", "shipping", "hello", "thanks", "your", "the", "please", "this"]) { return "en" }
        #if canImport(NaturalLanguage)
        if letters.count >= 5 && words.count >= 2 {
            let hints = ConversationTurnRouting.languageHypotheses(for: text).sorted { $0.value > $1.value }
            if let top = hints.first, top.value >= 0.64, top.value - (hints.dropFirst().first?.value ?? 0) >= 0.17 {
                let code = base(top.key)
                if ASTLanguages.spoken.contains(where: { $0.id == code }) { return code }
            }
        }
        #endif
        // A selected Latin-script pair can disambiguate short replies, but
        // cannot make a Latin transcript valid evidence for Mandarin or Arabic.
        let latin = count(0x41...0x24f) + count(0x1e00...0x1eff)
        let latinFallbacks: Set<String> = ["en", "es", "pt", "de", "fr", "it", "nl", "pl", "tr", "vi", "ms", "id", "sw", "fil"]
        return latinFallbacks.contains(fallback) && latin == letters.count ? fallback : nil
    }
}

/// Narrow guardrail for explicit USD prices and freight terms. This checks
/// transcript evidence only; it cannot verify an audio waveform or certify
/// arbitrary commercial terms.
enum VelaTradeCheck {
    private static let usd = #"(?:us\$|usd|\$|美金|美元|دولار|dollars?|d[óo]lares?)"#
    private static let amount = #"([0-9]+(?:[.,][0-9]+)*)"#
    private static let money = try! NSRegularExpression(
        pattern: "(?:" + usd + #"\s*"# + amount + "|" + amount + #"\s*"# + usd + ")"
    )
    private static let shipping = ["运费", "الشحن", "شحن", "freight", "shipping", "envío", "frete"]
    private static func normalized(_ text: String) -> String {
        var output = ""
        for c in text.lowercased().folding(options: [.diacriticInsensitive], locale: nil) {
            if c.isNumber, let n = c.wholeNumberValue, (0...9).contains(n) {
                output += String(n)
            } else if c == "٫" {
                output += "."
            } else if c != "٬" {
                output.append(c)
            }
        }
        return output
    }

    private static func amounts(_ text: String) -> [String] {
        let matches = money.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { match -> String? in
            let range = match.range(at: 1).location == NSNotFound ? match.range(at: 2) : match.range(at: 1)
            guard let r = Range(range, in: text) else { return nil }
            var parts = text[r].split(whereSeparator: { $0 == "," || $0 == "." })
            let fraction = parts.count > 1 && (parts.last?.count ?? 0) <= 2 ? String(parts.removeLast()) : ""
            return parts.joined() + "." + String((fraction + "00").prefix(2))
        }
    }

    private enum Freight: Equatable { case included, excluded, ambiguous, absent }
    private static func freight(_ text: String) -> Freight {
        let plain = text.filter { $0.isLetter }
        guard shipping.contains(where: { text.contains($0) || plain.contains($0) }) || text.contains("envio") else { return .absent }
        let negatives = ["不含", "不包括", "不包", "另算", "另计", "另付", "未含", "未包含", "另收",
                         "لايشمل", "لاتشمل", "لايتضمن", "لاتتضمن", "دون", "غيرشامل", "باستثناء", "بدون", "منفصل",
                         "exclud", "notinclud", "exclusive", "separate", "without", "extra", "sininclu", "noincluy", "semfrete", "naoinclu"]
        if negatives.contains(where: { plain.contains($0) }) { return .excluded }
        let positives = ["含运费", "包括运费", "包运费", "已含", "شامل", "يشمل", "تشمل", "بمافيذلك", "inclu"]
        if positives.contains(where: { plain.contains($0) }) { return .included }
        return .ambiguous
    }

    static func needsCheck(_ source: String) -> Bool {
        let text = normalized(source)
        return !amounts(text).isEmpty || freight(text) != .absent
    }

    static func agrees(_ source: String, _ translation: String) -> Bool {
        let input = normalized(source), output = normalized(translation)
        let values = amounts(input)
        if !values.isEmpty && values != amounts(output) { return false }
        let term = freight(input)
        return term == .absent || term == freight(output)
    }
}
