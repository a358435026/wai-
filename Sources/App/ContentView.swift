import SwiftUI

private let teal = VoiceTheme.accent

@MainActor
struct SettingsView: View {
    @ObservedObject var model: InterpreterModel
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var error: String?
    @State private var probe: ProviderConnectionProbe?
    @State private var probeTask: Task<Void, Never>?
    @State private var probeResult = ""
    @State private var testing = false
    var body: some View {
        NavigationView {
            Form {
                Section("同传服务") {
                    Picker("服务商", selection: Binding(get: { model.provider }, set: { model.selectProvider($0) })) {
                        ForEach(TranslationProvider.allCases) { provider in Text(provider.title).tag(provider) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("providerPicker").disabled(model.active || testing)
                    Text(model.provider == .bailian ? "Qwen 3.8实时同传 · 自动识别源语言" : "火山豆包实时同传 · 可指定源语言")
                        .font(.footnote).foregroundColor(.secondary)
                    if model.provider == .bailian {
                        TextField("业务空间 API Host（不是 Key）", text: $model.bailianHost)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("bailianHostField").disabled(model.active || testing)
                        DisclosureGroup("API Host 如何填写？") {
                            Text("在百炼业务空间管理复制API Host，例如 ws-xxx.cn-beijing.maas.aliyuncs.com。Key与Host必须属于同一业务空间和地域。")
                                .font(.footnote).foregroundColor(.secondary)
                        }
                    }
                }
                Section {
                    Label(model.keySaved ? "已保存 API Key" : "尚未配置 API Key",
                          systemImage: model.keySaved ? "checkmark.shield" : "key")
                    SecureField(model.keySaved ? "输入新 Key 以替换" : "粘贴\(model.provider.title) API Key", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("apiKeyField")
                        .disabled(model.active || testing)
                        .submitLabel(.done).onSubmit { testConnection() }
                    Button(testing ? "正在测试…" : key.isEmpty ? "测试当前连接（不录音）" : "测试并保存新 Key") { testConnection() }
                        .disabled(testing || model.active).accessibilityIdentifier("testProviderConnection")
                    if !probeResult.isEmpty {
                        Text(probeResult).font(.footnote).textSelection(.enabled).accessibilityIdentifier("connectionTestResult")
                    }
                    if model.keySaved {
                        Button("移除本机 API Key", role: .destructive) {
                            do { try model.deleteKey() } catch { self.error = error.localizedDescription }
                        }.disabled(model.active || testing)
                    }
                } header: { Text("个人自用凭据") } footer: {
                    Text("测试使用当前翻译方向、输出模式和词表。通过后才替换原 Key。测试会短暂建立会话，但不录音、不上传声音。")
                }
                Section {
                    NavigationLink { TerminologySettingsView(model: model) } label: {
                        Label("外贸专业术语", systemImage: "text.book.closed")
                    }.accessibilityIdentifier("tradeTerminology")
                }
                Section("连接与自动备用") {
                    Toggle("连接失败或译文长时间无响应时切换", isOn: $model.automaticFallback)
                        .disabled(model.active).accessibilityIdentifier("automaticFallback")
                    if model.automaticFallback {
                        Picker("火山备用源语言", selection: $model.backupSource) {
                            ForEach(ASTLanguages.sources.filter { $0.id != "auto" }) { Text($0.name).tag($0.id) }
                        }.disabled(model.active)
                        Text(model.fallbackDescription).font(.footnote).foregroundColor(.secondary)
                        Text("不会同时使用两家。每次开始最多换一次，不保证零延迟；切换会丢弃未完成的音频，请重说最后一句。静音或没有说话不会触发等待译文计时。")
                            .font(.footnote).foregroundColor(.secondary)
                    }
                    Text("已保存：\(model.configuredServices.isEmpty ? "暂无" : model.configuredServices)").font(.footnote)
                }
                Section("本机音频测试") {
                    Button("测试麦克风（不联网）") { dismiss(); model.testMicrophone() }.disabled(model.active)
                    Text("不需要 API Key，也不消耗服务额度。若已授权仍无法收音，可在连接诊断查看队列回调和设备信息。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("翻译输出") {
                    Toggle("仅字幕，不生成译音", isOn: $model.subtitlesOnly).disabled(model.active)
                    Text("这是服务端仅字幕模式，可避免生成译音。底部扬声器开关只控制本机播放。语言选择在首页顶部入口。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("语音播放") {
                    Toggle("自动播放译音", isOn: $model.playbackEnabled)
                    Toggle("外放时优先使用系统回声消除", isOn: $model.preferEchoCancellation)
                        .disabled(model.active).accessibilityIdentifier("preferEchoCancellation")
                    Text(model.preferEchoCancellation
                         ? "使用手机扬声器时优先消除回声，方便边听边说。若启动收音失败，会自动尝试兼容收音。"
                         : "优先使用兼容收音。若启动失败，外放时会尝试系统回声消除。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("使用兼容收音或百炼多语对话时，外放译音期间会暂停上传人声。戴耳机可边听边说。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("首版需保持应用在前台。进入后台或音频被中断时会结束连接；会话运行期间屏幕保持唤醒。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("服务与隐私") {
                    Link("开通同传服务 / API Key 管理", destination: URL(string: model.provider == .bailian ? "https://bailian.console.aliyun.com/cn-beijing/settings/api-key" : "https://console.volcengine.com/speech/new/setting/apikeys?projectName=default")!)
                    Link("官方同声传译文档", destination: URL(string: model.provider == .bailian ? "https://help.aliyun.com/zh/model-studio/livetranslate-realtime-websocket-access" : "https://docs.volcengine.com/docs/doubao-voice/simultaneous-interpretation?lang=zh")!)
                    Text("麦克风音频会实时发送至你选择的\(model.provider.title)。本应用不保存录音，字幕仅保留在当前内存会话中。与豆包 App 无账号关联。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("离线保存") { saveAndClose() }
                        .disabled(model.active || testing || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("saveCredentials")
                }
                ToolbarItem(placement: .navigationBarTrailing) { Button("完成") { dismiss() } }
            }
        }.navigationViewStyle(.stack).tint(teal)
             .onChange(of: model.provider) { _ in
                probeTask?.cancel(); probe?.cancel(); testing = false; probeResult = ""
                key = ""; error = nil
            }
            .onDisappear { probeTask?.cancel(); probe?.cancel() }
            .alert("无法保存设置", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("知道了", role: .cancel) { error = nil }
            } message: { Text(error ?? "请检查输入后重试。") }
    }
    private func testConnection() {
        guard !testing, !model.active else { return }
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let credential = value.isEmpty ? KeychainStore.read(provider: model.provider) : value,
              !credential.isEmpty else { error = "请先粘贴或保存当前服务的Key。"; return }
        testing = true; probeResult = ""
        let provider = model.provider
        let host = model.bailianHost
        let configuration = model.configuration
        let check = ProviderConnectionProbe(); probe = check
        probeTask = Task {
            do {
                let result = try await check.run(provider: provider, key: credential, host: host, configuration: configuration)
                guard !Task.isCancelled, model.provider == provider else { return }
                if !value.isEmpty {
                    try model.saveKey(credential)
                    key = ""
                }
                probeResult = provider.title + "：" + result + (value.isEmpty ? "" : " 新 Key 已保存。")
            } catch {
                if !Task.isCancelled && model.provider == provider {
                    probeResult = provider.title + "：" + error.localizedDescription + (value.isEmpty ? "" : " 新 Key 未保存。")
                }
            }
            if !Task.isCancelled { testing = false }
        }
    }
    private func saveAndClose() {
        do { try model.saveKey(key); key = ""; dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
