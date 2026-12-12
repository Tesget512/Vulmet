import Foundation
import XCTest
@testable import VulmetKit

final class Wave3GraphicsBackendTests: XCTestCase {
    private func makeTempDir(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-wave3-gfx-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeBytes(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func seedFreshPrefix(at prefix: URL, includeSys32D3D8: Bool = false) throws {
        let sys32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let syswow64 = prefix.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
        try FileManager.default.createDirectory(at: sys32, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: syswow64, withIntermediateDirectories: true)

        let allDLLs = ["d3d12.dll", "d3d12core.dll", "dxgi.dll", "d3d11.dll", "d3d10core.dll", "d3d9.dll", "d3d8.dll"]
        for dll in allDLLs {
            if dll != "d3d8.dll" || includeSys32D3D8 {
                try writeBytes("MZ_Wine builtin DLL_ORIG_64_\(dll)", to: sys32.appendingPathComponent(dll))
            }
            try writeBytes("MZ_Wine builtin DLL_ORIG_32_\(dll)", to: syswow64.appendingPathComponent(dll))
        }

        let userReg = """
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\DllOverrides] 1700000000
        "*d3dcompiler_47"="native"
        "winhttp"="n,b"
        """
        try writeBytes(userReg, to: prefix.appendingPathComponent("user.reg"))
    }

    private func seedLayers(at root: URL, tag: String, patchedVKD3D: Bool = true) throws -> (vkd3dDir: URL, dxvkDir: URL) {
        let vkd3d = root.appendingPathComponent("vkd3d-\(tag)", isDirectory: true)
        let dxvk = root.appendingPathComponent("dxvk-\(tag)", isDirectory: true)
        let patchMarkers = patchedVKD3D
            ? "allow_fl_without_sparse__emulate_tiled_resources"
            : "upstream_unpatched_vkd3d_proton_________________"

        try writeBytes("MZ_vkd3d-proton_\(tag)_x64_d3d12", to: vkd3d.appendingPathComponent("x64/d3d12.dll"))
        try writeBytes("MZ_vkd3d-proton_\(tag)_x64_\(patchMarkers)", to: vkd3d.appendingPathComponent("x64/d3d12core.dll"))
        try writeBytes("MZ_vkd3d-proton_\(tag)_x86_d3d12", to: vkd3d.appendingPathComponent("x86/d3d12.dll"))
        try writeBytes("MZ_vkd3d-proton_\(tag)_x86_\(patchMarkers)", to: vkd3d.appendingPathComponent("x86/d3d12core.dll"))

        for dll in ["dxgi.dll", "d3d11.dll", "d3d10core.dll", "d3d9.dll", "d3d8.dll"] {
            try writeBytes("MZ_DxvkAdapter_\(tag)_x64_\(dll)", to: dxvk.appendingPathComponent("x64/\(dll)"))
            try writeBytes("MZ_DxvkAdapter_\(tag)_x32_\(dll)", to: dxvk.appendingPathComponent("x32/\(dll)"))
        }
        return (vkd3d, dxvk)
    }

    // MARK: - 1. AccelVK Reversible Deploy, Backup, Redeploy, Restore & Round-Trip

    func testAccelVKDeployBackupRedeployAndRestore() throws {
        let tmp = try makeTempDir("deploy-restore")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fm = FileManager.default
        let prefix = tmp.appendingPathComponent("DailyApps", isDirectory: true)
        try seedFreshPrefix(at: prefix, includeSys32D3D8: false)
        let layersV1 = try seedLayers(at: tmp, tag: "v1")
        let layersV2 = try seedLayers(at: tmp, tag: "v2")

        let sys32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let syswow64 = prefix.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)

        // Deploy v1
        let res1 = try AccelVKPrefixDeployment.deploy(
            prefixPath: prefix.path,
            vkd3dDir: layersV1.vkd3dDir.path,
            dxvkDir: layersV1.dxvkDir.path,
            accelvkVersion: "v0.1.0",
            vkd3dVersion: "v3.2-vulmet.2",
            dxvkVersion: "v3.2.1"
        )
        XCTAssertEqual(res1.deployedCount, 14)
        XCTAssertEqual(res1.backedUpCount, 13)
        XCTAssertEqual(res1.reusedBackupCount, 0)
        XCTAssertTrue(AccelVKPrefixDeployment.hasActiveDeployment(at: prefix.path))

        // Verify backups exist for original files and NOT for system32/d3d8.dll (originally absent)
        XCTAssertTrue(fm.fileExists(atPath: sys32.appendingPathComponent("d3d11.dll.vulmet-orig").path))
        XCTAssertTrue(fm.fileExists(atPath: syswow64.appendingPathComponent("d3d8.dll.vulmet-orig").path))
        XCTAssertFalse(fm.fileExists(atPath: sys32.appendingPathComponent("d3d8.dll.vulmet-orig").path))
        XCTAssertEqual(
            try String(contentsOf: sys32.appendingPathComponent("d3d11.dll.vulmet-orig"), encoding: .utf8),
            "MZ_Wine builtin DLL_ORIG_64_d3d11.dll"
        )
        XCTAssertEqual(
            try String(contentsOf: sys32.appendingPathComponent("d3d11.dll"), encoding: .utf8),
            "MZ_DxvkAdapter_v1_x64_d3d11.dll"
        )

        // Verify manifest records hadOriginalBackup accurately
        let manifest1 = try XCTUnwrap(AccelVKPrefixDeployment.readManifest(at: prefix.path))
        XCTAssertEqual(manifest1.schemaVersion, AccelVKDeploymentManifest.currentSchemaVersion)
        XCTAssertEqual(manifest1.files.count, 14)
        let d3d8Sys32Record = try XCTUnwrap(manifest1.files.first(where: { $0.relativePath == "drive_c/windows/system32/d3d8.dll" }))
        XCTAssertFalse(d3d8Sys32Record.hadOriginalBackup)
        XCTAssertNil(d3d8Sys32Record.backupRelativePath)
        let d3d8WowRecord = try XCTUnwrap(manifest1.files.first(where: { $0.relativePath == "drive_c/windows/syswow64/d3d8.dll" }))
        XCTAssertTrue(d3d8WowRecord.hadOriginalBackup)
        XCTAssertEqual(d3d8WowRecord.backupRelativePath, "drive_c/windows/syswow64/d3d8.dll.vulmet-orig")

        // Re-deploy v2 MUST NOT overwrite `.vulmet-orig` backups and MUST NOT back up v1 `system32/d3d8.dll`
        let res2 = try AccelVKPrefixDeployment.deploy(
            prefixPath: prefix.path,
            vkd3dDir: layersV2.vkd3dDir.path,
            dxvkDir: layersV2.dxvkDir.path,
            accelvkVersion: "v0.2.0",
            vkd3dVersion: "v3.3-vulmet.1",
            dxvkVersion: "v3.3.0"
        )
        XCTAssertEqual(res2.deployedCount, 14)
        XCTAssertEqual(res2.backedUpCount, 0)
        XCTAssertEqual(res2.reusedBackupCount, 13)
        XCTAssertFalse(fm.fileExists(atPath: sys32.appendingPathComponent("d3d8.dll.vulmet-orig").path))
        XCTAssertEqual(
            try String(contentsOf: sys32.appendingPathComponent("d3d11.dll.vulmet-orig"), encoding: .utf8),
            "MZ_Wine builtin DLL_ORIG_64_d3d11.dll",
            "Re-deploy must never clobber the original Wine backup"
        )
        XCTAssertEqual(
            try String(contentsOf: sys32.appendingPathComponent("d3d11.dll"), encoding: .utf8),
            "MZ_DxvkAdapter_v2_x64_d3d11.dll"
        )

        // Restore prefix: originals return byte-for-byte, newly added system32/d3d8.dll is deleted,
        // manifest + legacy marker removed, managed DllOverrides cleared while user overrides stay intact.
        let restored = try AccelVKPrefixDeployment.restorePrefix(at: prefix.path)
        XCTAssertTrue(restored.didChange)
        XCTAssertEqual(restored.restoredFromBackupCount, 13)
        XCTAssertEqual(restored.removedDeployedCount, 1)
        XCTAssertTrue(restored.removedManifest)
        XCTAssertEqual(Set(restored.removedOverrides.map { $0.lowercased() }), Set(AccelVKPrefixDeployment.managedOverrideStems))
        XCTAssertFalse(AccelVKPrefixDeployment.hasActiveDeployment(at: prefix.path))
        XCTAssertNil(AccelVKPrefixDeployment.readManifest(at: prefix.path))
        XCTAssertFalse(fm.fileExists(atPath: prefix.appendingPathComponent(".vulmet-accelvk.json").path))
        XCTAssertFalse(fm.fileExists(atPath: sys32.appendingPathComponent("d3d8.dll").path))
        XCTAssertFalse(fm.fileExists(atPath: sys32.appendingPathComponent("d3d11.dll.vulmet-orig").path))
        XCTAssertEqual(
            try String(contentsOf: sys32.appendingPathComponent("d3d11.dll"), encoding: .utf8),
            "MZ_Wine builtin DLL_ORIG_64_d3d11.dll"
        )
        XCTAssertEqual(
            try String(contentsOf: syswow64.appendingPathComponent("d3d8.dll"), encoding: .utf8),
            "MZ_Wine builtin DLL_ORIG_32_d3d8.dll"
        )

        let remainingOverrides = WineLaunchEnvironment.readPrefixRegistryDLLOverrides(prefixPath: prefix.path)
        XCTAssertEqual(remainingOverrides["d3dcompiler_47"], "native")
        XCTAssertEqual(remainingOverrides["winhttp"], "n,b")
        for stem in AccelVKPrefixDeployment.managedOverrideStems {
            XCTAssertNil(remainingOverrides[stem], "Managed override \(stem) should be removed on restore")
        }
    }

    func testAccelVKRoundTripAcrossD3DMetalAndWineSwitches() throws {
        let tmp = try makeTempDir("roundtrip")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("SharedPrefix", isDirectory: true)
        try seedFreshPrefix(at: prefix, includeSys32D3D8: false)
        let layers = try seedLayers(at: tmp, tag: "rt")
        let sys32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)

        for cycle in 1...3 {
            // Deploy for .accelvk
            _ = try AccelVKPrefixDeployment.deploy(
                prefixPath: prefix.path,
                vkd3dDir: layers.vkd3dDir.path,
                dxvkDir: layers.dxvkDir.path,
                accelvkVersion: "v0.1.0",
                vkd3dVersion: "v3.2-vulmet.2",
                dxvkVersion: "v3.2.1"
            )
            let synced = AccelVKDeploymentSyncPolicy.evaluate(
                prefixPath: prefix.path,
                installedAccelVKVersion: "v0.1.0",
                installedVKD3DVersion: "v3.2-vulmet.2",
                installedDXVKVersion: "v3.2.1",
                vkd3dDir: layers.vkd3dDir.path,
                dxvkDir: layers.dxvkDir.path,
                requireManifest: true,
                verifyRegistryOverrides: true
            )
            XCTAssertFalse(synced.needsRedeploy, "Cycle \(cycle): expected synced state, got \(synced.reason ?? "")")

            // Restore before switching to .d3dmetal / .wine
            let restored = try AccelVKPrefixDeployment.restorePrefix(at: prefix.path)
            XCTAssertTrue(restored.didChange)
            XCTAssertEqual(restored.restoredFromBackupCount, 13)
            XCTAssertEqual(restored.removedDeployedCount, 1)
            XCTAssertEqual(
                try String(contentsOf: sys32.appendingPathComponent("d3d12core.dll"), encoding: .utf8),
                "MZ_Wine builtin DLL_ORIG_64_d3d12core.dll"
            )
            XCTAssertFalse(FileManager.default.fileExists(atPath: sys32.appendingPathComponent("d3d8.dll").path))

            // Sync policy must now detect AccelVK is not deployed so next .accelvk launch redeploys cleanly
            let afterRestore = AccelVKDeploymentSyncPolicy.evaluate(
                prefixPath: prefix.path,
                installedAccelVKVersion: "v0.1.0",
                installedVKD3DVersion: "v3.2-vulmet.2",
                installedDXVKVersion: "v3.2.1",
                vkd3dDir: layers.vkd3dDir.path,
                dxvkDir: layers.dxvkDir.path,
                requireManifest: true,
                verifyRegistryOverrides: true
            )
            XCTAssertTrue(afterRestore.needsRedeploy)
            XCTAssertEqual(afterRestore.reason, "missing_manifest")
        }
    }

    func testRestoreHandlesOrphanBackupsAndLegacyPreManifestPrefix() throws {
        let tmp = try makeTempDir("legacy-orphan")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fm = FileManager.default
        let prefix = tmp.appendingPathComponent("LegacyPrefix", isDirectory: true)
        let sys32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        try fm.createDirectory(at: sys32, withIntermediateDirectories: true)

        // Simulate pre-Wave-3 prefix: legacy marker, non-builtin DXVK d3d11.dll (no backup), plus one orphan backup
        try writeBytes("{\"accelvk_version\":\"v0.1.0\",\"vkd3d_version\":\"v3.2\",\"dxvk_version\":\"v3.2\",\"deployed_at\":1}", to: prefix.appendingPathComponent(".vulmet-accelvk.json"))
        try writeBytes("MZ_DxvkAdapter_legacy_d3d11", to: sys32.appendingPathComponent("d3d11.dll"))
        try writeBytes("MZ_Wine builtin DLL_stock_d3d9", to: sys32.appendingPathComponent("d3d9.dll"))
        try writeBytes("MZ_vkd3d_active_d3d12", to: sys32.appendingPathComponent("d3d12.dll"))
        try writeBytes("MZ_Wine builtin DLL_orig_d3d12", to: sys32.appendingPathComponent("d3d12.dll.vulmet-orig"))

        XCTAssertTrue(AccelVKPrefixDeployment.hasActiveDeployment(at: prefix.path))
        let res = try AccelVKPrefixDeployment.restorePrefix(at: prefix.path)
        XCTAssertTrue(res.didChange)
        XCTAssertEqual(res.restoredFromBackupCount, 1)
        XCTAssertEqual(res.removedDeployedCount, 1)
        XCTAssertEqual(
            try String(contentsOf: sys32.appendingPathComponent("d3d12.dll"), encoding: .utf8),
            "MZ_Wine builtin DLL_orig_d3d12"
        )
        XCTAssertFalse(fm.fileExists(atPath: sys32.appendingPathComponent("d3d11.dll").path))
        XCTAssertTrue(fm.fileExists(atPath: sys32.appendingPathComponent("d3d9.dll").path), "Unmodified Wine builtin DLL must be preserved")
        XCTAssertFalse(AccelVKPrefixDeployment.hasActiveDeployment(at: prefix.path))
    }

    // MARK: - 2. Retired Legacy .dxvk / .dxmt Decoding & Fallback

    func testLegacyDXVKAndDXMTDecodeTolerantlyAndFallBackCleanly() throws {
        let decodedDXVK = try JSONDecoder().decode(GraphicsBackendKind.self, from: Data("\"dxvk\"".utf8))
        let decodedDXMT = try JSONDecoder().decode(GraphicsBackendKind.self, from: Data("\"dxmt\"".utf8))
        XCTAssertEqual(decodedDXVK, .dxvk)
        XCTAssertEqual(decodedDXMT, .dxmt)

        let resWithD3DMetal = BackendCompatibility.resolve(
            containerKind: .wine,
            requested: "dxvk",
            installedLayers: ["accelvk", "dxvk", "dxmt"],
            d3dMetalAvailable: true
        )
        XCTAssertEqual(resWithD3DMetal.effective, .d3dmetal)
        XCTAssertEqual(resWithD3DMetal.allowed, [.accelvk, .d3dmetal, .wine])
        XCTAssertNotNil(resWithD3DMetal.warning)

        let resWineOnly = BackendCompatibility.resolve(
            containerKind: .wine,
            requested: "dxmt",
            installedLayers: ["dxvk", "dxmt"],
            d3dMetalAvailable: false
        )
        XCTAssertEqual(resWineOnly.effective, .wine)
        XCTAssertEqual(resWineOnly.allowed, [.wine])
        XCTAssertNotNil(resWineOnly.warning)

        // SteamCompat must NEVER auto-promote .wine to legacy .dxvk or .dxmt
        let steamNoPromo = SteamCompat.resolveEffectiveSteamBackend(
            requested: .wine,
            hasAMDRDNA: false,
            accelVKInstalled: false,
            dxvkUpstreamInstalled: false,
            d3dMetalAvailable: false,
            dxvkInstalled: true,
            dxmtInstalled: true
        )
        XCTAssertEqual(steamNoPromo.effective, .wine)
        XCTAssertNil(steamNoPromo.promotionReason)

        // Explicitly requested legacy .dxmt/.dxvk on Steam falls back safely
        let steamLegacyFallback = SteamCompat.resolveEffectiveSteamBackend(
            requested: .dxmt,
            hasAMDRDNA: true,
            accelVKInstalled: true,
            dxvkUpstreamInstalled: true,
            d3dMetalAvailable: true,
            dxvkInstalled: true,
            dxmtInstalled: true
        )
        XCTAssertEqual(steamLegacyFallback.effective, .accelvk)
        XCTAssertNotNil(steamLegacyFallback.promotionReason)
    }

    // MARK: - 3. AccelVKDeploymentSyncPolicy Full 32/64-bit, Manifest & Registry Verification

    func testSyncPolicyDetectsMissingOrModified32BitAnd64BitDLLsManifestAndOverrides() throws {
        let tmp = try makeTempDir("sync-full")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fm = FileManager.default
        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        try seedFreshPrefix(at: prefix)
        let layers = try seedLayers(at: tmp, tag: "sync")
        let sys32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let syswow64 = prefix.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)

        func evaluate() -> AccelVKDeploymentSyncCheck {
            AccelVKDeploymentSyncPolicy.evaluate(
                prefixPath: prefix.path,
                installedAccelVKVersion: "v0.1.0",
                installedVKD3DVersion: "v3.2-vulmet.2",
                installedDXVKVersion: "v3.2.1",
                vkd3dDir: layers.vkd3dDir.path,
                dxvkDir: layers.dxvkDir.path,
                requireManifest: true,
                verifyRegistryOverrides: true
            )
        }

        _ = try AccelVKPrefixDeployment.deploy(
            prefixPath: prefix.path,
            vkd3dDir: layers.vkd3dDir.path,
            dxvkDir: layers.dxvkDir.path,
            accelvkVersion: "v0.1.0",
            vkd3dVersion: "v3.2-vulmet.2",
            dxvkVersion: "v3.2.1"
        )
        XCTAssertFalse(evaluate().needsRedeploy)

        // 1. Missing 32-bit syswow64/d3d11.dll
        let wowD3D11 = syswow64.appendingPathComponent("d3d11.dll")
        let savedWowD3D11 = try Data(contentsOf: wowD3D11)
        try fm.removeItem(at: wowD3D11)
        let missingWow = evaluate()
        XCTAssertTrue(missingWow.needsRedeploy)
        XCTAssertEqual(missingWow.reason, "missing_x32_d3d11")
        try savedWowD3D11.write(to: wowD3D11)

        // 2. Modified 32-bit syswow64/d3d9.dll (same size, different bytes -> hash mismatch)
        let wowD3D9 = syswow64.appendingPathComponent("d3d9.dll")
        let savedWowD3D9 = try Data(contentsOf: wowD3D9)
        var tamperedWowD3D9 = savedWowD3D9
        tamperedWowD3D9[0] ^= 0xFF
        try tamperedWowD3D9.write(to: wowD3D9)
        let modifiedWow = evaluate()
        XCTAssertTrue(modifiedWow.needsRedeploy)
        XCTAssertEqual(modifiedWow.reason, "x32_d3d9_hash_mismatch")
        try savedWowD3D9.write(to: wowD3D9)

        // 3. Missing 64-bit d3d9.dll / d3d8.dll / dxgi.dll
        for dll in ["d3d9.dll", "d3d8.dll", "dxgi.dll"] {
            let target = sys32.appendingPathComponent(dll)
            let saved = try Data(contentsOf: target)
            try fm.removeItem(at: target)
            let check = evaluate()
            XCTAssertTrue(check.needsRedeploy, "Expected sync failure when system32/\(dll) is removed")
            try saved.write(to: target)
        }

        // 4. Version mismatch
        let verDrift = AccelVKDeploymentSyncPolicy.evaluate(
            prefixPath: prefix.path,
            installedAccelVKVersion: "v0.1.0",
            installedVKD3DVersion: "v3.2-vulmet.2",
            installedDXVKVersion: "v3.9.9",
            vkd3dDir: layers.vkd3dDir.path,
            dxvkDir: layers.dxvkDir.path,
            requireManifest: true,
            verifyRegistryOverrides: true
        )
        XCTAssertTrue(verDrift.needsRedeploy)
        XCTAssertTrue(verDrift.reason?.contains("dxvk_version_changed") == true)

        // 5. Missing registry override
        let userRegURL = prefix.appendingPathComponent("user.reg")
        let savedReg = try Data(contentsOf: userRegURL)
        try writeBytes("WINE REGISTRY Version 2\n\n[Software\\\\Wine\\\\DllOverrides] 1700000000\n\"dxgi\"=\"builtin\"\n", to: userRegURL)
        let missingReg = evaluate()
        XCTAssertTrue(missingReg.needsRedeploy)
        XCTAssertTrue(missingReg.reason?.hasPrefix("missing_registry_override(") == true)
        try savedReg.write(to: userRegURL)

        // 6. Missing manifest (even if legacy marker remains)
        try fm.removeItem(at: AccelVKPrefixDeployment.manifestURL(forPrefix: prefix.path))
        let missingManifest = evaluate()
        XCTAssertTrue(missingManifest.needsRedeploy)
        XCTAssertEqual(missingManifest.reason, "missing_manifest")
    }

    // MARK: - 4. wineModeDefaultOverrides & d3dMetalModeDefaultOverrides

    func testDefaultOverridesIncludeD3D8AndD3D9Protections() {
        let wineMap = Dictionary(uniqueKeysWithValues: WineLaunchEnvironment.wineModeDefaultOverrides)
        XCTAssertEqual(wineMap["d3d8"], "b")
        XCTAssertEqual(wineMap["d3d9"], "b")
        XCTAssertEqual(wineMap["winevulkan"], "")

        let d3dMetalMap = Dictionary(uniqueKeysWithValues: WineLaunchEnvironment.d3dMetalModeDefaultOverrides)
        XCTAssertEqual(d3dMetalMap["d3d9"], "b")
        XCTAssertEqual(d3dMetalMap["d3d8"], "b")
        XCTAssertEqual(d3dMetalMap["d3d12"], "n")
        XCTAssertEqual(d3dMetalMap["d3d11"], "n")

        let wineEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: "/opt/wine",
            prefixPath: "/tmp/pfx"
        ))
        XCTAssertTrue((wineEnv["WINEDLLOVERRIDES"] ?? "").contains("d3d8=b"))

        let d3dMetalEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .d3dmetal,
            wineRoot: "/opt/wine",
            prefixPath: "/tmp/pfx",
            d3dMetalRuntimeDir: "/opt/d3dmetal"
        ))
        let d3dOverrides = d3dMetalEnv["WINEDLLOVERRIDES"] ?? ""
        XCTAssertTrue(d3dOverrides.contains("d3d9=b"))
        XCTAssertTrue(d3dOverrides.contains("d3d8=b"))
    }

    // MARK: - 5. mergeDLLOverrides Disabled Semantics (P2-7)

    func testMergeDLLOverridesPreservesDisabledEmptyModes() {
        let disabledSingle = WineLaunchEnvironment.mergeDLLOverrides(
            defaults: [("foo", "b")],
            userMap: [:],
            existingEnvValue: "foo="
        )
        XCTAssertEqual(disabledSingle, "foo=")

        let disabledMulti = WineLaunchEnvironment.mergeDLLOverrides(
            defaults: [("d3d11", "b")],
            userMap: [:],
            existingEnvValue: "mscoree,mshtml="
        )
        XCTAssertEqual(disabledMulti, "mscoree=;mshtml=;d3d11=b")

        let mixed = WineLaunchEnvironment.mergeDLLOverrides(
            defaults: [("dxgi", "b")],
            userMap: [:],
            existingEnvValue: "foo=b,n;bar;baz="
        )
        XCTAssertEqual(mixed, "foo=b,n;bar=n;baz=;dxgi=b")
    }
}
