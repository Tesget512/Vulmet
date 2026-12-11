import XCTest
@testable import VulmetKit

final class StreamingLineDecoderTests: XCTestCase {
    func testReassemblesProgressLineSplitAcrossChunks() {
        var decoder = StreamingLineDecoder()

        XCTAssertEqual(decoder.append("PORT86_PROGR"), [])
        XCTAssertEqual(
            decoder.append("ESS:1/6:container: init\nnext"),
            ["PORT86_PROGRESS:1/6:container: init"]
        )
        XCTAssertEqual(decoder.finish(), ["next"])
    }

    func testIgnoresEmptyLinesAndNormalizesCarriageReturns() {
        var decoder = StreamingLineDecoder()

        XCTAssertEqual(
            decoder.append("first\r\n\r\nsecond\n"),
            ["first", "second"]
        )
        XCTAssertEqual(decoder.finish(), [])
    }

    func testCoalescedLogBatchBufferBatchesAndDetectsRuntimesOffMainThread() {
        var buffer = CoalescedLogBatchBuffer(flushThresholdBytes: 1024, maxBufferedBytes: 4096)
        XCTAssertFalse(buffer.hasPendingData)
        XCTAssertNil(buffer.drain())

        buffer.append(
            visibleLines: [
                "0024:err:module:import_dll Library VCRUNTIME140_1.dll not found",
                "0024:err:module:import_dll Library VCRUNTIME140_1.dll not found",
                "LepCreateProcess failed with 0xC0000142",
            ],
            hudLines: ["ACCELVK_WSI_STATS fps=60.0 frame_ms=16.6"]
        )
        XCTAssertTrue(buffer.hasPendingData)
        XCTAssertFalse(buffer.shouldFlushImmediately)

        let batch = buffer.drain()
        XCTAssertNotNil(batch)
        XCTAssertEqual(batch?.hudLines.count, 1)
        XCTAssertEqual(batch?.detectedRuntimes.map(\.verb), ["vcrun2022"])
        XCTAssertEqual(batch?.detectedLocaleEmulatorHint, true)
        XCTAssertFalse(buffer.hasPendingData)

        let longLine = String(repeating: "x", count: 1200)
        buffer.append(visibleLines: [longLine])
        XCTAssertTrue(buffer.shouldFlushImmediately)
        XCTAssertEqual(buffer.drain()?.text, longLine + "\n")
    }
}
