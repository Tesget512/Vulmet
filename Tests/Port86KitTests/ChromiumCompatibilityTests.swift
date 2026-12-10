import XCTest
@testable import Port86Kit

final class ChromiumCompatibilityTests: XCTestCase {
    func testModeLaunchArgumentsMatchSpec() {
        XCTAssertEqual(ChromiumCompatMode.off.launchArguments, [])
        XCTAssertEqual(
            ChromiumCompatMode.disableDirectComposition.launchArguments,
            ["--no-sandbox", "--disable-direct-composition", "--disable-gpu-vsync"]
        )
        XCTAssertEqual(
            ChromiumCompatMode.softwareFallback.launchArguments,
            ["--no-sandbox", "--disable-gpu", "--disable-gpu-compositing"]
        )
        for mode in ChromiumCompatMode.allCases {
            XCTAssertFalse(
                mode.launchArguments.contains("--in-process-gpu"),
                "Mode \(mode.rawValue) must never inject --in-process-gpu"
            )
        }
    }

    func testMergeLaunchArgumentsDeduplicatesExistingFlags() {
        let merged = ChromiumCompatibility.mergeLaunchArguments(
            mode: .softwareFallback,
            existingArgs: ["--disable-gpu", "--lang=zh-CN"]
        )
        XCTAssertEqual(
            merged,
            ["--disable-gpu", "--lang=zh-CN", "--no-sandbox", "--disable-gpu-compositing"]
        )
        XCTAssertFalse(merged.contains("--in-process-gpu"))

        let unchanged = ChromiumCompatibility.mergeLaunchArguments(
            mode: .off,
            existingArgs: ["--windowed"]
        )
        XCTAssertEqual(unchanged, ["--windowed"])
    }

    func testDefaultHardwareAcceleratedAndSoftwareFallbackMatrixNeverInjectsInProcessGPU() {
        let hwBackends: [GraphicsBackendKind] = [.accelvk, .dxvk, .d3dmetal, .dxmt]
        for backend in hwBackends {
            let defaultArgs = ChromiumCompatibility.mergeLaunchArguments(
                mode: .off,
                existingArgs: ["--lang=zh-CN"],
                isElectronOrChromium: true,
                backend: backend
            )
            XCTAssertEqual(defaultArgs, ["--lang=zh-CN", "--no-sandbox", "--disable-gpu-sandbox"])
            XCTAssertFalse(defaultArgs.contains("--disable-gpu"))
            XCTAssertFalse(defaultArgs.contains("--disable-gpu-compositing"))
            XCTAssertFalse(defaultArgs.contains("--in-process-gpu"))
        }

        let wineDefaultArgs = ChromiumCompatibility.mergeLaunchArguments(
            mode: .off,
            existingArgs: [],
            isElectronOrChromium: true,
            backend: .wine
        )
        XCTAssertEqual(wineDefaultArgs, ["--no-sandbox"])
        XCTAssertFalse(wineDefaultArgs.contains("--disable-gpu"))
        XCTAssertFalse(wineDefaultArgs.contains("--in-process-gpu"))

        let nonElectronArgs = ChromiumCompatibility.mergeLaunchArguments(
            mode: .off,
            existingArgs: ["--windowed"],
            isElectronOrChromium: false,
            backend: .accelvk
        )
        XCTAssertEqual(nonElectronArgs, ["--windowed"])

        for mode in ChromiumCompatMode.allCases {
            for backend in GraphicsBackendKind.allCases {
                let resolved = ChromiumCompatibility.mergeLaunchArguments(
                    mode: mode,
                    existingArgs: [],
                    isElectronOrChromium: true,
                    backend: backend
                )
                XCTAssertFalse(
                    resolved.contains("--in-process-gpu"),
                    "Never inject --in-process-gpu for mode=\(mode.rawValue) backend=\(backend.rawValue)"
                )
                XCTAssertFalse(
                    resolved.contains("--in-process-gpu") && resolved.contains("--disable-gpu"),
                    "Never combine --in-process-gpu and --disable-gpu"
                )
            }
        }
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
        XCTAssertEqual(electronRes.recommendedMode, .off)
        XCTAssertEqual(electronRes.recommendedBackend, .d3dmetal)
        XCTAssertEqual(
            electronRes.recommendedBackend(hasAMDRDNA: true, accelVKInstalled: true, d3dMetalAvailable: true),
            .accelvk
        )

        let chromiumDir = tmp.appendingPathComponent("chromium-app")
        try FileManager.default.createDirectory(at: chromiumDir, withIntermediateDirectories: true)
        try Data("mz".utf8).write(to: chromiumDir.appendingPathComponent("chrome_elf.dll"))
        let chromiumRes = ChromiumCompatibility.detectElectronOrChromium(atDirectory: chromiumDir)
        XCTAssertTrue(chromiumRes.detected)
        XCTAssertEqual(chromiumRes.markers, ["chrome_elf.dll"])
        XCTAssertEqual(chromiumRes.recommendedMode, .off)
        XCTAssertEqual(chromiumRes.recommendedBackend, .d3dmetal)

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
