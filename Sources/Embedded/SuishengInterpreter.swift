import AVFoundation
import SwiftUI
import UIKit

/// Public entry points for a host that has paused its own audio session.
/// Never starts capture or contacts a provider upon presentation.
@MainActor
@objc(SSTInterpreter)
public final class SuishengInterpreter: NSObject {
    private static weak var current: InterpreterPanel?

    @objc(presentFrom:hostRecording:onClose:)
    @discardableResult
    public static func present(from presenter: UIViewController, hostRecording: Bool,
                               onClose: @escaping () -> Void) -> Bool {
        guard !hostRecording, current == nil, presenter.viewIfLoaded?.window != nil,
              presenter.presentedViewController == nil, !presenter.isBeingDismissed,
              let purpose = Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String,
              !purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let panel = InterpreterPanel()
        panel.onClose = onClose
        panel.modalPresentationStyle = .fullScreen
        panel.isModalInPresentation = true
        current = panel
        presenter.present(panel, animated: true)
        return true
    }

    /// Use on logout or host shutdown. The on-screen close button asks
    /// before interrupting a live session.
    @objc public static func close() {
        current?.closePanel()
    }

    @objc(glossaryFrom:to:)
    public static func glossary(from source: String, to target: String) -> [String: String] {
        let from = code(source), to = code(target)
        guard from != to else { return [:] }
        let store = UserDefaults.standard
        let prefix = "app.tongchuan.embedded.terms."
        let enabled = store.object(forKey: prefix + "enabled") as? Bool ?? true
        guard enabled else { return [:] }
        let custom = store.string(forKey: prefix + "text") ?? ""
        return (try? TradeTerminology.combined(source: from, target: to, enabled: true,
            customSource: store.string(forKey: prefix + "source") ?? "zh",
            customTarget: store.string(forKey: prefix + "target") ?? "en", custom: custom))
            ?? TradeTerminology.preset(source: from, target: to)
    }

    private static func code(_ tag: String) -> String {
        String(tag.lowercased().prefix { $0 != "-" && $0 != "_" })
    }

    fileprivate static func released(_ panel: InterpreterPanel) {
        if current === panel { current = nil }
    }
}

@MainActor
private final class InterpreterPanel: UIViewController {
    var onClose: (() -> Void)?
    private let model = InterpreterModel()
    private let previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
    private let category = AVAudioSession.sharedInstance().category
    private let mode = AVAudioSession.sharedInstance().mode
    private let options = AVAudioSession.sharedInstance().categoryOptions
    private let bufferDuration = AVAudioSession.sharedInstance().preferredIOBufferDuration
    private var closed = false
    private var closing = false

    override func viewDidLoad() {
        super.viewDidLoad()
        let page = ContentView(model: model, closePanel: { [weak self] in self?.closePanel() })
        let child = UIHostingController(rootView: page)
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
    }

    func closePanel() {
        guard !closing, !closed else { return }
        closing = true
        releaseAudio()
        // Dismiss the whole subtree, including any open settings sheet.
        if let presenter = presentingViewController {
            presenter.dismiss(animated: true) { [self] in finishClose() }
        } else {
            finishClose()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if !closing && (isBeingDismissed || presentingViewController == nil) {
            releaseAudio()
            finishClose()
        }
    }

    private func releaseAudio() {
        model.releaseForHost()
        UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
        let session = AVAudioSession.sharedInstance()
        if session.category != category || session.mode != mode || session.categoryOptions != options {
            // The host decides when to reactivate capture in onClose.
            try? session.setCategory(category, mode: mode, options: options)
        }
        if bufferDuration > 0, session.preferredIOBufferDuration != bufferDuration {
            try? session.setPreferredIOBufferDuration(bufferDuration)
        }
    }

    private func finishClose() {
        guard !closed else { return }
        closed = true
        SuishengInterpreter.released(self)
        let callback = onClose
        onClose = nil
        callback?()
    }
}
