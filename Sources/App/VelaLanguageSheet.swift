#if !SUISHENG_EMBEDDED
import SwiftUI

@MainActor
struct VelaLanguageSheet: View {
    @ObservedObject var model: VelaModel
    @Environment(\.dismiss) private var dismiss
    private let codes = ["ar", "en", "es", "pt", "ru", "ur"]

    var body: some View {
        NavigationView {
            List {
                Section {
                    Toggle("锁定回复语言", isOn: $model.locked)
                        .accessibilityIdentifier("velaLocked")
                } footer: {
                    Text(model.locked
                         ? "你说中文时，始终译成选中的语言。"
                         : "你先说中文时使用以下语言。识别到对方的语言后，中文回复会自动跟随。")
                }
                Section("中文回复译为") {
                    ForEach(codes, id: \.self) { code in
                        Button {
                            model.partner = code
                            dismiss()
                        } label: {
                            HStack {
                                Text(ASTLanguages.target(code)?.shortName ?? code)
                                Spacer()
                                if model.partner == code {
                                    Image(systemName: "checkmark").foregroundStyle(VoiceTheme.incoming)
                                }
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(model.partner == code ? .isSelected : [])
                        .accessibilityIdentifier("velaPartner.\(code)")
                    }
                }
            }
            .navigationTitle("回复语言").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .tint(VoiceTheme.incoming)
        .onDisappear { model.saveSettings() }
    }
}
#endif
