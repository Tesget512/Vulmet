import Foundation
import XCTest
@testable import VulmetKit

final class VulmetMigrationRegressionTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-migration-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: - UserDefaults Legacy Fallback & One-Time Migration

    func testUserDefaultsMigratesLegacyKeysAndPrefersVulmetKeys() {
        let suiteName = "org.vulmet.app.tests.migration.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to allocate isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Seed historical Port86 keys only.
        defaults.set(false, forKey: VulmetDefaults.Keys.legacyGlobalSteamAntiFlicker)
        defaults.set(SteamUIScaleMode.scale1_5.rawValue, forKey: VulmetDefaults.Keys.legacyGlobalSteamUIScale)
        defaults.set("/tmp/LegacySteamPrefix", forKey: VulmetDefaults.Keys.legacyManagedSteamPrefixPath)
        defaults.set(HUDDisplayMode.topBar.rawValue, forKey: VulmetDefaults.Keys.legacyHUDGlobalMode)
        defaults.set(HUDCorner.bottomRight.rawValue, forKey: VulmetDefaults.Keys.legacyHUDCorner)
        defaults.set(false, forKey: VulmetDefaults.Keys.legacyMenuBarEnabled)

        // First reads fall back to legacy keys and materialize the new `vulmet.*` keys.
        XCTAssertEqual(
            VulmetDefaults.bool(
                forKey: VulmetDefaults.Keys.globalSteamAntiFlicker,
                legacyKey: VulmetDefaults.Keys.legacyGlobalSteamAntiFlicker,
                defaultValue: true,
                in: defaults
            ),
            false
        )
        XCTAssertEqual(defaults.object(forKey: VulmetDefaults.Keys.globalSteamAntiFlicker) as? Bool, false)

        XCTAssertEqual(SteamUIScaleMode.load(from: defaults), .scale1_5)
        XCTAssertEqual(defaults.string(forKey: VulmetDefaults.Keys.globalSteamUIScale), "1.5")

        XCTAssertEqual(
            VulmetDefaults.string(
                forKey: VulmetDefaults.Keys.managedSteamPrefixPath,
                legacyKey: VulmetDefaults.Keys.legacyManagedSteamPrefixPath,
                in: defaults
            ),
            "/tmp/LegacySteamPrefix"
        )
        XCTAssertEqual(defaults.string(forKey: VulmetDefaults.Keys.managedSteamPrefixPath), "/tmp/LegacySteamPrefix")

        VulmetDefaults.migrateAllLegacyKeys(in: defaults)
        XCTAssertEqual(defaults.string(forKey: VulmetDefaults.Keys.hudGlobalMode), HUDDisplayMode.topBar.rawValue)
        XCTAssertEqual(defaults.string(forKey: VulmetDefaults.Keys.hudCorner), HUDCorner.bottomRight.rawValue)
        XCTAssertEqual(defaults.object(forKey: VulmetDefaults.Keys.menuBarEnabled) as? Bool, false)

        // Updating the new key must never be overwritten by the older legacy key on subsequent migrations.
        SteamUIScaleMode.scale2_0.save(to: defaults)
        VulmetDefaults.migrateAllLegacyKeys(in: defaults)
        XCTAssertEqual(SteamUIScaleMode.load(from: defaults), .scale2_0)
        XCTAssertEqual(defaults.string(forKey: VulmetDefaults.Keys.legacyGlobalSteamUIScale), "1.5")
    }

    func testMenuBarAppStorageKeyIsDotFreeAndMigratesTransitionalDottedKey() {
        XCTAssertFalse(
            VulmetDefaults.Keys.menuBarEnabled.contains("."),
            "MenuBarExtra @AppStorage key must not contain '.' to avoid SwiftUI NSUserDefaultsDidChangeNotification invalidation loops"
        )
        XCTAssertEqual(VulmetDefaults.Keys.menuBarEnabled, "vulmetMenuBarEnabled")

        let suiteName = "org.vulmet.app.tests.menubar-migration.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to allocate isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(false, forKey: VulmetDefaults.Keys.legacyDottedMenuBarEnabled)
        defaults.set(true, forKey: VulmetDefaults.Keys.legacyMenuBarEnabled)
        VulmetDefaults.migrateAllLegacyKeys(in: defaults)
        XCTAssertEqual(
            defaults.object(forKey: VulmetDefaults.Keys.menuBarEnabled) as? Bool,
            false,
            "Transitional vulmet.menuBarEnabled preference must migrate into vulmetMenuBarEnabled"
        )
    }

    // MARK: - Environment Variable Precedence

    func testEnvironmentPrecedencePrefersVulmetOverPort86() {
        let appSupport = URL(fileURLWithPath: "/Users/example/Library/Application Support", isDirectory: true)
        let preferred = VulmetPaths.supportDirectory(
            environment: [
                "VULMET_DATA_DIR": "/tmp/vulmet-primary",
                "PORT86_DATA_DIR": "/tmp/port86-legacy",
            ],
            applicationSupport: appSupport
        )
        XCTAssertEqual(preferred.path, "/tmp/vulmet-primary")

        let fallback = VulmetPaths.supportDirectory(
            environment: ["PORT86_DATA_DIR": "/tmp/port86-legacy"],
            applicationSupport: appSupport
        )
        XCTAssertEqual(fallback.path, "/tmp/port86-legacy")

        XCTAssertEqual(
            SteamArtworkResolver.extractSteamAppID(
                customEnv: ["VULMET_STEAM_APPID": "1091500", "PORT86_STEAM_APPID": "620"],
                arguments: ""
            ),
            "1091500"
        )
        XCTAssertEqual(
            SteamArtworkResolver.extractSteamAppID(
                customEnv: ["PORT86_STEAM_APPID": "620"],
                arguments: ""
            ),
            "620"
        )
    }

    // MARK: - VulmetApps & Legacy Port86Apps Compatibility

    func testVulmetAppsAndLegacyPort86AppsBroadRootAndUninstallCompatibility() throws {
        let tmp = try makeTempDir("apps-compat")
        let fm = FileManager.default
        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        let driveC = prefix.appendingPathComponent("drive_c", isDirectory: true)
        let vulmetApps = driveC.appendingPathComponent("VulmetApps", isDirectory: true)
        let legacyApps = driveC.appendingPathComponent("Port86Apps", isDirectory: true)
        try fm.createDirectory(at: vulmetApps.appendingPathComponent("SiblingMod", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: legacyApps.appendingPathComponent("LegacySibling", isDirectory: true), withIntermediateDirectories: true)

        // Minimal valid DOS/PE stub for proxy DLL scanning.
        var peStub = Data(repeating: 0, count: 128)
        peStub[0] = 0x4D; peStub[1] = 0x5A
        try peStub.write(to: vulmetApps.appendingPathComponent("TopTool.exe"))
        try peStub.write(to: vulmetApps.appendingPathComponent("SiblingMod/winhttp.dll"))
        try peStub.write(to: legacyApps.appendingPathComponent("TopLegacy.exe"))
        try peStub.write(to: legacyApps.appendingPathComponent("LegacySibling/winhttp.dll"))

        // Broad-root guard must prevent sibling proxy leakage under BOTH VulmetApps and Port86Apps.
        let fromVulmetRoot = WineLaunchEnvironment.detectAppLocalProxyOverrides(
            exePath: #"C:\VulmetApps\TopTool.exe"#,
            prefixPath: prefix.path,
            workingDir: nil
        )
        XCTAssertTrue(fromVulmetRoot.isEmpty, "VulmetApps broad root must not leak sibling proxies: \(fromVulmetRoot)")

        let fromLegacyRoot = WineLaunchEnvironment.detectAppLocalProxyOverrides(
            exePath: #"C:\Port86Apps\TopLegacy.exe"#,
            prefixPath: prefix.path,
            workingDir: nil
        )
        XCTAssertTrue(fromLegacyRoot.isEmpty, "Port86Apps broad root must not leak sibling proxies: \(fromLegacyRoot)")

        // Archive export exclude patterns must cover both VulmetApps and legacy Port86Apps.
        XCTAssertTrue(PrefixArchiveManager.exportExcludePatterns.contains("drive_c/VulmetApps"))
        XCTAssertTrue(PrefixArchiveManager.exportExcludePatterns.contains("drive_c/Port86Apps"))

        // Uninstall guard protects both root containers from deletion.
        let vulmetGuard = SoftwareUninstallGuard.validateContainerTrashDirectory(
            vulmetApps,
            inPrefix: prefix.path
        )
        XCTAssertFalse(vulmetGuard.allowed)
        let legacyGuard = SoftwareUninstallGuard.validateContainerTrashDirectory(
            legacyApps,
            inPrefix: prefix.path
        )
        XCTAssertFalse(legacyGuard.allowed)
    }

    // MARK: - VKD3D-Proton v3.2-vulmet.2 Equivalence With Existing v3.2-port86.2

    func testVKD3DProtonMigrationEquivalencePreventsRedundantRedeploy() throws {
        XCTAssertEqual(VKD3DProtonPatchInspector.bundledVersion, "v3.2-vulmet.2")
        XCTAssertEqual(VKD3DProtonPatchInspector.bundledArchiveFileName, "vkd3d-proton-v3.2-vulmet.2.tar.zst")
        XCTAssertTrue(VKD3DProtonPatchInspector.areEquivalentVersions("v3.2-port86.2", "v3.2-vulmet.2"))
        XCTAssertTrue(VKD3DProtonPatchInspector.areEquivalentVersions("v3.2-vulmet.2", "v3.2-port86.2"))
        XCTAssertFalse(VKD3DProtonPatchInspector.areEquivalentVersions("v3.2-port86.1", "v3.2-vulmet.2"))

        // Confirm bundled archive in repo Resources/layers/ is discoverable.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let repoLayers = repoRoot.appendingPathComponent("Resources/layers", isDirectory: true)
        let bundled = VKD3DProtonPatchInspector.locateBundledPatchedArchive(
            bundleResourceURL: nil,
            extraDirectories: [repoLayers.path]
        )
        XCTAssertEqual(bundled?.version, "v3.2-vulmet.2")

        // Existing prefix deployed with `v3.2-port86.2` and patched DLLs must NOT require redeploy
        // when the installed layer reports `v3.2-vulmet.2`.
        let tmp = try makeTempDir("vkd3d-equiv")
        let fm = FileManager.default
        let prefix = tmp.appendingPathComponent("DefaultApps", isDirectory: true)
        let sys32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let vkd3dX64 = tmp.appendingPathComponent("vkd3d/x64", isDirectory: true)
        try fm.createDirectory(at: sys32, withIntermediateDirectories: true)
        try fm.createDirectory(at: vkd3dX64, withIntermediateDirectories: true)

        let marker = """
        {"accelvk_version":"AccelVK-macos-x86_64","vkd3d_version":"v3.2-port86.2","dxvk_version":"v3.2.1","deployed_at":1}
        """
        try Data(marker.utf8).write(to: prefix.appendingPathComponent(".vulmet-accelvk.json"))
        let patchedDLL = Data("MZ_allow_fl_without_sparse__emulate_tiled_resources__payload".utf8)
        try patchedDLL.write(to: vkd3dX64.appendingPathComponent("d3d12core.dll"))
        try patchedDLL.write(to: sys32.appendingPathComponent("d3d12core.dll"))

        let check = AccelVKDeploymentSyncPolicy.evaluate(
            prefixPath: prefix.path,
            installedAccelVKVersion: "AccelVK-macos-x86_64",
            installedVKD3DVersion: "v3.2-vulmet.2",
            installedDXVKVersion: "v3.2.1",
            vkd3dDir: tmp.appendingPathComponent("vkd3d").path,
            dxvkDir: nil
        )
        XCTAssertFalse(check.needsRedeploy, "Existing v3.2-port86.2 deployment must be accepted smoothly: \(check.reason ?? "")")
    }

    // MARK: - Font Synthetic Names & Orphan Port86* Registry Cleanup

    func testFontCatalogUsesVulmetNamesAndPurgesOrphanPort86RegistryEntries() throws {
        let allAliases = FontCatalog.standardSansAliases
            + FontCatalog.standardSerifAliases
            + FontCatalog.standardMonoAndKRAliases
        XCTAssertFalse(allAliases.isEmpty)
        for alias in allAliases {
            XCTAssertTrue(
                alias.postScriptBase.hasPrefix("Vulmet"),
                "Expected Vulmet* postScriptBase, got \(alias.postScriptBase)"
            )
            XCTAssertFalse(alias.postScriptBase.contains("Port86"))
        }

        let tmp = try makeTempDir("fonts-orphan")
        let fm = FileManager.default
        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true), withIntermediateDirectories: true)
        let sysRegURL = prefix.appendingPathComponent("system.reg")
        let seededSysReg = """
        WINE REGISTRY Version 2

        [Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\Fonts] 1700000000
        "Port86SimHei (TrueType)"="SourceHanSansCN-Regular.ttc"
        "Port86MSYH (TrueType)"="SourceHanSansCN-Regular.ttc"
        "Arial (TrueType)"="arial.ttf"
        """
        try seededSysReg.write(to: sysRegURL, atomically: true, encoding: .utf8)

        // cleanConflictingFonts must purge orphan Port86* keys even when no font files were deleted.
        let cleanup = try WineFontManager.cleanConflictingFonts(prefixPath: prefix.path)
        XCTAssertTrue(cleanup.removedRegistryEntries.contains("Port86SimHei (TrueType)"))
        XCTAssertTrue(cleanup.removedRegistryEntries.contains("Port86MSYH (TrueType)"))
        let afterCleanup = try String(contentsOf: sysRegURL, encoding: .utf8)
        XCTAssertFalse(afterCleanup.contains("Port86SimHei"))
        XCTAssertFalse(afterCleanup.contains("Port86MSYH"))
        XCTAssertTrue(afterCleanup.contains("\"Arial (TrueType)\""))

        // Re-seed orphan key and verify applyCJKFontConfiguration(mode: "reset") also strips it.
        try seededSysReg.write(to: sysRegURL, atomically: true, encoding: .utf8)
        _ = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "reset",
            panCJKFontSource: nil
        )
        let afterReapply = try String(contentsOf: sysRegURL, encoding: .utf8)
        XCTAssertFalse(afterReapply.contains("Port86SimHei"))
        XCTAssertFalse(afterReapply.contains("Port86MSYH"))
    }

    // MARK: - CrossOver Legacy Restore, Steam Manifest, SaveBackup Root & LogNoiseFilter

    func testCrossOverRestoresLegacyPort86AndGptkBackups() throws {
        let tmp = try makeTempDir("cx-legacy")
        let fm = FileManager.default
        for legacyBackupName in CrossOverBottleManager.legacyBackupFilenames {
            let bottle = tmp.appendingPathComponent("Bottle-\(legacyBackupName)", isDirectory: true)
            try fm.createDirectory(at: bottle, withIntermediateDirectories: true)
            try "[EnvironmentVariables]\n\"CX_GRAPHICS_BACKEND\" = \"dxvk\"\n".write(
                to: bottle.appendingPathComponent("cxbottle.conf"),
                atomically: true,
                encoding: .utf8
            )
            try "[EnvironmentVariables]\n\"CX_GRAPHICS_BACKEND\" = \"d3dmetal\"\n".write(
                to: bottle.appendingPathComponent(legacyBackupName),
                atomically: true,
                encoding: .utf8
            )
            let inspected = try XCTUnwrap(CrossOverBottleManager.inspectBottle(at: bottle))
            XCTAssertTrue(inspected.backupPresent, "Should detect legacy backup \(legacyBackupName)")
            _ = try CrossOverBottleManager.restoreBottle(at: bottle)
            let restored = try String(contentsOf: bottle.appendingPathComponent("cxbottle.conf"), encoding: .utf8)
            XCTAssertTrue(restored.contains("\"d3dmetal\""))
        }
    }

    func testSteamIsolationManifestReadsLegacyPort86AndSaveBackupUsesVulmetSupportDir() throws {
        XCTAssertEqual(SteamIsolationManager.manifestRelativePath, "drive_c/Vulmet/steam-dxvk.json")
        XCTAssertEqual(SteamIsolationManager.legacyManifestRelativePath, "drive_c/Port86/steam-dxvk.json")

        let tmp = try makeTempDir("steam-manifest")
        let fm = FileManager.default
        let cefDir = tmp.appendingPathComponent("drive_c/Program Files (x86)/Steam/bin/cef/cef.win7x64", isDirectory: true)
        try fm.createDirectory(at: cefDir, withIntermediateDirectories: true)
        for dll in SteamIsolationManager.dxvkDLLNames {
            try Data("dll".utf8).write(to: cefDir.appendingPathComponent(dll))
        }
        let legacyManifest = tmp.appendingPathComponent(SteamIsolationManager.legacyManifestRelativePath)
        try fm.createDirectory(at: legacyManifest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload: [String: Any] = ["schema": 1, "cef_dirs": [cefDir.path]]
        try JSONSerialization.data(withJSONObject: payload).write(to: legacyManifest)
        XCTAssertTrue(SteamIsolationManager.isDXVKIsolated(prefixPath: tmp.path))

        XCTAssertEqual(
            SaveBackupManager.defaultBackupsRoot().path,
            VulmetPaths.supportDirectory().appendingPathComponent("SaveBackups", isDirectory: true).path
        )
        XCTAssertFalse(LogNoiseFilter.shouldSuppress(line: "vulmet_progress:1/3:running"))
        XCTAssertFalse(LogNoiseFilter.shouldSuppress(line: "port86_progress:1/3:legacy"))
    }
}
