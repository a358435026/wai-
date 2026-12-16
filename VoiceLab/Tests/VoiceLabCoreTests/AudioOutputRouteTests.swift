import XCTest
@testable import VoiceLabCore

final class AudioOutputRouteTests: XCTestCase {
    func testSpeakerOnlyRouteAllowsBoost() {
        XCTAssertEqual(
            AudioOutputRoutePolicy.classify(portKinds: [.builtInSpeaker]),
            .builtInSpeaker
        )
        XCTAssertTrue(AudioOutputRoute.builtInSpeaker.allowsExternalBoost)
    }

    func testHeadphonesAndBluetoothDisableBoost() {
        XCTAssertEqual(
            AudioOutputRoutePolicy.classify(portKinds: [.builtInSpeaker, .headphones]),
            .headphones
        )
        XCTAssertEqual(
            AudioOutputRoutePolicy.classify(portKinds: [.builtInSpeaker, .bluetooth]),
            .bluetooth
        )
        XCTAssertFalse(AudioOutputRoute.headphones.allowsExternalBoost)
        XCTAssertFalse(AudioOutputRoute.bluetooth.allowsExternalBoost)
    }

    func testReceiverAndUnknownPortsAreConservative() {
        XCTAssertEqual(
            AudioOutputRoutePolicy.classify(portKinds: [.builtInReceiver]),
            .unknown
        )
        XCTAssertEqual(
            AudioOutputRoutePolicy.classify(portKinds: [.airPlay]),
            .unknown
        )
        XCTAssertEqual(
            AudioOutputRoutePolicy.classify(portKinds: []),
            .unknown
        )
        XCTAssertFalse(AudioOutputRoute.unknown.allowsExternalBoost)
    }
}
