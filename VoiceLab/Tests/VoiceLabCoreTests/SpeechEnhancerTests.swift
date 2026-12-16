import XCTest
import Foundation
@testable import VoiceLabCore

final class SpeechEnhancerTests: XCTestCase {
    private func sine(
        frequency: Double,
        sampleRate: Double,
        frames: Int,
        amplitude: Double
    ) -> [Int16] {
        (0..<frames).map { index in
            let value = amplitude * sin(
                2.0 * Double.pi * frequency * Double(index) / sampleRate
            )
            let scaled = Int((value * 32768.0).rounded())
            return Int16(max(Int(Int16.min), min(Int(Int16.max), scaled)))
        }
    }

    private func interleaved(
        left: [Int16],
        right: [Int16]
    ) -> [Int16] {
        var result = [Int16]()
        result.reserveCapacity(left.count * 2)
        for index in 0..<left.count {
            result.append(left[index])
            result.append(right[index])
        }
        return result
    }

    private func rms(_ samples: [Int16]) -> Double {
        guard !samples.isEmpty else { return 0 }
        var energy = 0.0
        for sample in samples {
            let value = Double(sample) / 32768.0
            energy += value * value
        }
        return sqrt(energy / Double(samples.count))
    }

    private func maxAbs(_ samples: [Int16]) -> Int {
        samples.reduce(0) { maximum, sample in
            max(maximum, abs(Int(sample)))
        }
    }

    private func warmUp(_ enhancer: SpeechEnhancer) {
        var silence = [Int16](repeating: 0, count: Int(enhancer.sampleRate * 0.05))
        enhancer.processInPlace(&silence)
    }

    func testHeadphonesAndUnknownAreExactBypass() {
        for route in [AudioOutputRoute.headphones, .bluetooth, .unknown] {
            let enhancer = SpeechEnhancer(
                sampleRate: 16000,
                channelCount: 1,
                preset: .clarity
            )
            enhancer.setRoute(route)
            let input: [Int16] = [1000, -2000, 3000, -4000, 32767, -32768]
            var output = input
            enhancer.processInPlace(&output)
            XCTAssertEqual(output, input, "route \(route) must emit dry PCM")
            XCTAssertEqual(enhancer.currentMix, 0.0, accuracy: 0.000001)
        }
    }

    func testSpeakerOnlyRouteAppliesMakeupGain() {
        let sampleRate = 16000.0
        let enhancer = SpeechEnhancer(
            sampleRate: sampleRate,
            channelCount: 1,
            preset: .clarity
        )
        enhancer.setRoute(.builtInSpeaker)
        warmUp(enhancer)
        XCTAssertEqual(enhancer.currentMix, 1.0, accuracy: 0.000001)

        var signal = sine(
            frequency: 1000,
            sampleRate: sampleRate,
            frames: 4000,
            amplitude: 0.05
        )
        let inputRMS = rms(signal)
        enhancer.processInPlace(&signal)
        let outputRMS = rms(signal)
        XCTAssertGreaterThan(outputRMS, inputRMS * 1.5)
    }

    func testWetPathIsLimitedOnce() {
        let sampleRate = 16000.0
        let enhancer = SpeechEnhancer(
            sampleRate: sampleRate,
            channelCount: 1,
            preset: .strong
        )
        enhancer.setRoute(.builtInSpeaker)
        warmUp(enhancer)

        var signal = sine(
            frequency: 1000,
            sampleRate: sampleRate,
            frames: 4000,
            amplitude: 0.99
        )
        enhancer.processInPlace(&signal)
        let ceiling = Int((0.55 * 32768.0).rounded()) + 1
        XCTAssertLessThanOrEqual(maxAbs(signal), ceiling)
    }

    func testSwitchToHeadphonesFadesOutThenBypasses() {
        let sampleRate = 16000.0
        let enhancer = SpeechEnhancer(
            sampleRate: sampleRate,
            channelCount: 1,
            preset: .strong
        )
        enhancer.setRoute(.builtInSpeaker)
        warmUp(enhancer)

        var active = sine(
            frequency: 1000,
            sampleRate: sampleRate,
            frames: 1000,
            amplitude: 0.2
        )
        enhancer.processInPlace(&active)

        enhancer.setRoute(.headphones)
        var fade = [Int16](repeating: 0, count: Int(sampleRate * 0.02))
        enhancer.processInPlace(&fade)
        XCTAssertEqual(enhancer.currentMix, 0.0, accuracy: 0.000001)

        let input: [Int16] = [1234, -5678, 9012, -3456]
        var output = input
        enhancer.processInPlace(&output)
        XCTAssertEqual(output, input)
    }

    func testSwitchToSpeakerStartsRamp() {
        let sampleRate = 16000.0
        let enhancer = SpeechEnhancer(
            sampleRate: sampleRate,
            channelCount: 1,
            preset: .clarity
        )
        enhancer.setRoute(.headphones)
        var dry = [Int16](repeating: 0, count: 100)
        enhancer.processInPlace(&dry)
        XCTAssertEqual(enhancer.currentMix, 0.0, accuracy: 0.000001)

        enhancer.setRoute(.builtInSpeaker)
        var ramp = [Int16](repeating: 0, count: 160)
        enhancer.processInPlace(&ramp)
        XCTAssertGreaterThan(enhancer.currentMix, 0.0)
        XCTAssertLessThan(enhancer.currentMix, 1.0)
    }

    func testChunkingDoesNotChangeOutput() {
        let sampleRate = 16000.0
        let input = sine(
            frequency: 1000,
            sampleRate: sampleRate,
            frames: 2000,
            amplitude: 0.2
        )

        let oneShotEnhancer = SpeechEnhancer(
            sampleRate: sampleRate,
            channelCount: 1,
            preset: .clarity
        )
        oneShotEnhancer.setRoute(.builtInSpeaker)
        warmUp(oneShotEnhancer)
        var oneShot = input
        oneShotEnhancer.processInPlace(&oneShot)

        let chunkedEnhancer = SpeechEnhancer(
            sampleRate: sampleRate,
            channelCount: 1,
            preset: .clarity
        )
        chunkedEnhancer.setRoute(.builtInSpeaker)
        warmUp(chunkedEnhancer)
        var chunked = input
        var offset = 0
        while offset < chunked.count {
            let end = min(offset + 64, chunked.count)
            var block = Array(chunked[offset..<end])
            chunkedEnhancer.processInPlace(&block)
            chunked.replaceSubrange(offset..<end, with: block)
            offset = end
        }

        XCTAssertEqual(oneShot, chunked)
    }

    func testSilenceStaysSilentOnSpeakerRoute() {
        let sampleRate = 16000.0
        let enhancer = SpeechEnhancer(
            sampleRate: sampleRate,
            channelCount: 1,
            preset: .strong
        )
        enhancer.setRoute(.builtInSpeaker)
        warmUp(enhancer)
        var silence = [Int16](repeating: 0, count: Int(sampleRate * 0.5))
        enhancer.processInPlace(&silence)
        XCTAssertEqual(maxAbs(silence), 0)
    }

    func testStereoChannelsAreIndependent() {
        let sampleRate = 48000.0
        let enhancer = SpeechEnhancer(
            sampleRate: sampleRate,
            channelCount: 2,
            preset: .clarity
        )
        enhancer.setRoute(.builtInSpeaker)
        var warmup = [Int16](repeating: 0, count: Int(sampleRate * 0.05) * 2)
        enhancer.processInPlace(&warmup)

        let left = sine(
            frequency: 1000,
            sampleRate: sampleRate,
            frames: 2400,
            amplitude: 0.2
        )
        let right = [Int16](repeating: 0, count: left.count)
        var signal = interleaved(left: left, right: right)
        enhancer.processInPlace(&signal)

        let leftOutput = stride(from: 0, to: signal.count, by: 2).map { signal[$0] }
        let rightOutput = stride(from: 1, to: signal.count, by: 2).map { signal[$0] }
        XCTAssertGreaterThan(maxAbs(leftOutput), 0)
        XCTAssertEqual(maxAbs(rightOutput), 0)
    }

    func testAllRequiredRatesAndChannelsRemainBounded() {
        for sampleRate in [16000.0, 24000.0, 44100.0, 48000.0] {
            for channels in [1, 2] {
                let enhancer = SpeechEnhancer(
                    sampleRate: sampleRate,
                    channelCount: channels,
                    preset: channels == 1 ? .clarity : .strong
                )
                enhancer.setRoute(.builtInSpeaker)
                var warmup = [Int16](
                    repeating: 0,
                    count: Int(sampleRate * 0.05) * channels
                )
                enhancer.processInPlace(&warmup)

                let mono = sine(
                    frequency: 1000,
                    sampleRate: sampleRate,
                    frames: 1200,
                    amplitude: 0.25
                )
                var signal: [Int16]
                if channels == 1 {
                    signal = mono
                } else {
                    signal = interleaved(left: mono, right: mono)
                }
                enhancer.processInPlace(&signal)
                XCTAssertFalse(signal.isEmpty)
                XCTAssertLessThanOrEqual(maxAbs(signal), 32767)
            }
        }
    }
}
