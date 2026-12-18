#if !SUISHENG_EMBEDDED
import SwiftUI

extension VelaRole {
    var velaSymbol: String {
        switch self {
        case .translator: return "globe"
        case .assistant: return "waveform"
        case .trade: return "briefcase"
        case .custom: return "plus.circle"
        }
    }

    var velaPrompt: String {
        switch self {
        case .translator: return "你和对方都可以先说"
        case .assistant: return "想聊点什么？"
        case .trade: return "一起准备下一份报价"
        case .custom: return "开始你的专属对话"
        }
    }

    var velaHelp: String {
        switch self {
        case .translator: return "外语译成中文，中文按当前回复语言翻译。"
        case .assistant: return "开始后直接提问，也可以用键盘继续对话。"
        case .trade: return "说出型号和客户需求，整理报价要点。价格和交期需要你确认。"
        case .custom: return "助手将遵循你的角色指令。点上方角色可重新编辑。"
        }
    }

    var velaSubtitle: String {
        switch self {
        case .translator: return "只翻译，不回答"
        case .assistant: return "自由聊天，连续追问"
        case .trade: return "整理询价，准备报价"
        case .custom: return "设置你的专属指令"
        }
    }
}

@MainActor
struct VelaRolesSheet: View {
    @ObservedObject var model: VelaModel
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var instructions = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack {
                    Text(editing ? "自定义角色" : "选择角色")
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button {
                        if editing { editing = false } else { dismiss() }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.medium))
                            .frame(width: 32, height: 32)
                            .background(Color.secondary.opacity(0.12), in: Circle())
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel(editing ? "取消编辑" : "关闭")
                }.padding(.bottom, 8)
                if editing {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("描述助手应该做什么，以及怎样回答。请勿填写密钥或敏感信息。")
                            .font(.callout).foregroundStyle(.secondary)
                        TextEditor(text: $instructions)
                            .frame(minHeight: 146).padding(7)
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.35)))
                            .accessibilityLabel("角色指令").accessibilityIdentifier("velaInstructions")
                        Button {
                            model.customInstructions = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
                            choose(.custom)
                        } label: {
                            Text("保存并使用").font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(Color(red: 0.01, green: 0.39, blue: 0.30), in: Capsule())
                                .foregroundStyle(.white)
                        }
                        .accessibilityIdentifier("velaUseCustom")
                        .disabled(instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else {
                    ForEach(VelaRole.allCases) { role in
                        roleRow(role)
                    }
                    if !model.messages.isEmpty {
                        Text("切换角色会清空当前对话。")
                            .font(.footnote).foregroundStyle(.secondary).padding(.top, 10)
                    }
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 22)
            .buttonStyle(.plain)
        }.tint(VoiceTheme.incoming)
    }

    private func roleRow(_ role: VelaRole) -> some View {
        let selected = role == model.role
        return Button {
            if role == .custom {
                instructions = model.customInstructions
                editing = true
            } else {
                choose(role)
            }
        } label: {
            HStack(spacing: 17) {
                Image(systemName: role.velaSymbol)
                    .font(.title2).foregroundStyle(VoiceTheme.incoming)
                    .frame(width: 29).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(role.title).font(.headline)
                    Text(role.velaSubtitle).font(.subheadline).foregroundStyle(.secondary)
                }.multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark").font(.headline)
                        .foregroundStyle(VoiceTheme.incoming).accessibilityHidden(true)
                }
            }
            .padding(14).frame(minHeight: 75)
            .background(selected ? VoiceTheme.incoming.opacity(0.11) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 16))
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("velaRole.\(role.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func choose(_ role: VelaRole) {
        if role != model.role || role == .custom { model.clear() }
        model.role = role
        model.saveSettings()
        dismiss()
    }
}
#endif
