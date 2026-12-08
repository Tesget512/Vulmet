import Foundation
import XCTest
@testable import Port86Kit

final class LaunchTuningAndPreviewTests: XCTestCase {
    func testWineSyncModeAutoSuppressesMSyncForElectron() {
        let electronEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: "/opt/wine",
            prefixPath: "/tmp/prefix",
            syncMode: .auto,
            msync: true,
            esync: false,
            isElectronOrChromium: true
        ))
        XCTAssertNil(electronEnv["WINEMSYNC"])
        XCTAssertNil(electronEnv["WINEESYNC"])

        let gameEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/wine",
            prefixPath: "/tmp/prefix",
            syncMode: .auto,
            msync: true,
            esync: false,
            isElectronOrChromium: false
        ))
        XCTAssertEqual(gameEnv["WINEMSYNC"], "1")
        XCTAssertNil(gameEnv["WINEESYNC"])
    }

    func testWineSyncModeExplicitModesOverrideCleanly() {
        let msyncEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/wine",
            prefixPath: "/tmp/prefix",
            baseEnv: ["WINEESYNC": "1"],
            syncMode: .msync
        ))
        XCTAssertEqual(msyncEnv["WINEMSYNC"], "1")
        XCTAssertNil(msyncEnv["WINEESYNC"])

        let esyncEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/wine",
            prefixPath: "/tmp/prefix",
            baseEnv: ["WINEMSYNC": "1"],
            syncMode: .esync
        ))
        XCTAssertEqual(esyncEnv["WINEESYNC"], "1")
        XCTAssertNil(esyncEnv["WINEMSYNC"])

        let noneEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/wine",
            prefixPath: "/tmp/prefix",
            baseEnv: ["WINEMSYNC": "1", "WINEESYNC": "1"],
            syncMode: .none,
            msync: true,
            esync: true
        ))
        XCTAssertNil(noneEnv["WINEMSYNC"])
        XCTAssertNil(noneEnv["WINEESYNC"])
    }

    func testFrameRateCapAppliesToDXVKAndAccelVK() {
        let accelEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/wine",
            prefixPath: "/tmp/prefix",
            dxvkFrameRate: 90
        ))
        XCTAssertEqual(accelEnv["DXVK_FRAME_RATE"], "90")

        let dxvkEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .dxvk,
            wineRoot: "/opt/wine",
            prefixPath: "/tmp/prefix",
            dxvkFrameRate: 60
        ))
        XCTAssertEqual(dxvkEnv["DXVK_FRAME_RATE"], "60")

        let uncappedEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/wine",
            prefixPath: "/tmp/prefix",
            dxvkFrameRate: 0
        ))
        XCTAssertNil(uncappedEnv["DXVK_FRAME_RATE"])
    }

    func testVirtualDesktopPresetMatching() {
        XCTAssertEqual(VirtualDesktopPreset.matching(resolution: "1280x720"), .hd720)
        XCTAssertEqual(VirtualDesktopPreset.matching(resolution: "1600×900"), .hd900)
        XCTAssertEqual(VirtualDesktopPreset.matching(resolution: "1920x1080"), .fhd1080)
        XCTAssertEqual(VirtualDesktopPreset.matching(resolution: "2560x1440"), .qhd1440)
        XCTAssertEqual(VirtualDesktopPreset.matching(resolution: "3440x1440"), .custom)
    }

    func testCommandPreviewBuilderIncludesKeyEnvUserEnvAndQuotedArgs() {
        let preview = LaunchCommandPreviewBuilder.build(
            executablePath: "/opt/wine/bin/wine64",
            arguments: ["explorer", "/desktop=Port86,1920x1080", "/Games/My Game/game.exe", "-windowed"],
            environment: [
                "WINEPREFIX": "/Users/test/Prefixes/My Games",
                "WINEMSYNC": "1",
                "DXVK_FRAME_RATE": "120",
                "MY_CUSTOM_FLAG": "hello world",
                "UNRELATED_HOST_NOISE": "skip-me",
            ],
            userEnvKeys: ["MY_CUSTOM_FLAG"],
            workingDirectory: "/Games/My Game",
            preLaunchCommand: "echo ready"
        )

        XCTAssertTrue(preview.copyableShellPreview.contains("cd '/Games/My Game'"))
        XCTAssertTrue(preview.copyableShellPreview.contains("echo ready"))
        XCTAssertTrue(preview.copyableShellPreview.contains("WINEPREFIX='/Users/test/Prefixes/My Games'"))
        XCTAssertTrue(preview.copyableShellPreview.contains("WINEMSYNC=1"))
        XCTAssertTrue(preview.copyableShellPreview.contains("DXVK_FRAME_RATE=120"))
        XCTAssertTrue(preview.copyableShellPreview.contains("MY_CUSTOM_FLAG='hello world'"))
        XCTAssertFalse(preview.copyableShellPreview.contains("UNRELATED_HOST_NOISE"))
        XCTAssertTrue(preview.copyableShellPreview.contains("/opt/wine/bin/wine64 explorer /desktop=Port86,1920x1080 '/Games/My Game/game.exe' -windowed"))
    }
}
