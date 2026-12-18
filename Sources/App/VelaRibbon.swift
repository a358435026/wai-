#if !SUISHENG_EMBEDDED
import SwiftUI

/// The ribbon is decorative. Only the active session animates and tracks input energy.
struct VelaRibbon: View {
    var active: Bool
    var level: Double
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let animate = active && !reducedMotion && phase == .active
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !animate)) { time in
            let tick = animate ? time.date.timeIntervalSinceReferenceDate * 1.65 : 0
            let strength = animate ? min(1, max(0, level)) : 0
            Canvas { context, size in
                guard size.width > 1, size.height > 1 else { return }
                let width = Double(size.width)
                let height = Double(size.height)
                let ink = Color(red: 0.01, green: 0.66, blue: 0.49)
                let aqua = Color(red: 0.15, green: 0.82, blue: 0.73)
                let mint = Color(red: 0.49, green: 0.89, blue: 0.68)
                let sun = Color(red: 0.99, green: 0.73, blue: 0.22)
                let gradient = Gradient(colors: [mint, ink, aqua, ink, mint, ink, aqua])
                let accent = Gradient(colors: [sun.opacity(0), sun.opacity(0.9), mint, sun, sun.opacity(0)])
                let stepCount = min(144, max(50, Int(width / 3)))
                let layers = 38
                let amplitude = 0.78 + 0.30 * sqrt(strength)
                let darkness = scheme == .dark
                for i in 0...layers {
                    let f = Double(i) / Double(layers)
                    var stroke = Path()
                    for j in 0...stepCount {
                        let x = Double(j) / Double(stepCount)
                        let a = 0.19 * sin(11.0 * x + 0.58 * tick - 0.2)
                        let b = -0.19 * sin(15.5 * x - 0.52 * tick - 0.8)
                        let edge = 0.13 * sin(8.6 * x + tick - 2.3)
                        let twist = 0.075 * sin(12 * x - 0.67 * tick + f * 3.6)
                        let y = 0.5 + (a * f + b * (1 - f) + edge + twist) * amplitude
                        let p = CGPoint(x: x * width, y: y * height)
                        if j == 0 { stroke.move(to: p) } else { stroke.addLine(to: p) }
                    }
                    let warm = (16...19).contains(i)
                    let shading = GraphicsContext.Shading.linearGradient(
                        warm ? accent : gradient, startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)
                    )
                    context.opacity = (warm ? 0.43 : 0.24) * (darkness ? 1.25 : 1)
                    context.stroke(stroke, with: shading, lineWidth: warm ? 1.1 : 0.74)
                }
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
#endif
