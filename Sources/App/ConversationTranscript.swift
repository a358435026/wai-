import SwiftUI

struct ConversationTranscript: View {
    @ObservedObject var model: InterpreterModel
    @ScaledMetric(relativeTo: .title2) private var translatedSize: CGFloat = 23
    private var sections: [ConversationCaptionSection] {
        model.previousCaptionSections + [ConversationCaptionSection(
            direction: model.captionDirection ?? model.translationTitle,
            source: model.source.captions, translation: model.translation.captions)]
    }
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                ForEach(0..<max(section.source.count, section.translation.count), id: \.self) { index in
                    captionRow(section, index: index)
                }
            }
        }.padding(.vertical, 4)
    }

    private func captionRow(_ section: ConversationCaptionSection, index: Int) -> some View {
        let source = index < section.source.count ? section.source[index] : nil
        let translation = index < section.translation.count ? section.translation[index] : nil
        let direction = source?.direction ?? translation?.direction ?? section.direction
        let incoming = direction.hasSuffix("→ 中文")
        let tint = incoming ? VoiceTheme.incoming : VoiceTheme.accent
        let isLatest = translation?.final != true && model.active
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: incoming ? "ear" : "waveform")
                    .accessibilityHidden(true)
                Text(direction)
                Spacer(minLength: 4)
                Text(String(format: "%02d", index + 1)).monospacedDigit()
                    .accessibilityHidden(true)
            }
            .font(.caption.weight(.semibold)).foregroundColor(tint)
            if let source = source, !source.text.isEmpty {
                Text(source.text).font(.body).foregroundColor(.secondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let translation = translation, !translation.text.isEmpty {
                Text(translation.text)
                    .font(.system(size: translatedSize, weight: .semibold))
                    .lineSpacing(3).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isLatest {
                Label("等待译文", systemImage: "ellipsis.bubble")
                    .font(.subheadline).foregroundColor(tint)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(VoiceTheme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .stroke(tint.opacity(isLatest ? 0.42 : 0.13), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}
