#if !SUISHENG_EMBEDDED
import SwiftUI

@MainActor
struct VelaView: View {
    @StateObject private var model = VelaModel()
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @State private var panel: Panel?
    @State private var reviewingHistory = false
    @State private var confirmClear = false
    @State private var composing = false
    @State private var draft = ""
    @FocusState private var writing: Bool

    private enum Panel: String, Identifiable {
        case settings, role, language, direct, quote
        var id: String { rawValue }
    }

    var body: some View {
        GeometryReader { area in
            let compact = area.size.height < 530 || typeSize.isAccessibilitySize
            VStack(spacing: 0) {
                header
                if !compact && !composing { modeControls }
                conversation(compact: compact)
                if composing {
                    composer
                } else {
                    controls(compact: compact)
                }
            }
            .frame(maxWidth: 670)
            .frame(maxWidth: .infinity)
        }
        .tint(VoiceTheme.incoming)
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .sheet(item: $panel) { item in
            switch item {
            case .role:
                if #available(iOS 16.0, *), !typeSize.isAccessibilitySize {
                    VelaRolesSheet(model: model)
                        .presentationDetents([.height(460), .large])
                        .presentationDragIndicator(.visible)
                } else {
                    VelaRolesSheet(model: model)
                }
            case .settings: VelaSettingsSheet(model: model)
            case .language: VelaLanguageSheet(model: model)
            case .direct:
                VStack(spacing: 0) {
                    HStack {
                        Button { panel = nil } label: {
                            Label("返回 Vela", systemImage: "chevron.backward")
                                .frame(minHeight: 44)
                        }.accessibilityIdentifier("velaDirectClose")
                        Spacer()
                    }.padding(.horizontal)
                    ContentView()
                }
            case .quote: VelaQuoteView()
            }
        }
        .alert("清空当前会话？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                model.clear()
                reviewingHistory = false
                draft = ""
            }
        } message: {
            Text("清空后无法恢复本次对话。")
        }
        .onChange(of: model.role) { _ in
            draft = ""
            reviewingHistory = false
            composing = false
        }
        .onChange(of: model.demo) { _ in
            draft = ""
            composing = false
            reviewingHistory = false
        }
    }

    private var header: some View {
        HStack {
            Menu {
                Button { panel = .direct } label: {
                    Label("火山 / 百炼 · 直连", systemImage: "antenna.radiowaves.left.and.right")
                }.disabled(model.active).accessibilityIdentifier("velaDirect")
                Button { panel = .quote } label: {
                    Label("报价单", systemImage: "doc.text")
                }.disabled(model.active).accessibilityIdentifier("velaQuote")
                Button { panel = .settings } label: {
                    Label("连接与诊断", systemImage: "gearshape")
                }
                Divider()
                Button(role: .destructive) { confirmClear = true } label: {
                    Label("清空会话", systemImage: "trash")
                }.disabled(model.messages.isEmpty || model.active).accessibilityIdentifier("velaClear")
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.title3).frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .accessibilityLabel("会话菜单").accessibilityIdentifier("velaMenu")
            Spacer(minLength: 6)
            Text("Vela").font(.system(.title, design: .rounded).weight(.bold))
                .lineLimit(1).minimumScaleFactor(0.65).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 6)
            Button { panel = .settings } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.body.weight(.medium))
                    .frame(width: 40, height: 40)
                    .background(Color.secondary.opacity(0.09), in: Circle())
                    .frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .accessibilityLabel("连接设置与诊断").accessibilityIdentifier("velaSettings")
        }
        .padding(.horizontal, 15)
        .foregroundStyle(.primary)
    }

    private var modeControls: some View {
        VStack(spacing: 2) {
            Button { panel = .role } label: {
                HStack(spacing: 10) {
                    Image(systemName: model.role.velaSymbol)
                    Text(model.role.title).font(.headline)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 20).padding(.vertical, 8)
                .frame(minHeight: 44)
                .background(VoiceTheme.incoming.opacity(0.11), in: Capsule())
            }
            .buttonStyle(.plain).disabled(model.active)
            .accessibilityLabel("选择角色，\(model.role.title)").accessibilityIdentifier("velaRole")
            if model.role == .translator {
                Button { panel = .language } label: {
                    HStack(spacing: 8) {
                        Image(systemName: model.locked ? "lock.fill" : "globe").foregroundStyle(VoiceTheme.incoming)
                        Text("中文 ⇄ \(ASTLanguages.target(model.partner)?.shortName ?? model.partner)")
                        Image(systemName: "chevron.down").font(.caption2)
                    }.font(.subheadline.weight(.medium))
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(model.active).accessibilityIdentifier("velaLanguage")
            } else if model.role == .trade {
                Button { panel = .quote } label: {
                    Label("打开报价单", systemImage: "doc.text").frame(minHeight: 44)
                }.disabled(model.active).accessibilityIdentifier("velaTradeQuote")
            }
        }
        .padding(.horizontal, 16).padding(.top, 9)
    }

    private func conversation(compact: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if compact && !composing {
                        modeControls.frame(maxWidth: .infinity)
                    }
                    if !compact && !composing {
                        VelaRibbon(active: model.active, level: model.level)
                            .frame(height: model.messages.isEmpty ? 155 : 92)
                    }
                    if model.messages.isEmpty && model.error.isEmpty && !composing {
                        introduction
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(model.messages) { message in
                                VelaTurnView(message: message, isTranslation: model.role == .translator,
                                             allowReplay: !model.active && model.playback && !message.blocked) {
                                    model.replay(message)
                                }
                                if model.messages.last?.id != message.id { Divider() }
                            }
                        }.padding(.horizontal, 24)
                    }
                    if !model.error.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("请检查会话", systemImage: "exclamationmark.circle")
                                .font(.headline)
                            Text(model.error).font(.callout).accessibilityIdentifier("velaError")
                            Button("打开连接诊断") { panel = .settings }.frame(minHeight: 44)
                        }.padding(.horizontal, 24).padding(.vertical)
                    }
                    Color.clear.frame(height: 5).id("velaEnd")
                }.frame(maxWidth: .infinity)
            }
            .simultaneousGesture(DragGesture(minimumDistance: 20).onChanged { value in
                if !model.messages.isEmpty && model.active && value.translation.height > 18 {
                    reviewingHistory = true
                }
            })
            .overlay(alignment: .bottom) {
                if reviewingHistory {
                    Button {
                        reviewingHistory = false
                        proxy.scrollTo("velaEnd", anchor: .bottom)
                    } label: {
                        Label("回到最新", systemImage: "arrow.down")
                            .font(.subheadline.weight(.medium)).padding(.horizontal, 14)
                            .frame(minHeight: 44).background(.regularMaterial, in: Capsule())
                    }.padding(.bottom, 5)
                }
            }
            .onChange(of: lastUpdate) { _ in
                if !reviewingHistory { proxy.scrollTo("velaEnd", anchor: .bottom) }
            }
            .onChange(of: model.error) { error in
                if !error.isEmpty {
                    reviewingHistory = false
                    proxy.scrollTo("velaEnd", anchor: .bottom)
                }
            }
        }
    }

    private var lastUpdate: [Int] {
        let last = model.messages.last
        return [last?.id ?? -1, last?.source.utf8.count ?? 0, last?.translation.utf8.count ?? 0]
    }

    private var introduction: some View {
        VStack(spacing: 12) {
            Text(model.demo ? "先听一段双语对话" : model.role.velaPrompt)
                .font(.title2.weight(.semibold))
            Text(model.demo ? "离线演示使用预设台词和系统语音，不会录音。" : model.role.velaHelp)
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.demo && !model.active {
                Button("连接语音服务") { panel = .settings }
                    .font(.callout.weight(.medium)).frame(minHeight: 44)
                    .accessibilityIdentifier("velaConfigure")
            }
        }.multilineTextAlignment(.center).padding(.horizontal, 34)
            .padding(.vertical, 15).frame(maxWidth: .infinity)
    }

    private func controls(compact: Bool) -> some View {
        VStack(spacing: 9) {
            Text((model.demo ? "离线演示 · " : "") + model.status)
                .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                .lineLimit(2).multilineTextAlignment(.center)
                .accessibilityIdentifier("velaStatus")
            HStack(spacing: 12) {
                Button {
                    if model.demo { panel = .settings }
                    else { composing = true }
                } label: {
                    auxiliaryIcon("keyboard")
                }
                .accessibilityLabel(model.demo ? "连接服务后输入文字" : "键盘输入")
                .disabled(model.active)
                .accessibilityIdentifier("velaKeyboard")
                Spacer(minLength: 0)
                Button {
                    if model.active { model.stop() }
                    else {
                        reviewingHistory = false
                        model.start()
                    }
                } label: {
                    let diameter: CGFloat = compact ? 56 : 76
                    Image(systemName: model.active ? "stop.fill" : "waveform")
                        .font(.system(size: compact ? 22 : 29, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: diameter, height: diameter)
                        .background(
                            LinearGradient(colors: [Color(red: 0.035, green: 0.49, blue: 0.34),
                                                    Color(red: 0.01, green: 0.24, blue: 0.2)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle()
                        )
                        .overlay(Circle().stroke(Color.mint.opacity(0.45), lineWidth: 1.5))
                        .padding(7).background(Color.mint.opacity(0.14), in: Circle())
                }
                .accessibilityLabel(model.active ? "停止会话" : model.demo ? "播放离线演示" : "开始会话")
                .accessibilityIdentifier("velaStart")
                Spacer(minLength: 0)
                Button {
                    model.playback.toggle()
                } label: {
                    auxiliaryIcon(model.playback ? "speaker.wave.2" : "speaker.slash")
                }
                .accessibilityLabel(model.playback ? "关闭播报" : "开启播报")
                .accessibilityIdentifier("velaPlayback")
            }.frame(maxWidth: 305)
            if !compact || (model.active && !model.demo) {
                if model.active && !model.demo {
                    Button {
                        model.muted.toggle()
                    } label: {
                        Label(model.muted ? "恢复收音" : "暂停收音", systemImage: model.muted ? "mic.slash" : "mic")
                            .font(.footnote.weight(.medium)).frame(minHeight: 44)
                    }.accessibilityIdentifier("velaMute")
                } else if !compact {
                    Text(model.active ? "点按停止" : model.demo ? "点按试听" : "点按开始")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain).padding(.horizontal, 22).padding(.vertical, compact ? 4 : 10)
    }

    private func auxiliaryIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 21, weight: .medium))
            .frame(width: 52, height: 52)
            .background(Color.secondary.opacity(scheme == .dark ? 0.18 : 0.09), in: Circle())
    }

    private var composer: some View {
        HStack(spacing: 8) {
            Button {
                composing = false
                writing = false
            } label: {
                Image(systemName: "waveform").frame(width: 44, height: 44)
            }.accessibilityLabel("返回语音")
            TextField("输入消息", text: $draft)
                .textFieldStyle(.roundedBorder).focused($writing)
                .submitLabel(.send).onSubmit(send)
                .accessibilityIdentifier("velaInput")
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
                    .frame(width: 44, height: 44)
            }
            .disabled(model.active || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("发送").accessibilityIdentifier("velaSend")
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .onAppear { writing = true }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.submit(text)
        if model.error.isEmpty { draft = ""; writing = false; composing = false }
    }
}
#endif
