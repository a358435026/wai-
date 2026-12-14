import Foundation

/// All positions are measured in 16 kHz mono PCM, independent of socket lag.
struct SpeechBoundary {
    private(set) var quietBytes = 0
    private var weakBytes = 0
    private static let bytesPerMS = 32

    static func startsSpeech(_ level: Float) -> Bool { level >= 0.013 }

    mutating func shouldClose(level: Float, bytes: Int, total: Int, confirmedEndMS: Int?) -> Bool {
        // A soft ending can keep an existing word alive, but background hum
        // below the onset threshold must not hold the connection indefinitely.
        if Self.startsSpeech(level) {
            weakBytes = 0
            quietBytes = 0
        } else if level >= 0.007 && weakBytes < 320 * Self.bytesPerMS {
            weakBytes += bytes
            quietBytes = 0
        } else {
            quietBytes += bytes
        }
        let elapsed = total / Self.bytesPerMS
        let quiet = quietBytes / Self.bytesPerMS
        // Only shorten the wait if the provider closed THIS phrase, not an
        // earlier sentence whose final event arrived during the next one.
        if let end = confirmedEndMS, end > 0, end <= elapsed,
           abs(end - (elapsed - quiet)) <= 160, quiet >= 400 { return true }
        if elapsed >= 15_000 { return true }
        return quiet >= 640
    }
}

enum SubtitleCompletion {
    static func merge(_ partial: String, final: String) -> String {
        guard !final.isEmpty else { return partial }
        guard !partial.isEmpty else { return final }
        if partial.hasSuffix(final) || partial.hasPrefix(final) { return partial }
        if final.hasPrefix(partial) { return final }
        // A full sentence may revise a provisional recognition (model names,
        // quantities). A short suffix alone is not a replacement sentence.
        let common = partial.commonPrefix(with: final).count
        if common >= 2, common * 2 >= partial.count, common * 2 >= final.count {
            return final
        }
        // A final event may repeat the end of a delta or contain just the tail.
        let limit = min(partial.count, final.count)
        for n in stride(from: min(limit, 64), through: 1, by: -1) {
            if partial.suffix(n) == final.prefix(n) { return partial + final.dropFirst(n) }
        }
        return partial + final
    }
}
