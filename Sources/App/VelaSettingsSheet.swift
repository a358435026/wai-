#if !SUISHENG_EMBEDDED
import SwiftUI

@MainActor
struct VelaSettingsSheet: View {
    @ObservedObject var model: VelaModel
    @Environment(\.dismiss) private var dismiss
    @State private var demo: Bool
    @State private var server: String
    @State private var token: String
    @State private var warning = ""

    init(model: VelaModel) {
        self.model = model
        _demo = State(initialValue: model.demo)
        _server = State(initialValue: model.serverURL)
        _token = State(initialValue: model.accessToken)
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Toggle("离线演示", isOn: $demo).accessibilityIdentifier("velaDemo")
                } footer: {
                    Text(model.active ? "请结束会话后再修改连接。"
                         : demo ? "使用本机系统声音播放预设对话。关闭演示后可连接 Vela 语音服务。"
                         : "语音和文字将送往你设置的服务器及其模型服务商。仅使用你信任的地址。")
                }
                .disabled(model.active)
                if !demo {
                    Section {
                        TextField("https://", text: $server)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityLabel("Vela 服务地址")
                            .accessibilityIdentifier("velaServer")
                            .onChange(of: server) { _ in
                                token = ""
                                warning = ""
                            }
                        SecureField("Vela 访问码", text: $token)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("velaToken")
                    } header: {
                        Text("服务器")
                    } footer: {
                        Text("访问码由 Vela 服务器提供，保存在本机钥匙串。请勿填写模型 API Key 或账号密码。更改地址后请重新填写访问码。")
                    }.disabled(model.active)
                }
                if !warning.isEmpty {
                    Text(warning).foregroundStyle(Color.red)
                }
                Section {
                    Label(model.status, systemImage: "waveform")
                    if !model.error.isEmpty {
                        Text(model.error).textSelection(.enabled)
                    }
                    if !model.diagnostics.isEmpty {
                        Text(model.diagnostics).font(.footnote.monospacedDigit())
                            .textSelection(.enabled)
                            .accessibilityIdentifier("velaDiagnostics")
                    }
                } header: {
                    Text("当前会话诊断")
                } footer: {
                    Text("需要单独配置火山引擎或阿里百炼时，请在首页左上角菜单选择“火山 / 百炼 · 直连”。")
                }
            }
            .navigationTitle("连接与诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.active ? "关闭" : "取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(model.active).accessibilityIdentifier("velaSave")
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(VoiceTheme.incoming)
    }

    private func save() {
        let address = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !demo {
            do {
                _ = try VelaGateway.endpoint(address)
            } catch {
                warning = error.localizedDescription
                return
            }
            guard code.count >= 32, !code.hasPrefix("sk-"), !code.contains(where: \.isWhitespace) else {
                warning = "请输入至少 32 位的 Vela 访问码。模型密钥应保存在服务器。"
                return
            }
        }
        if demo != model.demo || (!demo && address != model.serverURL) { model.clear() }
        if !demo {
            model.serverURL = address
            model.accessToken = code
        }
        model.demo = demo
        model.saveSettings()
        dismiss()
    }
}
#endif
