import Foundation

/// Each socket has one immutable AST direction. Keep microphone PCM until we
/// have verified both the source and the target of its utterance. A retry uses
/// that exact recording and a new socket with the opposite language pair.
@MainActor
final class VolcenginePairClient: TranslationClient {
    typealias Factory = @MainActor (@escaping (ASTResponse) -> Void, @escaping (Error) -> Void) -> any TranslationClient

    struct Diagnostics: Equatable {
        var reversals = 0
        var reused = 0
        var earlyVoices = 0
        var uploadQueueMS: Int?
        var subtitleToAudioMS: Int?
        var readyToPlayerMS: Int?
        var speakerDeadlines = 0
        var drainedHandoffs = 0
    }
    var onDiagnostics: ((Diagnostics) -> Void)?
    var requiresQuietSpeaker: () -> Bool = { false }
    private var diagnostics = Diagnostics()

    private final class Turn {
        let id = UUID().uuidString
        var frames: [Data] = []
        var byteCount = 0
        var boundary = SpeechBoundary()
        var sealed = false
        var preferredSource: String?
        var retried = false
        var provisionalRetry = false
        let createdAt = ProcessInfo.processInfo.systemUptime
        var uploadQueueMS: Int?
        var canSplit = true
        func append(_ frame: Data) { frames.append(frame); byteCount += frame.count }
    }

    private struct Sentence {
        var text = ""
        var language: String?
        var startMS: Int?
        var endMS: Int?
        var confirmed = false
        var publishedAt: TimeInterval?
    }

    // Each TTS sentence has its own gate. Never allow the next sentence's
    // audio through using the previous sentence's direction.
    private final class Voice {
        var startMS: Int?
        var packets = [Data]()
        var started = false
        var ended = false
        var framed = false
        var firstPCM: TimeInterval?
        var quietExpired = false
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
        var speakerTimer: Task<Void, Never>?
        var originals: [Sentence] = []
        var current = Sentence()
        var translations: [Sentence] = []
        var translation = Sentence()
        var voices = [Voice]()
        var published = 0
        var audioIndex = 0
        var warm = false
        var warmSilence = 0
        var reuseCount = 0
        var audioBytes = 0
        init(_ configuration: ASTConfiguration) { self.configuration = configuration }
        @MainActor func close() {
            timeout?.cancel(); task?.cancel(); sender?.cancel()
            speakerTimer?.cancel(); speakerTimer = nil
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
            if turns.isEmpty, let run = attempt {
                if run.warm {
                    // No paid keepalive audio between turns. Retire an unused
                    // verified session before the service idle timeout.
                    run.warmSilence += pcm.count
                    if run.warmSilence >= 3_000 * Self.bytesPerMS {
                        attempt = nil; run.close()
                    }
                } else { run.idleFrame = Data(repeating: 0, count: pcm.count) }
            }
        }
        if let turn = turns.first, let run = attempt, run.published > run.audioIndex {
            flushVoices(turn, run)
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
        if run.finishing {
            retireDrainedAttemptIfNeeded(run)
            return
        }
        guard run.ready, run.sender == nil else { return }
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
                    if run.warm {
                        run.warm = false
                        self.diagnostics.reused += 1
                        self.onDiagnostics?(self.diagnostics)
                    }
                    if run.sent < turn.frames.count {
                        if run.sent == 0 {
                            turn.uploadQueueMS = Self.milliseconds(since: turn.createdAt)
                        }
                        let packet = turn.frames[run.sent]; run.sent += 1
                        try await client.sendAudio(packet); continue
                    }
                    if turn.sealed {
                        if self.reuseVerifiedSession(turn, run) { continue }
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
        guard let run = attempt, run.id == id, !closed else { return }
        if run.warm && turns.isEmpty { attempt = nil; run.close(); return }
        disconnect(); onError(error)
    }

    private func receive(_ response: ASTResponse, id: UUID) {
        guard let run = attempt, run.id == id, !closed else { return }
        if run.warm {
            if [151, 152, 153].contains(response.event) {
                attempt = nil; run.close()
                drive()
            }
            return
        }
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
            if !run.current.text.isEmpty { run.originals.append(run.current) }
            run.current = Sentence(startMS: response.startMilliseconds)
        case 651:
            run.current.text += response.text
            // Short utterances may get their first words after FinishSession.
            if run.originals.isEmpty, let turn = turns.first, !turn.retried,
               VolcenginePairLanguage.clearPrefix(run.current.text, partner: partner) == run.configuration.target {
                reverse(turn, run, provisional: true)
                return
            }
        case 652:
            run.current.text = SubtitleCompletion.merge(run.current.text, final: response.text)
            run.current.language = response.sourceLanguage
            run.current.startMS = run.current.startMS ?? response.startMilliseconds
            run.current.endMS = response.endMilliseconds
            run.current.confirmed = true
            if run.originals.isEmpty, let turn = turns.first, (!turn.retried || turn.provisionalRetry),
               !run.current.text.isEmpty,
               VolcenginePairLanguage.identify(run.current.text, detected: response.sourceLanguage,
                                              partner: partner) == run.configuration.target {
                reverse(turn, run, provisional: false)
                return
            }
            if !run.current.text.isEmpty { run.originals.append(run.current) }
            run.current = Sentence()
        case 653:
            if !run.translation.text.isEmpty { run.translations.append(run.translation) }
            run.translation = Sentence(startMS: response.startMilliseconds)
        case 654: run.translation.text += response.text
        case 655:
            run.translation.text = SubtitleCompletion.merge(run.translation.text, final: response.text)
            run.translation.startMS = run.translation.startMS ?? response.startMilliseconds
            run.translation.endMS = response.endMilliseconds
            run.translation.confirmed = true
            if !run.translation.text.isEmpty { run.translations.append(run.translation) }
            run.translation = Sentence()
        case 350:
            run.voices.last?.ended = true
            let voice = Voice()
            voice.startMS = response.startMilliseconds
            voice.framed = true
            run.voices.append(voice)
        case 352, 351:
            if !response.audio.isEmpty {
                run.audioBytes += response.audio.count
                guard run.audioBytes <= 8 * 1_024 * 1_024 else {
                    failed(PairError("火山返回的单轮译音超过缓冲上限。"), id: id); return
                }
                if run.voices.last?.ended != false { run.voices.append(Voice()) }
                if let voice = run.voices.last {
                    if voice.firstPCM == nil { voice.firstPCM = ProcessInfo.processInfo.systemUptime }
                    voice.packets.append(response.audio)
                }
            }
            if response.event == 351 { run.voices.last?.ended = true }
        case 151, 152:
            guard run.finishing, let turn = turns.first else {
                failed(PairError("火山提前结束了双向对话连接。"), id: id); return
            }
            complete(turn, run: run)
            return
        default: return
        }
        guard let turn = turns.first, attempt === run else { return }
        if response.event == 652 || response.event == 655 { publishVerified(turn, run) }
        flushVoices(turn, run)
        if run.finishing { retireDrainedAttemptIfNeeded(run) }
    }

    private func reverse(_ turn: Turn, _ run: Attempt, provisional: Bool) {
        attempt = nil; run.close()
        turn.retried = true
        turn.provisionalRetry = provisional
        turn.preferredSource = run.configuration.target
        diagnostics.reversals += 1
        onDiagnostics?(diagnostics)
        drive()
    }

    private func captionID(_ turn: Turn, _ index: Int) -> String {
        index == 0 ? turn.id : "\(turn.id)-\(index)"
    }

    private func publish(_ turn: Turn, _ run: Attempt, original: String, translated: String) {
        let id = captionID(turn, run.published)
        run.published += 1
        let source = run.configuration.source
        onResponse(ASTResponse(event: 660, text: original, captionID: id, final: true, sourceLanguage: source))
        guard !closed else { return }
        onResponse(ASTResponse(event: 661, text: translated, captionID: id, final: true, sourceLanguage: source))
    }

    private func publishVerified(_ turn: Turn, _ run: Attempt) {
        while !closed && run.published < min(run.originals.count, run.translations.count) {
            let source = run.originals[run.published]
            let target = run.translations[run.published]
            guard source.confirmed, target.confirmed,
                  VolcenginePairLanguage.identify(source.text, detected: source.language, partner: partner) == run.configuration.source,
                  VolcenginePairLanguage.acceptsTranslation(target.text, source: source.text,
                                                            target: run.configuration.target, partner: partner) else { return }
            if let start = target.startMS, let end = source.endMS, end > 0, start >= end { return }
            if let start = source.startMS, let end = target.endMS, end > 0, start >= end { return }
            run.translations[run.published].publishedAt = ProcessInfo.processInfo.systemUptime
            publish(turn, run, original: source.text, translated: target.text)
        }
    }

    private static func milliseconds(since start: TimeInterval) -> Int {
        max(0, Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
    }

    private func deliver(_ voice: Voice, at index: Int, turn: Turn, run: Attempt, live: Bool) {
        guard !closed, !voice.packets.isEmpty else { return }
        let id = captionID(turn, index)
        if !voice.started {
            voice.started = true
            if live { diagnostics.earlyVoices += 1 }
            run.speakerTimer?.cancel()
            run.speakerTimer = nil
            if voice.quietExpired { diagnostics.speakerDeadlines += 1 }
            diagnostics.uploadQueueMS = turn.uploadQueueMS
            diagnostics.subtitleToAudioMS = nil
            diagnostics.readyToPlayerMS = nil
            if run.translations.indices.contains(index),
               let textTime = run.translations[index].publishedAt, let audioTime = voice.firstPCM {
                diagnostics.subtitleToAudioMS = max(0, Int((audioTime - textTime) * 1000))
                diagnostics.readyToPlayerMS = Self.milliseconds(since: max(textTime, audioTime))
            }
            onDiagnostics?(diagnostics)
            onResponse(ASTResponse(event: 350, captionID: id))
        }
        let packets = voice.packets
        voice.packets.removeAll(keepingCapacity: false)
        for data in packets where !closed { onResponse(ASTResponse(event: 352, audio: data, captionID: id)) }
    }

    private func flushVoices(_ turn: Turn, _ run: Attempt) {
        guard run.configuration.mode == .speechToSpeech else { return }
        while !closed && run.audioIndex < min(run.published, run.voices.count) {
            let index = run.audioIndex
            let voice = run.voices[index]
            // A missed 350 can still be delimited by 351. Never stream
            // unbounded PCM using the preceding sentence's authorisation.
            guard voice.framed || voice.ended else { return }
            if let start = voice.startMS, let end = run.originals[index].endMS,
               end > 0, start >= end { return }
            if !voice.started, !voice.packets.isEmpty, !turn.sealed,
               !voice.quietExpired, turn.boundary.quietBytes < 240 * Self.bytesPerMS,
               requiresQuietSpeaker() {
                // Room noise can reset the quiet counter throughout a turn.
                // This one-shot timer bypasses ONLY the wait for a breath.
                if run.speakerTimer == nil {
                    run.speakerTimer = Task { [weak self, weak run, weak turn, weak voice] in
                        do { try await Task.sleep(nanoseconds: 320_000_000) } catch { return }
                        guard let self, let run, let turn, let voice,
                              self.attempt === run, self.turns.first === turn,
                              run.audioIndex == index, run.voices.indices.contains(index),
                              run.voices[index] === voice, !voice.started else { return }
                        voice.quietExpired = true
                        run.speakerTimer = nil
                        self.flushVoices(turn, run)
                    }
                }
                return
            }
            deliver(voice, at: index, turn: turn, run: run, live: true)
            guard voice.ended else { return }
            run.audioIndex += 1
        }
    }

    // If another person is already speaking, a verified TTS end with full
    // timestamp coverage need not hold their audio behind a delayed 152.
    // Never reuse a socket after FinishSession.
    private func retireDrainedAttemptIfNeeded(_ run: Attempt) {
        guard attempt === run, run.finishing, turns.count > 1,
              let turn = turns.first, fullyDrained(turn, run) else { return }
        diagnostics.drainedHandoffs += 1
        onDiagnostics?(diagnostics)
        complete(turn, run: run)
    }

    private func fullyDrained(_ turn: Turn, _ run: Attempt) -> Bool {
        guard turn.sealed, run.sent == turn.frames.count, run.published > 0,
              run.published == run.originals.count, run.published == run.translations.count,
              run.current.text.isEmpty, run.translation.text.isEmpty,
              run.configuration.mode == .subtitles ||
                (run.audioIndex == run.published && run.voices.count == run.published && run.voices.allSatisfy({ $0.started && $0.ended })),
              let end = run.originals.last?.endMS, end > 0,
              turn.boundary.quietBytes >= 400 * Self.bytesPerMS else { return false }
        let lastVoiceMS = (run.idleBytes + turn.byteCount - turn.boundary.quietBytes) / Self.bytesPerMS
        return abs(end - lastVoiceMS) <= 160
    }

    private func reuseVerifiedSession(_ turn: Turn, _ run: Attempt) -> Bool {
        guard !stopping, run.reuseCount < 20, fullyDrained(turn, run) else { return false }
        turns.removeFirst()
        nextSource = run.configuration.source
        run.idleBytes += turn.byteCount
        run.sent = 0
        run.originals.removeAll(); run.translations.removeAll(); run.voices.removeAll()
        run.audioBytes = 0; run.audioIndex = 0; run.published = 0
        run.reuseCount += 1; run.warm = true; run.warmSilence = 0
        return true
    }

    private func complete(_ turn: Turn, run: Attempt) {
        attempt = nil; run.close()
        if !run.current.text.isEmpty { run.originals.append(run.current) }
        if !run.translation.text.isEmpty { run.translations.append(run.translation) }
        let languages = run.originals.map {
            VolcenginePairLanguage.identify($0.text, detected: $0.language, partner: partner)
        }
        let known = Set(languages.compactMap { $0 })
        let config = run.configuration
        // Some providers close the session with a last text delta instead
        // of explicit end events. Validate that tail independently.
        if run.published > 0 {
            for i in run.published..<run.originals.count { run.originals[i].confirmed = true }
            for i in run.published..<run.translations.count { run.translations[i].confirmed = true }
            publishVerified(turn, run)
            guard !closed else { return }
        }
        if run.published > 0 {
            // Already published sentences must never enter the replay path.
            // A speaker change can arrive before the microphone finds a pause.
            let n = run.published
            turns.removeFirst()
            nextSource = config.source
            if config.mode == .speechToSpeech {
                for (index, voice) in run.voices.prefix(n).enumerated() {
                    if let start = voice.startMS, let end = run.originals[index].endMS,
                       end > 0, start >= end, known.count > 1 { continue }
                    deliver(voice, at: index, turn: turn, run: run, live: false)
                }
                // Some providers split one verified translation across multiple
                // TTS spans. Only release extra spans after the entire source
                // and target are confirmed to be homogeneous.
                if n == run.originals.count && n == run.translations.count {
                    for voice in run.voices.dropFirst(n) {
                        deliver(voice, at: n - 1, turn: turn, run: run, live: false)
                    }
                }
                if run.voices.prefix(n).filter({ $0.started }).count < n {
                    onResponse(ASTResponse(event: 662, text: "有译文未收到对应译音。", captionID: turn.id))
                }
            }
            if n < run.originals.count || n < run.translations.count {
                if n < run.originals.count, turn.canSplit, let language = languages[n],
                   let tail = remainingTurn(turn, run, language: language) {
                    turns.insert(tail, at: 0)
                } else {
                    onResponse(ASTResponse(event: 662, text: "后半句未能确认翻译方向，请重说后半句。", captionID: turn.id))
                }
            }
        } else if known.count > 1, turn.canSplit,
                  let pieces = split(turn, at: run.originals, languages: languages, offset: run.idleBytes) {
            turns.replaceSubrange(0..<1, with: pieces)
        } else {
            // Preserve the session fallback for unaligned or incomplete
            // subtitle events, with the original direction checks.
            let original = run.originals.map(\.text).joined(separator: " ")
            let translated = run.translations.map(\.text).joined(separator: " ")
            if known == Set([config.source]), VolcenginePairLanguage.acceptsTranslation(translated, source: original,
                                                                                        target: config.target, partner: partner) {
                turns.removeFirst(); nextSource = config.source
                publish(turn, run, original: original, translated: translated)
                if config.mode == .speechToSpeech {
                    if run.audioBytes == 0 {
                        onResponse(ASTResponse(event: 662, text: "火山已返回本句译文，未返回译音。", captionID: turn.id))
                    }
                    for voice in run.voices { deliver(voice, at: 0, turn: turn, run: run, live: false) }
                }
            } else if (!turn.retried || turn.provisionalRetry) && known.count <= 1 {
                reverse(turn, run, provisional: false)
                return
            } else {
                turns.removeFirst()
                onResponse(ASTResponse(event: 662, text: "这句话的翻译方向未能确认，请再说一次。", captionID: turn.id))
            }
        }
        drive()
    }

    private func remainingTurn(_ turn: Turn, _ run: Attempt, language: String) -> Turn? {
        let n = run.published
        guard let ms = run.originals[n].startMS ?? run.originals[n-1].endMS,
              ms > 0, ms <= (run.idleBytes + turn.byteCount) / Self.bytesPerMS else { return nil }
        let offset = ms * Self.bytesPerMS - run.idleBytes
        guard offset > 0, offset < turn.byteCount else { return nil }
        let pcm = turn.frames.reduce(into: Data()) { $0.append($1) }
        let tail = Turn()
        tail.preferredSource = language; tail.sealed = true; tail.canSplit = false
        for start in stride(from: offset, to: pcm.count, by: PCMFramer.frameBytes) {
            tail.append(pcm.subdata(in: start..<min(start + PCMFramer.frameBytes, pcm.count)))
        }
        return tail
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
