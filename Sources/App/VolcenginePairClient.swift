import Foundation

/// Each socket has one immutable AST direction. Keep microphone PCM until we
/// have verified both the source and the target of its utterance. A retry uses
/// that exact recording and a new socket with the opposite language pair.
@MainActor
final class VolcenginePairClient: TranslationClient {
    typealias Factory = @MainActor (@escaping (ASTResponse) -> Void, @escaping (Error) -> Void) -> any TranslationClient

    private final class Turn {
        let id = UUID().uuidString
        var frames: [Data] = []
        var byteCount = 0
        var boundary = SpeechBoundary()
        var sealed = false
        var preferredSource: String?
        var retried = false
        var canSplit = true
        func append(_ frame: Data) { frames.append(frame); byteCount += frame.count }
    }

    private struct Sentence {
        var text = ""
        var language: String?
        var endMS: Int?
    }

    private final class Attempt {
        let id = UUID()
        let configuration: ASTConfiguration
        var client: (any TranslationClient)?
        var ready = false
        var sent = 0
        var idleBytes = 0
        var idleFrame: Data?
        var finishing = false
        var task: Task<Void, Never>?
        var sender: Task<Void, Never>?
        var timeout: Task<Void, Never>?
        var originals: [Sentence] = []
        var current = Sentence()
        var translations: [String] = []
        var translation = ""
        var audio: [Data] = []
        var audioBytes = 0
        init(_ configuration: ASTConfiguration) { self.configuration = configuration }
        @MainActor func close() {
            timeout?.cancel(); task?.cancel(); sender?.cancel()
            client?.disconnect(); client = nil
        }
    }

    private let makeClient: Factory
    private let onResponse: (ASTResponse) -> Void
    private let onError: (Error) -> Void
    private var key = ""
    private var base = ASTConfiguration()
    private var partner = ""
    private var nextSource = ""
    private var attempt: Attempt?
    private var turns: [Turn] = []
    private var capturing: Turn?
    private var preroll: [Data] = []
    private var announced = false
    private var stopping = false
    private var closed = false
    private static let bytesPerMS = 32

    init(onResponse: @escaping (ASTResponse) -> Void, onError: @escaping (Error) -> Void,
         makeClient: @escaping Factory = { ASTClient(onResponse: $0, onError: $1) }) {
        self.onResponse = onResponse; self.onError = onError; self.makeClient = makeClient
    }

    func connect(key: String, configuration: ASTConfiguration) async throws {
        guard !closed, attempt == nil, !announced else { throw PairError("火山对话会话已关闭或已连接。") }
        let pair = [configuration.source, configuration.target]
        guard pair.contains("zh"), let other = pair.first(where: { $0 != "zh" }),
              ASTLanguages.target(other) != nil else { throw PairError("请选择中文和一种对话外语。") }
        self.key = key; base = configuration; partner = other; nextSource = configuration.source
        open(source: nextSource)
    }

    func sendAudio(_ pcm: Data) async throws {
        guard !closed, !stopping else { throw PairError("火山对话已结束。") }
        guard !pcm.isEmpty else { return }
        let level = PCMLevel.normalized(pcm)
        let voiced = SpeechBoundary.startsSpeech(level)
        if capturing == nil && voiced {
            let turn = Turn()
            for frame in preroll { turn.append(frame) }
            preroll.removeAll()
            turns.append(turn); capturing = turn
        }
        if let turn = capturing {
            turn.append(pcm)
            var confirmedEnd: Int?
            if turns.first === turn, let run = attempt, run.current.text.isEmpty,
               let sentence = run.originals.last, let end = sentence.endMS,
               let mark = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines).last,
               "。！？.!?؟".contains(mark) {
                confirmedEnd = end - run.idleBytes / Self.bytesPerMS
            }
            if turn.boundary.shouldClose(level: level, bytes: pcm.count, total: turn.byteCount,
                                         confirmedEndMS: confirmedEnd) {
                turn.sealed = true; capturing = nil
            }
        } else {
            preroll.append(pcm)
            if preroll.count > 5 { preroll.removeFirst() }
            // Keep the already authenticated first socket fed while awaiting
            // first speech. Waiting turns store only their short pre-roll.
            if turns.isEmpty { attempt?.idleFrame = Data(repeating: 0, count: pcm.count) }
        }
        guard turns.count <= 24, turns.reduce(0, { $0 + $1.byteCount }) <= 60_000 * Self.bytesPerMS else {
            disconnect()
            throw PairError("火山处理积压已达上限，已停止本次对话。请重新开始。")
        }
        drive()
    }

    func finish() async throws {
        guard !closed, !stopping else { return }
        stopping = true; capturing?.sealed = true; capturing = nil
        preroll.removeAll(); drive()
    }

    func disconnect() {
        closed = true; key = ""
        let old = attempt; attempt = nil; old?.close()
        capturing = nil; turns.removeAll(); preroll.removeAll()
    }

    private func configuration(for source: String) -> ASTConfiguration {
        var config = base
        config.detectSourceLanguage = true
        if source != base.source {
            config.source = base.target; config.target = base.source
            config.glossary = [:]
            for (key, value) in base.glossary.sorted(by: { $0.key < $1.key }) where config.glossary[value] == nil {
                config.glossary[value] = key
            }
        }
        return config
    }

    private func open(source: String) {
        let run = Attempt(configuration(for: source))
        attempt = run
        let id = run.id
        let client = makeClient({ [weak self] in self?.receive($0, id: id) },
                                { [weak self] in self?.failed($0, id: id) })
        run.client = client
        armTimeout(run, seconds: 18, message: "火山双向会话连接超时。")
        run.task = Task { [weak self, weak run] in
            guard let self, let run, self.attempt === run else { return }
            do { try await client.connect(key: self.key, configuration: run.configuration) }
            catch { self.failed(error, id: id) }
        }
    }

    private func armTimeout(_ run: Attempt, seconds: UInt64, message: String) {
        run.timeout?.cancel()
        let id = run.id
        run.timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            self?.failed(PairError(message), id: id)
        }
    }

    private func drive() {
        guard !closed else { return }
        if stopping && turns.isEmpty {
            disconnect(); onResponse(ASTResponse(event: 152)); return
        }
        guard let run = attempt else {
            if let turn = turns.first { open(source: turn.preferredSource ?? nextSource) }
            return
        }
        guard run.ready, !run.finishing, run.sender == nil else { return }
        run.sender = Task { [weak self, weak run] in
            guard let self, let run, let client = run.client else { return }
            defer { run.sender = nil }
            do {
                while self.attempt === run && !Task.isCancelled {
                    guard let turn = self.turns.first else {
                        guard let idle = run.idleFrame else { break }
                        run.idleFrame = nil; run.idleBytes += idle.count
                        try await client.sendAudio(idle); continue
                    }
                    run.idleFrame = nil
                    if run.sent < turn.frames.count {
                        let packet = turn.frames[run.sent]; run.sent += 1
                        try await client.sendAudio(packet); continue
                    }
                    if turn.sealed {
                        run.finishing = true
                        self.armTimeout(run, seconds: 20, message: "火山未及时返回本句译文和译音。")
                        try await client.finish()
                    }
                    break
                }
            } catch { self.failed(error, id: run.id) }
        }
    }

    private func failed(_ error: Error, id: UUID) {
        guard attempt?.id == id, !closed else { return }
        disconnect(); onError(error)
    }

    private func receive(_ response: ASTResponse, id: UUID) {
        guard let run = attempt, run.id == id, !closed else { return }
        guard [0, 21000, 20000000].contains(response.statusCode), response.event != 153 else {
            disconnect(); onResponse(response); return
        }
        switch response.event {
        case 150:
            guard !run.ready else { return }
            run.ready = true; run.timeout?.cancel()
            if !announced { announced = true; onResponse(ASTResponse(event: 150)) }
            drive()
        case 650:
            if !run.current.text.isEmpty { run.originals.append(run.current); run.current = Sentence() }
        case 651: run.current.text += response.text
        case 652:
            run.current.text = SubtitleCompletion.merge(run.current.text, final: response.text)
            run.current.language = response.sourceLanguage; run.current.endMS = response.endMilliseconds
            // Reroute immediately on a confirmed first source sentence, even
            // while the original speaker is continuing. No rejected PCM is played.
            if run.originals.isEmpty, let turn = turns.first, !turn.retried,
               !run.current.text.isEmpty,
               VolcenginePairLanguage.identify(run.current.text, detected: response.sourceLanguage, partner: partner) == run.configuration.target {
                attempt = nil; run.close()
                turn.retried = true; turn.preferredSource = run.configuration.target
                drive(); return
            }
            if !run.current.text.isEmpty { run.originals.append(run.current) }
            run.current = Sentence()
        case 653:
            if !run.translation.isEmpty { run.translations.append(run.translation); run.translation = "" }
        case 654: run.translation += response.text
        case 655:
            run.translation = SubtitleCompletion.merge(run.translation, final: response.text)
            if !run.translation.isEmpty { run.translations.append(run.translation) }
            run.translation = ""
        case 352:
            run.audioBytes += response.audio.count
            guard run.audioBytes <= 8 * 1_024 * 1_024 else {
                failed(PairError("火山返回的单轮译音超过缓冲上限。"), id: id); return
            }
            if !response.audio.isEmpty { run.audio.append(response.audio) }
        case 151, 152:
            guard run.finishing, let turn = turns.first else {
                failed(PairError("火山提前结束了双向对话连接。"), id: id); return
            }
            complete(turn, run: run)
        default: break
        }
    }

    private func complete(_ turn: Turn, run: Attempt) {
        attempt = nil; run.close()
        if !run.current.text.isEmpty { run.originals.append(run.current) }
        if !run.translation.isEmpty { run.translations.append(run.translation) }
        let languages = run.originals.map {
            VolcenginePairLanguage.identify($0.text, detected: $0.language, partner: partner)
        }
        let known = Set(languages.compactMap { $0 })
        if known.count > 1, turn.canSplit,
           let pieces = split(turn, at: run.originals, languages: languages, offset: run.idleBytes) {
            turns.replaceSubrange(0..<1, with: pieces)
            drive(); return
        }
        let original = run.originals.map(\.text).joined(separator: " ")
        let translated = run.translations.joined(separator: " ")
        let config = run.configuration
        if known == Set([config.source]), VolcenginePairLanguage.acceptsTranslation(translated, source: original,
                                                                                    target: config.target, partner: partner) {
            turns.removeFirst(); nextSource = config.source
            onResponse(ASTResponse(event: 660, text: original, captionID: turn.id, final: true, sourceLanguage: config.source))
            onResponse(ASTResponse(event: 661, text: translated, captionID: turn.id, final: true, sourceLanguage: config.source))
            if !closed && config.mode == .speechToSpeech {
                if run.audio.isEmpty {
                    onResponse(ASTResponse(event: 662, text: "火山已返回本句译文，未返回译音。", captionID: turn.id))
                } else {
                    onResponse(ASTResponse(event: 350, captionID: turn.id))
                    for data in run.audio where !closed { onResponse(ASTResponse(event: 352, audio: data, captionID: turn.id)) }
                }
            }
        } else if !turn.retried && known.count <= 1 {
            turn.retried = true; turn.preferredSource = config.target
        } else {
            turns.removeFirst()
            onResponse(ASTResponse(event: 662, text: "这句话的翻译方向未能确认，请再说一次。", captionID: turn.id))
        }
        drive()
    }

    // Two people may hand over without the local silence interval. The
    // service's source-subtitle end time is relative to this specific socket.
    // Route those contiguous spans independently when real boundaries exist.
    private func split(_ turn: Turn, at sentences: [Sentence], languages: [String?], offset: Int) -> [Turn]? {
        guard languages.allSatisfy({ $0 != nil }) else { return nil }
        var cuts = [0], sources = [languages[0]!]
        for index in 1..<languages.count where languages[index] != languages[index - 1] {
            guard let ms = sentences[index - 1].endMS, ms > 0, ms <= (turn.byteCount + offset) / Self.bytesPerMS else { return nil }
            let cut = ms * Self.bytesPerMS - offset
            guard cut > cuts.last!, cut < turn.byteCount else { return nil }
            cuts.append(cut); sources.append(languages[index]!)
        }
        cuts.append(turn.byteCount)
        let data = turn.frames.reduce(into: Data()) { $0.append($1) }
        return sources.enumerated().map { index, source in
            let child = Turn()
            child.preferredSource = source; child.sealed = true; child.canSplit = false
            for start in stride(from: cuts[index], to: cuts[index+1], by: PCMFramer.frameBytes) {
                child.append(data.subdata(in: start..<min(start + PCMFramer.frameBytes, cuts[index+1])))
            }
            return child
        }
    }
}

private struct PairError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
