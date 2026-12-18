import AVFoundation
import Combine
import Foundation
import UIKit

#if SUISHENG_EMBEDDED
private let preferencePrefix = "app.tongchuan.embedded."
#else
private let preferencePrefix = ""
#endif

enum LanguageField: String, Identifiable, Hashable {
    case source, target
    var id: Self { self }
}

@MainActor
final class InterpreterModel: ObservableObject {
    enum Phase: Equatable { case idle, connecting, live, finishing }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var source = CaptionLane()
    @Published private(set) var translation = CaptionLane()
    @Published private(set) var errorMessage: String?
    @Published private(set) var status = "准备就绪"
    @Published private(set) var playing = false
    @Published private(set) var route = "扬声器 / 耳机"
    @Published private(set) var inputLevel: Float = 0
    @Published private(set) var outputLevel: Float = 0
    @Published private(set) var inputBuffers = 0
    @Published private(set) var inputBytes = 0
    @Published private(set) var inputDevice = "尚未启动"
    @Published private(set) var localTest = false
    @Published private(set) var capturePausedForSpeaker = false
    @Published private(set) var capturedPackets = 0
    @Published private(set) var sentPackets = 0
    @Published private(set) var speakerSuppressedPackets = 0
    @Published private(set) var receivedAudioBytes = 0
    @Published private(set) var sourceCode = "zh"
    @Published private(set) var targetCode = "en"
    @Published private(set) var bidirectional = false
    @Published private(set) var volcenginePairAutomatic = false
    @Published private(set) var multilingualConversation = UserDefaults.standard.bool(forKey: "\(preferencePrefix)routing.multilingual") {
        didSet { UserDefaults.standard.set(multilingualConversation, forKey: "\(preferencePrefix)routing.multilingual") }
    }
    @Published private(set) var conversationNotice = ""
    private var turnTranslator: BailianTextTranslation?
    private var turnTask: Task<Void, Never>?
    @Published private(set) var detectedReplyCode: String?
    private var turnRouting = ConversationTurnRouting()
    private var speechSynthesis: BailianSpeechSynthesis?
    private var speechTask: Task<Void, Never>?
    private var speechGeneration = UUID()
    private var pendingSpeech: [(text: String, target: String)] = []
    private var pendingTurns: [(id: String, text: String, target: String, finalizedAt: Date)] = []
    private var finalizedTurns: Set<String> = []
    private let turnSpeaker = AVSpeechSynthesizer()
    @Published var subtitlesOnly = false {
        didSet { UserDefaults.standard.set(subtitlesOnly, forKey: "\(preferencePrefix)translation.subtitlesOnly") }
    }
    @Published var preferEchoCancellation = InterpreterModel.prefersEchoCancellation(in: .standard) {
        didSet { UserDefaults.standard.set(preferEchoCancellation, forKey: "\(preferencePrefix)capture.preferAEC") }
    }
    @Published var micMuted = false
    @Published var playbackEnabled = true {
        didSet {
            if !playbackEnabled {
                speechTask?.cancel(); speechTask = nil
                speechGeneration = UUID()
                pendingSpeech.removeAll()
                audio?.clearPlayback()
                turnSpeaker.stopSpeaking(at: .immediate)
            }
        }
    }
    @Published private(set) var provider: TranslationProvider = .volcengine
    @Published private(set) var listenChinese = UserDefaults.standard.bool(forKey: "\(preferencePrefix)listening.chinese") {
        didSet { UserDefaults.standard.set(listenChinese, forKey: "\(preferencePrefix)listening.chinese") }
    }
    @Published var deferChineseSpeech = UserDefaults.standard.bool(forKey: "\(preferencePrefix)listening.deferSpeech") {
        didSet { UserDefaults.standard.set(deferChineseSpeech, forKey: "\(preferencePrefix)listening.deferSpeech") }
    }
    @Published var bailianHost = UserDefaults.standard.string(forKey: "\(preferencePrefix)bailian.host") ?? "" {
        didSet { UserDefaults.standard.set(bailianHost, forKey: "\(preferencePrefix)bailian.host") }
    }
    @Published var keySaved = false
    @Published var showSettings = false
    @Published var automaticFallback = UserDefaults.standard.object(forKey: "\(preferencePrefix)routing.automatic") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automaticFallback, forKey: "\(preferencePrefix)routing.automatic") }
    }
    @Published var backupSource = UserDefaults.standard.string(forKey: "\(preferencePrefix)routing.source") ?? "zh" {
        didSet { UserDefaults.standard.set(backupSource, forKey: "\(preferencePrefix)routing.source") }
    }
    @Published var terminologyEnabled = UserDefaults.standard.object(forKey: "\(preferencePrefix)terms.enabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(terminologyEnabled, forKey: "\(preferencePrefix)terms.enabled") }
    }
    @Published var customTerms = UserDefaults.standard.string(forKey: "\(preferencePrefix)terms.text") ?? "" {
        didSet { UserDefaults.standard.set(customTerms, forKey: "\(preferencePrefix)terms.text") }
    }
    @Published var termsSource = UserDefaults.standard.string(forKey: "\(preferencePrefix)terms.source") ?? "zh" {
        didSet { UserDefaults.standard.set(termsSource, forKey: "\(preferencePrefix)terms.source") }
    }
    @Published var termsTarget = UserDefaults.standard.string(forKey: "\(preferencePrefix)terms.target") ?? "en" {
        didSet { UserDefaults.standard.set(termsTarget, forKey: "\(preferencePrefix)terms.target") }
    }
    @Published private(set) var switchNotice = ""
    @Published private(set) var latestFailure = ""
    @Published private(set) var firstTranslationDelay: Double?
    @Published private(set) var pairDiagnostics = VolcenginePairClient.Diagnostics()
    @Published private(set) var playbackQueuedMS: Int?
    @Published private(set) var handshakeMilliseconds: Int?
    @Published private(set) var captionDirection: String?
    @Published private(set) var previousCaptionSections: [ConversationCaptionSection] = []
    private var pendingVolcengineSwap = false
    private var captionTarget: String?
    private var pendingListeningChange = false
    private let chineseReader = AVSpeechSynthesizer()
    private var pendingLanguageChange: (field: LanguageField, code: String)?
    private var attempted: Set<TranslationProvider> = []
    private var sessionOutputMode: ASTMode?
    private var health = TranslationHealth()
    private var connectionStarted = Date()
    private var latestSourceItem = ""
    private var pendingSwitchReason = ""
    var configuredServices: String { TranslationProvider.allCases.filter { KeychainStore.read(provider: $0) != nil }.map(\.title).joined(separator: "、") }
    var glossaryCount: Int { configuration.glossary.count }
    private var client: (any TranslationClient)?
    private var audio: AudioIO?
    private var streamContinuation: AsyncStream<Data>.Continuation?
    private var sendTask: Task<Void, Never>?
    private var connectionTask: Task<Void, Never>?
    private var deadlineTask: Task<Void, Never>?
    private var drainTask: Task<Void, Never>?
    private var captureWatchdog: Task<Void, Never>?
    private var lastCapture = Date()
    private var skipCurrentSpeech = false
    private var awaitingVoicePacket = false
    private var speakerHoldUntil = Date.distantPast
    var microphonePermission: String {
        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted: return "已授权"
        case .denied: return "未授权"
        default: return "尚未询问"
        }
    }
    private var observers: [NSObjectProtocol] = []
    private var generation = UUID()
    var active: Bool { phase != .idle }
    var sourceLanguage: ASTLanguage { provider == .bailian ? BailianLanguages.automatic : ASTLanguages.source(sourceCode)! }
    var replyLanguage: ASTLanguage {
        detectedReplyCode.flatMap(BailianLanguages.target) ?? targetLanguage
    }

    var targetLanguage: ASTLanguage { provider == .bailian ? BailianLanguages.target(targetCode)! : ASTLanguages.target(targetCode)! }
    private static let pairPartners = ASTLanguages.spoken.filter { $0.id != "zh" && $0.defaultSpeech }
    var selectedVolcenginePartner: ASTLanguage? {
        guard provider == .volcengine, sourceCode == "zh" || targetCode == "zh" else { return nil }
        let partner = sourceCode == "zh" ? targetCode : sourceCode
        return Self.pairPartners.first { $0.id == partner }
    }
    var availableTargets: [ASTLanguage] {
        if multilingualConversation { return BailianLanguages.targets.filter { BailianTextTranslation.replyCodes.contains($0.id) } }
        if bidirectional || volcenginePairAutomatic { return Self.pairPartners }
        return provider == .bailian ? BailianLanguages.targets : ASTLanguages.targets(for: sourceCode)
    }
    var translationTitle: String {
        if bidirectional { return "中英自动互译" }
        if volcenginePairAutomatic { return "中文 ↔ \(targetLanguage.shortName)" }
        if multilingualConversation { return "多语自动对话 · 回复\(replyLanguage.shortName)" }
        return "\(sourceLanguage.shortName) → \(targetLanguage.shortName)"
    }
    private var outputMode: ASTMode {
        if let sessionOutputMode { return sessionOutputMode }
        if readsChineseOnFinish || multilingualConversation { return .subtitles }
        if provider == .bailian { return subtitlesOnly || !targetLanguage.defaultSpeech ? .subtitles : .speechToSpeech }
        if bidirectional { return subtitlesOnly ? .subtitles : .speechToSpeech }
        return ASTLanguages.mode(target: targetCode, subtitlesOnly: subtitlesOnly)
    }
    var producesSpeech: Bool { multilingualConversation ? !subtitlesOnly : outputMode == .speechToSpeech }
    var readsChineseOnFinish: Bool { listenChinese && deferChineseSpeech && !subtitlesOnly }
    var canReadChineseCaptions: Bool {
        !active && captionTarget == "zh" && translation.captions.contains { !$0.text.isEmpty }
    }
    var canSwap: Bool { provider == .volcengine && !bidirectional && !volcenginePairAutomatic && ASTLanguages.target(sourceCode) != nil }
    var canSwitchVolcengineDirection: Bool {
        canSwap && !localTest && (phase == .idle || phase == .live)
    }
    var volcengineOtherLanguage: ASTLanguage? {
        guard canSwap, sourceCode == "zh" || targetCode == "zh" else { return nil }
        let other = sourceCode == "zh" ? targetLanguage : sourceLanguage
        return other.id == "en" ? nil : other
    }
    var switchingVolcengineDirection: Bool { pendingVolcengineSwap }
    var configuration: ASTConfiguration {
        var config = ASTConfiguration(source: provider == .bailian ? "bailian-auto" : bidirectional ? "zhen" : sourceCode,
                         target: bidirectional ? "zhen" : multilingualConversation ? "zh" : targetCode,
                         mode: outputMode,
                         glossary: (try? glossary()) ?? [:])
        config.useGlossaryForRecognition = provider == .volcengine && terminologyEnabled
        return config
    }
    private func glossary() throws -> [String: String] {
        try TradeTerminology.combined(source: provider == .bailian ? "bailian-auto" : sourceCode,
            target: multilingualConversation ? "zh" : targetCode, enabled: terminologyEnabled, customSource: termsSource,
            customTarget: termsTarget, custom: customTerms)
    }
    private var eligibleBackup: (provider: TranslationProvider, configuration: ASTConfiguration)? {
        guard automaticFallback, !localTest, !listenChinese, !multilingualConversation, !bidirectional, !volcenginePairAutomatic,
              let next = FailoverPolicy.destination(current: provider, tried: attempted,
                  configured: Set(TranslationProvider.allCases.filter { KeychainStore.read(provider: $0) != nil })),
              let recipe = FailoverPolicy.configuration(for: next, current: configuration, automaticSource: backupSource) else { return nil }
        if next == .bailian && (try? BailianWire.normalizedHost(bailianHost)) == nil { return nil }
        return (next, recipe)
    }
    var fallbackDescription: String {
        if multilingualConversation || bidirectional || volcenginePairAutomatic { return "自动对话使用当前服务。连接失败时保留自动方向，可重试或改用另一种模式。" }
        if listenChinese { return "听外语模式需要百炼自动识别源语言。不会切到固定源语种。" }
        let current = configuration
        let next: TranslationProvider = provider == .bailian ? .volcengine : .bailian
        guard KeychainStore.read(provider: next) != nil else { return "备用\(next.title)尚未配置Key；仍可单独使用当前服务。" }
        if next == .bailian && (try? BailianWire.normalizedHost(bailianHost)) == nil { return "备用百炼API Host尚未配置，不会自动切换。" }
        guard let recipe = FailoverPolicy.configuration(for: next, current: current, automaticSource: backupSource) else {
            return "备用服务不支持当前方向或译音能力，本次不会自动降级或改变目标语言。"
        }
        if next == .volcengine {
            return "百炼自动识别；备用火山按\(ASTLanguages.source(recipe.source)?.name ?? recipe.source) → \(targetLanguage.name)。请确保备用源语言与你说的语言一致。"
        }
        return "当前服务连接失败、8秒未就绪或完整原文10秒无译文时，最多切换一次；先关闭旧会话，再启用备用。不会同时上传两家。"
    }
    func selectSource(_ code: String) {
        guard provider == .volcengine, !active, ASTLanguages.source(code) != nil else { return }
        bidirectional = false; volcenginePairAutomatic = false; sourceCode = code
        if ASTLanguages.validationError(source: code, target: targetCode) != nil {
            targetCode = code == "zh" ? "en" : "zh"
        }
        restoreAutomaticPartnerIfPreferred()
        persistLanguages()
    }
    func selectTarget(_ code: String) {
        guard !active, availableTargets.contains(where: { $0.id == code }) else { return }
        if provider == .volcengine, bidirectional || volcenginePairAutomatic {
            setAutomaticPartner(code)
            persistLanguages()
            return
        }
        if code != "zh" { listenChinese = false }
        if code == "zh" { multilingualConversation = false }
        bidirectional = false; targetCode = code
        restoreAutomaticPartnerIfPreferred()
        persistLanguages()
    }
    func enterChineseListening() {
        guard !localTest else { return }
        if active {
            pendingListeningChange = true
            stop()
            return
        }
        if !listenChinese {
            UserDefaults.standard.set(provider.rawValue, forKey: "\(preferencePrefix)listening.replyProvider")
            UserDefaults.standard.set(targetCode, forKey: "\(preferencePrefix)listening.replyTarget")
        }
        multilingualConversation = false
        selectProvider(.bailian, preserveCaptions: true)
        selectTarget("zh")
        listenChinese = true
        subtitlesOnly = false
        playbackEnabled = true
        if !keySaved || (try? BailianWire.normalizedHost(bailianHost)) == nil { showSettings = true }
    }
    func exitChineseListening() {
        guard !active else { return }
        listenChinese = false
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: "\(preferencePrefix)listening.replyProvider"), let previous = TranslationProvider(rawValue: saved) {
            selectProvider(previous, preserveCaptions: true)
        }
        if provider == .volcengine { selectSource("zh") }
        selectTarget(defaults.string(forKey: "\(preferencePrefix)listening.replyTarget") ?? "en")
    }
    func requestLanguageChange(_ field: LanguageField, code: String) {
        guard !localTest else { return }
        if active {
            pendingLanguageChange = (field, code)
            stop()
        } else if field == .source {
            selectSource(code)
        } else {
            selectTarget(code)
        }
    }
    func selectPair(source: String, target: String) {
        guard provider == .volcengine, !active, ASTLanguages.validationError(source: source, target: target) == nil else { return }
        selectFixedDirection()
        bidirectional = false; sourceCode = source; targetCode = target; persistLanguages()
    }
    func swapLanguages() {
        guard canSwap else { return }
        selectPair(source: targetCode, target: sourceCode)
    }
    func switchVolcengineDirection() {
        guard canSwitchVolcengineDirection else { return }
        if phase == .idle {
            swapLanguages()
            return
        }
        pendingVolcengineSwap = true
        stop()
    }
    func selectBidirectional() {
        guard !active else { return }
        listenChinese = false
        multilingualConversation = false
        selectProvider(.volcengine, preserveCaptions: true)
        setAutomaticPartner("en")
        persistLanguages()
    }
    func selectVolcenginePairConversation() {
        guard !active else { return }
        let previous = selectedVolcenginePartner?.id ?? targetCode
        let saved = UserDefaults.standard.string(forKey: "\(preferencePrefix)routing.lastFirePartner")
        let partner = [previous, saved].compactMap { $0 }.first { code in
            code != "en" && Self.pairPartners.contains { $0.id == code }
        } ?? "ar"
        selectProvider(.volcengine, preserveCaptions: true)
        listenChinese = false
        multilingualConversation = false
        setAutomaticPartner(partner)
        persistLanguages()
    }
    private func setAutomaticPartner(_ partner: String) {
        sourceCode = "zh"; targetCode = partner
        bidirectional = partner == "en"
        volcenginePairAutomatic = !bidirectional
        UserDefaults.standard.set(false, forKey: "\(preferencePrefix)routing.fireExplicitFixed")
        if volcenginePairAutomatic { UserDefaults.standard.set(partner, forKey: "\(preferencePrefix)routing.lastFirePartner") }
    }
    private func restoreAutomaticPartnerIfPreferred() {
        guard !UserDefaults.standard.bool(forKey: "\(preferencePrefix)routing.fireExplicitFixed"),
              let partner = selectedVolcenginePartner, partner.id != "en" else { return }
        setAutomaticPartner(partner.id)
    }
    func selectMultilingualConversation() {
        guard !active else { return }
        let reply = BailianTextTranslation.replyCodes.contains(targetCode) ? targetCode : "en"
        listenChinese = false
        selectProvider(.bailian, preserveCaptions: true)
        selectTarget(reply)
        multilingualConversation = true
    }
    func selectFixedDirection() {
        guard !active else { return }
        bidirectional = false
        volcenginePairAutomatic = false
        if provider == .volcengine { UserDefaults.standard.set(true, forKey: "\(preferencePrefix)routing.fireExplicitFixed") }
        multilingualConversation = false
        listenChinese = false
        persistLanguages()
    }
    private func persistLanguages() {
        UserDefaults.standard.set(sourceCode, forKey: "\(preferencePrefix)translation.\(provider.rawValue).source")
        UserDefaults.standard.set(targetCode, forKey: "\(preferencePrefix)translation.\(provider.rawValue).target")
        if provider == .volcengine { UserDefaults.standard.set(bidirectional, forKey: "\(preferencePrefix)routing.fireBilingual") }
    }
    func selectProvider(_ value: TranslationProvider, preserveCaptions: Bool = false) {
        guard !active, value != provider else { return }
        listenChinese = false
        multilingualConversation = false
        provider = value
        UserDefaults.standard.set(value.rawValue, forKey: "\(preferencePrefix)translation.provider")
        restoreLanguages(); keySaved = KeychainStore.read(provider: provider) != nil
        if !preserveCaptions { clearCaptions() }
    }
    private func restoreLanguages() {
        let defaults = UserDefaults.standard
        if provider == .bailian {
            sourceCode = "bailian-auto"
            let saved = defaults.string(forKey: "\(preferencePrefix)translation.bailian.target") ?? "en"
            targetCode = BailianLanguages.target(saved) != nil ? saved : "en"
        } else {
            let input = defaults.string(forKey: "\(preferencePrefix)translation.volcengine.source") ?? defaults.string(forKey: "\(preferencePrefix)translation.source") ?? "zh"
            let output = defaults.string(forKey: "\(preferencePrefix)translation.volcengine.target") ?? defaults.string(forKey: "\(preferencePrefix)translation.target") ?? "en"
            sourceCode = ASTLanguages.validationError(source: input, target: output) == nil ? input : "zh"
            targetCode = ASTLanguages.validationError(source: input, target: output) == nil ? output : "en"
        }
        bidirectional = provider == .volcengine && sourceCode == "zh" && targetCode == "en"
            && (defaults.object(forKey: "\(preferencePrefix)routing.fireBilingual") as? Bool ?? true)
        volcenginePairAutomatic = false
        restoreAutomaticPartnerIfPreferred()
    }
    init() {
        provider = TranslationProvider(rawValue: UserDefaults.standard.string(forKey: "\(preferencePrefix)translation.provider") ?? "") ?? .volcengine
        restoreLanguages()
        if provider != .bailian || targetCode != "zh" { listenChinese = false }
        if provider != .bailian || !BailianTextTranslation.replyCodes.contains(targetCode) { multilingualConversation = false }
        keySaved = KeychainStore.read(provider: provider) != nil
        subtitlesOnly = UserDefaults.standard.bool(forKey: "\(preferencePrefix)translation.subtitlesOnly")
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-reset-languages") {
            provider = .volcengine; sourceCode = "zh"; targetCode = "en"; subtitlesOnly = false
            listenChinese = false
            bidirectional = false
            volcenginePairAutomatic = false
            UserDefaults.standard.removeObject(forKey: "\(preferencePrefix)routing.fireExplicitFixed")
            multilingualConversation = false
            keySaved = KeychainStore.read(provider: provider) != nil
        }
        if ProcessInfo.processInfo.arguments.contains("--ui-auth-error") {
            errorMessage = ConnectionFailure(provider: .volcengine, status: 401).localizedDescription
            status = "连接已停止"
        }
        if ProcessInfo.processInfo.arguments.contains("--ui-speaking") {
            playing = true; outputLevel = 0.7
        }
        if ProcessInfo.processInfo.arguments.contains("--ui-captions") {
            source.append("您好，我想了解这款电动车的续航和交货时间。"); source.end()
            translation.append("Hello, I would like to know the range and delivery time of this electric bike."); translation.end()
        }
        #endif
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                             object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.active else { return }
                self.fail("音频被来电或其他应用中断。请返回后重新开始。")
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                             object: nil, queue: .main) { [weak self] notification in
            let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor in
                guard let self else { return }
                self.route = self.audio?.routeName ?? "扬声器 / 耳机"
                if self.active && reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    self.fail("耳机或音频设备已断开。请确认播放设备后重新开始。")
                }
            }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                             object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.active else { return }
                self.cleanup()
                self.status = "已停止：应用进入后台"
            }
        })
    }
    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    func saveKey(_ value: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard trimmed.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }), trimmed.count >= 16 else {
            throw BailianError("请只粘贴完整Key，不要附带说明文字、换行或空格。")
        }
        if provider == .bailian {
            bailianHost = try BailianWire.normalizedHost(bailianHost)
            guard trimmed.hasPrefix("sk-"), !trimmed.contains("*") else { throw BailianError("请填写完整的百炼 API Key。") }
        }
        try KeychainStore.save(trimmed, provider: provider)
        keySaved = true
        if !active {
            errorMessage = nil
            status = "准备就绪"
        }
    }
    func deleteKey() throws { try KeychainStore.delete(provider: provider); keySaved = false }
    func clearCaptions() {
        source = CaptionLane(); translation = CaptionLane(); errorMessage = nil
        captionDirection = nil
        captionTarget = nil
        previousCaptionSections.removeAll()
    }
    func readChineseCaptions() {
        guard canReadChineseCaptions else { return }
        guard let voice = AVSpeechSynthesisVoice(language: "zh-CN") else {
            errorMessage = "系统没有可用的中文朗读声音，请在 iPhone 设置中下载。"
            return
        }
        chineseReader.stopSpeaking(at: .immediate)
        chineseReader.usesApplicationAudioSession = false
        for caption in translation.captions where !caption.text.isEmpty {
            let utterance = AVSpeechUtterance(string: caption.text)
            utterance.voice = voice
            chineseReader.speak(utterance)
        }
    }
    func interruptPlayback() {
        skipCurrentSpeech = true
        audio?.clearPlayback()
        turnSpeaker.stopSpeaking(at: .immediate)
    }

    // This test uses the exact recording path as a real session, without opening
    // a WebSocket or needing a key. It remains active until the user stops it.
    func testMicrophone() {
        guard !active else { return }
        resetAudioStats(); clearCaptions(); localTest = true
        phase = .connecting; status = "正在启动本机麦克风测试"
        let run = UUID(); generation = run
        connectionTask = Task { [weak self] in
            guard let self else { return }
            let allowed = await withCheckedContinuation { continuation in
                AVAudioSession.sharedInstance().requestRecordPermission { continuation.resume(returning: $0) }
            }
            guard self.generation == run else { return }
            guard allowed else { self.fail("麦克风权限被拒绝。请在 iPhone 设置中允许当前应用使用麦克风。"); return }
            guard await self.startVerifiedCapture(run: run) else { return }
            self.phase = .live; self.status = "本机收音测试中 · 不联网"
            UIApplication.shared.isIdleTimerDisabled = true
        }
    }
    private var captureFailureDescription: String {
        "麦克风\(microphonePermission)，但\(captureMethod)\(inputBuffers == 0 ? "没有返回缓冲" : "没有产生有效 PCM 包")。输入：\(inputDevice)；回调 \(inputBuffers) 次，\(inputBytes) 字节。请打开连接诊断查看。"
    }
    private func resetAudioStats() {
        pairDiagnostics = .init()
        playbackQueuedMS = nil; awaitingVoicePacket = false
        capturedPackets = 0; sentPackets = 0; receivedAudioBytes = 0
        speakerSuppressedPackets = 0
        inputBuffers = 0; inputBytes = 0; inputLevel = 0; outputLevel = 0
        inputDevice = "尚未启动"; capturePausedForSpeaker = false
        speakerHoldUntil = .distantPast
    }

    func start() { startSession(resuming: false) }
    private func startSession(resuming: Bool) {
        guard phase == .idle else { return }
        chineseReader.stopSpeaking(at: .immediate)
        if !resuming {
            attempted = []; switchNotice = ""; latestFailure = ""; pendingSwitchReason = ""
            conversationNotice = ""
        }
        attempted.insert(provider)
        do { _ = try glossary() } catch { errorMessage = error.localizedDescription; return }
        health = TranslationHealth(); latestSourceItem = ""; firstTranslationDelay = nil; handshakeMilliseconds = nil
        if provider == .volcengine, !bidirectional, let error = ASTLanguages.validationError(source: sourceCode, target: targetCode) {
            errorMessage = error; return
        }
        if provider == .bailian {
            do { bailianHost = try BailianWire.normalizedHost(bailianHost) }
            catch { errorMessage = error.localizedDescription; showSettings = true; return }
        }
        guard let key = KeychainStore.read(provider: provider), !key.isEmpty else {
            keySaved = false
            serviceFailed("\(provider.title)尚未保存可用的 API Key。")
            if phase == .idle { showSettings = true }
            return
        }
        if multilingualConversation {
            do {
                turnTranslator = try BailianTextTranslation(host: bailianHost, key: key)
                speechSynthesis = BailianSpeechSynthesis(host: bailianHost, key: key)
            }
            catch { errorMessage = error.localizedDescription; return }
        }
        if !resuming {
            clearCaptions()
            captionDirection = translationTitle
            captionTarget = multilingualConversation || bidirectional || volcenginePairAutomatic ? nil : targetCode
        }
        else { source.end(); translation.end(); errorMessage = nil }
        micMuted = false
        resetAudioStats(); localTest = false; skipCurrentSpeech = false
        phase = .connecting; status = "正在申请麦克风并连接"
        let run = UUID(); generation = run
        connectionTask = Task { [weak self] in
            guard let self else { return }
            let allowed = await withCheckedContinuation { continuation in
                if #available(iOS 17.0, *) {
                    AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
                } else {
                    AVAudioSession.sharedInstance().requestRecordPermission { continuation.resume(returning: $0) }
                }
            }
            guard self.generation == run && !Task.isCancelled else { return }
            guard allowed else { self.fail("麦克风权限未开启。请在 iPhone 设置中允许当前应用使用麦克风。"); return }
            self.status = "正在准备麦克风"
            guard await self.startVerifiedCapture(run: run) else { return }
            self.status = "正在连接\(self.provider.title)"
            self.connectionStarted = Date()
            let onResponse: (ASTResponse) -> Void = { [weak self] response in
                guard let self, self.generation == run else { return }
                self.receive(response)
            }
            let onError: (Error) -> Void = { [weak self] error in
                guard let self, self.generation == run else { return }
                self.serviceFailed(self.describe(error))
            }
            let client: any TranslationClient
            do {
                if self.provider == .bailian {
                    client = try BailianClient(host: self.bailianHost, onResponse: onResponse, onError: onError)
                } else if self.volcenginePairAutomatic {
                    let pair = VolcenginePairClient(onResponse: onResponse, onError: onError)
                    pair.onDiagnostics = { [weak self] stats in
                        guard let self, self.generation == run else { return }
                        self.pairDiagnostics = stats
                    }
                    pair.requiresQuietSpeaker = { [weak self] in
                        guard let self, self.playbackEnabled, let audio = self.audio else { return false }
                        return audio.isSpeaker && !audio.echoCancelledCapture
                    }
                    client = pair
                } else { client = ASTClient(onResponse: onResponse, onError: onError) }
            } catch { self.fail(error.localizedDescription); return }
            self.client = client
            self.deadlineTask = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: self?.eligibleBackup != nil ? 8_000_000_000 : 20_000_000_000) } catch { return }
                guard let self, self.generation == run, self.phase == .connecting else { return }
                self.serviceFailed("\(self.provider.title)连接超时，尚未确认同传会话。")
            }
            do { try await client.connect(key: key, configuration: self.configuration) }
            catch { if self.generation == run && !Task.isCancelled { self.serviceFailed(self.describe(error)) } }
        }
    }

    #if DEBUG
    func attachFixedPlaybackForTest(_ output: AudioIO) {
        provider = .volcengine
        sourceCode = "zh"; targetCode = "ar"
        multilingualConversation = false; volcenginePairAutomatic = false; bidirectional = false
        listenChinese = false; subtitlesOnly = false
        audio = output; phase = .live
    }

    func replayProviderEventForTest(_ response: ASTResponse) { receive(response) }
    #endif

    private func receive(_ response: ASTResponse) {
        if ![0, 21000, 20000000].contains(response.statusCode) || response.event == 153 {
            serviceFailed("\(provider.title)服务错误 \(response.statusCode)：\(response.message.isEmpty ? "请检查服务权限、余额和语言配置。" : response.message)")
            return
        }
        switch response.event {
        case 150:
            guard phase == .connecting else { return }
            deadlineTask?.cancel()
            handshakeMilliseconds = Int(Date().timeIntervalSince(connectionStarted) * 1000)
            persistLanguages()
            if automaticFallback { UserDefaults.standard.set(provider.rawValue, forKey: "\(preferencePrefix)translation.provider") }
            if !pendingSwitchReason.isEmpty { switchNotice = pendingSwitchReason + " 已连接；切换期间请重说最后一句。" }
            phase = .live; status = "正在聆听"
            lastCapture = Date()
            UIApplication.shared.isIdleTimerDisabled = true
        case 660:
            if multilingualConversation {
                let id = response.captionID
                guard !finalizedTurns.contains(id) else { return }
                if !translation.contains(remoteID: id) {
                    translation.set(id: id, text: "", final: false)
                }
                source.set(id: id, text: response.text, final: response.final)
                if response.final {
                    enqueueConversationTurn(id: id, text: response.text, providerLanguage: response.sourceLanguage)
                }
                return
            }
            if latestSourceItem != response.captionID { latestSourceItem = response.captionID; health.sourceBegan() }
            if volcenginePairAutomatic { conversationNotice = "" }
            source.set(id: response.captionID, text: response.text, final: response.final, direction: turnDirection(response))
            if response.final && !response.text.isEmpty { health.sourceCompleted(at: Date()) }
        case 661:
            if multilingualConversation { return }
            translation.set(id: response.captionID, text: response.text, final: response.final, direction: turnDirection(response))
            if !response.text.isEmpty { health.translated(at: Date()); firstTranslationDelay = health.lastLatency }
        case 662 where volcenginePairAutomatic: conversationNotice = response.text
        case 650: source.begin(); health.sourceBegan()
        case 651: source.append(response.text)
        case 652:
            source.end(finalText: response.text)
            if source.captions.last?.text.isEmpty == false { health.sourceCompleted(at: Date()) }
        case 653: translation.begin()
        case 654:
            translation.append(response.text)
            if !response.text.isEmpty { health.translated(at: Date()); firstTranslationDelay = health.lastLatency }
        case 655:
            translation.end(finalText: response.text)
            if !response.text.isEmpty { health.translated(at: Date()); firstTranslationDelay = health.lastLatency }
        case 350:
            skipCurrentSpeech = false
            awaitingVoicePacket = true
        case 352:
            receivedAudioBytes += response.audio.count
            guard !multilingualConversation && producesSpeech && playbackEnabled && !skipCurrentSpeech,
                  let audio, !response.audio.isEmpty else { return }
            if awaitingVoicePacket {
                // Estimate queued audio ahead of this sentence, excluding the new packet.
                playbackQueuedMS = Int(Double(audio.pendingSamples) * 1000 / provider.outputRate)
                awaitingVoicePacket = false
            }
            do { try audio.play(response.audio) } catch { fail(error.localizedDescription) }
        case 152, 151:
            finishReceiving()
        default: break // Includes usage, sentence boundaries, and future events.
        }
    }

    private func turnDirection(_ response: ASTResponse) -> String? {
        guard volcenginePairAutomatic, let language = response.sourceLanguage else { return nil }
        return language == "zh" ? "中文 → \(targetLanguage.shortName)" : "\(targetLanguage.shortName) → 中文"
    }

    private func enqueueConversationTurn(id: String, text: String, providerLanguage: String?) {
        let sentence = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty, let translator = turnTranslator,
              finalizedTurns.insert(id).inserted else { return }
        let target = turnRouting.route(text: sentence, providerLanguage: providerLanguage,
            hypotheses: ConversationTurnRouting.languageHypotheses(for: sentence),
            fallback: targetCode, supported: BailianTextTranslation.replyCodes)
        if detectedReplyCode != turnRouting.lastForeignLanguage {
            detectedReplyCode = turnRouting.lastForeignLanguage
        }
        guard pendingTurns.count < 16 else {
            conversationNotice = "文字翻译积压，这一句保留原文。请稍等再继续。"
            return
        }
        pendingTurns.append((id, sentence, target, Date()))
        guard turnTask == nil else { return }
        let run = generation
        turnTask = Task { [weak self] in
            guard let self else { return }
            while self.generation == run && !Task.isCancelled && !self.pendingTurns.isEmpty {
                let turn = self.pendingTurns.removeFirst()
                let target = turn.target
                do {
                    let terms = try TradeTerminology.combined(source: target == "zh" ? "bailian-auto" : "zh",
                        target: target, enabled: self.terminologyEnabled, customSource: self.termsSource,
                        customTarget: self.termsTarget, custom: self.customTerms)
                    let result = try await translator.translate(turn.text, to: target, terms: terms)
                    guard self.generation == run, !Task.isCancelled else { return }
                    guard self.translation.contains(remoteID: turn.id) else { continue }
                    self.translation.set(id: turn.id, text: result, final: true)
                    self.firstTranslationDelay = Date().timeIntervalSince(turn.finalizedAt)
                    if self.playbackEnabled && !self.subtitlesOnly { self.enqueueSpeech(result, target: target) }
                } catch {
                    guard self.generation == run, !Task.isCancelled else { return }
                    self.conversationNotice = error.localizedDescription
                }
            }
            if self.generation == run { self.turnTask = nil }
        }
    }

    private func enqueueSpeech(_ text: String, target: String) {
        guard pendingSpeech.count < 16 else {
            conversationNotice = "播报积压，这一句已保留字幕。"
            return
        }
        pendingSpeech.append((text, target))
        guard speechTask == nil else { return }
        let run = generation
        let speechRun = speechGeneration
        speechTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == run && self.speechGeneration == speechRun { self.speechTask = nil } }
            while self.generation == run, self.playbackEnabled, !Task.isCancelled, !self.pendingSpeech.isEmpty {
                let turn = self.pendingSpeech.removeFirst()
                var playedCloudAudio = false
                if let synth = self.speechSynthesis, BailianSpeechSynthesis.supports(turn.target) {
                    do {
                        try await synth.stream(turn.text, language: turn.target) { chunk in
                            guard self.generation == run, self.playbackEnabled, !Task.isCancelled,
                                  let audio = self.audio else { throw CancellationError() }
                            try audio.play(chunk)
                            playedCloudAudio = true
                            self.receivedAudioBytes += chunk.count
                        }
                        continue
                    } catch {
                        guard self.generation == run, self.playbackEnabled, !Task.isCancelled else { return }
                        if playedCloudAudio {
                            self.conversationNotice = "云端译音未完整播出，已保留完整字幕。"
                            continue
                        }
                        self.conversationNotice = "云端译音暂不可用，改用 iPhone 声音。"
                    }
                }
                while self.audio?.isPlaying == true {
                    do { try await Task.sleep(nanoseconds: 30_000_000) } catch { return }
                }
                guard self.generation == run, self.playbackEnabled, !Task.isCancelled else { return }
                if self.speakConversationTurn(turn.text, target: turn.target) {
                    repeat {
                        do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
                    } while self.turnSpeaker.isSpeaking
                }
            }
        }
    }

    @discardableResult
    private func speakConversationTurn(_ text: String, target: String) -> Bool {
        let voice = (target == "zh" ? AVSpeechSynthesisVoice(language: "zh-CN") : AVSpeechSynthesisVoice(language: target))
            ?? AVSpeechSynthesisVoice.speechVoices().first { $0.language.lowercased().hasPrefix(target + "-") }
        guard let voice else {
            conversationNotice = "已显示译文。系统缺少该语种的朗读声音。"
            return false
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        turnSpeaker.speak(utterance)
        playing = true
        return true
    }

    @Published private(set) var captureMethod = "尚未启动"
    private var captureAttempt = UUID()
    private var captureStartupError: String?

    private func startVerifiedCapture(run: UUID) async -> Bool {
        // AudioIO checks the actual speaker route after activating playAndRecord.
        // The previous route can be empty or still point to the receiver.
        for voice in Self.captureOrder(preferEchoCancellation: preferEchoCancellation) {
            guard generation == run, !Task.isCancelled else { return false }
            capturedPackets = 0; inputBuffers = 0; inputBytes = 0; captureStartupError = nil
            captureMethod = voice ? "系统回声消除收音" : "原生 PCM 录音队列"
            do {
                try prepareAudio(voiceProcessing: voice)
                let startupChecks = audio?.echoCancelledCapture == true && preferEchoCancellation ? 15 : 30
                for _ in 0..<startupChecks {
                    if captureStartupError != nil || capturedPackets > 0 { break }
                    try await Task.sleep(nanoseconds: 100_000_000)
                    guard generation == run else { return false }
                }
                if captureStartupError == nil && capturedPackets > 0 { return true }
            } catch {
                guard generation == run, !Task.isCancelled else { return false }
                captureStartupError = error.localizedDescription
            }
            captureAttempt = UUID()
            streamContinuation?.finish(); sendTask?.cancel(); captureWatchdog?.cancel()
            audio?.shutdown(); audio = nil
            status = "正在恢复麦克风收音"
        }
        fail(captureStartupError ?? captureFailureDescription)
        return false
    }

    nonisolated static func prefersEchoCancellation(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: "\(preferencePrefix)capture.preferAEC") as? Bool ?? true
    }

    nonisolated static func captureOrder(preferEchoCancellation: Bool) -> [Bool] {
        [preferEchoCancellation, !preferEchoCancellation]
    }

    private func prepareAudio(voiceProcessing: Bool) throws {
        let attempt = UUID(); captureAttempt = attempt
        let run = generation
        let stream = AsyncStream<Data>(bufferingPolicy: .bufferingOldest(16)) { self.streamContinuation = $0 }
        let continuation = streamContinuation!
        let audio = AudioIO(outputRate: provider.outputRate)
        self.audio = audio
        audio.onPlaybackChanged = { [weak self] value in
            guard let self, self.generation == run, self.captureAttempt == attempt else { return }
            self.playing = value
            if self.audio?.isSpeaker == true && (value || self.speakerHoldUntil == .distantFuture) {
                self.speakerHoldUntil = value ? .distantFuture : Date().addingTimeInterval(0.16)
            }
            if !value { self.outputLevel = 0 }
        }
        audio.onLevel = { [weak self] value in
            Task { @MainActor in
                guard let self, self.generation == run, self.captureAttempt == attempt else { return }
                self.inputLevel = self.micMuted ? 0 : max(value, self.inputLevel * 0.55)
            }
        }
        audio.onOutputLevel = { [weak self] value in
            Task { @MainActor in
                guard let self, self.generation == run, self.captureAttempt == attempt else { return }
                self.outputLevel = self.playing ? max(value, self.outputLevel * 0.65) : 0
            }
        }
        audio.onInputBuffer = { [weak self] bytes in
            Task { @MainActor in
                guard let self, self.generation == run, self.captureAttempt == attempt else { return }
                self.inputBuffers += 1; self.inputBytes += bytes
            }
        }
        do {
            try audio.start(voiceProcessing: voiceProcessing, emit: { [weak self] data in
                if case .dropped = continuation.yield(data) {
                    Task { @MainActor in
                        guard let self, self.generation == run, self.captureAttempt == attempt else { return }
                        self.serviceFailed("网络发送积压，已停止旧连接以避免延迟累积。")
                    }
                }
            }, failure: { [weak self] message in
                Task { @MainActor in
                    guard let self, self.generation == run, self.captureAttempt == attempt else { return }
                    if self.phase == .connecting { self.captureStartupError = message } else { self.fail(message) }
                }
            })
            captureMethod = audio.echoCancelledCapture ? "系统回声消除收音" : "原生 PCM 录音队列"
            route = audio.routeName
            inputDevice = audio.inputName.isEmpty ? "系统未提供输入路由" : audio.inputName
            sendTask = Task { [weak self] in
                do {
                    for await data in stream {
                        guard let self, self.generation == run, self.captureAttempt == attempt, !Task.isCancelled else { break }
                        self.capturedPackets += 1
                        self.lastCapture = Date()
                        guard self.phase == .live || self.phase == .finishing, let client = self.client else { continue }
                        if self.multilingualConversation {
                            let speaking = self.turnSpeaker.isSpeaking || audio.isPlaying
                            if self.playing && !speaking { self.speakerHoldUntil = Date().addingTimeInterval(0.16) }
                            if self.playing != speaking { self.playing = speaking }
                        }
                        self.capturePausedForSpeaker = audio.isSpeaker && (!audio.echoCancelledCapture || self.multilingualConversation) &&
                            (Date() < self.speakerHoldUntil || (self.multilingualConversation && self.turnSpeaker.isSpeaking))
                        if self.capturePausedForSpeaker && !self.micMuted { self.speakerSuppressedPackets += 1 }
                        let packet = (self.micMuted || self.capturePausedForSpeaker) ? Data(repeating: 0, count: data.count) : data
                        try await client.sendAudio(packet)
                        self.sentPackets += 1
                    }
                } catch {
                    guard let self, self.generation == run, self.captureAttempt == attempt, !Task.isCancelled else { return }
                    self.serviceFailed(self.describe(error))
                }
            }
            captureWatchdog = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                    guard let self, self.generation == run, self.captureAttempt == attempt else { return }
                    if self.phase == .live && !self.localTest && self.eligibleBackup != nil && self.health.stalled(at: Date(), suspended: self.micMuted || self.capturePausedForSpeaker || self.playing) {
                        self.serviceFailed("完整原文已返回，但等待译文超过10秒。"); return
                    }
                    if self.phase == .live && Date().timeIntervalSince(self.lastCapture) > 3 {
                        self.fail("麦克风音频流已中断，已结束连接。请检查音频设备后重新开始。"); return
                    }
                }
            }
        } catch { throw error }
    }

    func stop() {
        guard phase != .idle else { return }
        if localTest { cleanup(); status = "本机收音测试已结束"; return }
        if phase == .connecting { cleanup(); status = "已取消连接"; return }
        guard phase == .live else { return }
        phase = .finishing
        status = pendingVolcengineSwap ? "正在切换火山翻译方向" : "正在完成最后一句"
        audio?.stopCapture(); streamContinuation?.finish()
        let run = generation
        let sender = sendTask
        deadlineTask = Task { [weak self] in
            let timeout: UInt64 = self?.volcenginePairAutomatic == true ? 50_000_000_000 : 12_000_000_000
            do { try await Task.sleep(nanoseconds: timeout) } catch { return }
            guard let self, self.generation == run else { return }
            self.fail("服务未及时完成收尾，本次连接已关闭。已显示的字幕保留。")
        }
        Task { [weak self] in
            await sender?.value
            guard let self, self.generation == run else { return }
            do { try await self.client?.finish() } catch { self.fail(self.describe(error)); return }
        }
    }
    private func finishReceiving() {
        deadlineTask?.cancel()
        phase = .finishing
        status = pendingVolcengineSwap ? "播完本句后切换方向" : "正在播完译音"
        audio?.stopCapture(); streamContinuation?.finish()
        sendTask?.cancel()
        client?.disconnect()
        let run = generation
        drainTask = Task { [weak self] in
            for _ in 0..<220 {
                guard let self, self.generation == run else { return }
                if self.turnTask == nil && self.speechTask == nil && self.audio?.isPlaying != true && !self.turnSpeaker.isSpeaking { break }
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
            }
            guard let self, self.generation == run else { return }
            if self.turnTask != nil { self.conversationNotice = "部分文字翻译未及时返回，已保留收到的字幕。" }
            if self.speechTask != nil && self.turnTask == nil {
                self.conversationNotice = "部分译音未及时播完，已保留字幕。"
            }
            self.source.end(); self.translation.end()
            let shouldRead = self.readsChineseOnFinish && self.playbackEnabled
            let swap = self.pendingVolcengineSwap
            let wasMuted = self.micMuted
            self.cleanup()
            if swap {
                self.resumeWithSwappedVolcengineDirection(micWasMuted: wasMuted)
                return
            }
            self.status = "本次同传已结束"
            if shouldRead { self.readChineseCaptions() }
        }
    }
    private func resumeWithSwappedVolcengineDirection(micWasMuted: Bool) {
        if let captionDirection, (source.captions + translation.captions).contains(where: { !$0.text.isEmpty }) {
            previousCaptionSections.append(ConversationCaptionSection(
                direction: captionDirection, source: source.captions, translation: translation.captions))
            if previousCaptionSections.count > 12 { previousCaptionSections.removeFirst() }
        }
        source = CaptionLane(); translation = CaptionLane()
        swapLanguages()
        captionDirection = translationTitle
        captionTarget = targetCode
        attempted = []; attempted.insert(.volcengine)
        switchNotice = ""; latestFailure = ""; pendingSwitchReason = ""
        startSession(resuming: true)
        if active { micMuted = micWasMuted }
    }

    private func serviceFailed(_ message: String) {
        latestFailure = message
        guard phase != .finishing, let backup = eligibleBackup else { fail(message); return }
        let next = backup.provider; let recipe = backup.configuration
        let old = provider
        cleanup() // Invalidate all old callbacks and close socket/audio before creating another provider.
        sessionOutputMode = recipe.mode
        provider = next; sourceCode = next == .bailian ? "bailian-auto" : recipe.source
        targetCode = recipe.target; bidirectional = false
        keySaved = KeychainStore.read(provider: next) != nil
        pendingSwitchReason = "\(old.title)未就绪或响应过慢，已切换\(next.title)。"
        switchNotice = pendingSwitchReason
        startSession(resuming: true)
    }
    func fail(_ message: String) {
        cleanup(); errorMessage = message; status = "连接已停止"
    }
    #if SUISHENG_EMBEDDED
    func releaseForHost() {
        pendingLanguageChange = nil
        pendingListeningChange = false
        chineseReader.stopSpeaking(at: .immediate)
        cleanup()
        clearCaptions()
    }
    #endif

    func leaveDirectMode() {
        guard phase != .idle else { return }
        pendingLanguageChange = nil
        cleanup()
    }

    private func cleanup() {
        pendingVolcengineSwap = false
        sessionOutputMode = nil
        generation = UUID()
        deadlineTask?.cancel(); drainTask?.cancel(); connectionTask?.cancel(); captureWatchdog?.cancel()
        turnTask?.cancel(); turnTask = nil
        speechTask?.cancel(); speechTask = nil
        speechSynthesis?.close(); speechSynthesis = nil
        pendingSpeech.removeAll()
        turnRouting = ConversationTurnRouting(); detectedReplyCode = nil
        turnTranslator?.close(); turnTranslator = nil
        pendingTurns.removeAll(); finalizedTurns.removeAll()
        turnSpeaker.stopSpeaking(at: .immediate)
        audio?.shutdown(); audio = nil
        streamContinuation?.finish(); streamContinuation = nil
        sendTask?.cancel(); sendTask = nil
        client?.disconnect(); client = nil
        playing = false; phase = .idle; micMuted = false; inputLevel = 0; outputLevel = 0
        capturePausedForSpeaker = false; localTest = false
        UIApplication.shared.isIdleTimerDisabled = false
        if let change = pendingLanguageChange {
            pendingLanguageChange = nil
            requestLanguageChange(change.field, code: change.code)
        }
        if pendingListeningChange {
            pendingListeningChange = false
            enterChineseListening()
        }
    }
    private func describe(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return ConnectionFailure(provider: provider, code: nsError.code).localizedDescription
        }
        return error.localizedDescription
    }
}
