import Foundation
import Dispatch
import VoiceLabCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum CLIError: Error, CustomStringConvertible {
    case usage(String)
    case invalidOption(String)

    var description: String {
        switch self {
        case .usage(let detail): return detail
        case .invalidOption(let detail): return detail
        }
    }
}

private struct RouteChange {
    let time: Double
    let route: AudioOutputRoute
}

private struct ProcessReport: Codable {
    let input: String
    let output: String
    let label: String?
    let sampleRate: Int
    let channels: Int
    let preset: String
    let initialRoute: String
    let chunkFrames: Int
    let frames: Int
    let chunks: Int
    let dspP50Ms: Double
    let dspP95Ms: Double
    let dspMaxMs: Double
    let dspTotalMs: Double
    let warnings: [String]
}

private let usage = """
usage: VoiceLabCLI process --input INPUT.wav --output OUTPUT.wav [options]
  --preset clarity|strong       default: clarity
  --route speaker|headphones|bluetooth|unknown
                               initial output route; default: unknown
  --schedule TIME:ROUTE,...     apply route changes at these input times
  --chunk-frames N              processing/packet frame size; default: 512
  --json REPORT.json            write DSP timings and configuration
  --label NAME                  free-form run label for the JSON report
"""

private func parseOptions(_ arguments: [String]) throws -> [String: String] {
    var options = [String: String]()
    var index = 0
    while index < arguments.count {
        let key = arguments[index]
        guard key.hasPrefix("--") else {
            throw CLIError.usage("Unexpected argument: \(key)\n\(usage)")
        }
        guard index + 1 < arguments.count else {
            throw CLIError.usage("Option \(key) needs a value.\n\(usage)")
        }
        options[key] = arguments[index + 1]
        index += 2
    }
    return options
}

private func parseRoute(_ value: String) throws -> AudioOutputRoute {
    switch value {
    case "speaker": return .builtInSpeaker
    case "headphones": return .headphones
    case "bluetooth": return .bluetooth
    case "unknown": return .unknown
    default:
        throw CLIError.invalidOption("Unknown route: \(value)")
    }
}

private func parsePreset(_ value: String) throws -> SpeechEnhancementPreset {
    guard let preset = SpeechEnhancementPreset(rawValue: value) else {
        throw CLIError.invalidOption("Unknown preset: \(value)")
    }
    return preset
}

private func parseSchedule(_ value: String) throws -> [RouteChange] {
    guard !value.isEmpty else { return [] }
    var changes = [RouteChange]()
    for token in value.split(separator: ",") {
        let parts = token.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let time = Double(parts[0]) else {
            throw CLIError.invalidOption("Invalid schedule item: \(token)")
        }
        let route = try parseRoute(String(parts[1]))
        changes.append(RouteChange(time: time, route: route))
    }
    return changes.sorted { $0.time < $1.time }
}

private func percentile(_ values: [Double], _ fraction: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let index = Int(ceil(Double(sorted.count - 1) * fraction))
    return sorted[min(max(index, 0), sorted.count - 1)]
}

private func run() throws {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard let command = arguments.first else {
        throw CLIError.usage(usage)
    }
    guard command == "process" else {
        throw CLIError.usage("Unknown command: \(command)\n\(usage)")
    }

    let options = try parseOptions(Array(arguments.dropFirst()))
    guard let inputPath = options["--input"] else {
        throw CLIError.usage("--input is required.\n\(usage)")
    }
    guard let outputPath = options["--output"] else {
        throw CLIError.usage("--output is required.\n\(usage)")
    }

    let preset = try parsePreset(options["--preset"] ?? "clarity")
    let initialRoute = try parseRoute(options["--route"] ?? "unknown")
    let schedule = try parseSchedule(options["--schedule"] ?? "")
    let chunkFrames = max(1, Int(options["--chunk-frames"] ?? "512") ?? 512)

    var wav = try readWAV(inputPath)
    let channels = wav.channels
    let totalFrames = wav.samples.count / channels
    var warnings = [String]()

    if wav.samples.count % channels != 0 {
        warnings.append("Input has trailing samples that do not form a whole frame.")
    }
    if totalFrames == 0 {
        warnings.append("Input contains no PCM frames.")
    }

    let enhancer = SpeechEnhancer(
        sampleRate: Double(wav.sampleRate),
        channelCount: channels,
        preset: preset
    )
    enhancer.setRoute(initialRoute)

    var output = wav.samples
    var dspMilliseconds = [Double]()
    var processedFrames = 0
    var nextChange = 0
    var chunkCount = 0

    while processedFrames < totalFrames {
        let frames = min(chunkFrames, totalFrames - processedFrames)
        let blockTime = Double(processedFrames) / Double(wav.sampleRate)

        while nextChange < schedule.count,
              schedule[nextChange].time <= blockTime + 1e-9 {
            enhancer.setRoute(schedule[nextChange].route)
            nextChange += 1
        }

        let start = processedFrames * channels
        let end = start + frames * channels
        var block = Array(output[start..<end])

        let clockStart = DispatchTime.now().uptimeNanoseconds
        enhancer.processInPlace(&block)
        let clockEnd = DispatchTime.now().uptimeNanoseconds

        dspMilliseconds.append(
            Double(clockEnd - clockStart) / 1_000_000.0
        )
        output.replaceSubrange(start..<end, with: block)

        processedFrames += frames
        chunkCount += 1
    }

    if nextChange < schedule.count {
        warnings.append(
            "\(schedule.count - nextChange) scheduled route change(s) are beyond the input."
        )
    }

    wav.samples = output

    let outputURL = URL(fileURLWithPath: outputPath)
    try FileManager.default.createDirectory(
        at: outputURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try writeWAV(wav, to: outputPath)

    let report = ProcessReport(
        input: inputPath,
        output: outputPath,
        label: options["--label"],
        sampleRate: wav.sampleRate,
        channels: channels,
        preset: preset.rawValue,
        initialRoute: initialRoute.rawValue,
        chunkFrames: chunkFrames,
        frames: totalFrames,
        chunks: chunkCount,
        dspP50Ms: percentile(dspMilliseconds, 0.50),
        dspP95Ms: percentile(dspMilliseconds, 0.95),
        dspMaxMs: dspMilliseconds.max() ?? 0,
        dspTotalMs: dspMilliseconds.reduce(0, +),
        warnings: warnings
    )

    if let reportPath = options["--json"] {
        let reportURL = URL(fileURLWithPath: reportPath)
        try FileManager.default.createDirectory(
            at: reportURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: reportURL)
    }

    print(
        "\(outputPath): frames=\(totalFrames) chunks=\(chunkCount) "
            + "dsp_p50=\(String(format: "%.3f", report.dspP50Ms))ms "
            + "dsp_p95=\(String(format: "%.3f", report.dspP95Ms))ms"
    )
}

do {
    try run()
} catch {
    let message = "VoiceLabCLI: \(error)\n"
    FileHandle.standardError.write(Data(message.utf8))
    exit(1)
}
