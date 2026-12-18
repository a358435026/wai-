import SwiftUI

@MainActor
struct ContentView: View {
    #if SUISHENG_EMBEDDED
    @ObservedObject var model: InterpreterModel
    let closePanel: () -> Void
    @State private var confirmExit = false

    init(model: InterpreterModel, closePanel: @escaping () -> Void) {
        self.model = model
        self.closePanel = closePanel
    }
    #else
    @StateObject private var model = InterpreterModel()
    #endif
    @State private var showCaptions = true
    @State private var following = true
    @State private var showScenes = false
    @State private var quickLanguagePicker: LanguageField?
    @State private var pendingQuickLanguage: String?
    @State private var confirmListening = false
    @State private var showConversationModes = false
    @State private var sourcePickerOpen = false
    @State private var targetPickerOpen = false
    @State private var showDiagnostics = false
    @State private var showMore = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var hasCaptions: Bool {
        !model.previousCaptionSections.isEmpty || model.source.captions.contains { !$0.text.isEmpty }
            || model.translation.captions.contains { !$0.text.isEmpty }
    }
    var body: some View {
        VStack(spacing: 8) {
            toolbar
            languageBar
            listeningControls
            liveStatus
            transcriptArea
            controls
        }
        .frame(maxWidth: 700).frame(maxWidth: .infinity)
        .foregroundColor(VoiceTheme.ink).background(VoiceTheme.background.ignoresSafeArea())
        .sheet(isPresented: $model.showSettings) { SettingsView(model: model) }
        .sheet(isPresented: $showScenes) { sceneSheet }
        .sheet(item: $quickLanguagePicker) { field in quickLanguageSheet(field) }
        .sheet(isPresented: $showDiagnostics) { diagnostics }
        .confirmationDialog("更多操作", isPresented: $showMore, titleVisibility: .hidden) {
            Button("设置") { model.showSettings = true }.disabled(model.active)
            Button("语言与输出") { showScenes = true }.disabled(model.active)
            Button("连接诊断 / 测试收音") { showDiagnostics = true }
            Button("清空字幕", role: .destructive) { model.clearCaptions() }.disabled(model.active)
            Button("取消", role: .cancel) {}
        }
        .alert("切换到听外语", isPresented: $confirmListening) {
            Button("结束并切换") { model.enterChineseListening() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前会话结束后切到百炼。再次点“开始同传”，自动识别外语并译成中文。")
        }
        .tint(VoiceTheme.accent)
        #if !SUISHENG_EMBEDDED
        .onDisappear { model.leaveDirectMode() }
        #endif
    }
    private var liveStatus: some View {
        Button { if model.playing { model.interruptPlayback() } } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(model.capturePausedForSpeaker || model.micMuted ? Color.orange :
                          model.phase == .live ? VoiceTheme.incoming : VoiceTheme.accent)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(statusTitle).font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
                if model.phase == .live && !model.micMuted && !model.capturePausedForSpeaker {
                    HStack(spacing: 3) {
                        ForEach(0..<7, id: \.self) { i in
                            Capsule().fill(VoiceTheme.accent)
                                .frame(width: 3, height: 4 + CGFloat(model.inputLevel) * CGFloat(18 - abs(i - 3) * 4))
                        }
                    }.frame(height: 24).accessibilityHidden(true)
                } else if model.playing { Image(systemName: "stop.circle").accessibilityHidden(true) }
            }.frame(minHeight: model.playing ? 44 : 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!model.playing)
        .accessibilityLabel(statusTitle)
        .accessibilityIdentifier("voiceStatus").padding(.horizontal, 24)
    }

    private var transcriptArea: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 12) {
                    if let error = model.errorMessage { errorCard(error).id("failure") }
                    if showCaptions && hasCaptions {
                        ConversationTranscript(model: model)
                    } else if model.errorMessage == nil {
                        emptyConversation
                    }
                    sessionNotes
                    Color.clear.frame(height: 1).id("latest")
                }.padding(.horizontal, 18).padding(.bottom, 12)
            }
            .simultaneousGesture(DragGesture(minimumDistance: 14).onChanged { drag in
                if drag.translation.height > 14 && showCaptions && hasCaptions { following = false }
            })
            .onChange(of: model.translation.captions) { _ in
                if following && showCaptions { reader.scrollTo("latest", anchor: .bottom) }
            }
            .onChange(of: model.source.captions) { _ in
                if following && showCaptions { reader.scrollTo("latest", anchor: .bottom) }
            }
            .onChange(of: model.errorMessage) { value in
                if value != nil { reader.scrollTo("failure", anchor: .top) }
            }
            .onChange(of: model.phase) { phase in if phase == .connecting { following = true } }
            .onChange(of: showCaptions) { shown in
                if shown { following = true; reader.scrollTo("latest", anchor: .bottom) }
            }
            .overlay(alignment: .bottom) {
                if !following && showCaptions && hasCaptions {
                    Button {
                        following = true
                        reader.scrollTo("latest", anchor: .bottom)
                    } label: {
                        Label("回到最新", systemImage: "arrow.down")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16).frame(minHeight: 44)
                            .foregroundColor(VoiceTheme.onAccent).background(VoiceTheme.accent, in: Capsule())
                    }.accessibilityIdentifier("resumeCaptions")
                }
            }
        }
    }

    private var emptyConversation: some View {
        VStack(spacing: 10) {
            VoiceOrb(level: model.inputLevel, output: model.outputLevel,
                     active: model.phase == .live, playing: model.playing)
                .frame(width: 152, height: 152)
                .overlay(Image(systemName: "waveform").font(.title).foregroundColor(VoiceTheme.accent))
                .accessibilityHidden(true)
            Text(model.localTest ? "对着手机说话" : (!showCaptions ? "字幕已隐藏" :
                    (model.phase == .live ? "可以开始说话了" : model.active ? model.status : "准备开始对话")))
                .font(.title3.weight(.semibold))
            Text(model.localTest ? "本机测试不联网，不消耗额度" : (!showCaptions ? "点右上角字幕图标恢复显示" :
                    (model.bidirectional || model.volcenginePairAutomatic ? "双方轮流说，自动判断翻译方向" : model.translationTitle)))
                .font(.subheadline).foregroundColor(.secondary)
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity)
    }

    private var toolbar: some View {
        HStack {
            #if SUISHENG_EMBEDDED
            Button {
                if model.active { confirmExit = true } else { closePanel() }
            } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }
            .accessibilityIdentifier("exitInterpreter")
            .accessibilityLabel("关闭随声同传")
            .alert("结束同传并返回？", isPresented: $confirmExit) {
                Button("结束并返回", role: .destructive, action: closePanel)
                Button("继续同传", role: .cancel) {}
            } message: { Text("将停止录音和播报，未完成的翻译及当前字幕不会保留。") }
            #endif
            Text("随声同传").font(.title2.weight(.bold))
            Spacer()
            Button { showCaptions.toggle() } label: {
                Image(systemName: showCaptions ? "captions.bubble.fill" : "captions.bubble")
                    .font(.title3).frame(width: 44, height: 44)
            }.accessibilityLabel(showCaptions ? "隐藏字幕" : "显示字幕")
            Button { showMore = true } label: {
                Image(systemName: "slider.horizontal.3").font(.title3).frame(width: 44, height: 44)
                    .background(VoiceTheme.surface, in: Circle())
            }.accessibilityLabel("更多选项").accessibilityIdentifier("moreOptions")
        }.padding(.horizontal, 22).padding(.top, 8).buttonStyle(.plain)
    }
    private var languageBar: some View {
        Group {
            if model.bidirectional || model.volcenginePairAutomatic {
                Button { quickLanguagePicker = .target } label: {
                    HStack(spacing: 8) {
                        LanguageEmblem(code: "zh", provider: .volcengine)
                            .accessibilityHidden(true)
                        Text("中文")
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.subheadline).foregroundColor(.secondary)
                        LanguageEmblem(code: model.targetCode, provider: .volcengine)
                            .accessibilityHidden(true)
                        Text(model.targetLanguage.shortName)
                        Image(systemName: "chevron.down").font(.caption).foregroundColor(.secondary)
                    }
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("中文 ↔ \(model.targetLanguage.shortName)")
                .accessibilityHint("选择对方的语言")
                .accessibilityIdentifier(model.bidirectional ? "bilingualDirection" : "scenePicker")
                .disabled(!canPickLanguage)
            } else if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 8) {
                    HStack { sourceLanguageButton; swapLanguageButton }
                    Divider()
                    targetLanguageButton
                }
            } else {
                HStack(spacing: 2) { sourceLanguageButton; swapLanguageButton; targetLanguageButton }
            }
        }.padding(7).background(VoiceTheme.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(VoiceTheme.line, lineWidth: 1))
            .padding(.horizontal, 20).buttonStyle(.plain)
    }
    private var sourceLanguageButton: some View {
        Button { quickLanguagePicker = .source } label: {
            languageCell(title: "说话语言", language: model.sourceLanguage, selectable: model.provider != .bailian)
        }
            .accessibilityLabel("说话语言：\(model.sourceLanguage.name)")
            .accessibilityIdentifier("homeSourceLanguage")
            .disabled(model.provider == .bailian || !canPickLanguage)
    }
    private var targetLanguageButton: some View {
        Button { quickLanguagePicker = .target } label: {
            languageCell(title: model.multilingualConversation
                ? (model.detectedReplyCode == nil ? "默认回复语言" : "中文回复跟随") : "译为",
                language: model.multilingualConversation ? model.replyLanguage : model.targetLanguage)
        }
            .accessibilityLabel(model.translationTitle).accessibilityIdentifier("scenePicker")
            .disabled(!canPickLanguage)
    }
    private var swapLanguageButton: some View {
        Button { model.switchVolcengineDirection() } label: {
            Image(systemName: "arrow.left.arrow.right").font(.body.weight(.medium))
                .frame(minWidth: 44, minHeight: 44).padding(4)
                .background(VoiceTheme.soft, in: RoundedRectangle(cornerRadius: 12))
        }.disabled(!model.canSwitchVolcengineDirection).accessibilityLabel(model.provider == .bailian ? "自动识别源语言，无需交换" : "交换翻译方向")
            .accessibilityIdentifier("quickSwapLanguages")
    }
    private var canPickLanguage: Bool {
        !model.localTest && (model.phase == .idle || model.phase == .live)
    }
    private func languageCell(title: String, language: ASTLanguage, selectable: Bool = true) -> some View {
        HStack(spacing: 6) {
            LanguageEmblem(code: language.id, provider: model.provider)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption2).foregroundColor(.secondary)
                Text(language.id == "en" ? "English" : language.shortName)
                    .font(.subheadline.weight(.semibold)).lineLimit(2)
            }
            Spacer(minLength: 0)
            if selectable {
                Image(systemName: "chevron.down").font(.caption2).foregroundColor(.secondary)
            }
        }.frame(maxWidth: .infinity, minHeight: 48).padding(.horizontal, 4).contentShape(Rectangle())
    }
    private func quickLanguageSheet(_ field: LanguageField) -> some View {
        let selected = field == .source ? model.sourceCode : model.targetCode
        let choices = field == .source ? ASTLanguages.sources : model.availableTargets
        return NavigationView {
            LanguageSelectionView(title: field == .source ? "说话语言" : targetPickerTitle,
                options: choices, selected: selected, showSpeechSupport: field == .target && !model.multilingualConversation,
                provider: model.provider) { code in
                    if code == selected { quickLanguagePicker = nil; return }
                    if model.active { pendingQuickLanguage = code }
                    else { applyQuickLanguage(field, code: code) }
                }
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("完成") { quickLanguagePicker = nil }
                    }
                }
                .alert("切换语言", isPresented: Binding(
                    get: { pendingQuickLanguage != nil },
                    set: { if !$0 { pendingQuickLanguage = nil } }
                ), presenting: pendingQuickLanguage) { code in
                    Button("结束并应用") { applyQuickLanguage(field, code: code) }
                    Button("取消", role: .cancel) { pendingQuickLanguage = nil }
                } message: { _ in
                    Text("先完成当前同传，再应用新语言。准备好后点“开始同传”。")
                }
        }.navigationViewStyle(.stack)
    }
    private func applyQuickLanguage(_ field: LanguageField, code: String) {
        model.requestLanguageChange(field, code: code)
        pendingQuickLanguage = nil
        quickLanguagePicker = nil
    }
    private var targetPickerTitle: String {
        model.bidirectional || model.volcenginePairAutomatic ? "对方的语言" : "目标语言"
    }
    private var conversationModeTitle: String {
        if model.bidirectional { return "中英自动互译" }
        if model.volcenginePairAutomatic { return "双向自动互译" }
        if model.multilingualConversation { return "多语自动对话" }
        if model.listenChinese { return "听外语译中文" }
        return "固定方向"
    }
    private var sessionNotes: some View {
        VStack(spacing: 8) {
            if model.phase == .connecting || model.phase == .finishing { ProgressView() }
            if model.localTest { Text("本机麦克风测试 · 不联网") }
            if !model.switchNotice.isEmpty { Text(model.switchNotice).accessibilityIdentifier("switchNotice") }
            if !model.conversationNotice.isEmpty { Text(model.conversationNotice) }
            if model.micMuted && model.active { Text("麦克风已静音，会话仍可能计费") }
            if model.readsChineseOnFinish && !model.localTest {
                Text("持续收音，结束后朗读中文")
            } else if !model.producesSpeech && !model.localTest {
                Text("仅字幕：本次不生成译音").accessibilityIdentifier("outputModeHint")
            }
            if model.canReadChineseCaptions {
                Button { model.readChineseCaptions() } label: {
                    Label("朗读中文译文", systemImage: "speaker.wave.2")
                }.buttonStyle(.bordered)
            }
            if model.active && !model.localTest { Text(model.route) }
        }.font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
    }
    private var listeningControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { showConversationModes = true } label: {
                    HStack {
                        Label(conversationModeTitle, systemImage: "arrow.left.arrow.right")
                        Spacer()
                        Image(systemName: "chevron.down").font(.caption)
                    }
                    .padding(.horizontal, 10).frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(VoiceTheme.accent)
                .background(VoiceTheme.soft, in: RoundedRectangle(cornerRadius: 14))
                .disabled(model.active)
                .accessibilityLabel("对话模式：\(conversationModeTitle)")
                .accessibilityIdentifier("conversationMode")
                .confirmationDialog("对话模式", isPresented: $showConversationModes, titleVisibility: .visible) {
                    if let partner = model.selectedVolcenginePartner, partner.id != "en" {
                        Button("中文 ↔ \(partner.shortName) · 火山") { model.selectVolcenginePairConversation() }
                    } else {
                        Button("双向自动互译 · 火山") { model.selectVolcenginePairConversation() }
                    }
                    Button("中英自动互译 · 火山") { model.selectBidirectional() }
                    Button("多语自动对话 · 百炼") { model.selectMultilingualConversation() }
                    Button("固定方向") { model.selectFixedDirection() }
                    Button("取消", role: .cancel) {}
                }
            }
            if model.active && (model.bidirectional || model.volcenginePairAutomatic || model.multilingualConversation) {
                EmptyView()
            } else if model.bidirectional {
                Text("说中文译成英语，说英语译成中文。轻点上方语言可更换对话语种。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if model.volcenginePairAutomatic {
                Text("对方说\(model.targetLanguage.shortName)时译成中文，你说中文时译成\(model.targetLanguage.shortName)。")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("pairedConversationHint")
            } else if model.multilingualConversation {
                Text("外语译成中文。中文回复跟随最近识别的外语，识别前使用默认语言。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if model.listenChinese {
              HStack {
                Button("回到说中文") { model.exitChineseListening() }.disabled(model.active)
                Spacer()
                Toggle("听完再播", isOn: $model.deferChineseSpeech)
                    .fixedSize().disabled(model.active || model.subtitlesOnly)
                    .accessibilityIdentifier("deferChineseSpeech")
              }
            } else if let other = model.volcengineOtherLanguage {
                Button { model.switchVolcengineDirection() } label: {
                    Label(model.targetCode == "zh" ? "我说中文 → \(other.shortName)" : "对方说\(other.shortName) → 中文",
                          systemImage: model.targetCode == "zh" ? "mic" : "ear")
                }
                .disabled(!model.canSwitchVolcengineDirection)
                .accessibilityIdentifier("volcengineTurnDirection")
            } else {
                Button {
                    if model.active { confirmListening = true }
                    else { model.enterChineseListening() }
                } label: {
                    Label("听外语 → 中文", systemImage: "ear")
                }.disabled(!canPickLanguage).accessibilityIdentifier("listenChinese")
            }
        }.font(.subheadline).padding(.horizontal, 20)
    }
    private var statusTitle: String {
        if model.switchingVolcengineDirection { return model.status }
        if model.playing && model.capturePausedForSpeaker { return "外放中，收音暂停 · 点此打断" }
        if model.playing { return "正在播报 · 点击打断" }
        if model.capturePausedForSpeaker && model.phase == .live { return "正在恢复收音" }
        if model.localTest && model.phase == .live { return "对着手机说话，观察声音变化" }
        if model.phase == .live { return model.micMuted ? "麦克风已静音" : "正在聆听" }
        if model.active { return model.status }
        if !model.keySaved { return "先配置 API Key" }
        return model.status
    }
    private func errorCard(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(error.contains("麦克风") ? "收音未启动" : "连接未完成", systemImage: "exclamationmark.circle").font(.headline)
            Text(error).font(.footnote).accessibilityIdentifier("errorMessage")
            HStack {
                Button("重新连接") { model.start() }.disabled(model.active)
                Spacer()
                Button("连接诊断") { showDiagnostics = true }
            }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
            if error.contains("麦克风") {
                Button("测试本机收音") { model.testMicrophone() }
                    .font(.subheadline.weight(.semibold)).disabled(model.active)
            } else {
                Button("检查服务和 Key") { model.showSettings = true }
                    .font(.subheadline.weight(.semibold)).disabled(model.active)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(VoiceTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.red.opacity(0.35), lineWidth: 1))
    }
    private var controls: some View {
        VStack(spacing: 4) {
            if dynamicTypeSize.isAccessibilitySize {
                mainAction
                HStack { micControl; Spacer(); speakerControl }
            } else {
                HStack(alignment: .top, spacing: 12) { micControl; mainAction; speakerControl }
            }
            Button { model.showSettings = true } label: {
                HStack(spacing: 5) {
                    Text(dynamicTypeSize.isAccessibilitySize ? model.provider.title : "\(model.provider.title) · \(model.bidirectional || model.volcenginePairAutomatic || model.multilingualConversation ? "自动对话" : model.provider == .bailian ? "自动识别源语言" : "固定翻译方向")")
                    Image(systemName: "chevron.right").font(.caption2)
                }.font(.caption).foregroundColor(.secondary).frame(minHeight: 36)
            }.disabled(model.active).accessibilityIdentifier("currentProvider")
        }.padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 2)
            .background(VoiceTheme.background).overlay(alignment: .top) { VoiceTheme.line.frame(height: 1) }
    }
    private var mainAction: some View {
        let title = model.phase == .connecting ? "取消连接" : model.active ? "结束同传" : "开始同传"
        return Button { if model.active { model.stop() } else { model.start() } } label: {
            HStack(spacing: 8) {
                if model.phase == .connecting { ProgressView().tint(VoiceTheme.onAccent) }
                else { Image(systemName: model.active ? "stop.fill" : "waveform") }
                Text(title).fontWeight(.semibold)
            }.font(.body).frame(maxWidth: .infinity, minHeight: 54)
                .foregroundColor(VoiceTheme.onAccent)
                .background(VoiceTheme.accent, in: Capsule())
        }.accessibilityLabel(title)
            .accessibilityIdentifier("mainAction").disabled(model.phase == .finishing).buttonStyle(.plain)
    }
    private var micControl: some View {
        VStack(spacing: 6) {
            Button { model.micMuted.toggle() } label: {
                Image(systemName: model.micMuted ? "mic.slash" : "mic")
                    .font(.title3).frame(width: 54, height: 54)
                    .background(VoiceTheme.surface, in: RoundedRectangle(cornerRadius: 15))
            }.disabled(model.phase != .live).accessibilityLabel(model.micMuted ? "打开麦克风" : "麦克风静音")
            Text(model.micMuted ? "已静音" : "收音").font(.caption2).foregroundColor(.secondary)
        }.buttonStyle(.plain)
    }
    private var speakerControl: some View {
        let canSpeak = model.producesSpeech || model.readsChineseOnFinish
        return VStack(spacing: 6) {
            Button { model.playbackEnabled.toggle() } label: {
                Image(systemName: model.playbackEnabled && canSpeak ? "speaker.wave.2" : "speaker.slash")
                    .font(.title3).frame(width: 54, height: 54)
                    .background(VoiceTheme.surface, in: RoundedRectangle(cornerRadius: 15))
            }.disabled(!canSpeak)
                .accessibilityLabel(!canSpeak ? "仅字幕模式" : (model.playbackEnabled ? "关闭译音" : "开启译音"))
            Text(!canSpeak ? "仅字幕" : !model.playbackEnabled ? "已静音" : model.readsChineseOnFinish ? "结束后播" : "译音开启")
                .font(.caption2).foregroundColor(.secondary)
        }.buttonStyle(.plain)
    }
    private var sceneSheet: some View {
        NavigationView {
            Form {
                Section("翻译语言") {
                    if model.provider == .bailian {
                        HStack { Text("源语言"); Spacer(); Text("自动识别（60语种）").foregroundColor(.secondary) }
                    } else if model.bidirectional || model.volcenginePairAutomatic {
                        HStack { Text("我的语言"); Spacer(); Text("中文（普通话）").foregroundColor(.secondary) }
                    } else {
                    NavigationLink(isActive: $sourcePickerOpen) {
                        LanguageSelectionView(title: "源语言", options: ASTLanguages.sources,
                            selected: model.sourceCode, showSpeechSupport: false, provider: model.provider) { code in
                                model.selectSource(code); sourcePickerOpen = false
                            }
                    } label: {
                        HStack { Text("源语言"); Spacer(); Text(model.sourceLanguage.name).foregroundColor(.secondary) }
                    }.accessibilityIdentifier("sourceLanguagePicker")
                    }
                    NavigationLink(isActive: $targetPickerOpen) {
                        LanguageSelectionView(title: targetPickerTitle, options: model.availableTargets,
                            selected: model.targetCode, showSpeechSupport: !model.multilingualConversation, provider: model.provider) { code in
                                model.selectTarget(code); targetPickerOpen = false
                            }
                    } label: {
                        HStack { Text(targetPickerTitle); Spacer(); Text(model.targetLanguage.name).foregroundColor(.secondary) }
                    }.accessibilityIdentifier("targetLanguagePicker")
                    if model.provider == .volcengine && !model.bidirectional && !model.volcenginePairAutomatic {
                    Button { model.swapLanguages() } label: {
                        Label("交换源语言与目标语言", systemImage: "arrow.up.arrow.down")
                    }.disabled(!model.canSwap).accessibilityIdentifier("swapLanguages")
                    }
                    Text(languageSettingsHint)
                        .font(.footnote).foregroundColor(.secondary)
                }
                Section("输出方式") {
                    Toggle("仅字幕，不生成译音", isOn: $model.subtitlesOnly)
                        .accessibilityIdentifier("subtitlesOnly")
                    if model.multilingualConversation {
                        Text("优先使用百炼云端音色，云端音色不可用时使用 iPhone 声音。云端合成单独计费。")
                            .font(.footnote).foregroundColor(.secondary)
                    } else if !model.targetLanguage.defaultSpeech && !model.bidirectional {
                        Text("本版\(model.targetLanguage.name)暂仅提供字幕，已自动采用不生成译音的模式。")
                            .font(.footnote).foregroundColor(.secondary)
                    } else {
                        Text(model.subtitlesOnly ? "服务端仅返回字幕，不生成翻译语音。" : "服务端返回双语字幕和翻译语音。关闭底部扬声器只静音；要停止生成译音，请在这里启用仅字幕。")
                            .font(.footnote).foregroundColor(.secondary)
                    }
                }
                if model.provider == .bailian {
                    Section("常用译入语言") {
                        Button("译为英语") { model.selectTarget("en") }
                        Button("译为中文") { model.selectTarget("zh") }
                    }
                } else {
                Section("常用方向") {
                    Button { model.selectPair(source: "zh", target: "en") } label: {
                        Label("中文译为英语", systemImage: "person.2")
                    }.accessibilityIdentifier("faceToFaceScene")
                    Button { model.selectPair(source: "en", target: "zh") } label: {
                        Label("英语译为中文", systemImage: "person.2")
                    }
                    Button { model.selectBidirectional() } label: {
                        Label("中英自动互译", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                }
                Section { Text("切换语言或输出方式前需要结束当前会话。会记住上次选择的语言与字幕模式。")
                    .font(.footnote).foregroundColor(.secondary) }
            }.navigationTitle("语言与输出").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("完成") { showScenes = false } } }
        }.navigationViewStyle(.stack)
    }
    private var languageSettingsHint: String {
        if model.provider == .bailian { return "百炼自动识别源语言。60种译入语言中29种可播报；其余自动仅字幕。" }
        if model.volcenginePairAutomatic { return "逐句确认方向后开始播报。换人时可能重传本句，额外消耗火山额度。戴耳机可边说边听。" }
        if model.bidirectional { return "双方可以轮流说中文和英语。选择对方的语言可更换对话语种。" }
        return "当前接口要求至少一端为中文或英语。方言仅作为输入；中英混合识别只能译成中文或英语。"
    }
    @ViewBuilder
    private var pairPlaybackStats: some View {
        if let ms = model.pairDiagnostics.uploadQueueMS {
            LabeledContentCompat("本轮上传前等待", "\(ms) ms")
        }
        if let ms = model.pairDiagnostics.subtitleToAudioMS {
            LabeledContentCompat("字幕后等译音", "\(ms) ms")
        }
        if let ms = model.pairDiagnostics.readyToPlayerMS {
            LabeledContentCompat("译音就绪后等送播", "\(ms) ms")
        }
        if let ms = model.playbackQueuedMS {
            LabeledContentCompat("前面排队的译音", "约 \(ms) ms")
        }
        Text("上传前等待含排队、建连和换向。最近一句按字幕确认、收到译音和交给播放器分段计时。语音先到时，字幕后等待为 0。未测量扬声器实际出声时间。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private var diagnostics: some View {
        NavigationView {
            Form {
                Section {
                    Button("测试本机麦克风（不联网）") { showDiagnostics = false; model.testMicrophone() }
                        .disabled(model.active).accessibilityIdentifier("localMicTest")
                    Text("兼容收音时，外放会暂停上传。若外放静音包数持续增加，建议戴耳机测试连续讲话。")
                        .font(.footnote).foregroundColor(.secondary)
                }
                Section("当前会话") {
                    LabeledContentCompat("服务商", model.provider.title)
                    LabeledContentCompat("译音采样率", model.provider == .bailian ? "24 kHz" : "16 kHz")
                    LabeledContentCompat("状态", model.status)
                    LabeledContentCompat("自动备用", model.automaticFallback ? "开启，最多切换一次" : "关闭")
                    LabeledContentCompat("已保存服务", model.configuredServices)
                    LabeledContentCompat("连接确认耗时", model.handshakeMilliseconds.map { "\($0) ms" } ?? "尚未就绪")
                    if model.volcenginePairAutomatic {
                        LabeledContentCompat("提前交付译音", String(model.pairDiagnostics.earlyVoices))
                        LabeledContentCompat("沿用连接次数", String(model.pairDiagnostics.reused))
                        LabeledContentCompat("反向重传次数", String(model.pairDiagnostics.reversals))
                        LabeledContentCompat("跳过会话收尾等待", String(model.pairDiagnostics.drainedHandoffs))
                        LabeledContentCompat("外放等待达上限", String(model.pairDiagnostics.speakerDeadlines))
                        if model.producesSpeech { pairPlaybackStats }
                    }
                    if !model.volcenginePairAutomatic, let delay = model.firstTranslationDelay {
                        LabeledContentCompat("原文完成至首条译文", String(format: "%.2f 秒", delay))
                    }
                    LabeledContentCompat("术语数量", String(model.glossaryCount))
                    if model.provider == .volcengine {
                        LabeledContentCompat("识别热词", String(model.configuration.recognitionHints.count))
                    }
                    if !model.latestFailure.isEmpty { Text(model.latestFailure).font(.footnote).textSelection(.enabled) }
                    LabeledContentCompat("翻译方向", model.translationTitle)
                    LabeledContentCompat("服务模式", model.producesSpeech ? "字幕与译音 S2S" : "仅字幕 S2T")
                    LabeledContentCompat("麦克风权限", model.microphonePermission)
                    LabeledContentCompat("录音方式", model.captureMethod)
                    LabeledContentCompat("输入设备", model.inputDevice)
                    LabeledContentCompat("录音回调次数", String(model.inputBuffers))
                    LabeledContentCompat("收到麦克风字节", String(model.inputBytes))
                    LabeledContentCompat("麦克风采集包数", String(model.capturedPackets))
                    LabeledContentCompat("音频已发送包数", String(model.sentPackets))
                    LabeledContentCompat("外放静音包数", String(model.speakerSuppressedPackets))
                    LabeledContentCompat("收到译音字节", String(model.receivedAudioBytes))
                    LabeledContentCompat("播放设备", model.route)
                }
                Section { Text("每个完整音频包约 80 毫秒。诊断不含 API Key 或录音。当前版本需保持应用在前台。") }
            }.navigationTitle("连接诊断").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("完成") { showDiagnostics = false } } }
        }.navigationViewStyle(.stack)
    }
}
