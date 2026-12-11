import Foundation
import XCTest
@testable import VulmetKit

final class GraphicsProbeAndAudioHealthTests: XCTestCase {
    private func makeTempDir(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-gfxprobe-test-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testParseMarkedProbeOutputDecodesAllSections() throws {
        let sample = """
        === Port86 Win64 Graphics & Runtime Capability Probe ===
        Windows (RtlGetVersion): 10.0.19045 (no CSD)
        Wine: 11.23 (wine-11.23)

        ---PORT86-GFX-PROBE-JSON-BEGIN---
        {
          "schemaVersion": 1,
          "os": {"ok":true,"major":10,"minor":0,"build":19045,"platformId":2,"csdVersion":"","wineVersion":"11.23","wineBuildId":"wine-11.23"},
          "environment": {
            "VKD3D_CONFIG": "allow_fl_without_sparse",
            "VKD3D_FEATURE_LEVEL": null,
            "MESA_SHADER_CACHE_DIR": "/Users/test/Library/Caches/Port86/mesa-shader-cache"
          },
          "modules": [
            {"name":"d3d12core.dll","loaded":true,"path":"C:\\\\windows\\\\system32\\\\d3d12core.dll","fileSize":5910528,"fileVersion":"10.0.19041.1","productVersion":"10.0.19041.1","fileDescription":"Direct3D 12 Runtime","companyName":"vkd3d-proton","isVkd3dProton":true,"hasAllowFlWithoutSparse":true,"isDxvk":false,"isWineBuiltin":false},
            {"name":"dxgi.dll","loaded":true,"path":"C:\\\\windows\\\\system32\\\\dxgi.dll","fileSize":5632000,"fileVersion":"10.0.17763.1","productVersion":"10.0.17763.1","fileDescription":"DXGI","companyName":"DXVK","isVkd3dProton":false,"hasAllowFlWithoutSparse":false,"isDxvk":true,"isWineBuiltin":false}
          ],
          "dxgiAdapters": [
            {"index":0,"description":"AMD Radeon RX 6700 XT","vendorId":"0x1002","deviceId":"0x73df","subSysId":"0x0","revision":0,"dedicatedVideoMemory":12616466432,"dedicatedSystemMemory":0,"sharedSystemMemory":6442450944,"flags":0,"driverVersion":"35.0.65535.65535"}
          ],
          "d3d12": {
            "available": true,
            "error": null,
            "createHResult": "0x00000000",
            "adapterIndex": 0,
            "adapterName": "AMD Radeon RX 6700 XT",
            "maxSupportedFeatureLevel": "12_1",
            "maxSupportedFeatureLevelRaw": 49408,
            "highestShaderModel": "6_8",
            "highestShaderModelRaw": 104,
            "resourceBindingTier": 3,
            "tiledResourcesTier": 0,
            "rovsSupported": true,
            "conservativeRasterizationTier": 3,
            "variableShadingRateTier": 2,
            "shadingRateImageTileSize": 8,
            "additionalShadingRatesSupported": false,
            "meshShaderTier": 0,
            "samplerFeedbackTier": 90,
            "raytracingTier": 11,
            "renderPassesTier": 0,
            "shaderCacheFlags": 15,
            "shaderCacheFlagsText": "SINGLE_PSO|LIBRARY|AUTOMATIC_INPROC_CACHE|AUTOMATIC_DISK_CACHE",
            "typedUAVLoadAdditionalFormats": true,
            "doublePrecisionFloatShaderOps": true
          },
          "vulkan": {
            "available": true,
            "error": null,
            "apiVersion": "1.4.368",
            "apiVersionRaw": 4211056,
            "vendorId": "0x1002",
            "deviceId": "0x73df",
            "deviceName": "AMD Radeon RX 6700 XT",
            "driverId": 3,
            "driverIdName": "MESA_RADV",
            "driverName": "radv",
            "driverInfo": "Mesa 27.0.0-devel",
            "deviceExtensionCount": 217,
            "sparseBinding": false,
            "sparseResidencyBuffer": false,
            "sparseResidencyImage2D": false,
            "meshShader": true,
            "taskShader": false,
            "fragmentShadingRate": true,
            "conservativeRasterization": true,
            "fragmentShaderInterlock": true,
            "rayQuery": true,
            "rayTracingPipeline": true,
            "extMeshShader": true,
            "extFragmentShadingRate": true,
            "extConservativeRasterization": true,
            "extFragmentShaderInterlock": true,
            "extRayQuery": true,
            "extRayTracingPipeline": true
          },
          "d3d11": {"available":true,"createHResult":"0x00000000","maxFeatureLevel":"11_1","error":null},
          "opengl": {"available":true,"vendor":"ATI","renderer":"AMD Radeon","version":"2.1 ATI","glslVersion":"1.20","error":null},
          "audio": {"waveOutNumDevs":6,"mmdevapiOk":true,"mmdevapiHResult":"0x00000000","activeRenderEndpoints":6,"defaultRenderEndpoint":"Speakers (Colorfly CDA M1P)","xaudio29Loaded":true,"xaudio29HasCreateExport":true,"xaudio29Ok":true,"xaudio29HResult":"0x00000000","xaudio29Path":"C:\\\\windows\\\\system32\\\\xaudio2_9.dll","xaudio27Ok":true,"xaudio27HResult":"0x00000000","error":null}
        }
        ---PORT86-GFX-PROBE-JSON-END---
        """

        let parsed = try GraphicsProbeLocator.parseOutput(sample)
        XCTAssertEqual(parsed.report.schemaVersion, 1)
        XCTAssertEqual(parsed.report.d3d12.maxSupportedFeatureLevel, "12_1")
        XCTAssertEqual(parsed.report.d3d12.highestShaderModel, "6_8")
        XCTAssertEqual(parsed.report.d3d12.resourceBindingTier, 3)
        XCTAssertEqual(parsed.report.d3d12.tiledResourcesTier, 0)
        XCTAssertEqual(parsed.report.d3d12.raytracingTier, 11)
        XCTAssertEqual(parsed.report.vulkan.deviceExtensionCount, 217)
        XCTAssertEqual(parsed.report.vulkan.meshShader, true)
        XCTAssertEqual(parsed.report.vulkan.taskShader, false)
        XCTAssertEqual(parsed.report.modules.first?.hasAllowFlWithoutSparse, true)
        XCTAssertEqual(parsed.report.modules.last?.isDxvk, true)
        XCTAssertEqual(parsed.report.audio.xaudio29Ok, true)
        XCTAssertEqual(parsed.report.audio.xaudio27Ok, true)
        XCTAssertTrue(parsed.summaryText.contains("Port86 Win64 Graphics"))
    }

    func testGraphicsProbeLocatorPrefersBundledOverSupportTools() throws {
        let tmp = try makeTempDir("locator")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let bundleRes = tmp.appendingPathComponent("App.app/Contents/Resources", isDirectory: true)
        let bundleTools = bundleRes.appendingPathComponent("tools", isDirectory: true)
        let supportDir = tmp.appendingPathComponent("Support", isDirectory: true)
        let supportTools = supportDir.appendingPathComponent("Tools", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleTools, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportTools, withIntermediateDirectories: true)

        let bundledExe = bundleTools.appendingPathComponent(GraphicsProbeLocator.binaryFileName)
        let supportExe = supportTools.appendingPathComponent(GraphicsProbeLocator.binaryFileName)
        try Data("MZ".utf8).write(to: supportExe)

        let locatedSupport = try GraphicsProbeLocator.locate(supportDir: supportDir, bundleResourceURL: bundleRes)
        XCTAssertEqual(locatedSupport, supportExe.path)

        try Data("MZ".utf8).write(to: bundledExe)
        let locatedBundled = try GraphicsProbeLocator.locate(supportDir: supportDir, bundleResourceURL: bundleRes)
        XCTAssertEqual(locatedBundled, bundledExe.path)
    }

    func testAccelVKDeploymentSyncPolicyDetectsVersionAndSizeDrift() throws {
        let tmp = try makeTempDir("sync")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        let sys32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let vkd3dDir = tmp.appendingPathComponent("vkd3d/x64", isDirectory: true)
        let dxvkDir = tmp.appendingPathComponent("dxvk/x64", isDirectory: true)
        try FileManager.default.createDirectory(at: sys32, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: vkd3dDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dxvkDir, withIntermediateDirectories: true)

        try Data(repeating: 0xAA, count: 128).write(to: vkd3dDir.appendingPathComponent("d3d12core.dll"))
        try Data(repeating: 0xBB, count: 256).write(to: dxvkDir.appendingPathComponent("d3d11.dll"))

        // 1. Missing marker -> needs redeploy
        let missing = AccelVKDeploymentSyncPolicy.evaluate(
            prefixPath: prefix.path,
            installedAccelVKVersion: "b918923",
            installedVKD3DVersion: "v3.2-port86.1",
            installedDXVKVersion: "v3.2",
            vkd3dDir: tmp.appendingPathComponent("vkd3d").path,
            dxvkDir: tmp.appendingPathComponent("dxvk").path
        )
        XCTAssertTrue(missing.needsRedeploy)
        XCTAssertEqual(missing.reason, "missing_marker")

        // 2. Old marker version -> needs redeploy
        let staleMarker = """
        {"accelvk_version":"v0.1.0","vkd3d_version":"v3.2","dxvk_version":"v3.2","deployed_at":1}
        """
        try Data(staleMarker.utf8).write(to: prefix.appendingPathComponent(".port86-accelvk.json"))
        let versionDrift = AccelVKDeploymentSyncPolicy.evaluate(
            prefixPath: prefix.path,
            installedAccelVKVersion: "b918923",
            installedVKD3DVersion: "v3.2-port86.1",
            installedDXVKVersion: "v3.2",
            vkd3dDir: tmp.appendingPathComponent("vkd3d").path,
            dxvkDir: tmp.appendingPathComponent("dxvk").path
        )
        XCTAssertTrue(versionDrift.needsRedeploy)
        XCTAssertTrue(versionDrift.reason?.contains("vkd3d_version_changed") == true)

        // 3. Matching marker but missing/mismatched DLL size -> needs redeploy
        let currentMarker = """
        {"accelvk_version":"b918923","vkd3d_version":"v3.2-port86.1","dxvk_version":"v3.2","deployed_at":2}
        """
        try Data(currentMarker.utf8).write(to: prefix.appendingPathComponent(".port86-accelvk.json"))
        try Data(repeating: 0xCC, count: 64).write(to: sys32.appendingPathComponent("d3d12core.dll"))
        try Data(repeating: 0xBB, count: 256).write(to: sys32.appendingPathComponent("d3d11.dll"))
        let sizeDrift = AccelVKDeploymentSyncPolicy.evaluate(
            prefixPath: prefix.path,
            installedAccelVKVersion: "b918923",
            installedVKD3DVersion: "v3.2-port86.1",
            installedDXVKVersion: "v3.2",
            vkd3dDir: tmp.appendingPathComponent("vkd3d").path,
            dxvkDir: tmp.appendingPathComponent("dxvk").path
        )
        XCTAssertTrue(sizeDrift.needsRedeploy)
        XCTAssertEqual(sizeDrift.reason, "d3d12core_size_mismatch")

        // 4. All synced -> no redeploy needed
        try Data(repeating: 0xAA, count: 128).write(to: sys32.appendingPathComponent("d3d12core.dll"))
        let synced = AccelVKDeploymentSyncPolicy.evaluate(
            prefixPath: prefix.path,
            installedAccelVKVersion: "b918923",
            installedVKD3DVersion: "v3.2-port86.1",
            installedDXVKVersion: "v3.2",
            vkd3dDir: tmp.appendingPathComponent("vkd3d").path,
            dxvkDir: tmp.appendingPathComponent("dxvk").path
        )
        XCTAssertFalse(synced.needsRedeploy)
        XCTAssertNil(synced.reason)
    }

    func testVKD3DProtonPatchInspectorAndSyncPolicyDetectMissingAllowFLPatch() throws {
        let tmp = try makeTempDir("vkd3d-patch")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        let sys32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let vkd3dDir = tmp.appendingPathComponent("vkd3d/x64", isDirectory: true)
        let bundleLayers = tmp.appendingPathComponent("BundleRes/layers", isDirectory: true)
        try FileManager.default.createDirectory(at: sys32, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: vkd3dDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundleLayers, withIntermediateDirectories: true)

        // Same size (64 bytes), but source carries allow_fl_without_sparse while prefix DLL does not.
        let patchedBytes = Data("MZ_HEADER__allow_fl_without_sparse__PADDING_0123456789ABCDEF0123".utf8)
        let unpatchedBytes = Data("MZ_HEADER__upstream_vkd3d_proton____PADDING_0123456789ABCDEF0123".utf8)
        XCTAssertEqual(patchedBytes.count, unpatchedBytes.count)

        let srcCore = vkd3dDir.appendingPathComponent("d3d12core.dll")
        let dstCore = sys32.appendingPathComponent("d3d12core.dll")
        try patchedBytes.write(to: srcCore)
        try unpatchedBytes.write(to: dstCore)

        XCTAssertTrue(VKD3DProtonPatchInspector.d3d12CoreSupportsAllowFLWithoutSparse(at: srcCore.path))
        XCTAssertFalse(VKD3DProtonPatchInspector.d3d12CoreSupportsAllowFLWithoutSparse(at: dstCore.path))
        XCTAssertTrue(VKD3DProtonPatchInspector.layerSupportsAllowFLWithoutSparse(layerDir: tmp.appendingPathComponent("vkd3d").path))

        let marker = """
        {"accelvk_version":"b918923","vkd3d_version":"v3.2-port86.1","dxvk_version":"v3.2.1","deployed_at":10}
        """
        try Data(marker.utf8).write(to: prefix.appendingPathComponent(".vulmet-accelvk.json"))

        let missingPatch = AccelVKDeploymentSyncPolicy.evaluate(
            prefixPath: prefix.path,
            installedAccelVKVersion: "b918923",
            installedVKD3DVersion: "v3.2-port86.1",
            installedDXVKVersion: "v3.2.1",
            vkd3dDir: tmp.appendingPathComponent("vkd3d").path,
            dxvkDir: nil
        )
        XCTAssertTrue(missingPatch.needsRedeploy)
        XCTAssertEqual(missingPatch.reason, "d3d12core_missing_allow_fl_without_sparse")

        // Copying patched DLL clears the redeploy requirement.
        try patchedBytes.write(to: dstCore)
        let clean = AccelVKDeploymentSyncPolicy.evaluate(
            prefixPath: prefix.path,
            installedAccelVKVersion: "b918923",
            installedVKD3DVersion: "v3.2-port86.1",
            installedDXVKVersion: "v3.2.1",
            vkd3dDir: tmp.appendingPathComponent("vkd3d").path,
            dxvkDir: nil
        )
        XCTAssertFalse(clean.needsRedeploy)
        XCTAssertNil(clean.reason)

        // Same size (64 bytes), source carries both allow_fl_without_sparse and emulate_tiled_resources,
        // while prefix DLL only carries allow_fl_without_sparse -> must trigger redeploy.
        let v2Bytes = Data("MZ_allow_fl_without_sparse__emulate_tiled_resources__0123456789A".utf8)
        let v1Bytes = Data("MZ_allow_fl_without_sparse___________________________0123456789A".utf8)
        XCTAssertEqual(v2Bytes.count, v1Bytes.count)
        try v2Bytes.write(to: srcCore)
        try v1Bytes.write(to: dstCore)
        XCTAssertTrue(VKD3DProtonPatchInspector.layerSupportsAllVulmetPatches(layerDir: tmp.appendingPathComponent("vkd3d").path))
        let missingEmulateTiled = AccelVKDeploymentSyncPolicy.evaluate(
            prefixPath: prefix.path,
            installedAccelVKVersion: "b918923",
            installedVKD3DVersion: "v3.2-port86.1",
            installedDXVKVersion: "v3.2.1",
            vkd3dDir: tmp.appendingPathComponent("vkd3d").path,
            dxvkDir: nil
        )
        XCTAssertTrue(missingEmulateTiled.needsRedeploy)
        XCTAssertEqual(missingEmulateTiled.reason, "d3d12core_missing_emulate_tiled_resources")

        try v2Bytes.write(to: dstCore)
        let cleanV2 = AccelVKDeploymentSyncPolicy.evaluate(
            prefixPath: prefix.path,
            installedAccelVKVersion: "b918923",
            installedVKD3DVersion: "v3.2-port86.1",
            installedDXVKVersion: "v3.2.1",
            vkd3dDir: tmp.appendingPathComponent("vkd3d").path,
            dxvkDir: nil
        )
        XCTAssertFalse(cleanV2.needsRedeploy)
        XCTAssertNil(cleanV2.reason)

        // Bundled patched archive discovery in bundleResourceURL/layers
        let bundledArchive = bundleLayers.appendingPathComponent(VKD3DProtonPatchInspector.bundledArchiveFileName)
        try Data("zstd-stub".utf8).write(to: bundledArchive)
        let located = VKD3DProtonPatchInspector.locateBundledPatchedArchive(
            bundleResourceURL: tmp.appendingPathComponent("BundleRes", isDirectory: true)
        )
        XCTAssertEqual(located?.url.standardizedFileURL, bundledArchive.standardizedFileURL)
        XCTAssertEqual(located?.version, VKD3DProtonPatchInspector.bundledVersion)
    }

    func testPrefixAudioHealthInspectorDetectsAndRepairsWinetricksFAudioAndDriver() throws {
        let tmp = try makeTempDir("audio-health")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let userReg = """
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\DllOverrides] 1796660844
        "*d3dcompiler_47"="native"
        "*dxgi"="native,builtin"
        "*FAudio"="native"
        "*SDL2"="native"
        "*xaudio2_7"="native"
        "*xaudio2_9"="native"
        "*x3daudio1_7"="native"
        "*xapofx1_5"="native"
        "*xactengine3_7"="native"

        [Software\\\\Wine\\\\Drivers] 1796660844
        "Audio"=""
        """
        let userRegURL = tmp.appendingPathComponent("user.reg")
        try userReg.write(to: userRegURL, atomically: true, encoding: .utf8)

        let before = PrefixAudioHealthInspector.inspect(prefixPath: tmp.path)
        XCTAssertFalse(before.isHealthy)
        XCTAssertTrue(before.hasDisabledOrInvalidDriver)
        XCTAssertEqual(before.brokenNativeAudioOverrides.count, 7)

        let repair = try PrefixAudioHealthInspector.repair(prefixPath: tmp.path)
        XCTAssertTrue(repair.didChange)
        XCTAssertTrue(repair.resetAudioDriverKey)
        XCTAssertEqual(repair.removedOverrides.count, 7)

        let after = PrefixAudioHealthInspector.inspect(prefixPath: tmp.path)
        XCTAssertTrue(after.isHealthy)
        XCTAssertFalse(after.hasDisabledOrInvalidDriver)
        XCTAssertTrue(after.brokenNativeAudioOverrides.isEmpty)

        // Verify unrelated overrides were preserved
        let updatedText = try String(contentsOf: userRegURL, encoding: .utf8)
        let remainingOverrides = WineRegistryEditor.readSectionValues(
            in: updatedText,
            section: "[Software\\\\Wine\\\\DllOverrides]"
        )
        XCTAssertEqual(remainingOverrides["*d3dcompiler_47"], "native")
        XCTAssertEqual(remainingOverrides["*dxgi"], "native,builtin")
        XCTAssertNil(remainingOverrides["*xaudio2_9"])
        XCTAssertNil(remainingOverrides["*FAudio"])
    }

    func testWinetricksPresetsExcludeBrokenFAudioVerb() {
        let standard = WinetricksCatalog.presets.first(where: { $0.id == "standard" })
        let media = WinetricksCatalog.presets.first(where: { $0.id == "media" })
        XCTAssertNotNil(standard)
        XCTAssertNotNil(media)
        XCTAssertFalse(standard?.verbs.contains("faudio") ?? true)
        XCTAssertFalse(media?.verbs.contains("faudio") ?? true)
        let faudioItem = WinetricksCatalog.items.first(where: { $0.verb == "faudio" })
        XCTAssertEqual(faudioItem?.recommended, false)
    }
}
