import XCTest
@testable import TongchuanCore

final class SpeechBoundaryTests: XCTestCase {
    func testPauseAndResumeDoesNotSplitAWord() {
        var policy = SpeechBoundary()
        let frame = PCMFramer.frameBytes
        // A half-second hesitation mid-sentence, including after the old 8s cutoff.
        for i in 1...118 {
            let level: Float = (13...18).contains(i) || (105...110).contains(i) ? 0 : 0.05
            XCTAssertFalse(policy.shouldClose(level: level, bytes: frame, total: i * frame, confirmedEndMS: nil))
        }
        for i in 119...126 {
            XCTAssertEqual(policy.shouldClose(level: 0, bytes: frame, total: i * frame, confirmedEndMS: nil), i == 126)
        }
    }

    func testConfirmedEndCanCloseEarlyButStaleBoundaryCannot() {
        for end in [160, 1600] {
            var policy = SpeechBoundary()
            for i in 1...5 {
                XCTAssertEqual(policy.shouldClose(level: 0, bytes: 2560, total: 51200 + i * 2560,
                                                  confirmedEndMS: end), end == 1600 && i == 5)
            }
        }
    }

    func testSoftEndingAndSteadyLowNoise() {
        var policy = SpeechBoundary()
        XCTAssertFalse(SpeechBoundary.startsSpeech(0.008))
        for i in 1...12 {
            XCTAssertEqual(policy.shouldClose(level: 0.008, bytes: 2560, total: 32000 + i * 2560,
                                              confirmedEndMS: nil), i == 12)
        }
    }

    func testOnlyClearScriptHintsCanRequestEarlyReversal() {
        XCTAssertNil(VolcenginePairLanguage.clearPrefix("FOB", partner: "pt"))
        XCTAssertNil(VolcenginePairLanguage.clearPrefix("SKU AB123", partner: "es"))
        XCTAssertNil(VolcenginePairLanguage.clearPrefix("FOB 报价", partner: "pt"))
        XCTAssertNil(VolcenginePairLanguage.clearPrefix("東京港", partner: "ja"))
        XCTAssertEqual(VolcenginePairLanguage.clearPrefix("这个价格", partner: "ar"), "zh")
        XCTAssertEqual(VolcenginePairLanguage.clearPrefix("كم السعر", partner: "ar"), "ar")
        XCTAssertEqual(VolcenginePairLanguage.clearPrefix("Como vai você", partner: "pt"), "pt")
    }

    func testSourceTimingFields() throws {
        let wire = ProtoWire.int(2, 652) + ProtoWire.int(5, 160) + ProtoWire.int(6, 960)
        let reply = try ASTResponse(data: wire)
        XCTAssertEqual(reply.startMilliseconds, 160)
        XCTAssertEqual(reply.endMilliseconds, 960)
    }

    func testFinalRevisionReplacesProvisionalWord() {
        XCTAssertEqual(SubtitleCompletion.merge("电动三轮扯", final: "电动三轮车。"), "电动三轮车。")
        XCTAssertEqual(SubtitleCompletion.merge("Order 300", final: "Order 350"), "Order 350")
    }

    func testFinalTextCanBeCompleteRepeatedOrTrailing() {
        var lane = CaptionLane()
        lane.begin()
        lane.append("葡萄牙")
        lane.end(finalText: "葡萄牙语")
        lane.begin()
        lane.append("电动三轮")
        lane.end(finalText: "三轮车")
        lane.begin()
        lane.append("كم السعر")
        lane.end(finalText: "؟")
        lane.begin()
        lane.end(finalText: "Thank you")
        lane.end(finalText: "Thank you")
        XCTAssertEqual(lane.captions.map { $0.text }, ["葡萄牙语", "电动三轮车", "كم السعر؟", "Thank you"])
        XCTAssertTrue(lane.captions.allSatisfy { $0.final })
    }
}
