#if os(iOS)
import AVFoundation
import Foundation

/// Read-only observer for the current iPhone output route.
///
/// It deliberately does not set the AVAudioSession category, mode, options or
/// activation state. World Freetalk may already be in a play-and-record/AEC
/// configuration; changing it here would be a separate behavioural change and
/// could weaken echo cancellation or cause record/play level changes.
public final class AVAudioSessionRouteMonitor {
    public typealias ChangeHandler = (AudioOutputRoute) -> Void

    private let handler: ChangeHandler
    private let notificationQueue: OperationQueue
    private var observer: NSObjectProtocol?

    public init(
        notificationQueue: OperationQueue = .main,
        handler: @escaping ChangeHandler
    ) {
        self.notificationQueue = notificationQueue
        self.handler = handler
    }

    deinit {
        stop()
    }

    public func start() {
        stop()
        let session = AVAudioSession.sharedInstance()
        handler(Self.classify(route: session.currentRoute))
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: notificationQueue
        ) { [weak self] _ in
            guard let self else { return }
            self.handler(Self.classify(route: AVAudioSession.sharedInstance().currentRoute))
        }
    }

    public func stop() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }

    public static func currentRoute() -> AudioOutputRoute {
        classify(route: AVAudioSession.sharedInstance().currentRoute)
    }

    public static func classify(route: AVAudioSessionRouteDescription) -> AudioOutputRoute {
        let kinds = route.outputs.map { output -> AudioOutputPortKind in
            switch output.portType {
            case .builtInSpeaker:
                return .builtInSpeaker
            case .builtInReceiver:
                return .builtInReceiver
            case .headphones:
                return .headphones
            case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
                return .bluetooth
            case .airPlay:
                return .airPlay
            case .usbAudio:
                return .usb
            case .carAudio:
                return .carAudio
            case .lineOut:
                return .lineOut
            default:
                return .other
            }
        }
        return AudioOutputRoutePolicy.classify(portKinds: kinds)
    }
}
#endif
