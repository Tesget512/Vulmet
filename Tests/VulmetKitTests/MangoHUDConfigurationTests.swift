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
        HUDLayerEnvironment.apply(
            HUDLaunchSettings(backend: .mangohud, mango: MangoHUDConfiguration(preset: .detailed)),
            accelVKDir: "/accel", to: &env, component: component
        )
        XCTAssertEqual(env["VK_ADD_LAYER_PATH"], "/custom:/accel:\(explicit.path)")
        XCTAssertEqual(env["VK_INSTANCE_LAYERS"], "VK_LAYER_CUSTOM:\(MangoHUDComponent.layerName)")
        XCTAssertEqual(env["MANGOHUD"], "1")
        XCTAssertEqual(env["MANGOHUD_CONFIG"], MangoHUDConfiguration(preset: .detailed).configString)

        var invalid = MangoHUDConfiguration(preset: .custom)
        invalid.setMetric(.fps, enabled: true)
        let launch = HUDLaunchSettings(backend: .mangohud, mango: invalid)
        XCTAssertEqual(launch.resolved(for: .mangoHorizontal).mango, MangoHUDConfiguration(preset: .horizontal))
        XCTAssertEqual(launch.resolved(for: .off).backend, .off)
        XCTAssertEqual(HUDLayerEnvironment.merge("/a:/b", "/b:/c"), "/a:/b:/c")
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
