import XCTest
@testable import Port86Kit

final class ChromiumCompatibilityTests: XCTestCase {
    func testModeLaunchArgumentsMatchSpec() {
        XCTAssertEqual(ChromiumCompatMode.off.launchArguments, [])
        XCTAssertEqual(
            ChromiumCompatMode.disableDirectComposition.launchArguments,
            ["--disable-direct-composition", "--disable-gpu-vsync"]
        )
        XCTAssertEqual(
            ChromiumCompatMode.softwareFallback.launchArguments,
            ["--in-process-gpu", "--disable-gpu", "--disable-gpu-compositing"]
        )
    }

    func testMergeLaunchArgumentsDeduplicatesExistingFlags() {
        let merged = ChromiumCompatibility.mergeLaunchArguments(
            mode: .softwareFallback,
            existingArgs: ["--in-process-gpu", "--lang=zh-CN"]
        )
        XCTAssertEqual(
            merged,
            ["--in-process-gpu", "--lang=zh-CN", "--disable-gpu", "--disable-gpu-compositing"]
        )

        let unchanged = ChromiumCompatibility.mergeLaunchArguments(
            mode: .off,
            existingArgs: ["--windowed"]
        )
        XCTAssertEqual(unchanged, ["--windowed"])
    }

    func testDetectsElectronAppAsarAndChromeElf() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-electron-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let plainDir = tmp.appendingPathComponent("plain")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)
        let plainRes = ChromiumCompatibility.detectElectronOrChromium(atDirectory: plainDir)
        XCTAssertFalse(plainRes.detected)
        XCTAssertEqual(plainRes.recommendedMode, .off)

        let electronDir = tmp.appendingPathComponent("electron-vn")
        let resourcesDir = electronDir.appendingPathComponent("resources")
        try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
        try Data("asar".utf8).write(to: resourcesDir.appendingPathComponent("app.asar"))
        let electronRes = ChromiumCompatibility.detectElectronOrChromium(
            forExecutable: electronDir.appendingPathComponent("sonoyome_more.exe")
        )
        XCTAssertTrue(electronRes.detected)
        XCTAssertEqual(electronRes.markers, ["resources/app.asar"])
        XCTAssertEqual(electronRes.recommendedMode, .disableDirectComposition)

        let chromiumDir = tmp.appendingPathComponent("chromium-app")
        try FileManager.default.createDirectory(at: chromiumDir, withIntermediateDirectories: true)
        try Data("mz".utf8).write(to: chromiumDir.appendingPathComponent("chrome_elf.dll"))
        let chromiumRes = ChromiumCompatibility.detectElectronOrChromium(atDirectory: chromiumDir)
        XCTAssertTrue(chromiumRes.detected)
        XCTAssertEqual(chromiumRes.markers, ["chrome_elf.dll"])
        XCTAssertEqual(chromiumRes.recommendedMode, .disableDirectComposition)
    }
}
