import CoreGraphics
import Foundation
import ImageIO
import VulmetKit
import XCTest

final class AutomationAndCLITests: XCTestCase {
    private func makeTempDir(_ label: String = #function) throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("vulmet-auto-test-\(UUID().uuidString.prefix(8))-\(label)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.resolvingSymlinksInPath()
    }

    func testAutomationProfileConfigRoundTrip() {
        let cfg = AutomationProfileConfig(
            frameProfPath: "/tmp/fp.log",
            perfStats: true,
            wsiStats: true,
            infoLog: true,
            wsiDumpDir: "/tmp/dump",
            wsiDumpTrigger: "/tmp/dump.trigger",
            wsiDumpCount: 16,
            wsiDumpStride: 2,
            radvDebug: "info",
            vkd3dDebug: "warn",
            wineDebug: "-all",
            disableRT: true,
            softwareRT: false,
            extraEnv: ["CUSTOM_KEY": "42"]
        )
        let env = cfg.toEnvironment()
        XCTAssertEqual(env["ACCELVK_FRAME_PROF"], "/tmp/fp.log")
        XCTAssertEqual(env["ACCELVK_PERF_STATS"], "1")
        XCTAssertEqual(env["ACCELVK_WSI_STATS"], "1")
        XCTAssertEqual(env["ACCELVK_INFO_LOG"], "1")
        XCTAssertEqual(env["ACCELVK_WSI_DUMP_DIR"], "/tmp/dump")
        XCTAssertEqual(env["ACCELVK_WSI_DUMP_TRIGGER"], "/tmp/dump.trigger")
        XCTAssertEqual(env["ACCELVK_WSI_DUMP_COUNT"], "16")
        XCTAssertEqual(env["ACCELVK_WSI_DUMP_STRIDE"], "2")
        XCTAssertEqual(env["RADV_DEBUG"], "info")
        XCTAssertEqual(env["VKD3D_DEBUG"], "warn")
        XCTAssertEqual(env["WINEDEBUG"], "-all")
        XCTAssertEqual(env["ACCELVK_DISABLE_RT"], "1")
        XCTAssertNil(env["ACCELVK_SW_RT"])
        XCTAssertEqual(env["CUSTOM_KEY"], "42")

        let roundTripped = AutomationProfileConfig.fromEnvironment(env)
        XCTAssertEqual(roundTripped, cfg)
    }

    func testLibraryIndexResolvePrefersGenericSteamOverSteamGames() {
        let sottr = VulmetLibraryRecord(
            id: "B307CA4A-8E20-49CC-A653-14EDCAE3BEF0",
            title: "Shadow of the Tomb Raider Trial",
            productID: "steam:974630",
            steamAppID: "974630",
            exePath: "/Prefixes/DailyApps/drive_c/Program Files (x86)/Steam/Steam.exe",
            arguments: "-silent -applaunch 974630",
            winePrefix: "/Prefixes/DailyApps"
        )
        let steam = VulmetLibraryRecord(
            id: "D53A9DC2-7DD1-4CB3-B067-C06337789C22",
            title: "Steam",
            productID: "steam:client",
            steamAppID: "",
            exePath: "/Prefixes/DailyApps/drive_c/Program Files (x86)/Steam/Steam.exe",
            winePrefix: "/Prefixes/DailyApps"
        )
        let items = [sottr, steam]

        XCTAssertEqual(VulmetLibraryIndex.resolve(query: "steam", in: items)?.id, steam.id)
        XCTAssertEqual(VulmetLibraryIndex.resolve(query: "974630", in: items)?.id, sottr.id)
        XCTAssertEqual(VulmetLibraryIndex.resolve(query: "steam:974630", in: items)?.id, sottr.id)
        XCTAssertEqual(VulmetLibraryIndex.resolve(query: "tomb raider", in: items)?.id, sottr.id)
        XCTAssertEqual(VulmetLibraryIndex.resolve(query: "B307CA4A-8E20-49CC-A653-14EDCAE3BEF0", in: items)?.id, sottr.id)
    }

    func testTelemetrySnapshotCSVAndCircuitBreaker() {
        let snap = IOAcceleratorTelemetrySnapshot(
            timestamp: "2026-12-14T13:30:00Z",
            elapsedSec: 12.5,
            acceleratorClass: "AMDRadeonX6000_AMDBaffinAccelerator",
            deviceUtilizationPct: 98,
            gpuActivityPct: 99,
            vramUsedBytes: 8_589_934_592,
            vramFreeBytes: 4_294_967_296,
            orphanedReusableVidMemoryBytes: 128,
            gartUsedBytes: 1_073_741_824,
            gartFreeBytes: 5_368_709_120,
            gartSizeBytes: 6_442_450_944,
            coreClockMHz: 2450,
            memoryClockMHz: 1000,
            temperatureC: 68,
            totalPowerW: 175,
            recoveryCount: 0,
            gpuRestartReportCount: 69
        )
        XCTAssertFalse(snap.circuitBreakerTripped(baselineRecoveryCount: 0, baselineRestartCount: 69))
        let row = snap.csvRow()
        XCTAssertTrue(row.contains("12.50"))
        XCTAssertTrue(row.contains("AMDRadeonX6000"))

        let trippedRec = IOAcceleratorTelemetrySnapshot(
            timestamp: "2026-12-14T13:30:01Z",
            elapsedSec: 13.5,
            acceleratorClass: "AMDRadeonX6000",
            deviceUtilizationPct: 0,
            gpuActivityPct: 0,
            vramUsedBytes: 0,
            vramFreeBytes: 0,
            orphanedReusableVidMemoryBytes: 0,
            gartUsedBytes: 0,
            gartFreeBytes: 0,
            gartSizeBytes: 0,
            coreClockMHz: 0,
            memoryClockMHz: 0,
            temperatureC: 0,
            totalPowerW: 0,
            recoveryCount: 1,
            gpuRestartReportCount: 69
        )
        XCTAssertTrue(trippedRec.circuitBreakerTripped(baselineRecoveryCount: 0, baselineRestartCount: 69))
    }

    func testWSIDumpDecode8BitAnd10BitToFullResPNG() throws {
        let dir = try makeTempDir("wsi")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 8-bit BGRA 2x2 with stride = 12 (8 pixel bytes + 4 padding bytes per row)
        var raw8 = Data(count: 12 * 2)
        // pixel(0,0) BGRA = (10, 20, 200, 255) -> RGB (200, 20, 10)
        raw8[0] = 10; raw8[1] = 20; raw8[2] = 200; raw8[3] = 255
        // pixel(1,1) BGRA = (30, 180, 40, 255) -> RGB (40, 180, 30)
        raw8[16] = 30; raw8[17] = 180; raw8[18] = 40; raw8[19] = 255

        let png8 = dir.appendingPathComponent("out8.png")
        try WSIDumpCaptureClient.decodeRawFrameToPNG(
            rawData: raw8,
            width: 2,
            height: 2,
            strideBytes: 12,
            is10Bit: false,
            outputURL: png8
        )
        let src8 = try XCTUnwrap(CGImageSourceCreateWithURL(png8 as CFURL, nil))
        let img8 = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src8, 0, nil))
        XCTAssertEqual(img8.width, 2)
        XCTAssertEqual(img8.height, 2)

        // 10-bit A2R10G10B10 2x1: pixel0 = full red (r=1023, g=0, b=0) -> 0x3FF00000; pixel1 = full blue (r=0, g=0, b=1023) -> 0x000003FF
        var raw10 = Data(count: 8)
        let px0: UInt32 = (0x3 << 30) | (0x3FF << 20)
        let px1: UInt32 = (0x3 << 30) | 0x3FF
        raw10[0] = UInt8(px0 & 0xFF)
        raw10[1] = UInt8((px0 >> 8) & 0xFF)
        raw10[2] = UInt8((px0 >> 16) & 0xFF)
        raw10[3] = UInt8((px0 >> 24) & 0xFF)
        raw10[4] = UInt8(px1 & 0xFF)
        raw10[5] = UInt8((px1 >> 8) & 0xFF)
        raw10[6] = UInt8((px1 >> 16) & 0xFF)
        raw10[7] = UInt8((px1 >> 24) & 0xFF)

        let png10 = dir.appendingPathComponent("out10.png")
        try WSIDumpCaptureClient.decodeRawFrameToPNG(
            rawData: raw10,
            width: 2,
            height: 1,
            strideBytes: 8,
            is10Bit: true,
            outputURL: png10
        )
        let src10 = try XCTUnwrap(CGImageSourceCreateWithURL(png10 as CFURL, nil))
        let img10 = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src10, 0, nil))
        XCTAssertEqual(img10.width, 2)
        XCTAssertEqual(img10.height, 1)

        var decodedPixels = Data(count: 8)
        let cs = CGColorSpaceCreateDeviceRGB()
        try decodedPixels.withUnsafeMutableBytes { buf in
            let ctx = try XCTUnwrap(CGContext(
                data: buf.baseAddress,
                width: 2,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 8,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.draw(img10, in: CGRect(x: 0, y: 0, width: 2, height: 1))
        }
        XCTAssertEqual(decodedPixels[0], 255)
        XCTAssertEqual(decodedPixels[1], 0)
        XCTAssertEqual(decodedPixels[2], 0)
        XCTAssertEqual(decodedPixels[4], 0)
        XCTAssertEqual(decodedPixels[5], 0)
        XCTAssertEqual(decodedPixels[6], 255)
    }

    func testSessionLogTeeWriterAndCachePruneCorrupt() throws {
        let dir = try makeTempDir("tee_cache")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logURL = dir.appendingPathComponent("nested/session.log")
        let tee = try SessionLogTeeWriter(fileURL: logURL)
        tee.append("line1\n")
        tee.append(Data("line2\n".utf8))
        tee.close()
        tee.append("ignored_after_close\n")
        let content = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertEqual(content, "line1\nline2\n")

        let cacheRoot = dir.appendingPathComponent("mesa", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        let zeroFile = cacheRoot.appendingPathComponent("zero.bin")
        let healthyFile = cacheRoot.appendingPathComponent("healthy.bin")
        try Data().write(to: zeroFile)
        try Data("shader_ok".utf8).write(to: healthyFile)

        let dry = VulmetCacheMaintenance.pruneCorrupt(roots: [cacheRoot], dryRun: true)
        XCTAssertTrue(dry.dryRun)
        XCTAssertEqual(
            dry.matchedFiles.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
            [zeroFile.resolvingSymlinksInPath().path]
        )
        XCTAssertEqual(dry.deletedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: zeroFile.path))

        let actual = VulmetCacheMaintenance.pruneCorrupt(roots: [cacheRoot], dryRun: false)
        XCTAssertFalse(actual.dryRun)
        XCTAssertEqual(actual.deletedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: zeroFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: healthyFile.path))
    }

    func testCLICommandParser() throws {
        XCTAssertEqual(try VulmetCLICommand.parse(["version", "--json"]), .version(json: true))
        XCTAssertEqual(try VulmetCLICommand.parse(["status"]), .status(json: false))
        XCTAssertEqual(try VulmetCLICommand.parse(["library", "show", "974630", "--json"]), .libraryShow(query: "974630", json: true))
        XCTAssertEqual(try VulmetCLICommand.parse(["prefix", "kill", "DailyApps", "--force", "--json"]), .prefixKill(prefix: "DailyApps", force: true, json: true))
        XCTAssertEqual(
            try VulmetCLICommand.parse(["telemetry", "--interval", "0.5", "--count", "3", "--circuit-breaker", "--json"]),
            .telemetry(intervalSec: 0.5, count: 3, csvPath: nil, circuitBreaker: true, json: true)
        )
        XCTAssertEqual(
            try VulmetCLICommand.parse(["capture", "--dump-dir", "/tmp/d", "--trigger", "/tmp/t", "--out", "/tmp/o.png", "--10bit"]),
            .capture(dumpDir: "/tmp/d", triggerFile: "/tmp/t", outputPNG: "/tmp/o.png", is10Bit: true, timeoutSec: 6.0, keepRaw: false, json: false)
        )
        XCTAssertEqual(
            try VulmetCLICommand.parse(["cache", "prune-corrupt", "--since", "100", "--until", "200", "--dry-run"]),
            .cachePruneCorrupt(sinceEpoch: 100, untilEpoch: 200, dryRun: true, json: false)
        )

        let execCmd = try VulmetCLICommand.parse([
            "exec", "--prefix", "DailyApps", "--exe", "/tmp/app.exe",
            "--perf-stats", "--wsi-stats", "--disable-rt", "--env", "FOO=bar",
            "--", "-nolauncher"
        ])
        if case let .exec(opts, json) = execCmd {
            XCTAssertFalse(json)
            XCTAssertEqual(opts.prefix, "DailyApps")
            XCTAssertEqual(opts.exe, "/tmp/app.exe")
            XCTAssertTrue(opts.profile.perfStats)
            XCTAssertTrue(opts.profile.wsiStats)
            XCTAssertTrue(opts.profile.disableRT)
            XCTAssertEqual(opts.profile.extraEnv["FOO"], "bar")
            XCTAssertEqual(opts.passThroughArgs, ["-nolauncher"])
        } else {
            XCTFail("Expected .exec")
        }

        XCTAssertThrowsError(try VulmetCLICommand.parse(["unknown-subcmd"]))
        XCTAssertThrowsError(try VulmetCLICommand.parse(["exec", "--prefix", "DailyApps"]))
    }
}
