#if !SUISHENG_EMBEDDED
import AVFoundation
import SwiftUI
import NaturalLanguage

enum VelaRole: String, Identifiable, CaseIterable {
    case translator, assistant, trade, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .translator: return "随行翻译"
        case .assistant: return "语音助手"
        case .trade: return "外贸顾问"
        case .custom: return "自定义角色"
        }
    }
}

struct VelaMessage: Identifiable {
    let id: Int
    var source = ""
    var translation = ""
    var target = ""
    var blocked = false
}

@MainActor
final class VelaModel: ObservableObject {
    @Published var role = VelaRole.translator {
        didSet {
            if oldValue != role {
                resetConversation()
                UserDefaults.standard.set(role.rawValue, forKey: "vela.role")
            }
        }
    }
    @Published var customInstructions = UserDefaults.standard.string(forKey: "vela.instructions") ?? "" {
        didSet { UserDefaults.standard.set(customInstructions, forKey: "vela.instructions") }
    }
    @Published var partner = UserDefaults.standard.string(forKey: "vela.partner") ?? "ar" {
        didSet { UserDefaults.standard.set(partner, forKey: "vela.partner") }
    }
    @Published var locked = UserDefaults.standard.bool(forKey: "vela.locked") {
        didSet { UserDefaults.standard.set(locked, forKey: "vela.locked") }
    }
    @Published var playback = true {
        didSet {
            if !playback { audio?.clearPlayback(); narrator.stopSpeaking(at: .immediate) }
        }
    }
    @Published var muted = false
    @Published var demo = UserDefaults.standard.object(forKey: "vela.demo") as? Bool ?? false {
        didSet { if demo != oldValue { resetConversation() } }
    }
    @Published var serverURL = UserDefaults.standard.string(forKey: "vela.server") ?? "" {
        didSet { if oldValue != serverURL { accessToken = VelaCredentials.load(serverURL) } }
    }
    @Published var accessToken = ""
    @Published private(set) var active = false
    @Published private(set) var status = "准备就绪"
    @Published private(set) var error = ""
    @Published private(set) var messages: [VelaMessage] = []
    @Published private(set) var diagnostics = "尚未建立会话"
    @Published private(set) var level: Double = 0

    private let narrator = AVSpeechSynthesizer()
    private var audio: AudioIO?
    private var gate: VelaGate?
    private var connection: VelaGateway?
    private var epoch = UUID()
    private var runner: Task<Void,Never>?
    private var sender: Task<Void,Never>?
    private var monitor: Task<Void,Never>?
    private var packets: AsyncStream<Data>.Continuation?
    private var stopping = false
    private var ready = false
    private var voice = false
    private var ownsSession = false
    private var endingAt: TimeInterval?
    private var readyAt: TimeInterval?
    private var lastMic: TimeInterval?
    private var micCount = 0
    private var played = 0
    private var audioRestarts = 0
    private var receivedFrames = 0
    private var lastTurnID = 0
    private var observation: [NSObjectProtocol] = []
    private var signedOff = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init() {
        accessToken = VelaCredentials.load(serverURL)
        if let saved = UserDefaults.standard.string(forKey:"vela.role"), let r = VelaRole(rawValue:saved) { role = r }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--vela-demo-test") {
            demo = true; role = .translator; playback = false; locked = false; partner = "ar"
        }
        #endif
    }
    func saveSettings() {
        guard !active else { return }
        error = ""
        do {
            if !serverURL.isEmpty {
                _ = try VelaGateway.endpoint(serverURL)
                let code = accessToken.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !code.hasPrefix("sk-") else { throw VelaFailure("请使用 Vela 访问码，不能在手机保存模型密钥。") }
                try VelaCredentials.save(code, address:serverURL)
                accessToken = code
            } else if !demo { throw VelaFailure("在线模式需要设置服务地址。") }
            UserDefaults.standard.set(serverURL, forKey:"vela.server")
            UserDefaults.standard.set(demo, forKey:"vela.demo")
            status = "设置已保存"
        } catch { self.error = error.localizedDescription }
    }
    func clear() {
        guard !active else { return }
        resetConversation()
    }
    private func resetConversation() {
        if active || ownsSession { teardown() }
        narrator.stopSpeaking(at: .immediate)
        messages.removeAll(); error = ""; status = "准备就绪"
    }

    func start() { begin(nil) }
    func submit(_ text: String) {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        guard !active else { error = "请先结束当前语音，再发送文字。"; return }
        guard input.count <= 1500 else { error = "请将输入控制在 1500 字以内。"; return }
        begin(input)
    }
    func stop() {
        guard active else { narrator.stopSpeaking(at: .immediate); return }
        if demo || !ready || stopping || !voice {
            teardown()
            status = "会话已结束"
            return
        }
        stopping = true
        endingAt = now
        status = "收尾中 · 再点一次立即停止"
        audio?.stopCapture()
        packets?.finish()  // sender transmits the final partial frame before finish
    }

    private func begin(_ text: String?) {
        guard !active else { return }
        if ownsSession { teardown() }
        narrator.stopSpeaking(at:.immediate)
        error = ""; messages.removeAll()
        if role == .custom && customInstructions.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            error = "请先填写自定义角色指令。"; return
        }
        active = true; stopping = false; ready = false; signedOff = false
        voice = text == nil
        micCount = 0; played = 0; receivedFrames = 0; audioRestarts = 0; lastTurnID = 0
        readyAt = nil; endingAt = nil; lastMic = nil
        let run = UUID()
        epoch = run
        installObservers(run)
        if demo {
            diagnostics = "本机演示 · 示例文本和系统朗读，无云端识别"
            runner = Task { [weak self] in await self?.runDemo(text: text, run: run) }
            return
        }
        status = "正在建立会话"
        diagnostics = "等待服务器响应"
        runner = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try VelaGateway.endpoint(self.serverURL)
                if text == nil {
                    let granted: Bool = await withCheckedContinuation { continuation in
                        AVAudioSession.sharedInstance().requestRecordPermission { continuation.resume(returning: $0) }
                    }
                    guard self.epoch == run else { return }
                    guard granted else { throw VelaFailure("请在系统设置中允许 Vela 使用麦克风，或改用文字输入。") }
                }
                let link = VelaGateway()
                self.connection = link
                self.gate = VelaGate(epoch: run, partner: self.partner, locked: self.locked, translator: self.role == .translator)
                self.watch(run)
                try await link.open(address: self.serverURL, access:self.accessToken, role:self.role,
                                    partner:self.partner, locked:self.locked, instructions:self.customInstructions)
                while self.epoch == run && !Task.isCancelled {
                    let packet = try await link.receive()
                    guard self.epoch == run else { return }
                    if packet.type == "ready" {
                        guard !self.ready else { continue }
                        self.ready = true; self.readyAt = self.now
                        if let text {
                            if self.playback {
                                let output = AudioIO(outputRate:24000)
                                self.audio = output
                                try output.startPlaybackOnly()
                            }
                            let data = try JSONSerialization.data(withJSONObject:["type":"text","text":text])
                            try await link.send(.string(String(decoding:data, as:UTF8.self)))
                            guard run == self.epoch else { return }
                            self.status = "已提交文字 · 等待回复"
                        } else { try self.capture(run, link:link) }
                        if packet.demo == true { self.status = "网关测试 · 合成测试音" }
                    } else if packet.type == "finished" {
                        self.signedOff = true
                        self.audio?.stopCapture(); self.packets?.finish()
                        try self.route(.finish)
                        self.status = "正在播放最后一句"
                        while self.epoch == run && self.audio?.isPlaying == true {
                            try await Task.sleep(nanoseconds:80_000_000)
                        }
                        guard run == self.epoch else { return }
                        self.status = "会话已结束"; self.teardown(); return
                    } else {
                        try self.consume(packet)
                        if text != nil && packet.type == "done" && !self.stopping {
                            self.stopping = true; self.endingAt = self.now
                            try await link.send(.string(#"{"type":"finish"}"#))
                        }
                    }
                }
            } catch {
                guard self.epoch == run else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    private func capture(_ run: UUID, link: VelaGateway) throws {
        let io = AudioIO(outputRate:24000)
        audio = io
        var sink: AsyncStream<Data>.Continuation!
        let stream = AsyncStream<Data>(bufferingPolicy:.bufferingOldest(30)) { sink = $0 }
        let channel = sink!
        packets = channel
        io.onLevel = { [weak self, weak io] power in
            Task { @MainActor in
                guard let self, let io, self.epoch == run, self.audio === io else { return }
                self.level = self.muted ? 0 : Double(power)
            }
        }
        try io.start(voiceProcessing:true, emit: { [weak self] pcm in
            if case .dropped = channel.yield(pcm) {
                Task { @MainActor in
                    guard let self, self.epoch == run else { return }
                    self.fail("网络上传积压，已停止以避免漏句。请检查连接。")
                }
            }
        }, failure: { [weak self] message in
            Task { @MainActor in if self?.epoch == run { self?.fail(message) } }
        })
        status = "正在聆听"
        sender = Task { [weak self] in
            do {
                for await frame in stream {
                    guard let self, self.epoch == run, !Task.isCancelled, !self.signedOff else { return }
                    self.lastMic = self.now; self.micCount += 1
                    // Only the explicit mute button silences the input. VoiceProcessingIO handles speaker echo.
                    try await link.send(.data(self.muted ? Data(count:frame.count) : frame))
                }
                guard let self, self.epoch == run, self.stopping, !Task.isCancelled, !self.signedOff else { return }
                try await link.send(.string(#"{"type":"finish"}"#))
            } catch {
                if let self, self.epoch == run, !self.signedOff, !Task.isCancelled { self.fail(error.localizedDescription) }
            }
        }
    }

    private func watch(_ run: UUID) {
        let opened = now
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 400_000_000) } catch { return }
                guard let self, self.epoch == run else { return }
                let t = self.now
                do {
                    if !self.ready && t-opened > 20 { throw VelaFailure("服务连接超时，请检查网关状态。") }
                    if let end = self.endingAt, t-end > 32 { throw VelaFailure("最后一句等待超时，已保留字幕。") }
                    guard self.ready, !self.signedOff, let start = self.readyAt else { continue }
                    if self.voice && !self.stopping && t-(self.lastMic ?? start) > 3 {
                        guard self.audioRestarts == 0, let link = self.connection else {
                            throw VelaFailure("重新启动录音后仍未收到音频，请检查麦克风和音频路由。")
                        }
                        // A stalled tap must not start a second stream or duplicate already accepted speech.
                        guard self.micCount == 0 else { throw VelaFailure("录音流已中断，请重新开始。") }
                        self.audioRestarts += 1
                        self.sender?.cancel(); self.audio?.shutdown(); self.packets?.finish()
                        self.readyAt = t
                        try self.capture(run,link:link)
                    }
                    if !self.voice && t-start > 45 { throw VelaFailure("等待文字回复超时。") }
                    try self.route(.tick)
                    let aec = self.audio?.echoCancelledCapture == true ? "开" : "关"
                    self.diagnostics = "采集 \(self.micCount) 包 · 重启 \(self.audioRestarts) 次 · 回声消除\(aec)\n收到 \(self.receivedFrames) 包 · 入队 \(self.played) 包 · \(self.audio?.routeName ?? "仅文字")"
                } catch { self.fail(error.localizedDescription); return }
            }
        }
    }

    private func consume(_ packet: VelaPacket) throws {
        if packet.type == "error" { throw VelaFailure(packet.message ?? "服务返回错误") }
        guard let id = packet.id, id > 0 else { return }
        switch packet.type {
        case "source", "translation":
            guard let value = packet.text else { return }
            if !messages.contains(where: { $0.id == id }) {
                guard id > lastTurnID - 100 else { return }
                lastTurnID = max(lastTurnID, id)
                messages.append(VelaMessage(id:id))
                messages.sort { $0.id < $1.id }
                if messages.count > 100 { messages.removeFirst() }
            }
            if let i = messages.firstIndex(where: { $0.id == id }) {
                if packet.type == "source" {
                    messages[i].source = value
                    try route(.source(id,value))
                } else {
                    messages[i].translation = value
                    try route(.translation(id,value))
                }
            }
        case "audio":
            guard let index = packet.seq, let encoded = packet.pcm,
                  let audio = Data(base64Encoded:encoded), !audio.isEmpty, audio.count % 2 == 0
            else { throw VelaFailure("收到损坏的译音帧。") }
            receivedFrames += 1
            try route(.audio(id,index,audio,packet.lang))
        case "done": try route(.done(id))
        default: break
        }
    }

    private func route(_ event: VelaGate.Event) throws {
        guard let gate else { return }
        for output in gate.ingest(event,epoch:epoch) {
            switch output {
            case .pcm(_,let data):
                if playback, let audio {
                    try audio.play(data)
                    played += 1
                }
            case .direction(let id,_,let target):
                if let i = messages.firstIndex(where:{ $0.id == id }) { messages[i].target = target }
                if !locked && role == .translator && partner != gate.partner { partner = gate.partner }
            case .warning(let id,let message):
                if let i = messages.firstIndex(where: { $0.id == id }) { messages[i].blocked = true }
                error = message
            case .completed: break
            }
        }
    }

    private func installObservers(_ run: UUID) {
        let center = NotificationCenter.default
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
                     AVAudioSession.mediaServicesWereResetNotification, UIApplication.didEnterBackgroundNotification] {
            observation.append(center.addObserver(forName:name, object:nil, queue:.main) { [weak self] note in
                if note.name == AVAudioSession.routeChangeNotification {
                    guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                          let reason = AVAudioSession.RouteChangeReason(rawValue:raw),
                          reason == .oldDeviceUnavailable || reason == .newDeviceAvailable else { return }
                }
                Task { @MainActor in
                    guard let self, self.epoch == run else { return }
                    self.fail("音频设备或前台状态已改变。为保护私密对话，已停止，请重新开始。")
                }
            })
        }
    }

    private func fail(_ message: String) {
        error = message
        status = "会话已停止"
        teardown()
    }
    private func teardown() {
        epoch = UUID()
        observation.forEach { NotificationCenter.default.removeObserver($0) }; observation.removeAll()
        runner?.cancel(); runner = nil; monitor?.cancel(); monitor = nil
        sender?.cancel(); sender = nil
        audio?.shutdown(); audio = nil
        packets?.finish(); packets = nil
        connection?.close(); connection = nil; gate = nil
        narrator.stopSpeaking(at:.immediate)
        if ownsSession {
            try? AVAudioSession.sharedInstance().setActive(false, options:.notifyOthersOnDeactivation)
            ownsSession = false
        }
        active = false; muted = false; level = 0; ready = false
    }
}

extension VelaModel {
    private func speak(_ text: String, language: String, run: UUID) async throws {
        guard playback, run == epoch else { return }
        let locales = ["zh":"zh-CN","ar":"ar-SA","es":"es-ES","pt":"pt-BR","en":"en-US",
                       "ru":"ru-RU","ur":"ur-PK","de":"de-DE","fr":"fr-FR","ja":"ja-JP"]
        let locale = locales[language] ?? language
        guard !locale.isEmpty, let voice = AVSpeechSynthesisVoice(language: locale),
              voice.language.split(separator:"-").first.map(String.init) == language else {
            throw VelaFailure("本机没有对应的朗读声音。可在系统设置中下载该语言的声音。")
        }
        if !ownsSession {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode:.spokenAudio)
            try session.setActive(true)
            ownsSession = true
        }
        let line = AVSpeechUtterance(string:text)
        line.voice = voice
        line.rate = AVSpeechUtteranceDefaultSpeechRate
        narrator.speak(line)
        let deadline = now + 75
        repeat {
            try await Task.sleep(nanoseconds:120_000_000)
            guard epoch == run else { throw CancellationError() }
            if now > deadline { throw VelaFailure("本机朗读超时，请检查声音设置。") }
        } while narrator.isSpeaking
    }

    func replay(_ message: VelaMessage) {
        guard !active, playback, !message.translation.isEmpty, !message.blocked else { return }
        let lang = message.target.isEmpty
            ? VelaGate.identify(message.translation, fallback:"") ?? NLLanguageRecognizer.dominantLanguage(for:message.translation)?.rawValue.components(separatedBy:"-").first ?? ""
            : message.target
        let run = UUID()
        epoch = run
        active = true; ready = false; status = "本机重播中"
        installObservers(run)
        runner = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.speak(message.translation, language:lang, run:run)
                guard self.epoch == run else { return }
                self.status = "重播完成"
                self.teardown()
            } catch {
                if self.epoch == run { self.fail(error.localizedDescription) }
            }
        }
    }

    private func runDemo(text: String?, run: UUID) async {
        guard text == nil else { fail("请输入服务地址并关闭离线演示后再发送文字。"); return }
        let lines: [(String,String,String)]
        switch role {
        case .translator:
            // Scripted pairs never change the user's saved live preference.
            let examples: [String:[String]] = [
                "ar":["كم سعر هذه الدراجة؟","سعر الوحدة 480 دولارًا أمريكيًا، ولا يشمل الشحن.","كم يستغرق التسليم؟","مدة التسليم 15 يومًا."],
                "es":["¿Cuánto cuesta esta bicicleta?","Son 480 dólares por unidad, sin incluir el envío.","¿Cuánto tarda la entrega?","El plazo de entrega es de 15 días."],
                "en":["How much is this bike?","480 US dollars each, excluding shipping.","How long does delivery take?","Delivery takes 15 days."],
                "pt":["Quanto custa esta bicicleta?","480 dólares por unidade, sem frete.","Qual é o prazo de entrega?","O prazo de entrega é de 15 dias."],
                "ru":["Сколько стоит этот велосипед?","480 долларов США за штуку без доставки.","Каков срок доставки?","Срок доставки — 15 дней."],
                "ur":["اس سائیکل کی قیمت کیا ہے؟","فی یونٹ 480 امریکی ڈالر، ترسیل کے اخراجات شامل نہیں۔","ترسیل میں کتنا وقت لگتا ہے؟","ترسیل میں 15 دن لگتے ہیں۔"]
            ]
            guard let first = examples[partner] else { fail("离线示例暂不包含此语言。请选择其他语言或连接服务。"); return }
            let next = locked ? partner : (partner == "es" ? "ar" : "es")
            let second = examples[next] ?? first
            lines = [(first[0],"这辆车多少钱？","zh"),("每辆 480 美元，不含运费。",first[1],partner),
                     (second[2],"需要多久交货？","zh"),("交期为 15 天。",second[3],next)]
        case .assistant:
            lines = [("明天接待客户，要准备什么？","先确认来访人数、沟通语言和到访时间。","zh"),
                     ("还有呢？","带好样品、规格表和可以对外提供的报价单。","zh")]
        case .trade:
            lines = [("客户想买 20 辆，每辆 480 美元。","货款共 9,600 美元。运费、交期和付款条件需要再确认。","zh")]
        case .custom:
            lines = [("自定义角色示例","连接服务后，我会根据你设置的角色指令回答。","zh")]
        }
        for (index,line) in lines.enumerated() {
            guard run == epoch, !Task.isCancelled else { return }
            status = "示例 \(index+1) / \(lines.count)"
            level = 0.5
            messages.append(VelaMessage(id:index+1,source:line.0,translation:line.1,target:line.2))
            do {
                try await speak(line.1, language:line.2, run:run)
            } catch {
                guard run == epoch else { return }
                self.error = error.localizedDescription
            }
            do { try await Task.sleep(nanoseconds:playback ? 650_000_000 : 1_300_000_000) }
            catch { return }
        }
        guard run == epoch else { return }
        status = "演示结束"; teardown()
    }
}
#endif
