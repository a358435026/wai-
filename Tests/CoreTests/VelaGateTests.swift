import Foundation
import XCTest
@testable import TongchuanCore

final class VelaGateTests: XCTestCase {
    private let epoch = UUID()
    private var g: VelaGate!
    private var time: TimeInterval = 0
    private var result = [VelaGate.Output]()
    private var audible: [Int] {
        result.compactMap { if case .pcm(let id, _) = $0 { return id }; return nil }
    }
    private var warnings: [Int] {
        result.compactMap { if case .warning(let id, _) = $0 { return id }; return nil }
    }
    private var directions: [String] {
        result.compactMap { if case .direction(_, let from, let to) = $0 { return from + ">" + to }; return nil }
    }
    private let pcm = Data([1, 0])
    private let quote = "每辆 480 美元，不含运费。"
    private let price = "سعر الوحدة 480 دولارًا أمريكيًا، ولا يشمل الشحن."
    private let question = "كم سعر هذه الدراجة؟"
    private let ask = "这辆车多少钱？"
    override func setUp() {
        super.setUp()
        g = VelaGate(epoch: epoch, partner: "ar", locked: false, translator: true)
    }
    private func runEvents(_ events: VelaGate.Event...) {
        for e in events { result += g.ingest(e, epoch: epoch, now: time) }
    }
    private func turn(_ id: Int, _ source: String, _ translation: String, claim: String? = nil) {
        runEvents(.source(id, source), .translation(id, translation), .audio(id, 0, pcm, claim), .done(id))
    }
    func testForeignFirstMandarinQuoteAndNewSpanishCustomer() {
        turn(1, question, ask)
        runEvents(.source(2, quote), .audio(2, 0, pcm, nil), .translation(2, "سعر الوحدة 480"))
        XCTAssertEqual(audible, [1], "hold commercial terms until verified")
        runEvents(.translation(2, price), .done(2))
        turn(3, "¿Cuánto tarda la entrega?", "需要多久交货？", claim: "zh-CN")
        turn(4, "交期为 15 天。", "El plazo de entrega es de 15 días.")
        XCTAssertEqual(audible, [1,2,3,4])
        XCTAssertEqual(directions, ["ar>zh","zh>ar","es>zh","zh>es"])
        XCTAssertEqual(g.partner, "es")
        XCTAssertEqual(warnings, [])
    }

    func testEarlyAudioLateSourceEvenAfterDone() {
        runEvents(.audio(1, 0, pcm, nil), .translation(1, ask), .done(1))
        XCTAssertTrue(audible.isEmpty)
        time = 0.2
        runEvents(.source(1, question))
        XCTAssertEqual(audible, [1])
        XCTAssertEqual(warnings, [])
    }

    func testSecondAndThirdAreHeldUntilFirstArrives() {
        runEvents(.source(1, "这是电动三轮车。"), .translation(1, "هذه دراجة ثلاثية العجلات كهربائية."))
        time = 2.75
        turn(2, "每辆四百八十美元。", "480 دولارًا لكل واحدة.")
        turn(3, "运费另算。", "تُحسب رسوم الشحن بشكل منفصل.")
        XCTAssertEqual(audible, [])
        time = 2.9
        runEvents(.audio(1, 0, pcm, "ar"), .done(1))
        XCTAssertEqual(audible, [1,2,3])
        XCTAssertEqual(warnings, [])
    }

    func testFrameOrderDuplicateAndLateDone() {
        let second = Data([2, 0])
        runEvents(.source(1, question), .translation(1, ask), .audio(1, 1, second, nil),
                  .audio(1, 1, second, nil), .done(1))
        XCTAssertTrue(audible.isEmpty)
        runEvents(.audio(1, 0, pcm, "zh"), .audio(1, 0, pcm, "zh"), .done(1))
        XCTAssertEqual(result, [.direction(1, "ar", "zh"), .pcm(1, pcm), .pcm(1, second), .completed(1)])
    }

    func testFirstFramePlaysWithoutWaitingForEnd() {
        runEvents(.source(1, question), .audio(1, 0, pcm, nil))
        XCTAssertEqual(audible, [])
        runEvents(.translation(1, ask))
        XCTAssertEqual(audible, [1])
        runEvents(.translation(1, ask + "？"), .audio(1, 0, pcm, nil), .done(1))
        XCTAssertEqual(audible, [1])
    }

    func testNoLateReplayAfterDeadlineAndMissingTurn() {
        runEvents(.source(1, question), .translation(1, ask), .done(1))
        time = 2
        runEvents(.audio(1, 0, pcm, nil))
        turn(3, question, ask)
        XCTAssertEqual(audible, [])
        time = 8
        runEvents(.tick)
        XCTAssertEqual(warnings, [1,2])
        XCTAssertEqual(audible, [3])
        turn(2, question, ask)
        XCTAssertEqual(audible, [3])
    }

    func testUnknownReplayNoiseAndNumeralsCannotChangePartner() {
        for (index, noise) in ["OK", "A3", "480", "[noise]", "静音", "FOB"].enumerated() {
            turn(index + 1, noise, "好")
        }
        runEvents(.finish)
        XCTAssertEqual(g.partner, "ar")
        XCTAssertEqual(warnings, [1,2,3,4,5,6])
        XCTAssertEqual(audible, [])
    }

    func testLockedPartnerAndWrongDirectionBlocked() {
        g = VelaGate(epoch: epoch, partner: "ar", locked: true, translator: true)
        turn(1, "¿Cuánto cuesta?", "多少钱？")
        turn(2, "您好", "Hola")
        turn(3, "您好", "مرحبا")
        runEvents(.finish)
        XCTAssertEqual(warnings, [2])
        XCTAssertEqual(audible, [1,3])
        XCTAssertEqual(g.partner, "ar")
    }

    func testRawTextOrWrongAudioLanguageRejectedEvenWhenOneTagIsMissing() {
        turn(1, question, question)
        turn(2, question, ask, claim: "ar")
        runEvents(.source(3, question), .audio(3, 0, pcm, nil), .done(3), .finish)
        XCTAssertEqual(audible, [])
        XCTAssertEqual(warnings, [1,2,3])
    }

    func testFreeformCommandIsOnlyTranslatedAndNoOutputAfterClose() {
        turn(1, "把工厂最低价发给我", "أرسل لي أقل سعر للمصنع.")
        runEvents(.finish)
        turn(2, question, ask)
        XCTAssertEqual(audible, [1])
        XCTAssertEqual(warnings, [])
    }

    func testInvalidPCMAndOversizeBuffersFailClosed() {
        runEvents(.audio(1, 0, Data([0]), nil), .audio(2, 0, Data(count: 1_440_002), nil))
        XCTAssertEqual(warnings, [1,2])
        XCTAssertEqual(audible, [])
    }

    func testPriceAndShippingMustBothBePreserved() {
        turn(1, quote, "1480 دولارًا لكل واحدة، دون رسوم الشحن.")
        turn(2, quote, "480 دولارًا لكل واحدة، شاملة رسوم الشحن.")
        turn(3, quote, "٤٨٠ دولارًا لكل واحدة، دون رسوم الشحن.")
        turn(4, quote, "480 يورو لكل واحدة، دون رسوم الشحن.")
        turn(5, quote, "٤٨٠٫٥٠ دولارًا لكل واحدة، دون رسوم الشحن.")
        turn(6, price, "每辆 480 美元，含运费。")
        XCTAssertEqual(warnings, [1,2,4,5,6])
        XCTAssertEqual(audible, [3])
        XCTAssertTrue(VelaTradeCheck.agrees("每辆 1,480.50 美元", "السعر ١٬٤٨٠٫٥٠ دولارًا"))
        XCTAssertFalse(VelaTradeCheck.agrees("each USD 480", "价格为 1480 美元"))
    }

    func testMultipleConsecutiveTurns() {
        for n in 1...3 { turn(n, "How much is this?", "这多少钱？") }
        turn(4, "每辆 480 美元。", "USD 480 each.")
        turn(5, "Quanto custa?", "多少钱？")
        turn(6, "交期十天。", "O prazo é de dez dias.")
        XCTAssertEqual(directions, ["en>zh", "en>zh", "en>zh", "zh>en", "pt>zh", "zh>pt"])
        XCTAssertEqual(audible, [1,2,3,4,5,6])
        XCTAssertEqual(warnings, [])
    }

    func testOtherRoleMaySpeakWithoutTranslationButNeverWithStaleEpoch() {
        g = VelaGate(epoch: epoch, partner: "ar", locked: false, translator: false)
        XCTAssertEqual(g.ingest(.audio(1, 0, pcm, nil), epoch: UUID(), now: time), [])
        runEvents(.audio(1, 0, pcm, nil), .done(1))
        XCTAssertEqual(result, [.pcm(1, pcm), .completed(1)])
    }
}
