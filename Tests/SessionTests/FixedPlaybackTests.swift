import XCTest
@testable import Tongchuan

final class FixedPlaybackTests: XCTestCase {
    @MainActor
    func testCaptureRecoveryOrder() {
        XCTAssertEqual(InterpreterModel.captureOrder(speaker: true, modern: false), [false, true])
        XCTAssertEqual(InterpreterModel.captureOrder(speaker: true, modern: true), [true, false])
        XCTAssertEqual(InterpreterModel.captureOrder(speaker: false, modern: false), [false, true])
    }

    @MainActor
    func testThreeFixedOutputsRenderInOrderBeforeSessionEnds() throws {
        let output = AudioIO()
        try output.startRenderTest()
        defer { output.shutdown() }
        let model = InterpreterModel()
        model.attachFixedPlaybackForTest(output)
        // Each marker has a distinct amplitude. Render it before the next
        // sentence is supplied and verify the graph returns to silence.
        for level: Int16 in [4096, 8192, 12288] {
            let pcm = Array(repeating: level.littleEndian, count: 1024).withUnsafeBytes { Data($0) }
            model.replayProviderEventForTest(ASTResponse(event: 350))
            model.replayProviderEventForTest(ASTResponse(event: 352, audio: pcm))
            let rendered = try (0..<8).flatMap { _ in try output.renderTestBlock() }
            let signal = rendered.filter { abs($0) > 0.001 }
            XCTAssertEqual(signal.count, 1024)
            XCTAssertEqual(signal.max() ?? 0, Float(level) / 32768, accuracy: 0.001)
            XCTAssertEqual(model.phase, .live)
        }
    }
}
