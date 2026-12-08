import XCTest
@testable import Port86Kit

final class SteamCompatAndHUDTests: XCTestCase {
    func testSteamAntiFlickerAndRetinaScalingOnlyApplyToSteamExe() {
        let steamArgs = SteamCompat.mergeSteamLaunchArguments(
            exePath: "C:\\Program Files (x86)\\Steam\\steam.exe",
            existingArgs: ["-silent"],
            antiFlickerEnabled: true,
            retinaEnabled: true,
            prefixDPI: 144
        )
        XCTAssertEqual(
            steamArgs,
            ["-silent", "-cef-disable-gpu", "-cef-disable-gpu-compositing", "-forcedesktopscaling", "1.5"]
        )

        // Non-Retina must not pass -forcedesktopscaling
        let nonRetinaArgs = SteamCompat.mergeSteamLaunchArguments(
            exePath: "/prefix/drive_c/Program Files (x86)/Steam/steam.exe",
            existingArgs: [],
            antiFlickerEnabled: true,
            retinaEnabled: false,
            prefixDPI: 96
        )
        XCTAssertEqual(nonRetinaArgs, ["-cef-disable-gpu", "-cef-disable-gpu-compositing"])

        // Non-Steam game executable must NEVER receive Steam CEF flags
        let gameArgs = SteamCompat.mergeSteamLaunchArguments(
            exePath: "C:\\Games\\Cyberpunk\\game.exe",
            existingArgs: ["-dx12"],
            antiFlickerEnabled: true,
            retinaEnabled: true,
            prefixDPI: 144
        )
        XCTAssertEqual(gameArgs, ["-dx12"])
    }

    func testShouldApplyAntiFlickerAndSteamArgsOmitDisableGPUAcrossAllBackends() {
        XCTAssertFalse(
            SteamCompat.shouldApplyAntiFlicker(forBackend: .accelvk, antiFlickerEnabled: true, dxvkIsolated: false)
        )
        XCTAssertFalse(
            SteamCompat.shouldApplyAntiFlicker(forBackend: .dxvk, antiFlickerEnabled: true, dxvkIsolated: false)
        )
        XCTAssertFalse(
            SteamCompat.shouldApplyAntiFlicker(forBackend: .d3dmetal, antiFlickerEnabled: true, dxvkIsolated: true)
        )
        XCTAssertFalse(
            SteamCompat.shouldApplyAntiFlicker(forBackend: .d3dmetal, antiFlickerEnabled: true, dxvkIsolated: false)
        )
        XCTAssertFalse(
            SteamCompat.shouldApplyAntiFlicker(forBackend: .wine, antiFlickerEnabled: true, dxvkIsolated: false)
        )
        XCTAssertFalse(
            SteamCompat.shouldApplyAntiFlicker(forBackend: .wine, antiFlickerEnabled: false, dxvkIsolated: false)
        )

        let accelArgs = SteamIsolationManager.buildSteamLaunchArguments(
            mode: .inProcessDisableGPU,
            language: .simplifiedChinese,
            appID: "570",
            antiFlickerEnabled: true,
            retinaEnabled: true,
            prefixDPI: 144,
            dxvkIsolated: false,
            backend: .accelvk
        )
        XCTAssertFalse(accelArgs.contains("-cef-disable-gpu"))
        XCTAssertFalse(accelArgs.contains("-cef-disable-gpu-compositing"))
        XCTAssertTrue(accelArgs.contains("-forcedesktopscaling"))
        XCTAssertTrue(accelArgs.contains("1.5"))
        XCTAssertTrue(accelArgs.contains("-language"))
        XCTAssertTrue(accelArgs.contains("schinese"))
        XCTAssertTrue(accelArgs.contains("-applaunch"))
        XCTAssertTrue(accelArgs.contains("570"))

        let dxvkArgs = SteamIsolationManager.buildSteamLaunchArguments(
            mode: .inProcessDisableGPU,
            language: .english,
            appID: nil,
            antiFlickerEnabled: true,
            retinaEnabled: false,
            prefixDPI: 96,
            dxvkIsolated: false,
            backend: .dxvk
        )
        XCTAssertFalse(dxvkArgs.contains("-cef-disable-gpu"))
        XCTAssertFalse(dxvkArgs.contains("-cef-disable-gpu-compositing"))
        XCTAssertEqual(dxvkArgs, ["-language", "english"])

        let d3dMetalArgs = SteamIsolationManager.buildSteamLaunchArguments(
            mode: .inProcessDisableGPU,
            language: nil,
            appID: nil,
            antiFlickerEnabled: true,
            retinaEnabled: false,
            prefixDPI: 96,
            dxvkIsolated: false,
            backend: .d3dmetal
        )
        XCTAssertFalse(d3dMetalArgs.contains("-cef-disable-gpu"))
        XCTAssertFalse(d3dMetalArgs.contains("-cef-disable-gpu-compositing"))
        XCTAssertEqual(d3dMetalArgs, [])
    }

    func testHostsInspectorDetectsSteam302LoopbackEntries() {
        let sample = """
        127.0.0.1 localhost
        # S302 BEGIN abcdef
        127.0.0.1 api.steampowered.com #S302
        127.0.0.1 store.steampowered.com #S302
        ::1 steamcommunity.com
        # 127.0.0.1 commented.steampowered.com
        """
        let status = SteamCompat.inspectHostsText(sample)
        XCTAssertTrue(status.detected)
        XCTAssertEqual(status.matchedCount, 3)
        XCTAssertEqual(status.markerHint, "Steam302 (#S302)")
    }

    func testAccelVKWSIStatsParserExtractsFPSAndFrameTime() {
        let line = "radv-wsi-macos: frame=240 fps=144.20 dt_last=6.93ms (1920x1080)"
        let parsed = AccelVKWSIStatsParser.parse(line: line)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.frame, 240)
        XCTAssertEqual(parsed?.fps ?? 0, 144.20, accuracy: 0.01)
        XCTAssertEqual(parsed?.frameTimeMs ?? 0, 6.93, accuracy: 0.01)
        XCTAssertEqual(parsed?.width, 1920)
        XCTAssertEqual(parsed?.height, 1080)

        XCTAssertNil(AccelVKWSIStatsParser.parse(line: "wine: fixme: d3d: unrelated noise"))
    }

    func testHUDModeAndCornerCycleAndColdStartReadiness() {
        XCTAssertEqual(HUDDisplayMode.off.nextMode, .minimalFPS)
        XCTAssertEqual(HUDDisplayMode.minimalFPS.nextMode, .topBar)
        XCTAssertEqual(HUDDisplayMode.topBar.nextMode, .fullCard)
        XCTAssertEqual(HUDDisplayMode.fullCard.nextMode, .off)

        XCTAssertEqual(HUDCorner.topLeft.nextCorner, .topRight)
        XCTAssertEqual(HUDOverride.inherit.resolved(global: .topBar), .topBar)
        XCTAssertEqual(HUDOverride.fullCard.resolved(global: .off), .fullCard)

        // Cold start must show Library immediately when cached snapshot or items exist
        XCTAssertEqual(
            OnboardingState.deriveForColdStart(
                loading: true,
                engineCount: 0,
                containerCount: 0,
                hasCachedSnapshot: true,
                libraryItemCount: 0,
                hasLocalContainersOnDisk: false
            ),
            .ready
        )
        XCTAssertEqual(
            OnboardingState.deriveForColdStart(
                loading: true,
                engineCount: 0,
                containerCount: 0,
                hasCachedSnapshot: false,
                libraryItemCount: 1,
                hasLocalContainersOnDisk: false
            ),
            .ready
        )
    }
}
