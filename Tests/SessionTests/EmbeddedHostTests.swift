import AVFoundation
import SuishengKit
import UIKit
import XCTest

final class EmbeddedHostTests: XCTestCase {
    @MainActor
    func testLanguageTagsAndSettingsIsolation() {
        let prefs = UserDefaults.standard
        let prefix = "app.tongchuan.embedded.terms."
        let keys = ["enabled", "text", "target", "source"].map { prefix + $0 } + ["terms.enabled"]
        let saved = keys.map { ($0, prefs.object(forKey: $0)) }
        defer { for (key, value) in saved { prefs.set(value, forKey: key) } }
        prefs.set(false, forKey: "terms.enabled")
        prefs.set(true, forKey: prefix + "enabled")
        prefs.set("", forKey: prefix + "text")
        XCTAssertEqual(SuishengInterpreter.glossary(from: "zh-Hans", to: "pt-BR")["电动三轮车"], "triciclo elétrico")
        XCTAssertEqual(SuishengInterpreter.glossary(from: "pt_BR", to: "zh-CN")["triciclo elétrico"], "电动三轮车")
        XCTAssertFalse(SuishengInterpreter.glossary(from: "zh", to: "ar-SA").isEmpty)
        XCTAssertTrue(SuishengInterpreter.glossary(from: "zh", to: "zh-CN").isEmpty)
        prefs.set("zh", forKey: prefix + "source")
        prefs.set("en", forKey: prefix + "target")
        prefs.set("电动三轮车\tcargo trike", forKey: prefix + "text")
        XCTAssertEqual(SuishengInterpreter.glossary(from: "zh", to: "en")["电动三轮车"], "cargo trike")
        XCTAssertFalse(prefs.bool(forKey: "terms.enabled"))
        prefs.set(false, forKey: prefix + "enabled")
        XCTAssertTrue(SuishengInterpreter.glossary(from: "zh", to: "pt").isEmpty)
    }

    @MainActor
    func testOffscreenHostCannotPresent() {
        XCTAssertFalse(SuishengInterpreter.present(from: UIViewController(), hostRecording: false) {
            XCTFail("No handoff occurred")
        })
    }

    @MainActor
    func testExclusivePanelAndHostReturn() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        host.loadViewIfNeeded()
        let animations = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer {
            SuishengInterpreter.close()
            window.isHidden = true
            UIView.setAnimationsEnabled(animations)
        }
        XCTAssertNotNil(host.view.window)
        let session = AVAudioSession.sharedInstance()
        let category = session.category
        let mode = session.mode
        let options = session.categoryOptions
        let wasIdle = UIApplication.shared.isIdleTimerDisabled
        var exits = 0
        XCTAssertFalse(SuishengInterpreter.present(from: host, hostRecording: true) { XCTFail("Busy host") })
        for pass in 1...2 {
            guard SuishengInterpreter.present(from: host, hostRecording: false, onClose: { exits += 1 }) else {
                XCTFail("Cannot present pass \(pass)")
                return
            }
            for _ in 0..<100 {
                if host.presentedViewController?.viewIfLoaded?.window != nil { break }
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            let panel = try XCTUnwrap(host.presentedViewController)
            XCTAssertNotNil(panel.viewIfLoaded?.window)
            XCTAssertFalse(SuishengInterpreter.present(from: panel, hostRecording: false) { XCTFail("Duplicate") })
            // Simulate audio configuration changes without opening the mic or a cloud connection.
            UIApplication.shared.isIdleTimerDisabled = !wasIdle
            try session.setCategory(category == .playback ? .ambient : .playback, mode: .default, options: [])
            XCTAssertNotEqual(session.category, category)
            if pass == 1 {
                SuishengInterpreter.close()
                SuishengInterpreter.close()
            } else {
                host.dismiss(animated: false)
            }
            for _ in 0..<100 {
                if exits == pass && host.presentedViewController == nil { break }
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            XCTAssertEqual(exits, pass)
            XCTAssertNil(host.presentedViewController)
            XCTAssertEqual(UIApplication.shared.isIdleTimerDisabled, wasIdle)
            XCTAssertEqual(session.category, category)
            XCTAssertEqual(session.mode, mode)
            XCTAssertEqual(session.categoryOptions, options)
        }
    }
}
