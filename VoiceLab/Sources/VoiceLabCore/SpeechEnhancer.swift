import Foundation

/// Two existing clarity presets are kept name-compatible with the previous
/// host experiments so a route-gated module result can be compared with the
/// earlier ungated builds. Neither preset is approved for external output on
/// its own: the route gate below decides whether any wet signal is emitted.
public enum SpeechEnhancementPreset: String, Sendable, Codable, CaseIterable {
    case clarity
    case strong
}

private extension SpeechEnhancementPreset {
    var makeupDB: Double {
        switch self {
        case .clarity: return 11.0
        case .strong: return 14.0
        }
    }

    var attackSeconds: Double {
        switch self {
        case .clarity: return 0.008
        case .strong: return 0.005
        }
    }

    var releaseSeconds: Double {
        switch self {
        case .clarity: return 0.150
        case .strong: return 0.120
        }
    }

    var limiterThreshold: Double { 0.45 }
    var limiterCeiling: Double { 0.55 }
}

/// A single-pass speech enhancer for interleaved signed 16-bit PCM.
///
/// Signal chain: six biquads -> peak-envelope compressor -> fixed makeup gain
/// -> soft limiter. The chain runs once. When the route is not a speaker-only
/// route, the dry input is emitted; route transitions crossfade the dry and wet
/// paths. Turning the external boost off uses a short 5 ms ramp; turning it back
/// on uses a 30 ms ramp. The class never changes the audio session, the system
/// volume, or microphone capture. It is therefore compatible with an existing
/// play-and-record/AEC configuration, but actual AEC effectiveness must be
/// measured on a device.
///
/// This type is not internally synchronized. The host integration must call
/// `setRoute` and `processInPlace` on the same serial render path, or otherwise
/// guarantee that state is not accessed concurrently. The separate iOS route
/// observer only reads AVAudioSession and reports changes.
public final class SpeechEnhancer {
    public let sampleRate: Double
    public let channelCount: Int
    public let preset: SpeechEnhancementPreset
    public private(set) var route: AudioOutputRoute = .unknown

    private let coefficients: [BiquadCoefficients]
    private var filterStates: [BiquadState]
    private var envelopes: [Double]
    private let gainTable: [Double]
    private let makeup: Double
    private let attackCoefficient: Double
    private let releaseCoefficient: Double
    private let limiterThreshold: Double
    private let limiterWidth: Double
    private let onRampStep: Double
    private let offRampStep: Double
    private var mix: Double = 0
    private var targetMix: Double = 0
    private var mixStep: Double = 0

    public init(
        sampleRate: Double,
        channelCount: Int,
        preset: SpeechEnhancementPreset = .clarity
    ) {
        precondition(sampleRate > 0, "sampleRate must be positive")
        precondition(channelCount > 0, "channelCount must be positive")
        let filters = BiquadDesign.chain(sampleRate: sampleRate)
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.preset = preset
        self.coefficients = filters
        self.filterStates = Array(
            repeating: BiquadState(),
            count: channelCount * filters.count
        )
        self.envelopes = Array(repeating: 0, count: channelCount)
        self.gainTable = SpeechEnhancer.makeGainTable()
        self.makeup = pow(10.0, preset.makeupDB / 20.0)
        self.attackCoefficient = 1.0 - exp(-1.0 / (preset.attackSeconds * sampleRate))
        self.releaseCoefficient = 1.0 - exp(-1.0 / (preset.releaseSeconds * sampleRate))
        self.limiterThreshold = preset.limiterThreshold
        self.limiterWidth = preset.limiterCeiling - preset.limiterThreshold
        self.onRampStep = 1.0 / (0.030 * sampleRate)
        self.offRampStep = 1.0 / (0.005 * sampleRate)
    }

    /// Updates the route. The wet/dry transition is ramped; it is not an
    /// immediate hard switch. Repeating the current target does not restart a
    /// ramp that is already in progress.
    public func setRoute(_ newRoute: AudioOutputRoute) {
        route = newRoute
        let target: Double = newRoute.allowsExternalBoost ? 1.0 : 0.0
        guard target != targetMix else { return }
        targetMix = target
        mixStep = target > mix ? onRampStep : offRampStep
    }

    /// Clears filter and compressor history. Does not change the route or the
    /// current wet/dry mix. Call at a stream boundary, while no audio is being
    /// rendered.
    public func resetState() {
        for index in filterStates.indices {
            filterStates[index].reset()
        }
        for index in envelopes.indices {
            envelopes[index] = 0
        }
    }

    /// Processes interleaved Int16 PCM in place. Incomplete trailing samples
    /// (when the count is not a whole number of frames) are left untouched.
    public func processInPlace(_ samples: inout [Int16]) {
        let frames = samples.count / channelCount
        guard frames > 0 else { return }

        for frame in 0..<frames {
            advanceMix()
            let base = frame * channelCount
            for channel in 0..<channelCount {
                let index = base + channel
                let input = Double(samples[index]) / 32768.0
                let wet = processWet(input, channel: channel)
                let output = input + (wet - input) * mix
                let scaled = output * 32768.0
                let rounded = Int(scaled.rounded())
                let clamped = max(Int(Int16.min), min(Int(Int16.max), rounded))
                samples[index] = Int16(clamped)
            }
        }
    }

    /// Internal read-only diagnostic used by module tests and the offline CLI.
    var currentMix: Double { mix }

    @inline(__always)
    private func advanceMix() {
        if mix < targetMix {
            mix = min(targetMix, mix + mixStep)
        } else if mix > targetMix {
            mix = max(targetMix, mix - mixStep)
        }
    }

    @inline(__always)
    private func processWet(_ input: Double, channel: Int) -> Double {
        var sample = input
        let filterBase = channel * coefficients.count

        for filterIndex in 0..<coefficients.count {
            sample = filterStates[filterBase + filterIndex].process(
                sample,
                coefficients[filterIndex]
            )
        }

        let magnitude = abs(sample)
        var envelope = envelopes[channel]
        let coefficient = magnitude > envelope ? attackCoefficient : releaseCoefficient
        envelope += coefficient * (magnitude - envelope)
        envelopes[channel] = envelope

        sample *= interpolatedGain(for: envelope)
        sample *= makeup
        return limit(sample)
    }

    private func interpolatedGain(for envelope: Double) -> Double {
        let bounded = min(max(envelope, 0.0), 1.0)
        let position = bounded * Double(gainTable.count - 2)
        let lower = Int(position)
        let upper = min(lower + 1, gainTable.count - 1)
        let fraction = position - Double(lower)
        return gainTable[lower] + (gainTable[upper] - gainTable[lower]) * fraction
    }

    private func limit(_ sample: Double) -> Double {
        let magnitude = abs(sample)
        guard magnitude > limiterThreshold else { return sample }
        let over = (magnitude - limiterThreshold) / limiterWidth
        let limitedMagnitude = limiterThreshold
            + limiterWidth * (over / (over + 1.0))
        return sample < 0 ? -limitedMagnitude : limitedMagnitude
    }

    /// 3:1 peak compressor, -20 dBFS threshold, 6 dB soft knee, 513 sample
    /// gain table. The table is indexed by the linear peak envelope and then
    /// linearly interpolated, matching the host assembly implementation.
    private static func makeGainTable() -> [Double] {
        let count = 513
        let threshold = -20.0
        let ratio = 3.0
        let knee = 6.0
        var table = [Double](repeating: 1.0, count: count)

        for index in 0..<count {
            let envelope = Double(index) / Double(count - 1)
            if envelope <= 1e-12 { continue }

            let inputDB = 20.0 * log10(envelope)
            let over = inputDB - threshold
            let outputDB: Double

            if 2.0 * over < -knee {
                outputDB = inputDB
            } else if 2.0 * over > knee {
                outputDB = threshold + over / ratio
            } else {
                let kneePosition = over + knee / 2.0
                outputDB = inputDB
                    + (1.0 / ratio - 1.0)
                    * kneePosition * kneePosition / (2.0 * knee)
            }

            table[index] = pow(10.0, (outputDB - inputDB) / 20.0)
        }
        return table
    }
}
