import XCTest
@testable import Tongchuan

final class FixedPlaybackTests: XCTestCase {
    func testTailFlushedOnceAndLateTapIgnored() {
        final class Sink: @unchecked Sendable { var packets = [Data]() }
        let sink = Sink()
        let stream = CapturePackets { sink.packets.append($0) }
        let full = Data(repeating: 12, count: PCMFramer.frameBytes)
        let tail = Data(repeating: 15, count: 1000)
        stream.append(full + tail)
        stream.finish()
        stream.append(full)
        stream.finish()
        XCTAssertEqual(sink.packets, [full, tail])
    }

    @MainActor
    func testCaptureRecoveryOrder() throws {
        let suite = "CapturePreference-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func order() -> [Bool] {
            InterpreterModel.captureOrder(preferEchoCancellation: InterpreterModel.prefersEchoCancellation(in: defaults))
        }
        XCTAssertEqual(order(), [true, false])
        defaults.set(false, forKey: "capture.preferAEC")
        XCTAssertEqual(order(), [false, true])
        defaults.set(true, forKey: "capture.preferAEC")
        XCTAssertEqual(order(), [true, false])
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
