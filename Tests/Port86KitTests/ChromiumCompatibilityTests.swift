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
            ["--no-sandbox", "--in-process-gpu", "--disable-gpu", "--disable-gpu-compositing"]
        )
    }

    func testMergeLaunchArgumentsDeduplicatesExistingFlags() {
        let merged = ChromiumCompatibility.mergeLaunchArguments(
            mode: .softwareFallback,
            existingArgs: ["--disable-gpu", "--lang=zh-CN"]
        )
        XCTAssertEqual(
            merged,
            ["--disable-gpu", "--lang=zh-CN", "--no-sandbox", "--in-process-gpu", "--disable-gpu-compositing"]
        )
        XCTAssertTrue(merged.contains("--in-process-gpu"))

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
        XCTAssertEqual(plainRes.recommendedBackend, .d3dmetal)

        let electronDir = tmp.appendingPathComponent("electron-vn")
        let resourcesDir = electronDir.appendingPathComponent("resources")
        try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
        try Data("asar".utf8).write(to: resourcesDir.appendingPathComponent("app.asar"))
        let electronRes = ChromiumCompatibility.detectElectronOrChromium(
            forExecutable: electronDir.appendingPathComponent("sonoyome_more.exe")
        )
        XCTAssertTrue(electronRes.detected)
        XCTAssertEqual(electronRes.markers, ["resources/app.asar"])
        XCTAssertEqual(electronRes.recommendedMode, .softwareFallback)
        XCTAssertEqual(electronRes.recommendedBackend, .wine)

        let chromiumDir = tmp.appendingPathComponent("chromium-app")
        try FileManager.default.createDirectory(at: chromiumDir, withIntermediateDirectories: true)
        try Data("mz".utf8).write(to: chromiumDir.appendingPathComponent("chrome_elf.dll"))
        let chromiumRes = ChromiumCompatibility.detectElectronOrChromium(atDirectory: chromiumDir)
        XCTAssertTrue(chromiumRes.detected)
        XCTAssertEqual(chromiumRes.markers, ["chrome_elf.dll"])
        XCTAssertEqual(chromiumRes.recommendedMode, .softwareFallback)
        XCTAssertEqual(chromiumRes.recommendedBackend, .wine)

        XCTAssertFalse(
            ChromiumCompatibility.isElectronOrChromiumApp(
                exePath: plainDir.appendingPathComponent("game.exe").path,
                mode: .off
            )
        )
        XCTAssertTrue(
            ChromiumCompatibility.isElectronOrChromiumApp(
                exePath: plainDir.appendingPathComponent("game.exe").path,
                mode: .softwareFallback
            )
        )
        XCTAssertTrue(
            ChromiumCompatibility.isElectronOrChromiumApp(
                exePath: plainDir.appendingPathComponent("game.exe").path,
                mode: .disableDirectComposition
            )
        )
        XCTAssertTrue(
            ChromiumCompatibility.isElectronOrChromiumApp(
                exePath: electronDir.appendingPathComponent("sonoyome_more.exe").path,
                mode: .off
            )
        )
        XCTAssertTrue(
            ChromiumCompatibility.isElectronOrChromiumApp(
                exePath: chromiumDir.appendingPathComponent("app.exe").path,
                mode: .off
            )
        )
    }

    func testIsElectronOrChromiumAppResolvesWindowsDrivePathWithPrefix() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
            .appendingPathComponent("port86-electron-winpath-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        let electronResources = prefix.appendingPathComponent("drive_c/Port86Apps/ElectronApp/resources", isDirectory: true)
        let nativeApp = prefix.appendingPathComponent("drive_c/Port86Apps/NativeApp", isDirectory: true)
        let externalChromium = tmp.appendingPathComponent("ExternalChromium", isDirectory: true)
        try fm.createDirectory(at: electronResources, withIntermediateDirectories: true)
        try fm.createDirectory(at: nativeApp, withIntermediateDirectories: true)
        try fm.createDirectory(at: externalChromium, withIntermediateDirectories: true)

        try Data("asar".utf8).write(to: electronResources.appendingPathComponent("app.asar"))
        try Data("mz".utf8).write(to: externalChromium.appendingPathComponent("chrome_elf.dll"))
        try fm.createSymbolicLink(
            atPath: prefix.appendingPathComponent("drive_c/Port86Apps/LinkedChromium").path,
            withDestinationPath: externalChromium.path
        )

        XCTAssertTrue(
            ChromiumCompatibility.isElectronOrChromiumApp(
                exePath: "C:\\Port86Apps\\ElectronApp\\app.exe",
                mode: .off,
                prefixPath: prefix.path
            )
        )
        XCTAssertTrue(
            ChromiumCompatibility.isElectronOrChromiumApp(
                exePath: "C:\\Port86Apps\\LinkedChromium\\launcher.exe",
                mode: .off,
                prefixPath: prefix.path
            )
        )
        XCTAssertFalse(
            ChromiumCompatibility.isElectronOrChromiumApp(
                exePath: "C:\\Port86Apps\\NativeApp\\game.exe",
                mode: .off,
                prefixPath: prefix.path
            )
        )
    }
}
