import Foundation
import XCTest
@testable import VulmetKit

final class MangoHUDConfigurationTests: XCTestCase {
    func testPresetsSerializeDeterministicallyAndExposeSupportedMetricsOnly() {
        let minimal = MangoHUDConfiguration(preset: .minimal)
        XCTAssertTrue(minimal.configString.contains("fps_only=1"))
        XCTAssertTrue(minimal.configString.contains("gpu_stats=0"))
        XCTAssertEqual(minimal.configString, minimal.configString)

        let horizontal = MangoHUDConfiguration(preset: .horizontal)
        XCTAssertTrue(horizontal.configString.contains("horizontal=1"))
        XCTAssertTrue(horizontal.configString.contains("position=top-center"))
        XCTAssertTrue(horizontal.effectiveMetrics.contains(.frameTiming))
        XCTAssertFalse(horizontal.effectiveMetrics.contains(.gpuMemClock))

        let detailed = MangoHUDConfiguration(preset: .detailed)
        XCTAssertTrue(detailed.configString.contains("horizontal=0"))
        XCTAssertTrue(detailed.effectiveMetrics.contains(.gpuMemClock))
        XCTAssertFalse(detailed.configString.contains("gpu_mem="))
        XCTAssertFalse(detailed.showCPUModel)
        XCTAssertTrue(detailed.configString.contains("cpu_text=CPU"))
    }

    func testCPUModelToggleAndLegacyJSONDecoding() throws {
        var config = MangoHUDConfiguration(preset: .detailed)
        XCTAssertTrue(config.configFileContent().contains("cpu_text=CPU\n"))

        config.showCPUModel = true
        XCTAssertFalse(config.configString.contains("cpu_text=CPU"))
        XCTAssertFalse(config.configFileContent().contains("cpu_text=CPU\n"))

        // Extra options remain last so raw cpu_text overrides still win when provided.
        config.showCPUModel = false
        config.extra = "cpu_text=CustomCPU"
        let lines = config.configFileContent().split(separator: "\n").map(String.init)
        XCTAssertLessThan(lines.firstIndex(of: "cpu_text=CPU") ?? Int.max, lines.firstIndex(of: "cpu_text=CustomCPU") ?? -1)

        // Older persisted JSON without `showCPUModel` must decode cleanly with default `false`.
        let legacyJSON = """
        {
          "preset": "detailed",
          "metrics": ["fps", "cpu_stats"],
          "layout": "card",
          "position": "top-left",
          "fontSize": 24,
          "opacity": 70,
          "rounding": 8,
          "startHidden": false,
          "toggleHUD": "Shift_R+F12",
          "extra": ""
        }
        """
        let decoded = try JSONDecoder().decode(MangoHUDConfiguration.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.preset, .detailed)
        XCTAssertEqual(decoded.fontSize, 24)
        XCTAssertFalse(decoded.showCPUModel)
        XCTAssertTrue(decoded.configString.contains("cpu_text=CPU"))
    }

    func testDependenciesClampRangesAndRawOptionsAreLast() {
        var config = MangoHUDConfiguration(preset: .minimal)
        config.setMetric(.gpuMemClock, enabled: true)
        XCTAssertTrue(config.effectiveMetrics.contains(.gpuStats))
        XCTAssertTrue(config.effectiveMetrics.contains(.vram))
        XCTAssertTrue(config.effectiveMetrics.contains(.gpuMemClock))
        config.setMetric(.gpuStats, enabled: false)
        XCTAssertFalse(config.effectiveMetrics.contains(.gpuTemp))
        XCTAssertFalse(config.effectiveMetrics.contains(.vram))

        config.fontSize = 90
        config.opacity = 120
        config.rounding = -4
        config.extra = "font_size=31"
        XCTAssertTrue(config.configString.contains("font_size=48"))
        XCTAssertTrue(config.configString.contains("background_alpha=1.00"))
        XCTAssertTrue(config.configString.contains("round_corners=0"))
        XCTAssertTrue(config.configString.hasSuffix("font_size=31"))
    }

    func testLaunchPriorityAndLayerListsKeepExistingPaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = root.appendingPathComponent("Resources")
        let explicit = resources.appendingPathComponent("layers/mangohud/explicit_layer.d")
        try FileManager.default.createDirectory(at: explicit, withIntermediateDirectories: true)
        try Data("layer".utf8).write(to: explicit.appendingPathComponent("libMangoHud.dylib"))
        let json = try JSONSerialization.data(withJSONObject: ["layer": [
            "name": MangoHUDComponent.layerName, "library_path": "./libMangoHud.dylib"
        ]])
        try json.write(to: explicit.appendingPathComponent("MangoHud.x86_64.json"))
        let component = MangoHUDComponent(resourcesDirectory: resources, supportDirectory: root)

        var env = ["VK_ADD_LAYER_PATH": "/custom:/accel:/custom", "VK_INSTANCE_LAYERS": "VK_LAYER_CUSTOM"]
        let managedConf = root.appendingPathComponent("Config/MangoHud.conf")
        HUDLayerEnvironment.apply(
            HUDLaunchSettings(backend: .mangohud, mango: MangoHUDConfiguration(preset: .detailed)),
            accelVKDir: "/accel", to: &env, component: component, managedConfigFileURL: managedConf
        )
        XCTAssertEqual(env["VK_ADD_LAYER_PATH"], "/custom:/accel:\(explicit.path)")
        XCTAssertEqual(env["VK_INSTANCE_LAYERS"], "VK_LAYER_CUSTOM:\(MangoHUDComponent.layerName)")
        XCTAssertEqual(env["MANGOHUD"], "1")
        XCTAssertNil(env["MANGOHUD_CONFIG"])
        XCTAssertEqual(env["MANGOHUD_CONFIGFILE"], managedConf.path)
        let written = try String(contentsOf: managedConf, encoding: .utf8)
        XCTAssertTrue(written.contains("no_display=0\n"))
        XCTAssertTrue(written.contains("horizontal=0\n"))
        XCTAssertTrue(written.contains("gpu_mem_clock=1\n"))

        // Global `.off` with managed config still mounts MangoHud with `no_display=1` for live toggling.
        var hiddenEnv: [String: String] = [:]
        HUDLayerEnvironment.apply(
            HUDLaunchSettings(backend: .off, mango: MangoHUDConfiguration(preset: .horizontal), useManagedConfigFile: true),
            accelVKDir: "/accel", to: &hiddenEnv, component: component, managedConfigFileURL: managedConf
        )
        XCTAssertEqual(hiddenEnv["VK_INSTANCE_LAYERS"], MangoHUDComponent.layerName)
        XCTAssertEqual(hiddenEnv["MANGOHUD"], "1")
        XCTAssertEqual(hiddenEnv["MANGOHUD_CONFIGFILE"], managedConf.path)
        XCTAssertNil(hiddenEnv["MANGOHUD_CONFIG"])
        let hiddenText = try String(contentsOf: managedConf, encoding: .utf8)
        XCTAssertTrue(hiddenText.contains("no_display=1\n"))

        // Explicit per-game static preset uses inline MANGOHUD_CONFIG without touching global config.
        var presetEnv: [String: String] = [:]
        let staticPreset = HUDLaunchSettings(backend: .mangohud).resolved(for: .mangoMinimal)
        HUDLayerEnvironment.apply(
            staticPreset,
            accelVKDir: "/accel", to: &presetEnv, component: component, managedConfigFileURL: managedConf
        )
        XCTAssertEqual(presetEnv["MANGOHUD_CONFIG"], MangoHUDConfiguration(preset: .minimal).configString)
        XCTAssertNil(presetEnv["MANGOHUD_CONFIGFILE"])

        var invalid = MangoHUDConfiguration(preset: .custom)
        invalid.setMetric(.fps, enabled: true)
        let launch = HUDLaunchSettings(backend: .mangohud, mango: invalid)
        XCTAssertEqual(launch.resolved(for: .mangoHorizontal).mango, MangoHUDConfiguration(preset: .horizontal))
        XCTAssertEqual(launch.resolved(for: .off).backend, .off)
        XCTAssertFalse(launch.resolved(for: .off).useManagedConfigFile)
        XCTAssertEqual(HUDLayerEnvironment.merge("/a:/b", "/b:/c"), "/a:/b:/c")
    }

    func testConfigFileContentSplitsExtraOptionsAndSupportsForceHidden() throws {
        var config = MangoHUDConfiguration(preset: .horizontal)
        config.extra = "fps_limit=60, custom_text=Vulmet"
        let visible = config.configFileContent(forceHidden: false)
        XCTAssertTrue(visible.contains("no_display=0\n"))
        XCTAssertTrue(visible.contains("fps_limit=60\n"))
        XCTAssertTrue(visible.contains("custom_text=Vulmet\n"))

        let hidden = config.configFileContent(forceHidden: true)
        XCTAssertTrue(hidden.contains("no_display=1\n"))
        XCTAssertFalse(hidden.contains("no_display=0\n"))
    }

    func testDefaultProcessBlacklistAndCustomOverride() {
        let defaultConfig = MangoHUDConfiguration(preset: .horizontal)
        let expectedFileLine = "blacklist=steam.exe,steamwebhelper.exe,explorer.exe,winecfg.exe,regedit.exe,uninstaller.exe,conhost.exe,services.exe,winedevice.exe\n"
        XCTAssertTrue(defaultConfig.configFileContent().contains(expectedFileLine))
        XCTAssertTrue(
            defaultConfig.configString.contains(
                "blacklist=steam.exe+steamwebhelper.exe+explorer.exe+winecfg.exe+regedit.exe+uninstaller.exe+conhost.exe+services.exe+winedevice.exe"
            )
        )

        // Custom blacklist in extra replaces default and preserves comma-separated values on one line.
        var custom = MangoHUDConfiguration(preset: .detailed)
        custom.extra = "fps_limit=60\nblacklist=launcher.exe,helper.exe"
        let customFile = custom.configFileContent()
        XCTAssertFalse(customFile.contains("steamwebhelper.exe"))
        XCTAssertTrue(customFile.contains("fps_limit=60\n"))
        XCTAssertTrue(customFile.contains("blacklist=launcher.exe,helper.exe\n"))

        // Explicit empty blacklist= clears default exclusions.
        var cleared = MangoHUDConfiguration(preset: .minimal)
        cleared.extra = "blacklist="
        let clearedFile = cleared.configFileContent()
        XCTAssertFalse(clearedFile.contains("steam.exe"))
        XCTAssertTrue(clearedFile.contains("blacklist=\n"))
    }

    func testCLIOptionsSelectBackendAndPreset() throws {
        let command = try VulmetCLICommand.parse([
            "exec", "--prefix", "DailyApps", "--exe", "/tmp/game.exe",
            "--hud-backend", "mangohud", "--hud-preset", "horizontal"
        ])
        guard case let .exec(options, _) = command else { return XCTFail("Expected exec command") }
        XCTAssertEqual(options.hudBackend, .mangohud)
        XCTAssertEqual(options.hudPreset, .horizontal)
        let resolved = options.resolvedHUD(
            global: HUDLaunchSettings(backend: .off, mango: MangoHUDConfiguration(preset: .minimal)),
            record: nil
        )
        XCTAssertEqual(resolved.backend, .mangohud)
        XCTAssertEqual(resolved.mango.preset, .horizontal)
        XCTAssertThrowsError(try VulmetCLICommand.parse([
            "exec", "--prefix", "DailyApps", "--exe", "/tmp/game.exe", "--hud", "compact",
            "--hud-preset", "horizontal"
        ]))
    }
}
