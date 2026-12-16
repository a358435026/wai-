import Foundation

/// Normalized biquad coefficients (a0 is 1).
struct BiquadCoefficients: Sendable {
    let b0: Double
    let b1: Double
    let b2: Double
    let a1: Double
    let a2: Double
}

/// Direct Form II transposed biquad state.
struct BiquadState: Sendable {
    private var z1: Double
    private var z2: Double

    init() {
        z1 = 0
        z2 = 0
    }

    mutating func reset() {
        z1 = 0
        z2 = 0
    }

    @inline(__always)
    mutating func process(_ input: Double, _ c: BiquadCoefficients) -> Double {
        let output = c.b0 * input + z1
        let nextZ1 = c.b1 * input - c.a1 * output + z2
        let nextZ2 = c.b2 * input - c.a2 * output
        z1 = nextZ1
        z2 = nextZ2
        return output
    }
}

enum BiquadDesign {
    /// Same six-filter speech shaping chain used by the earlier host clarity
    /// work, recomputed for the actual rate instead of being fixed at 16 kHz.
    static func chain(sampleRate: Double) -> [BiquadCoefficients] {
        [
            highPass(sampleRate: sampleRate, cutoff: 80, q: 0.70710678),
            lowShelf(sampleRate: sampleRate, cutoff: 250, gainDB: -2.0, slope: 1.0),
            peaking(sampleRate: sampleRate, center: 650, gainDB: -1.0, q: 1.0),
            peaking(sampleRate: sampleRate, center: 1500, gainDB: 2.0, q: 1.0),
            peaking(sampleRate: sampleRate, center: 3000, gainDB: 3.0, q: 1.0),
            peaking(sampleRate: sampleRate, center: 5000, gainDB: 1.0, q: 1.0)
        ]
    }

    static func highPass(sampleRate: Double, cutoff: Double, q: Double) -> BiquadCoefficients {
        let frequency = min(cutoff, sampleRate * 0.45)
        let w0 = 2.0 * Double.pi * frequency / sampleRate
        let c = cos(w0)
        let alpha = sin(w0) / (2.0 * q)
        let a0 = 1.0 + alpha
        return BiquadCoefficients(
            b0: ((1.0 + c) / 2.0) / a0,
            b1: (-(1.0 + c)) / a0,
            b2: ((1.0 + c) / 2.0) / a0,
            a1: (-2.0 * c) / a0,
            a2: (1.0 - alpha) / a0
        )
    }

    static func lowShelf(
        sampleRate: Double,
        cutoff: Double,
        gainDB: Double,
        slope: Double = 1.0
    ) -> BiquadCoefficients {
        let frequency = min(cutoff, sampleRate * 0.45)
        let a = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Double.pi * frequency / sampleRate
        let c = cos(w0)
        let s = sin(w0)
        let alpha = s / 2.0 * sqrt((a + 1.0 / a) * (1.0 / slope - 1.0) + 2.0)
        let a0 = (a + 1.0) + (a - 1.0) * c + 2.0 * sqrt(a) * alpha
        let b0 = a * ((a + 1.0) - (a - 1.0) * c + 2.0 * sqrt(a) * alpha)
        let b1 = 2.0 * a * ((a - 1.0) - (a + 1.0) * c)
        let b2 = a * ((a + 1.0) - (a - 1.0) * c - 2.0 * sqrt(a) * alpha)
        return BiquadCoefficients(
            b0: b0 / a0,
            b1: b1 / a0,
            b2: b2 / a0,
            a1: (-2.0 * ((a - 1.0) + (a + 1.0) * c)) / a0,
            a2: ((a + 1.0) + (a - 1.0) * c - 2.0 * sqrt(a) * alpha) / a0
        )
    }

    static func peaking(
        sampleRate: Double,
        center: Double,
        gainDB: Double,
        q: Double
    ) -> BiquadCoefficients {
        let frequency = min(center, sampleRate * 0.45)
        let a = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Double.pi * frequency / sampleRate
        let c = cos(w0)
        let alpha = sin(w0) / (2.0 * q)
        let a0 = 1.0 + alpha / a
        return BiquadCoefficients(
            b0: (1.0 + alpha * a) / a0,
            b1: (-2.0 * c) / a0,
            b2: (1.0 - alpha * a) / a0,
            a1: (-2.0 * c) / a0,
            a2: (1.0 - alpha / a) / a0
        )
    }
}
