#if !SUISHENG_EMBEDDED
import SwiftUI

struct VelaTurnView: View {
    let message: VelaMessage
    let isTranslation: Bool
    let allowReplay: Bool
    let replay: () -> Void

    private var speaker: String {
        if !isTranslation { return "我 · 助手" }
        switch message.target {
        case "": return "正在听"
        case "zh": return "对方"
        default: return "我"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(speaker).font(.subheadline.weight(.semibold))
                if allowReplay && !message.translation.isEmpty {
                    Button(action: replay) {
                        Image(systemName: "speaker.wave.2")
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(isTranslation ? "重播这句译文" : "重播回答")
                    .accessibilityIdentifier("velaReplay.\(message.id)")
                }
            }
            .frame(minHeight: 44)
            .foregroundStyle(VoiceTheme.incoming)
            if !message.source.isEmpty {
                Text(message.source).font(.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if !message.translation.isEmpty {
                Text(message.translation).font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("velaMessage.\(message.id)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 5).padding(.bottom, 19)
    }
}
#endif
