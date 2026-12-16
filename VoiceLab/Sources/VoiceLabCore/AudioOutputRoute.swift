import Foundation

/// Output routes that matter to the external-playback decision.
///
/// The product requirement is deliberately conservative: only a route whose
/// outputs are exclusively the built-in speaker is eligible for external
/// speech enhancement. Everything else — including an unrecognised or empty
/// route — must use the untouched input.
public enum AudioOutputRoute: String, Sendable, Codable, CaseIterable {
    case builtInSpeaker
    case headphones
    case bluetooth
    case unknown

    public var allowsExternalBoost: Bool {
        self == .builtInSpeaker
    }
}

/// Platform-independent description of an AVAudioSession output port.
public enum AudioOutputPortKind: String, Sendable, Codable {
    case builtInSpeaker
    case builtInReceiver
    case headphones
    case bluetooth
    case airPlay
    case usb
    case carAudio
    case lineOut
    case other
}

public enum AudioOutputRoutePolicy {
    /// Classifies a route from all current output ports.
    ///
    /// A route with the built-in speaker plus any other output is not treated
    /// as a speaker-only route. Headphones and Bluetooth win over the speaker
    /// decision, and everything else is `.unknown`.
    public static func classify(portKinds kinds: [AudioOutputPortKind]) -> AudioOutputRoute {
        guard !kinds.isEmpty else { return .unknown }
        if kinds.allSatisfy({ $0 == .builtInSpeaker }) { return .builtInSpeaker }
        if kinds.contains(.headphones) { return .headphones }
        if kinds.contains(.bluetooth) { return .bluetooth }
        return .unknown
    }
}
