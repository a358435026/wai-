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
        LazyVStack(alignment: .leading, spacing: 28) {
            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                ForEach(0..<max(section.source.count, section.translation.count), id: \.self) { index in
                    captionRow(section, index: index)
                }
            }
        }.padding(.vertical, 14)
    }

    private func captionRow(_ section: ConversationCaptionSection, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(String(format: "%02d", index + 1))
                    .font(.caption2.monospacedDigit()).foregroundColor(VoiceTheme.accent)
                    .padding(5).background(VoiceTheme.soft, in: Circle())
                Text(section.direction).font(.caption).foregroundColor(.secondary)
            }.accessibilityHidden(true)
            if index < section.source.count {
                Text(section.source[index].text).font(.body).foregroundColor(.secondary)
                    .textSelection(.enabled)
            }
            if index < section.translation.count {
                Text(section.translation[index].text)
                    .font(.system(size: translatedSize, weight: .medium))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
