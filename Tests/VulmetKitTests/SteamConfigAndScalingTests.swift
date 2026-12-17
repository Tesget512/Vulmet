import Foundation
import XCTest
@testable import VulmetKit

final class SteamConfigAndScalingTests: XCTestCase {
    func testSteamClientConfigStoreSaveLoadResetRoundTrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-steam-config-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let configURL = SteamClientConfigStore.defaultURL(supportDir: tmpDir)
        XCTAssertEqual(configURL.lastPathComponent, "steam-client-config.json")
        XCTAssertNil(SteamClientConfigStore.load(from: configURL))

        let original = SteamClientConfig(
            graphicsBackend: "accelvk",
            uiScaleMode: .scale1_25,
            arguments: "-nobigpicture -language english",
            locale: "en_US.UTF-8",
            hudOverride: .compact,
            steamAntiFlicker: false,
            wineRoot: "/opt/port86/wine-staging",
            dllOverrides: ["winmm": "n,b", "dinput8": "n,b"],
            customEnv: ["DXVK_ASYNC": "1", "PORT86_TEST": "yes"],
            virtualDesktopEnabled: true,
            virtualDesktopResolution: "1600x900",
            preLaunchCommand: "echo ready",
            noCache: true,
            dxvkHud: "fps,devinfo",
            dxvkFrameRate: 120,
            dxvkDisableMetalArgBuffers: false,
            dxmtHud: true
        )

        try SteamClientConfigStore.save(original, to: configURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: configURL.path))

        let loaded = SteamClientConfigStore.load(from: configURL)
        XCTAssertEqual(loaded, original)

        SteamClientConfigStore.reset(at: configURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: configURL.path))
        XCTAssertNil(SteamClientConfigStore.load(from: configURL))
    }

    func testSteamClientConfigPartialJSONDecodesWithDefaults() throws {
        let json = """
        {
          "graphicsBackend": "d3dmetal",
          "uiScaleMode": "1.0"
        }
        """
        let decoded = try JSONDecoder().decode(SteamClientConfig.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.graphicsBackend, "d3dmetal")
        XCTAssertEqual(decoded.uiScaleMode, .scale1_0)
        XCTAssertEqual(decoded.arguments, "")
        XCTAssertEqual(decoded.locale, "zh_CN.UTF-8")
        XCTAssertEqual(decoded.hudOverride, .inherit)
        XCTAssertTrue(decoded.steamAntiFlicker)
        XCTAssertEqual(decoded.wineRoot, "")
        XCTAssertEqual(decoded.dllOverrides, [:])
        XCTAssertEqual(decoded.customEnv, [:])
        XCTAssertFalse(decoded.virtualDesktopEnabled)
        XCTAssertEqual(decoded.virtualDesktopResolution, "1280x720")
        XCTAssertEqual(decoded.preLaunchCommand, "")
        XCTAssertFalse(decoded.noCache)
        XCTAssertEqual(decoded.dxvkHud, "")
        XCTAssertEqual(decoded.dxvkFrameRate, 0)
        XCTAssertTrue(decoded.dxvkDisableMetalArgBuffers)
        XCTAssertFalse(decoded.dxmtHud)
    }

    func testResolveExplicitScalingValueAllModesAndAutoMatrix() {
        // Explicit 1.0x MUST return "1.0" even on a Retina 144-DPI container
        XCTAssertEqual(
            SteamCompat.resolveExplicitScalingValue(scaleMode: .scale1_0, retinaEnabled: true, prefixDPI: 144),
            "1.0"
        )
        XCTAssertEqual(
            SteamCompat.resolveExplicitScalingValue(scaleMode: .scale1_0, retinaEnabled: false, prefixDPI: 96),
            "1.0"
        )
        XCTAssertEqual(
            SteamCompat.resolveExplicitScalingValue(scaleMode: .scale1_25, retinaEnabled: false, prefixDPI: 96),
            "1.25"
        )
        XCTAssertEqual(
            SteamCompat.resolveExplicitScalingValue(scaleMode: .scale1_5, retinaEnabled: false, prefixDPI: 96),
            "1.5"
        )
        XCTAssertEqual(
            SteamCompat.resolveExplicitScalingValue(scaleMode: .scale1_75, retinaEnabled: false, prefixDPI: 96),
            "1.75"
        )
        XCTAssertEqual(
            SteamCompat.resolveExplicitScalingValue(scaleMode: .scale2_0, retinaEnabled: false, prefixDPI: 96),
            "2.0"
        )

        // Auto mode follows prefixDPI (> 96) first, then retinaEnabled -> "2.0", else nil
        XCTAssertEqual(
            SteamCompat.resolveExplicitScalingValue(scaleMode: .auto, retinaEnabled: true, prefixDPI: 144),
            "1.5"
        )
        XCTAssertEqual(
            SteamCompat.resolveExplicitScalingValue(scaleMode: .auto, retinaEnabled: true, prefixDPI: 96),
            "2.0"
        )
        XCTAssertNil(
            SteamCompat.resolveExplicitScalingValue(scaleMode: .auto, retinaEnabled: false, prefixDPI: 96)
        )
    }

    func testResolveSteamScalingEnvironmentInjectsBothEnvAndArgsAcrossAllModes() {
        let steamExe = "/prefix/drive_c/Program Files (x86)/Steam/steam.exe"

        let explicitModes: [(SteamUIScaleMode, String)] = [
            (.scale1_0, "1.0"),
            (.scale1_25, "1.25"),
            (.scale1_5, "1.5"),
            (.scale1_75, "1.75"),
            (.scale2_0, "2.0"),
        ]
        for (mode, expected) in explicitModes {
            let res = SteamCompat.resolveSteamScalingEnvironment(
                exePath: steamExe,
                existingArgs: ["-language", "schinese"],
                existingEnv: ["PORT86_PROVIDER": "steam"],
                scaleMode: mode,
                retinaEnabled: true,
                prefixDPI: 144
            )
            XCTAssertEqual(res.resolvedFactor, expected, "Failed for mode \(mode.rawValue)")
            XCTAssertEqual(res.env["STEAM_FORCE_DESKTOPUI_SCALING"], expected, "Env mismatch for mode \(mode.rawValue)")
            XCTAssertEqual(res.args, ["-language", "schinese", "-forcedesktopscaling", expected])

            // Idempotency check: second pass (SteamService -> DirectWineLauncher) must not duplicate flags
            let secondPass = SteamCompat.resolveSteamScalingEnvironment(
                exePath: steamExe,
                existingArgs: res.args,
                existingEnv: res.env,
                scaleMode: mode,
                retinaEnabled: true,
                prefixDPI: 144
            )
            XCTAssertEqual(secondPass.resolvedFactor, expected)
            XCTAssertEqual(secondPass.env["STEAM_FORCE_DESKTOPUI_SCALING"], expected)
            XCTAssertEqual(secondPass.args, res.args)
        }

        // Auto mode matrix
        let autoRetina144 = SteamCompat.resolveSteamScalingEnvironment(
            exePath: steamExe,
            existingArgs: [],
            existingEnv: [:],
            scaleMode: .auto,
            retinaEnabled: true,
            prefixDPI: 144
        )
        XCTAssertEqual(autoRetina144.resolvedFactor, "1.5")
        XCTAssertEqual(autoRetina144.env["STEAM_FORCE_DESKTOPUI_SCALING"], "1.5")
        XCTAssertEqual(autoRetina144.args, ["-forcedesktopscaling", "1.5"])

        let autoRetina96 = SteamCompat.resolveSteamScalingEnvironment(
            exePath: steamExe,
            existingArgs: [],
            existingEnv: [:],
            scaleMode: .auto,
            retinaEnabled: true,
            prefixDPI: 96
        )
        XCTAssertEqual(autoRetina96.resolvedFactor, "2.0")
        XCTAssertEqual(autoRetina96.env["STEAM_FORCE_DESKTOPUI_SCALING"], "2.0")
        XCTAssertEqual(autoRetina96.args, ["-forcedesktopscaling", "2.0"])

        let autoNonRetina96 = SteamCompat.resolveSteamScalingEnvironment(
            exePath: steamExe,
            existingArgs: ["-silent"],
            existingEnv: ["FOO": "bar"],
            scaleMode: .auto,
            retinaEnabled: false,
            prefixDPI: 96
        )
        XCTAssertNil(autoNonRetina96.resolvedFactor)
        XCTAssertNil(autoNonRetina96.env["STEAM_FORCE_DESKTOPUI_SCALING"])
        XCTAssertEqual(autoNonRetina96.args, ["-silent"])
    }

    func testResolveSteamScalingEnvironmentPlacementDeduplicationAndNonSteamGuard() {
        let steamExe = "C:\\Program Files (x86)\\Steam\\steam.exe"

        // Placed BEFORE -applaunch so Steam parses it as a client option
        let appLaunch = SteamCompat.resolveSteamScalingEnvironment(
            exePath: steamExe,
            existingArgs: ["-silent", "-applaunch", "570"],
            existingEnv: [:],
            scaleMode: .scale1_0,
            retinaEnabled: true,
            prefixDPI: 144
        )
        XCTAssertEqual(appLaunch.resolvedFactor, "1.0")
        XCTAssertEqual(appLaunch.env["STEAM_FORCE_DESKTOPUI_SCALING"], "1.0")
        XCTAssertEqual(appLaunch.args, ["-silent", "-forcedesktopscaling", "1.0", "-applaunch", "570"])

        // Honors explicit user -forcedesktopscaling arg and syncs env without duplicating flag
        let userArg = SteamCompat.resolveSteamScalingEnvironment(
            exePath: steamExe,
            existingArgs: ["-forcedesktopscaling", "1.35", "-applaunch", "570"],
            existingEnv: [:],
            scaleMode: .scale2_0,
            retinaEnabled: true,
            prefixDPI: 144
        )
        XCTAssertEqual(userArg.resolvedFactor, "1.35")
        XCTAssertEqual(userArg.env["STEAM_FORCE_DESKTOPUI_SCALING"], "1.35")
        XCTAssertEqual(userArg.args, ["-forcedesktopscaling", "1.35", "-applaunch", "570"])

        // Honors explicit user -forcedesktopscaling=1.6 arg
        let userEqualsArg = SteamCompat.resolveSteamScalingEnvironment(
            exePath: steamExe,
            existingArgs: ["-forcedesktopscaling=1.6"],
            existingEnv: [:],
            scaleMode: .scale2_0,
            retinaEnabled: true,
            prefixDPI: 144
        )
        XCTAssertEqual(userEqualsArg.resolvedFactor, "1.6")
        XCTAssertEqual(userEqualsArg.env["STEAM_FORCE_DESKTOPUI_SCALING"], "1.6")
        XCTAssertEqual(userEqualsArg.args, ["-forcedesktopscaling=1.6"])

        // Honors explicit user STEAM_FORCE_DESKTOPUI_SCALING env and inserts CLI flag before -applaunch
        let userEnv = SteamCompat.resolveSteamScalingEnvironment(
            exePath: steamExe,
            existingArgs: ["-silent", "-applaunch", "730"],
            existingEnv: ["STEAM_FORCE_DESKTOPUI_SCALING": "1.4"],
            scaleMode: .scale2_0,
            retinaEnabled: true,
            prefixDPI: 144
        )
        XCTAssertEqual(userEnv.resolvedFactor, "1.4")
        XCTAssertEqual(userEnv.env["STEAM_FORCE_DESKTOPUI_SCALING"], "1.4")
        XCTAssertEqual(userEnv.args, ["-silent", "-forcedesktopscaling", "1.4", "-applaunch", "730"])

        // Non-steam.exe executables are NEVER modified
        let nonSteam = SteamCompat.resolveSteamScalingEnvironment(
            exePath: "C:\\Games\\Cyberpunk\\bin\\x64\\Cyberpunk2077.exe",
            existingArgs: ["-dx12"],
            existingEnv: ["FOO": "1"],
            scaleMode: .scale1_5,
            retinaEnabled: true,
            prefixDPI: 144
        )
        XCTAssertNil(nonSteam.resolvedFactor)
        XCTAssertNil(nonSteam.env["STEAM_FORCE_DESKTOPUI_SCALING"])
        XCTAssertEqual(nonSteam.args, ["-dx12"])
    }

    func testWindowsSteamHighDPIAndTargetDPIMapping() {
        XCTAssertNil(SteamCompat.targetDPI(for: .auto))
        XCTAssertNil(SteamCompat.targetDPI(for: .scale1_0))
        XCTAssertEqual(SteamCompat.targetDPI(for: .scale1_25), 120)
        XCTAssertEqual(SteamCompat.targetDPI(for: .scale1_5), 144)
        XCTAssertEqual(SteamCompat.targetDPI(for: .scale1_75), 168)
        XCTAssertEqual(SteamCompat.targetDPI(for: .scale2_0), 192)

        let steamExe = "/prefix/drive_c/Program Files (x86)/Steam/steam.exe"
        let args1x = SteamCompat.applyWindowsHighDPIScalingArgs(
            exePath: steamExe,
            args: ["-language", "schinese", "-forcedesktopscaling", "1.0", "-applaunch", "570"],
            scaleMode: .scale1_0,
            resolvedFactor: "1.0"
        )
        XCTAssertEqual(
            args1x,
            ["-language", "schinese", "-forcedesktopscaling", "1.0", "-disablehighdpi", "-applaunch", "570"]
        )

        // Deduplicates existing -disablehighdpi
        let args1xDup = SteamCompat.applyWindowsHighDPIScalingArgs(
            exePath: steamExe,
            args: ["-disablehighdpi", "-forcedesktopscaling", "1.0"],
            scaleMode: .scale1_0,
            resolvedFactor: "1.0"
        )
        XCTAssertEqual(args1xDup, ["-disablehighdpi", "-forcedesktopscaling", "1.0"])

        // Does not inject -disablehighdpi for > 1.0x modes or non-Steam binaries
        let args15x = SteamCompat.applyWindowsHighDPIScalingArgs(
            exePath: steamExe,
            args: ["-language", "schinese", "-forcedesktopscaling", "1.5"],
            scaleMode: .scale1_5,
            resolvedFactor: "1.5"
        )
        XCTAssertEqual(args15x, ["-language", "schinese", "-forcedesktopscaling", "1.5"])

        let nonSteam = SteamCompat.applyWindowsHighDPIScalingArgs(
            exePath: "C:\\Games\\App\\game.exe",
            args: ["-windowed"],
            scaleMode: .scale1_0,
            resolvedFactor: "1.0"
        )
        XCTAssertEqual(nonSteam, ["-windowed"])
    }

    func testAutoSteamScalingGatedByHostDisplayHiDPIWhilePreservingExplicitModes() {
        let steamExe = "/prefix/drive_c/Program Files (x86)/Steam/steam.exe"

        // 1. Live 1x non-HiDPI host display: `.auto` MUST NOT inject 1.5x/2.0x scaling
        //    even when the prefix registry has RetinaMode="Y" and LogPixels=144.
        XCTAssertNil(
            SteamCompat.resolveDesktopScalingFactor(
                scaleMode: .auto,
                retinaEnabled: true,
                prefixDPI: 144,
                hostDisplayIsHiDPI: false
            )
        )
        XCTAssertNil(
            SteamCompat.resolveDesktopScalingFactor(
                scaleMode: .auto,
                retinaEnabled: true,
                prefixDPI: 96,
                hostDisplayIsHiDPI: false
            )
        )
        XCTAssertNil(
            SteamCompat.resolveExplicitScalingValue(
                scaleMode: .auto,
                retinaEnabled: true,
                prefixDPI: 144,
                hostDisplayIsHiDPI: false
            )
        )

        let auto1xEnv = SteamCompat.resolveSteamScalingEnvironment(
            exePath: steamExe,
            existingArgs: ["-language", "schinese", "-silent"],
            existingEnv: ["VULMET_PROVIDER": "steam"],
            scaleMode: .auto,
            retinaEnabled: true,
            prefixDPI: 144,
            hostDisplayIsHiDPI: false
        )
        XCTAssertNil(auto1xEnv.resolvedFactor)
        XCTAssertNil(auto1xEnv.env["STEAM_FORCE_DESKTOPUI_SCALING"])
        XCTAssertEqual(auto1xEnv.args, ["-language", "schinese", "-silent"])

        let merged1x = SteamCompat.mergeSteamLaunchArguments(
            exePath: steamExe,
            existingArgs: ["-language", "schinese"],
            antiFlickerEnabled: true,
            retinaEnabled: true,
            prefixDPI: 144,
            uiScaleMode: .auto,
            hostDisplayIsHiDPI: false
        )
        XCTAssertFalse(merged1x.contains("-forcedesktopscaling"))

        let built1x = SteamIsolationManager.buildSteamLaunchArguments(
            mode: .inProcessDisableGPU,
            language: .simplifiedChinese,
            appID: nil,
            antiFlickerEnabled: false,
            retinaEnabled: true,
            prefixDPI: 144,
            dxvkIsolated: false,
            backend: .accelvk,
            hostDisplayIsHiDPI: false
        )
        XCTAssertFalse(built1x.contains("-forcedesktopscaling"))

        // 2. True 2x HiDPI host display: `.auto` preserves existing 1.5x (144 DPI) / 2.0x (96 DPI + Retina).
        let auto2xEnv = SteamCompat.resolveSteamScalingEnvironment(
            exePath: steamExe,
            existingArgs: ["-language", "schinese"],
            existingEnv: [:],
            scaleMode: .auto,
            retinaEnabled: true,
            prefixDPI: 144,
            hostDisplayIsHiDPI: true
        )
        XCTAssertEqual(auto2xEnv.resolvedFactor, "1.5")
        XCTAssertEqual(auto2xEnv.env["STEAM_FORCE_DESKTOPUI_SCALING"], "1.5")
        XCTAssertEqual(auto2xEnv.args, ["-language", "schinese", "-forcedesktopscaling", "1.5"])

        XCTAssertEqual(
            SteamCompat.resolveExplicitScalingValue(
                scaleMode: .auto,
                retinaEnabled: true,
                prefixDPI: 96,
                hostDisplayIsHiDPI: true
            ),
            "2.0"
        )

        // 3. Explicit manual scale modes MUST still be honored verbatim on 1x non-HiDPI displays.
        let manualModes: [(SteamUIScaleMode, String)] = [
            (.scale1_0, "1.0"),
            (.scale1_25, "1.25"),
            (.scale1_5, "1.5"),
            (.scale1_75, "1.75"),
            (.scale2_0, "2.0"),
        ]
        for (mode, expected) in manualModes {
            let res = SteamCompat.resolveSteamScalingEnvironment(
                exePath: steamExe,
                existingArgs: ["-language", "schinese"],
                existingEnv: [:],
                scaleMode: mode,
                retinaEnabled: true,
                prefixDPI: 144,
                hostDisplayIsHiDPI: false
            )
            XCTAssertEqual(res.resolvedFactor, expected, "Manual mode \(mode.rawValue) must not be overridden on 1x")
            XCTAssertEqual(res.env["STEAM_FORCE_DESKTOPUI_SCALING"], expected)
            XCTAssertEqual(res.args, ["-language", "schinese", "-forcedesktopscaling", expected])
        }

        // 4. Explicit user -forcedesktopscaling arg or env MUST still be honored on 1x under `.auto`.
        let explicitUserArgOn1x = SteamCompat.resolveSteamScalingEnvironment(
            exePath: steamExe,
            existingArgs: ["-forcedesktopscaling", "1.25"],
            existingEnv: [:],
            scaleMode: .auto,
            retinaEnabled: true,
            prefixDPI: 144,
            hostDisplayIsHiDPI: false
        )
        XCTAssertEqual(explicitUserArgOn1x.resolvedFactor, "1.25")
        XCTAssertEqual(explicitUserArgOn1x.env["STEAM_FORCE_DESKTOPUI_SCALING"], "1.25")
        XCTAssertEqual(explicitUserArgOn1x.args, ["-forcedesktopscaling", "1.25"])

        let explicitUserEnvOn1x = SteamCompat.resolveSteamScalingEnvironment(
            exePath: steamExe,
            existingArgs: ["-silent"],
            existingEnv: ["STEAM_FORCE_DESKTOPUI_SCALING": "1.35"],
            scaleMode: .auto,
            retinaEnabled: true,
            prefixDPI: 144,
            hostDisplayIsHiDPI: false
        )
        XCTAssertEqual(explicitUserEnvOn1x.resolvedFactor, "1.35")
        XCTAssertEqual(explicitUserEnvOn1x.args, ["-silent", "-forcedesktopscaling", "1.35"])
    }
}
