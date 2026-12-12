import XCTest
@testable import VulmetKit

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
        XCTAssertEqual(dxvkArgs, ["-cef-disable-hevc", "-language", "english"])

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
        XCTAssertEqual(d3dMetalArgs, ["-cef-disable-hevc"])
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

    func testSteamUIScaleModeCasesLabelsAndUserDefaultsRoundTrip() {
        let expectedCases: [SteamUIScaleMode] = [
            .auto, .scale1_0, .scale1_25, .scale1_5, .scale1_75, .scale2_0,
        ]
        XCTAssertEqual(SteamUIScaleMode.allCases, expectedCases)
        XCTAssertEqual(SteamUIScaleMode.auto.rawValue, "auto")
        XCTAssertEqual(SteamUIScaleMode.auto.localizedLabelZH, "自动（跟随 Retina/DPI）")
        XCTAssertEqual(SteamUIScaleMode.auto.localizedLabelEN, "Auto (Follow Retina / DPI)")
        XCTAssertEqual(SteamUIScaleMode.scale1_0.localizedLabelEN, "1.0x")
        XCTAssertEqual(SteamUIScaleMode.scale1_25.localizedLabelEN, "1.25x")
        XCTAssertEqual(SteamUIScaleMode.scale1_5.localizedLabelEN, "1.5x")
        XCTAssertEqual(SteamUIScaleMode.scale1_75.localizedLabelEN, "1.75x")
        XCTAssertEqual(SteamUIScaleMode.scale2_0.localizedLabelEN, "2.0x")

        let suiteName = "com.port86.tests.steamScale.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Unset defaults fall back to .auto
        XCTAssertEqual(SteamUIScaleMode.load(from: defaults), .auto)

        // Invalid raw value falls back to .auto
        defaults.set("invalid_scale", forKey: SteamUIScaleMode.userDefaultsKey)
        XCTAssertEqual(SteamUIScaleMode.load(from: defaults), .auto)

        // Every valid mode round-trips cleanly
        for mode in SteamUIScaleMode.allCases {
            mode.save(to: defaults)
            XCTAssertEqual(SteamUIScaleMode.load(from: defaults), mode)
        }
    }

    func testResolveDesktopScalingFactorAllModesAndAutoMatrix() {
        // .auto mode
        XCTAssertEqual(
            SteamCompat.resolveDesktopScalingFactor(scaleMode: .auto, retinaEnabled: true, prefixDPI: 144),
            "1.5"
        )
        XCTAssertEqual(
            SteamCompat.resolveDesktopScalingFactor(scaleMode: .auto, retinaEnabled: true, prefixDPI: 192),
            "2.0"
        )
        XCTAssertEqual(
            SteamCompat.resolveDesktopScalingFactor(scaleMode: .auto, retinaEnabled: true, prefixDPI: 96),
            "2.0"
        )
        XCTAssertNil(
            SteamCompat.resolveDesktopScalingFactor(scaleMode: .auto, retinaEnabled: false, prefixDPI: 96)
        )
        XCTAssertEqual(
            SteamCompat.resolveDesktopScalingFactor(scaleMode: .auto, retinaEnabled: false, prefixDPI: 144),
            "1.5"
        )

        // .scale1_0 suppresses -forcedesktopscaling even under Retina + 144 DPI
        XCTAssertNil(
            SteamCompat.resolveDesktopScalingFactor(scaleMode: .scale1_0, retinaEnabled: true, prefixDPI: 144)
        )
        XCTAssertNil(
            SteamCompat.resolveDesktopScalingFactor(scaleMode: .scale1_0, retinaEnabled: false, prefixDPI: 96)
        )

        // Explicit factors apply regardless of Retina/DPI
        XCTAssertEqual(
            SteamCompat.resolveDesktopScalingFactor(scaleMode: .scale1_25, retinaEnabled: false, prefixDPI: 96),
            "1.25"
        )
        XCTAssertEqual(
            SteamCompat.resolveDesktopScalingFactor(scaleMode: .scale1_5, retinaEnabled: false, prefixDPI: 96),
            "1.5"
        )
        XCTAssertEqual(
            SteamCompat.resolveDesktopScalingFactor(scaleMode: .scale1_75, retinaEnabled: false, prefixDPI: 96),
            "1.75"
        )
        XCTAssertEqual(
            SteamCompat.resolveDesktopScalingFactor(scaleMode: .scale2_0, retinaEnabled: false, prefixDPI: 96),
            "2.0"
        )
    }

    func testMergeSteamLaunchArgumentsScaleModesPreservationAndGuards() {
        let steamExe = "C:\\Program Files (x86)\\Steam\\steam.exe"

        // Explicit 1.75x with antiFlickerEnabled: false omits -cef-disable-gpu* and passes -forcedesktopscaling 1.75
        let explicitArgs = SteamCompat.mergeSteamLaunchArguments(
            exePath: steamExe,
            existingArgs: ["-language", "schinese"],
            antiFlickerEnabled: false,
            retinaEnabled: false,
            prefixDPI: 96,
            uiScaleMode: .scale1_75
        )
        XCTAssertEqual(explicitArgs, ["-language", "schinese", "-forcedesktopscaling", "1.75"])
        XCTAssertFalse(explicitArgs.contains("-cef-disable-gpu"))
        XCTAssertFalse(explicitArgs.contains("-cef-disable-gpu-compositing"))

        // Explicit 1.0x omits -forcedesktopscaling even with RetinaMode=Y and DPI 144
        let oneXArgs = SteamCompat.mergeSteamLaunchArguments(
            exePath: steamExe,
            existingArgs: ["-language", "schinese"],
            antiFlickerEnabled: false,
            retinaEnabled: true,
            prefixDPI: 144,
            uiScaleMode: .scale1_0
        )
        XCTAssertEqual(oneXArgs, ["-language", "schinese"])

        // When -applaunch is present, -forcedesktopscaling is inserted BEFORE -applaunch so Steam parses it
        let appLaunchArgs = SteamCompat.mergeSteamLaunchArguments(
            exePath: steamExe,
            existingArgs: ["-silent", "-applaunch", "570"],
            antiFlickerEnabled: false,
            retinaEnabled: true,
            prefixDPI: 144,
            uiScaleMode: .scale2_0
        )
        XCTAssertEqual(appLaunchArgs, ["-silent", "-forcedesktopscaling", "2.0", "-applaunch", "570"])

        // Does not override user-provided -forcedesktopscaling (space-separated or equals-separated)
        let customSpaceArgs = SteamCompat.mergeSteamLaunchArguments(
            exePath: steamExe,
            existingArgs: ["-forcedesktopscaling", "1.35"],
            antiFlickerEnabled: false,
            retinaEnabled: true,
            prefixDPI: 144,
            uiScaleMode: .scale2_0
        )
        XCTAssertEqual(customSpaceArgs, ["-forcedesktopscaling", "1.35"])

        let customEqualsArgs = SteamCompat.mergeSteamLaunchArguments(
            exePath: steamExe,
            existingArgs: ["-forcedesktopscaling=1.35"],
            antiFlickerEnabled: false,
            retinaEnabled: true,
            prefixDPI: 144,
            uiScaleMode: .scale2_0
        )
        XCTAssertEqual(customEqualsArgs, ["-forcedesktopscaling=1.35"])

        // Non-Steam executables are never modified even with explicit scale mode
        let nonSteamArgs = SteamCompat.mergeSteamLaunchArguments(
            exePath: "C:\\Games\\Sample\\game.exe",
            existingArgs: ["-windowed"],
            antiFlickerEnabled: false,
            retinaEnabled: true,
            prefixDPI: 144,
            uiScaleMode: .scale2_0
        )
        XCTAssertEqual(nonSteamArgs, ["-windowed"])
    }

    func testParseAndReadPrefixDisplaySettingsFromUserReg() throws {
        let sampleReg = """
        WINE REGISTRY Version 2

        [Control Panel\\\\Desktop] 1796655060
        #time=1dd865a5f98a200
        "LogPixels"=dword:00000090

        [Software\\\\Wine\\\\Mac Driver] 1796655060
        #time=1dd865a5f98a200
        "RetinaMode"="Y"
        """
        let parsed = SteamCompat.parsePrefixDisplaySettings(userReg: sampleReg)
        XCTAssertEqual(parsed, SteamPrefixDisplaySettings(retinaMode: true, dpi: 144))

        let lowercaseReg = """
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\Fonts] 1796696933
        "LogPixels"=dword:000000c0

        [Software\\\\Wine\\\\Mac Driver]
        "RetinaMode"="y"
        """
        XCTAssertEqual(
            SteamCompat.parsePrefixDisplaySettings(userReg: lowercaseReg),
            SteamPrefixDisplaySettings(retinaMode: true, dpi: 192)
        )

        let disabledReg = """
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\Mac Driver]
        "RetinaMode"="N"
        """
        XCTAssertEqual(
            SteamCompat.parsePrefixDisplaySettings(userReg: disabledReg),
            SteamPrefixDisplaySettings(retinaMode: false, dpi: 96)
        )

        // Round-trip file read from temporary prefix directory
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-steam-display-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        XCTAssertNil(SteamCompat.readPrefixDisplaySettings(prefixPath: tmpDir.path))
        try sampleReg.write(to: tmpDir.appendingPathComponent("user.reg"), atomically: true, encoding: .utf8)
        XCTAssertEqual(
            SteamCompat.readPrefixDisplaySettings(prefixPath: tmpDir.path),
            SteamPrefixDisplaySettings(retinaMode: true, dpi: 144)
        )
    }

    func testStripInheritedProxyAndStandardLoopbackNoProxy() {
        var env: [String: String] = [
            "PATH": "/usr/bin",
            "http_proxy": "http://127.0.0.1:7890",
            "https_proxy": "http://127.0.0.1:7890",
            "all_proxy": "socks5://127.0.0.1:7890",
            "HTTP_PROXY": "http://127.0.0.1:7890",
            "HTTPS_PROXY": "http://127.0.0.1:7890",
            "ALL_PROXY": "socks5://127.0.0.1:7890",
        ]
        SteamCompat.stripInheritedProxyEnvironment(from: &env)
        for key in SteamCompat.proxyEnvironmentKeys {
            XCTAssertNil(env[key])
        }
        XCTAssertEqual(env["PATH"], "/usr/bin")

        env["http_proxy"] = "http://127.0.0.1:7890"
        SteamCompat.ensureLoopbackNoProxy(in: &env)
        XCTAssertEqual(env["NO_PROXY"], "localhost,127.0.0.1,[::1],*.local,<local>")
        XCTAssertEqual(env["no_proxy"], "localhost,127.0.0.1,[::1],*.local,<local>")
    }

    func testSteamInstallPolicyDefaultsToExistingContainerAndInteractiveInstaller() {
        let prefixes = [
            "/Users/tester/Library/Application Support/Vulmet/Prefixes/Work",
            "/Users/tester/Library/Application Support/Vulmet/Prefixes/DefaultApps",
        ]
        XCTAssertEqual(
            SteamInstallPolicy.defaultDestinationMode(existingPrefixPaths: prefixes),
            .existingContainer
        )
        XCTAssertEqual(
            SteamInstallPolicy.defaultDestinationMode(existingPrefixPaths: []),
            .newContainer
        )
        // Prefers DefaultApps when selectedPrefixPath is empty.
        XCTAssertEqual(
            SteamInstallPolicy.preferredExistingPrefixPath(
                selectedPrefixPath: "",
                existingPrefixPaths: prefixes
            ),
            "/Users/tester/Library/Application Support/Vulmet/Prefixes/DefaultApps"
        )
        // Respects explicit selectedPrefixPath when it matches an existing prefix.
        XCTAssertEqual(
            SteamInstallPolicy.preferredExistingPrefixPath(
                selectedPrefixPath: "/Users/tester/Library/Application Support/Vulmet/Prefixes/Work/",
                existingPrefixPaths: prefixes
            ),
            "/Users/tester/Library/Application Support/Vulmet/Prefixes/Work"
        )
        // Interactive SteamSetup.exe args must NEVER force /S silent install.
        let args = SteamInstallPolicy.installerArguments(setupPath: "/tmp/SteamSetup.exe")
        XCTAssertEqual(args, ["/tmp/SteamSetup.exe"])
        XCTAssertFalse(args.contains("/S"))
    }

    func testSteamCEFBackendPromotionAndGPUAccelPolicyPreventBlackScreen() {
        XCTAssertFalse(SteamCompat.shouldDisableGPUAccelWebViews(forBackend: .accelvk, antiFlickerEnabled: true))
        XCTAssertFalse(SteamCompat.shouldDisableGPUAccelWebViews(forBackend: .dxvk, antiFlickerEnabled: true))
        XCTAssertFalse(SteamCompat.shouldDisableGPUAccelWebViews(forBackend: .d3dmetal, antiFlickerEnabled: true))
        XCTAssertFalse(SteamCompat.shouldDisableGPUAccelWebViews(forBackend: .dxmt, antiFlickerEnabled: true))
        XCTAssertTrue(SteamCompat.shouldDisableGPUAccelWebViews(forBackend: .wine, antiFlickerEnabled: true))

        // Hardware FL11+ backends must NEVER be paired with steamwebhelper.exe=builtin overrides.
        XCTAssertTrue(SteamCompat.shouldClearBuiltinWebHelperOverrides(forBackend: .accelvk, antiFlickerEnabled: true))
        XCTAssertTrue(SteamCompat.shouldClearBuiltinWebHelperOverrides(forBackend: .dxvk, antiFlickerEnabled: true))
        XCTAssertTrue(SteamCompat.shouldClearBuiltinWebHelperOverrides(forBackend: .d3dmetal, antiFlickerEnabled: true))
        XCTAssertTrue(SteamCompat.shouldClearBuiltinWebHelperOverrides(forBackend: .dxmt, antiFlickerEnabled: true))
        XCTAssertFalse(SteamCompat.shouldClearBuiltinWebHelperOverrides(forBackend: .wine, antiFlickerEnabled: true))

        let promoRDNA = SteamCompat.resolveEffectiveSteamBackend(
            requested: .wine,
            hasAMDRDNA: true,
            accelVKInstalled: true,
            dxvkUpstreamInstalled: true,
            d3dMetalAvailable: false,
            dxvkInstalled: false,
            dxmtInstalled: false
        )
        XCTAssertEqual(promoRDNA.effective, .accelvk)
        XCTAssertNotNil(promoRDNA.promotionReason)

        let promoD3DMetal = SteamCompat.resolveEffectiveSteamBackend(
            requested: .wine,
            hasAMDRDNA: false,
            accelVKInstalled: false,
            dxvkUpstreamInstalled: false,
            d3dMetalAvailable: true,
            dxvkInstalled: false,
            dxmtInstalled: false
        )
        XCTAssertEqual(promoD3DMetal.effective, .d3dmetal)
        XCTAssertNotNil(promoD3DMetal.promotionReason)

        let alreadyAccelVK = SteamCompat.resolveEffectiveSteamBackend(
            requested: .accelvk,
            hasAMDRDNA: true,
            accelVKInstalled: true,
            dxvkUpstreamInstalled: true,
            d3dMetalAvailable: false,
            dxvkInstalled: false,
            dxmtInstalled: false
        )
        XCTAssertEqual(alreadyAccelVK.effective, .accelvk)
        XCTAssertNil(alreadyAccelVK.promotionReason)
    }
}
