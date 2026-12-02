import Foundation

/// The AST service accepts a fixed pair. Only evidence from the input sentence
/// can choose its direction; the voice or the selected destination cannot.
public enum VolcenginePairLanguage {
    private static func tag(_ value: String?) -> String? {
        guard let code = value?.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first else { return nil }
        switch code {
        case "cmn", "zho", "chi", "cn": return "zh"
        case "ara": return "ar"
        case "eng": return "en"
        default: return String(code)
        }
    }

    public static func identify(_ text: String, detected: String? = nil, partner: String) -> String? {
        let metadata = tag(detected)
        let candidate = metadata == partner || metadata == "zh" ? metadata : nil
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return candidate }
        func count(_ ranges: [ClosedRange<UInt32>]) -> Int {
            letters.filter { letter in ranges.contains { $0.contains(letter.value) } }.count
        }
        let han = count([0x3400...0x9fff, 0xf900...0xfaff, 0x20000...0x2fa1f])
        let kana = count([0x3040...0x30ff, 0xff66...0xff9d])
        if partner == "ja" && kana > 0 { return partner }
        if han > 0 && han * 2 >= letters.count {
            if partner == "ja" {
                // Both languages use kanji. A string such as “日本” proves neither.
                return candidate ?? naturalLanguage(text, partner: partner)
            }
            return "zh"
        }
        let partnerLetters: Int
        switch partner {
        case "ar": partnerLetters = count([0x0600...0x06ff, 0x0750...0x077f, 0x08a0...0x08ff, 0xfb50...0xfdff, 0xfe70...0xfeff])
        case "ru": partnerLetters = count([0x0400...0x052f])
        case "ko": partnerLetters = count([0x1100...0x11ff, 0x3130...0x318f, 0xac00...0xd7af])
        case "th": partnerLetters = count([0x0e00...0x0e7f])
        case "ja": partnerLetters = kana
        default: partnerLetters = count([0x0041...0x007a, 0x00c0...0x024f, 0x1e00...0x1eff])
        }
        if partnerLetters > 0 && partnerLetters * 2 > letters.count {
            // A pure Latin acronym can occur inside a Chinese sentence. Prefer
            // actual speech identification for such terms.
            if text == text.uppercased(), text != text.lowercased(), let candidate { return candidate }
            return partner
        }
        return candidate
    }

    private static func naturalLanguage(_ text: String, partner: String) -> String? {
        #if canImport(NaturalLanguage)
        let best = ConversationTurnRouting.languageHypotheses(for: text).max { $0.value < $1.value }
        if let best, best.value >= 0.85, let code = tag(best.key), code == "zh" || code == partner { return code }
        #endif
        return nil
    }

    public static func acceptsTranslation(_ text: String, source: String, target: String, partner: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        if letters.isEmpty { return text.unicodeScalars.contains(where: CharacterSet.decimalDigits.contains) }
        // A target transcript identical to a source word/name cannot establish
        // that a translated voice was synthesized in the requested language.
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(
            source.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame else { return false }
        return identify(text, partner: partner) == target
    }
}
