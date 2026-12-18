import Foundation
import XCTest
@testable import VulmetKit

final class MesaOverlayHUDTests: XCTestCase {
    func testHUDDisplayModeCycleAndLegacyPersistenceMigration() throws {
        XCTAssertEqual(HUDDisplayMode.off.nextMode, .compact)
        XCTAssertEqual(HUDDisplayMode.compact.nextMode, .detailed)
        XCTAssertEqual(HUDDisplayMode.detailed.nextMode, .off)

        // Legacy raw values from older hand-rolled HUD migrate cleanly without throwing.
        XCTAssertEqual(HUDDisplayMode.fromPersisted("minimalFPS"), .compact)
        XCTAssertEqual(HUDDisplayMode.fromPersisted("topBar"), .compact)
        XCTAssertEqual(HUDDisplayMode.fromPersisted("fullCard"), .detailed)
        XCTAssertEqual(HUDDisplayMode.fromPersisted("off"), .off)

        let decodedCompact = try JSONDecoder().decode(HUDDisplayMode.self, from: Data(#""topBar""#.utf8))
        let decodedDetailed = try JSONDecoder().decode(HUDDisplayMode.self, from: Data(#""fullCard""#.utf8))
        XCTAssertEqual(decodedCompact, .compact)
        XCTAssertEqual(decodedDetailed, .detailed)

        let ovCompact = try JSONDecoder().decode(HUDOverride.self, from: Data(#""minimalFPS""#.utf8))
        let ovDetailed = try JSONDecoder().decode(HUDOverride.self, from: Data(#""fullCard""#.utf8))
        XCTAssertEqual(ovCompact, .compact)
        XCTAssertEqual(ovDetailed, .detailed)
    }

    func testMesaOverlayHUDConfigPresetsAndZeroOverheadWhenOff() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("vulmet-mesa-hud-\(UUID().uuidString)", isDirectory: true)
        let explicitDir = tmp.appendingPathComponent("explicit_layer.d", isDirectory: true)
        try fm.createDirectory(at: explicitDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        try Data("{}".utf8).write(to: explicitDir.appendingPathComponent("VkLayer_MESA_overlay.json"))

        // Off -> zero overhead, zero env vars injected
        XCTAssertNil(MesaOverlayHUDBuilder.overlayConfigString(mode: .off, corner: .topLeft))
        var offEnv: [String: String] = [:]
        XCTAssertFalse(MesaOverlayHUDBuilder.applyEnvironment(
            mode: .off,
            corner: .topLeft,
            accelVKDir: tmp.path,
            to: &offEnv
        ))
        XCTAssertNil(offEnv["VK_INSTANCE_LAYERS"])
        XCTAssertNil(offEnv["VK_ADD_LAYER_PATH"])
        XCTAssertNil(offEnv["VK_LAYER_MESA_OVERLAY_CONFIG"])

        // Compact -> FPS + frame_timing, no device/format clutter
        var compactEnv: [String: String] = [:]
        XCTAssertTrue(MesaOverlayHUDBuilder.applyEnvironment(
            mode: .compact,
            corner: .topRight,
            accelVKDir: tmp.path,
            to: &compactEnv
        ))
        XCTAssertEqual(compactEnv["VK_ADD_LAYER_PATH"], explicitDir.path)
        XCTAssertEqual(compactEnv["VK_INSTANCE_LAYERS"], "VK_LAYER_MESA_overlay")
        let compactCfg = compactEnv["VK_LAYER_MESA_OVERLAY_CONFIG"] ?? ""
        XCTAssertTrue(compactCfg.contains("fps=1"))
        XCTAssertTrue(compactCfg.contains("frame_timing=1"))
        XCTAssertTrue(compactCfg.contains("device=0"))
        XCTAssertTrue(compactCfg.contains("position=top-right"))

        // Detailed -> device + format + submit + draw + gpu_timing
        var detailedEnv: [String: String] = [:]
        XCTAssertTrue(MesaOverlayHUDBuilder.applyEnvironment(
            mode: .detailed,
            corner: .bottomLeft,
            accelVKDir: tmp.path,
            to: &detailedEnv
        ))
        let detailedCfg = detailedEnv["VK_LAYER_MESA_OVERLAY_CONFIG"] ?? ""
        XCTAssertTrue(detailedCfg.contains("device=1"))
        XCTAssertTrue(detailedCfg.contains("format=1"))
        XCTAssertTrue(detailedCfg.contains("submit=1"))
        XCTAssertTrue(detailedCfg.contains("draw=1"))
        XCTAssertTrue(detailedCfg.contains("gpu_timing=1"))
        XCTAssertTrue(detailedCfg.contains("position=bottom-left"))
    }

    func testMesaOverlayRespectsExistingLayersAndUserOverrideConfig() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("vulmet-mesa-hud-user-\(UUID().uuidString)", isDirectory: true)
        let explicitDir = tmp.appendingPathComponent("explicit_layer.d", isDirectory: true)
        try fm.createDirectory(at: explicitDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        try Data("{}".utf8).write(to: explicitDir.appendingPathComponent("VkLayer_MESA_overlay.json"))

        var env: [String: String] = [:]
        let userEnv = [
            "VK_INSTANCE_LAYERS": "VK_LAYER_CUSTOM_test",
            "VK_ADD_LAYER_PATH": "/opt/custom/layers",
            "VK_LAYER_MESA_OVERLAY_CONFIG": "fps=1,position=bottom-right",
        ]
        XCTAssertTrue(MesaOverlayHUDBuilder.applyEnvironment(
            mode: .compact,
            corner: .topLeft,
            accelVKDir: tmp.path,
            to: &env,
            userEnv: userEnv
        ))
        XCTAssertEqual(env["VK_INSTANCE_LAYERS"], "VK_LAYER_CUSTOM_test:VK_LAYER_MESA_overlay")
        XCTAssertEqual(env["VK_ADD_LAYER_PATH"], "/opt/custom/layers:\(explicitDir.path)")
        XCTAssertNil(env["VK_LAYER_MESA_OVERLAY_CONFIG"], "User custom config must not be overwritten")
    }

    func testLayerCatalogAlignedWithAccelVKv024() {
        XCTAssertEqual(LayerCatalog.recommendedAccelVKVersion, "v0.2.4")
        XCTAssertEqual(LayerCatalog.recommendedAccelVKArchiveName, "AccelVK-v0.2.4-macos-x86_64.tar.gz")
        XCTAssertEqual(LayerCatalog.recommendedAccelVKArchiveSHA256.count, 64)
        XCTAssertEqual(
            LayerCatalog.recommendedAccelVKArchiveSHA256,
            "08f9751fa0d8b2c36af86ecfa0abb710a4b7187a34f0bf55372aee01dffa2186"
        )
        XCTAssertTrue(LayerCatalog.recommendedAccelVKDownloadURL.contains("v0.2.4"))
    }
}
