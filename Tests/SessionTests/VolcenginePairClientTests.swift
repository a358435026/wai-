import XCTest
@testable import Tongchuan

// Records the original uplink bytes and replays AST wire events. The real pair client
// handles voice boundaries, session lifetimes, replay and the audio/subtitles delivered to the UI.
final class VolcenginePairClientTests: XCTestCase {
    @MainActor
    func testBriefHesitationDoesNotEndTurnOrDuplicatePlayback() async throws {
        let service = ReplayService()
        let client = service.makePair()
        defer { client.disconnect() }
        try await client.connect(key: "offline", configuration: ASTConfiguration(source: "zh", target: "ar"))
        try await waitUntil { service.events.contains { $0.event == 150 } }
        let frames = SpokenTurn.mandarin.frames
        for frame in frames.prefix(6) { try await client.sendAudio(frame) }
        for _ in 0..<6 { try await client.sendAudio(Data(repeating: 0, count: PCMFramer.frameBytes)) }
        for frame in frames.suffix(6) { try await client.sendAudio(frame) }
        try await waitUntil { service.sessions.first?.speechFrames.count == frames.count }
        XCTAssertFalse(service.sessions[0].receivedFinish)
        try await client.finish()
        try await waitUntil { service.events.contains { $0.event == 152 } }
        XCTAssertEqual(service.sessions[0].speechFrames, frames)
        XCTAssertEqual(service.events.filter { $0.event == 661 }.map(\.text), [SpokenTurn.mandarin.translation])
        XCTAssertEqual(service.events.filter { $0.event == 352 }.reduce(into: Data()) { $0.append($1.audio) },
                       SpokenTurn.mandarin.translatedAudio)
    }

    @MainActor
    func testConfirmedArabicPrefixReroutesBeforeEndOfSpeech() async throws {
        let service = ReplayService()
        let client = service.makePair()
        defer { client.disconnect() }
        try await client.connect(key: "offline", configuration: ASTConfiguration(source: "zh", target: "ar"))
        try await waitUntil { service.events.contains { $0.event == 150 } }
        let firstFrame = SpokenTurn.arabic.frames[0]
        try await client.sendAudio(firstFrame)
        try await waitUntil { service.sessions.first?.speechFrames.count == 1 }
        let outgoing = try XCTUnwrap(service.sessions.first)
        XCTAssertFalse(outgoing.receivedFinish)
        outgoing.receive(ASTResponse(event: 652, text: SpokenTurn.arabic.original, sourceLanguage: "ar"))
        try await waitUntil { service.sessions.last?.configuration?.target == "zh" && service.sessions.last?.speechFrames.count == 1 }
        XCTAssertEqual(service.sessions.last?.speechFrames, [firstFrame])
        XCTAssertFalse(service.events.contains { $0.event == 352 })
    }

    @MainActor
    func testArabicFirstThenMandarinThenArabicWithoutChangingDirection() async throws {
        let service = ReplayService()
        let client = service.makePair()
        defer { client.disconnect() }
        try await client.connect(key: "offline", configuration: ASTConfiguration(source: "zh", target: "ar"))
        try await waitUntil { service.events.contains { $0.event == 150 } }

        // Queue all three utterances before waiting for the cloud responses.
        let turns: [SpokenTurn] = [.arabic, .mandarin, .arabic]
        for turn in turns {
            try await speak(turn, to: client)
        }
        try await client.finish()
        try await waitUntil { service.events.contains { $0.event == 152 } || !service.errors.isEmpty }
        XCTAssertTrue(service.errors.isEmpty, service.errors.joined(separator: ", "))
        let targets = service.events.filter { $0.event == 661 && $0.final }
        let sources = service.events.filter { $0.event == 660 && $0.final }
        XCTAssertEqual(sources.map(\.text), turns.map(\.original))
        XCTAssertEqual(targets.map(\.text), turns.map(\.translation))
        XCTAssertEqual(sources.map(\.sourceLanguage), turns.map { Optional($0.source) })
        XCTAssertEqual(sources.map(\.captionID), targets.map(\.captionID))
        XCTAssertEqual(Set(targets.map(\.captionID)).count, turns.count)
        XCTAssertFalse(targets.contains { $0.captionID.isEmpty })
        let played = service.events.filter { $0.event == 352 }.reduce(into: Data()) { $0.append($1.audio) }
        XCTAssertEqual(played, turns.reduce(into: Data()) { $0.append($1.translatedAudio) })
        XCTAssertEqual(service.events.last?.event, 152)

        let spokenSessions = service.sessions.filter { $0.turn != nil }
        // Check every non-silent frame including the first syllable and final frame
        // on the incorrectly oriented attempt AND on its reverse-language replay.
        for session in spokenSessions {
            let turn = try XCTUnwrap(session.turn)
            XCTAssertEqual(session.speechFrames, turn.frames)
        }
        let correctSessions = spokenSessions.filter { $0.configuration?.source == $0.turn?.source }
        XCTAssertEqual(correctSessions.compactMap { $0.configuration?.target }, ["zh", "ar", "zh"])
        let firstAttempt = try XCTUnwrap(spokenSessions.first)
        XCTAssertEqual(firstAttempt.configuration?.target, "ar")
        let count = service.events.count
        firstAttempt.emitCloudResult()
        XCTAssertEqual(service.events.count, count, "A late callback replayed a retired turn")
    }

    @MainActor
    func testMandarinCanStartAndSameSpeakerCanContinueWhenWrongDirectionReturnsNothing() async throws {
        let service = ReplayService()
        service.omitIncorrectTranscripts = true
        let client = service.makePair()
        defer { client.disconnect() }
        try await client.connect(key: "offline", configuration: ASTConfiguration(source: "zh", target: "ar"))
        try await waitUntil { service.events.contains { $0.event == 150 } }
        try await speak(.mandarin, to: client)
        try await waitUntil { service.events.contains { $0.event == 661 && $0.final } || !service.errors.isEmpty }
        try await speak(.mandarin, to: client)
        try await speak(.arabic, to: client)
        try await client.finish()
        try await waitUntil { service.events.contains { $0.event == 152 } || !service.errors.isEmpty }
        XCTAssertTrue(service.errors.isEmpty, service.errors.joined(separator: ", "))
        let turns: [SpokenTurn] = [.mandarin, .mandarin, .arabic]
        XCTAssertEqual(service.events.filter { $0.event == 661 && $0.final }.map(\.text), turns.map(\.translation))
        XCTAssertEqual(service.events.filter { $0.event == 352 }.reduce(into: Data()) { $0.append($1.audio) },
                       turns.reduce(into: Data()) { $0.append($1.translatedAudio) })
        XCTAssertTrue(service.sessions.contains { $0.turn != nil && $0.configuration?.source != $0.turn?.source })
    }

    @MainActor
    func testDisconnectSilencesDelayedCloudAudioAndCaptions() async throws {
        let service = ReplayService()
        service.holdFinish = true
        let client = service.makePair()
        try await client.connect(key: "offline", configuration: ASTConfiguration(source: "zh", target: "ar"))
        try await waitUntil { service.events.contains { $0.event == 150 } }
        try await speak(.arabic, to: client)
        try await waitUntil { service.sessions.contains { $0.receivedFinish } }
        XCTAssertFalse(service.events.contains { $0.event == 352 || $0.event == 661 })
        client.disconnect()
        let count = service.events.count
        for session in service.sessions { session.emitCloudResult() }
        await Task.yield()
        XCTAssertEqual(service.events.count, count)
        XCTAssertTrue(service.errors.isEmpty)
    }

    @MainActor
    private func livePair(_ service: ReplayService, partner: String = "ar") async throws -> VolcenginePairClient {
        service.holdFinish = true
        let client = service.makePair()
        try await client.connect(key: "offline", configuration: ASTConfiguration(source: "zh", target: partner))
        try await waitUntil { service.events.contains { $0.event == 150 } }
        try await client.sendAudio(SpokenTurn.mandarin.frames[0])
        try await waitUntil { service.sessions.first?.speechFrames.count == 1 }
        return client
    }

    @MainActor
    func testThreeVerifiedSentencesStartAudioBeforeFinishWithoutDoublePlay() async throws {
        let service = ReplayService()
        let client = try await livePair(service, partner: "pt")
        defer { client.disconnect() }
        let socket = try XCTUnwrap(service.sessions.first)
        var expected = Data()
        for (i, text) in ["Qual é o preço?", "Podemos entregar amanhã.", "Muito obrigado."].enumerated() {
            if i > 0 {
                try await client.sendAudio(SpokenTurn.mandarin.frames[i])
                socket.receive(ASTResponse(event: 350))
                socket.receive(ASTResponse(event: 352, audio: Data([UInt8(i), 0])))
            }
            // The first voice is already queued by ReplaySocket, before any captions.
            socket.receive(ASTResponse(event: 652, text: ["价格多少？", "明天交货。", "谢谢。"][i], sourceLanguage: "zh"))
            socket.receive(ASTResponse(event: 654, text: text))
            XCTAssertEqual(service.played, expected, "Unverified voice escaped")
            socket.receive(ASTResponse(event: 655))
            expected.append(i == 0 ? Data(SpokenTurn.mandarin.translatedAudio.prefix(2)) : Data([UInt8(i), 0]))
            XCTAssertEqual(service.played, expected)
            XCTAssertFalse(socket.receivedFinish)
            socket.receive(ASTResponse(event: 352, audio: Data([UInt8(i + 10), 0])))
            expected.append(Data([UInt8(i + 10), 0]))
            socket.receive(ASTResponse(event: 351))
            XCTAssertEqual(service.played, expected)
        }
        XCTAssertEqual(service.events.filter { $0.event == 661 }.count, 3)
        try await client.finish()
        try await waitUntil { socket.receivedFinish }
        socket.receive(ASTResponse(event: 152))
        XCTAssertEqual(service.played, expected)
        XCTAssertEqual(service.events.filter { $0.event == 661 }.count, 3)
        XCTAssertEqual(service.events.last?.event, 152)
    }

    @MainActor
    func testOrdinarySpeakerOnlyWaitsForOneBreath() async throws {
        let service = ReplayService()
        let client = try await livePair(service)
        defer { client.disconnect() }
        client.requiresQuietSpeaker = { true }
        let socket = try XCTUnwrap(service.sessions.first)
        socket.receive(ASTResponse(event: 652, text: "明天交货。", sourceLanguage: "zh"))
        socket.receive(ASTResponse(event: 655, text: "التسليم غدا"))
        XCTAssertTrue(service.played.isEmpty)
        for _ in 0..<2 { try await client.sendAudio(Data(repeating: 0, count: PCMFramer.frameBytes)) }
        XCTAssertTrue(service.played.isEmpty)
        try await client.sendAudio(Data(repeating: 0, count: PCMFramer.frameBytes))
        XCTAssertEqual(service.played, Data(SpokenTurn.mandarin.translatedAudio.prefix(2)))
        XCTAssertFalse(socket.receivedFinish)
    }

    @MainActor
    func testDirectionChangesOnStrongPartialBeforeEndAndIgnoresOldAudio() async throws {
        for (partner, text) in [("ar", "كم سعر"), ("pt", "Qual é o preço"), ("es", "Cuánto cuesta este"), ("ru", "Сколько")] {
            let service = ReplayService()
            let client = try await livePair(service, partner: partner)
            defer { client.disconnect() }
            let first = try XCTUnwrap(service.sessions.first)
            first.receive(ASTResponse(event: 651, text: text))
            try await waitUntil { service.sessions.last?.configuration?.source == partner }
            first.receive(ASTResponse(event: 352, audio: Data([0xee, 0xef])))
            XCTAssertTrue(service.played.isEmpty)
            XCTAssertEqual(service.sessions.last?.configuration?.target, "zh")
        }
    }

    @MainActor
    func testConfirmedTurnReusesOneSocketAndKeepsNextVoicePrivate() async throws {
        let service = ReplayService()
        let client = try await livePair(service)
        defer { client.disconnect() }
        let socket = try XCTUnwrap(service.sessions.first)
        var first = ASTResponse(event: 652, text: "你好。", sourceLanguage: "zh")
        first.endMilliseconds = 80
        socket.receive(first)
        socket.receive(ASTResponse(event: 655, text: "مرحبا"))
        socket.receive(ASTResponse(event: 351))
        let firstAudio = service.played
        XCTAssertFalse(firstAudio.isEmpty)
        for _ in 0..<6 { try await client.sendAudio(Data(repeating: 0, count: PCMFramer.frameBytes)) }
        try await client.sendAudio(SpokenTurn.mandarin.frames[1])
        try await waitUntil { socket.speechFrames.count == 2 }
        XCTAssertEqual(service.sessions.count, 1)
        XCTAssertFalse(socket.receivedFinish)
        socket.receive(ASTResponse(event: 350))
        socket.receive(ASTResponse(event: 352, audio: Data([7, 8])))
        XCTAssertEqual(service.played, firstAudio)
        socket.receive(ASTResponse(event: 655, text: "شكرا"))
        XCTAssertEqual(service.played, firstAudio)
        socket.receive(ASTResponse(event: 652, text: "谢谢。", sourceLanguage: "zh"))
        XCTAssertEqual(service.played, firstAudio + Data([7, 8]))
    }

    @MainActor
    func testMixedTurnOnlyReplaysUntranslatedTail() async throws {
        let service = ReplayService()
        let client = try await livePair(service)
        defer { client.disconnect() }
        let socket = try XCTUnwrap(service.sessions.first)
        let second = SpokenTurn.arabic.frames[0]
        try await client.sendAudio(second)
        var first = ASTResponse(event: 652, text: "你好。", sourceLanguage: "zh")
        first.endMilliseconds = 80
        socket.receive(first)
        socket.receive(ASTResponse(event: 655, text: "مرحبا"))
        socket.receive(ASTResponse(event: 351))
        let originalAudio = service.played
        XCTAssertFalse(originalAudio.isEmpty)
        socket.receive(ASTResponse(event: 350))
        socket.receive(ASTResponse(event: 352, audio: Data([0xee, 0xef])))
        socket.receive(ASTResponse(event: 652, text: "كم السعر؟", sourceLanguage: "ar"))
        socket.receive(ASTResponse(event: 655, text: "كم السعر؟"))
        socket.receive(ASTResponse(event: 351))
        try await client.finish()
        try await waitUntil { socket.receivedFinish }
        socket.receive(ASTResponse(event: 152))
        try await waitUntil { service.sessions.count == 2 && service.sessions.last?.receivedFinish == true }
        XCTAssertEqual(service.sessions.last?.speechFrames, [second])
        XCTAssertEqual(service.played, originalAudio)
        service.sessions.last?.emitCloudResult()
        XCTAssertEqual(service.played, originalAudio + SpokenTurn.arabic.translatedAudio)
        XCTAssertEqual(service.events.filter { $0.event == 661 }.count, 2)
    }

    @MainActor
    func testSubtitleModeNeverReleasesPCMAndPublishesBeforeStop() async throws {
        let service = ReplayService()
        let client = service.makePair()
        defer { client.disconnect() }
        try await client.connect(key: "offline", configuration: ASTConfiguration(source: "zh", target: "es", mode: .subtitles))
        try await waitUntil { service.events.contains { $0.event == 150 } }
        try await client.sendAudio(SpokenTurn.mandarin.frames[0])
        try await waitUntil { service.sessions.first?.speechFrames.count == 1 }
        let socket = try XCTUnwrap(service.sessions.first)
        socket.receive(ASTResponse(event: 652, text: "这是多少钱？", sourceLanguage: "zh"))
        socket.receive(ASTResponse(event: 655, text: "¿Cuánto cuesta?"))
        XCTAssertEqual(service.events.last?.event, 661)
        XCTAssertTrue(service.played.isEmpty)
        XCTAssertFalse(socket.receivedFinish)
    }

    @MainActor
    func testUnfinishedFinalTextDoesNotDiscardSecondVoice() async throws {
        let service = ReplayService()
        let client = try await livePair(service, partner: "es")
        defer { client.disconnect() }
        let socket = try XCTUnwrap(service.sessions.first)
        socket.receive(ASTResponse(event: 652, text: "你好。", sourceLanguage: "zh"))
        socket.receive(ASTResponse(event: 655, text: "Hola."))
        socket.receive(ASTResponse(event: 351))
        let prefix = service.played
        socket.receive(ASTResponse(event: 350))
        socket.receive(ASTResponse(event: 352, audio: Data([33, 34])))
        socket.receive(ASTResponse(event: 651, text: "谢谢。"))
        socket.receive(ASTResponse(event: 654, text: "Gracias."))
        XCTAssertEqual(service.played, prefix)
        try await client.finish()
        try await waitUntil { socket.receivedFinish }
        socket.receive(ASTResponse(event: 152))
        XCTAssertEqual(service.played, prefix + Data([33, 34]))
        XCTAssertEqual(service.events.filter { $0.event == 661 }.map(\.text), ["Hola.", "Gracias."])
    }

    @MainActor
    func testRawSpeakerNoiseCannotHoldJapaneseOrMalayForWholeTurn() async throws {
        for (partner, text) in [("ja", "これは何だ？"), ("ms", "Apa khabar?")] {
            let service = ReplayService()
            let client = try await livePair(service, partner: partner)
            defer { client.disconnect() }
            var stats = VolcenginePairClient.Diagnostics()
            client.onDiagnostics = { stats = $0 }
            client.requiresQuietSpeaker = { true }
            let socket = try XCTUnwrap(service.sessions.first)
            socket.receive(ASTResponse(event: 652, text: "这是什么？", sourceLanguage: "zh"))
            let start = ProcessInfo.processInfo.systemUptime
            socket.receive(ASTResponse(event: 655, text: text))
            socket.receive(ASTResponse(event: 351))
            XCTAssertTrue(service.played.isEmpty)
            // A steady fan at about -48 dBFS keeps the old 240ms quiet
            // detector above its threshold. Supply no silent frames at all.
            let noise = Data(repeating: 1, count: PCMFramer.frameBytes)
            XCTAssertTrue(SpeechBoundary.startsSpeech(PCMLevel.normalized(noise)))
            for _ in 0..<6 {
                try await client.sendAudio(noise)
                try await Task.sleep(nanoseconds: 80_000_000)
            }
            try await waitUntil { !service.played.isEmpty }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            XCTAssertLessThan(elapsed, 1.5, "A background noise packet rearmed the wait")
            XCTAssertFalse(socket.receivedFinish)
            XCTAssertEqual(stats.speakerDeadlines, 1)
            XCTAssertEqual(stats.subtitleToAudioMS, 0)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(stats.readyToPlayerMS), 300)
            let expected = Data(SpokenTurn.mandarin.translatedAudio.prefix(2))
            XCTAssertEqual(service.played, expected)
            try await client.finish()
            try await waitUntil { socket.receivedFinish }
            socket.receive(ASTResponse(event: 152))
            XCTAssertEqual(service.played, expected)
        }
    }

    @MainActor
    func testSpeakerDeadlineCannotAuthoriseUnverifiedOrRetiredAudio() async throws {
        let service = ReplayService()
        let client = try await livePair(service)
        client.requiresQuietSpeaker = { true }
        let socket = try XCTUnwrap(service.sessions.first)
        socket.receive(ASTResponse(event: 652, text: "明天送达。", sourceLanguage: "zh"))
        try await Task.sleep(nanoseconds: 420_000_000)
        XCTAssertTrue(service.played.isEmpty)
        socket.receive(ASTResponse(event: 655, text: "التسليم غدا"))
        client.disconnect()
        try await Task.sleep(nanoseconds: 420_000_000)
        XCTAssertTrue(service.played.isEmpty)
    }

    @MainActor
    func testLatePartialAfterFinishReversesWithoutWaitingForSessionEnd() async throws {
        let service = ReplayService()
        let client = try await livePair(service)
        defer { client.disconnect() }
        let old = try XCTUnwrap(service.sessions.first)
        try await client.finish()
        try await waitUntil { old.receivedFinish }
        old.receive(ASTResponse(event: 651, text: "كم سعر"))
        try await waitUntil { service.sessions.last?.configuration?.source == "ar" }
        old.receive(ASTResponse(event: 352, audio: Data([0xee, 0xef])))
        old.receive(ASTResponse(event: 152))
        XCTAssertEqual(service.sessions.count, 2)
        XCTAssertTrue(service.played.isEmpty)
    }

    @MainActor
    func testMissingVoiceStartRequiresVerifiedTextAndVoiceEnd() async throws {
        let service = ReplayService()
        let client = try await livePair(service, partner: "ja")
        defer { client.disconnect() }
        let socket = try XCTUnwrap(service.sessions.first)
        socket.receive(ASTResponse(event: 652, text: "这是什么？", sourceLanguage: "zh"))
        socket.receive(ASTResponse(event: 655, text: "これは何だ？"))
        socket.receive(ASTResponse(event: 351))
        let first = service.played
        XCTAssertFalse(first.isEmpty)
        let second = Data([13, 14])
        socket.receive(ASTResponse(event: 352, audio: second))
        socket.receive(ASTResponse(event: 652, text: "你好。", sourceLanguage: "zh"))
        socket.receive(ASTResponse(event: 655, text: "こんにちは。"))
        XCTAssertEqual(service.played, first)
        socket.receive(ASTResponse(event: 351))
        XCTAssertEqual(service.played, first + second)
        XCTAssertFalse(socket.receivedFinish)
    }

    @MainActor
    func testVerifiedAudioEndUnblocksQueuedTurnBeforeLateClose() async throws {
        let service = ReplayService()
        let client = try await livePair(service)
        defer { client.disconnect() }
        let socket = try XCTUnwrap(service.sessions.first)
        for _ in 0..<8 { try await client.sendAudio(Data(repeating: 0, count: PCMFramer.frameBytes)) }
        try await waitUntil { socket.receivedFinish }
        try await client.sendAudio(SpokenTurn.mandarin.frames[1])
        var final = ASTResponse(event: 652, text: "你好。", sourceLanguage: "zh")
        final.endMilliseconds = 80
        socket.receive(final)
        socket.receive(ASTResponse(event: 655, text: "مرحبا"))
        XCTAssertEqual(service.sessions.count, 1)
        socket.receive(ASTResponse(event: 351))
        try await waitUntil { service.sessions.count == 2 && service.sessions.last?.speechFrames.count == 1 }
        let before = service.events
        socket.receive(ASTResponse(event: 152))
        XCTAssertEqual(service.events, before)
        XCTAssertFalse(service.played.isEmpty)
    }

    @MainActor
    private func speak(_ turn: SpokenTurn, to client: VolcenginePairClient) async throws {
        for frame in turn.frames { try await client.sendAudio(frame) }
        for _ in 0..<12 { try await client.sendAudio(Data(repeating: 0, count: PCMFramer.frameBytes)) }
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(8)
        while !condition() {
            guard Date() < deadline else { throw ReplayError.timeout }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}

private enum ReplayError: Error { case timeout }

private enum SpokenTurn: Equatable {
    case arabic, mandarin

    var source: String { self == .arabic ? "ar" : "zh" }
    var original: String { self == .arabic ? "كم سعر هذه الدراجة؟" : "这辆车明天发货。" }
    var translation: String { self == .arabic ? "这辆自行车多少钱？" : "سيتم شحن الدراجة غدًا." }
    var translatedAudio: Data { self == .arabic ? Data([0x51, 0x52, 0x53, 0x54]) : Data([0x61, 0x62, 0x63, 0x64]) }
    var frames: [Data] {
        // Deterministic 16-bit PCM. The changing frame tag also detects dropped or reordered audio.
        (0..<12).map { index in
            let tag: UInt8 = self == .arabic ? 0x21 : 0x31
            let pattern: [UInt8] = [tag, 0x22, UInt8(index), 0xDE]
            return Data((0..<PCMFramer.frameBytes).map { pattern[$0 % pattern.count] })
        }
    }
}

@MainActor
private final class ReplayService {
    var played: Data { events.filter { $0.event == 352 }.reduce(into: Data()) { $0.append($1.audio) } }
    var sessions = [ReplaySocket]()
    var events = [ASTResponse]()
    var errors = [String]()
    var holdFinish = false
    var omitIncorrectTranscripts = false

    func makePair() -> VolcenginePairClient {
        VolcenginePairClient(onResponse: { [weak self] in self?.events.append($0) },
                             onError: { [weak self] in self?.errors.append($0.localizedDescription) },
                             makeClient: { [unowned self] receive, _ in
            let socket = ReplaySocket(receive: receive, service: self)
            self.sessions.append(socket)
            return socket
        })
    }
}

@MainActor
private final class ReplaySocket: TranslationClient {
    let receive: (ASTResponse) -> Void
    unowned let service: ReplayService
    var configuration: ASTConfiguration?
    var speechFrames = [Data]()
    var receivedFinish = false
    var turn: SpokenTurn? { speechFrames.first.map { $0.first == 0x21 ? .arabic : .mandarin } }

    init(receive: @escaping (ASTResponse) -> Void, service: ReplayService) {
        self.receive = receive
        self.service = service
    }

    func connect(key: String, configuration: ASTConfiguration) async throws {
        self.configuration = configuration
        receive(ASTResponse(event: 150))
    }

    func sendAudio(_ pcm: Data) async throws {
        guard pcm.contains(where: { $0 != 0 }) else { return }
        speechFrames.append(pcm)
        if speechFrames.count == 1, let turn {
            let correct = configuration?.source == turn.source
            send(350)
            send(352, audio: correct ? Data(turn.translatedAudio.prefix(2)) : Data([0xEE, 0xEF]))
            XCTAssertFalse(service.events.contains { $0.event == 352 && $0.audio.contains(0xEE) },
                           "Original-language audio escaped before language detection")
        }
    }

    func finish() async throws {
        receivedFinish = true
        if !service.holdFinish { emitCloudResult() }
    }

    func disconnect() {}

    // Intentionally allow callbacks after disconnect(), as buffered WebSocket callbacks can arrive late.
    func emitCloudResult() {
        guard let turn else { send(152); return }
        let correct = configuration?.source == turn.source
        if correct || !service.omitIncorrectTranscripts {
            send(650)
            send(651, text: turn.original)
            send(652, language: turn.source)
            send(653)
            send(654, text: correct ? turn.translation : turn.original)
            send(655)
        }
        send(352, audio: correct ? Data(turn.translatedAudio.suffix(2)) : Data([0xEE, 0xEF]))
        send(351)
        send(152)
    }

    private func send(_ event: Int, text: String = "", audio: Data = Data(), language: String? = nil) {
        var bytes = ProtoWire.int(2, UInt64(event))
        if !text.isEmpty { bytes += ProtoWire.string(4, text) }
        if !audio.isEmpty { bytes += ProtoWire.bytes(3, audio) }
        if let language { bytes += ProtoWire.string(10, language) }
        do { receive(try ASTResponse(data: bytes)) }
        catch { XCTFail("Malformed replay event: \(error)") }
    }
}
