import Foundation
import XCTest
@testable import VulmetKit

final class ShaderCacheAndRetinaTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeBytes(_ string: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(string.utf8).write(to: url)
    }

    // MARK: - 1. Multi-Engine ShaderCacheManager Scanning & Cleanup

    func testScanInventoryMultiEngineCategoriesAndConditionalD3DMetal() throws {
        let tmp = try makeTempDir("shader-inv")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fm = FileManager.default
        let mesaPrimary = tmp.appendingPathComponent("caches/mesa-shader-cache", isDirectory: true)
        let mesaLegacy = tmp.appendingPathComponent("legacy/mesa_shader_cache", isDirectory: true)
        let radvBuiltin = tmp.appendingPathComponent("legacy/radv_builtin_shaders", isDirectory: true)
        let vkd3dRoot = tmp.appendingPathComponent("caches/vkd3d-proton", isDirectory: true)
        let prefixA = tmp.appendingPathComponent("prefixes/Steam", isDirectory: true)
        let prefixB = tmp.appendingPathComponent("prefixes/Games", isDirectory: true)
        let outsideDir = tmp.appendingPathComponent("outside", isDirectory: true)
        let d3dMetalRoot = tmp.appendingPathComponent("caches/shaders", isDirectory: true)

        // 1. Mesa RADV primary + legacy paths
        try writeBytes("mesa-primary-blob", to: mesaPrimary.appendingPathComponent("0a/shader1"))
        try writeBytes("legacy-mesa-blob", to: mesaLegacy.appendingPathComponent("ff/shader2"))
        try writeBytes("radv-builtin-bin", to: radvBuiltin.appendingPathComponent("part0/bin"))

        // 2. vkd3d-proton (grouped .cache + .cache.write + standalone game)
        try writeBytes("vkd3d-main", to: vkd3dRoot.appendingPathComponent("vkd3d-proton.b1-Win64-Shipping.exe.cache"))
        try writeBytes("write", to: vkd3dRoot.appendingPathComponent("vkd3d-proton.b1-Win64-Shipping.exe.cache.write"))
        try writeBytes("other-dx12", to: vkd3dRoot.appendingPathComponent("vkd3d-proton.OtherGame.exe.cache"))

        // 3. DXVK state caches inside containers + dosdevices symlink trap
        try writeBytes("dxvk-alpha", to: prefixA.appendingPathComponent("drive_c/Games/Alpha/Alpha.dxvk-cache"))
        try writeBytes("dxvk-beta-1234", to: prefixB.appendingPathComponent("drive_c/Port86Apps/Beta/Beta.dxvk-cache"))
        try writeBytes("must-not-scan", to: outsideDir.appendingPathComponent("Escape.dxvk-cache"))
        let dosDir = prefixA.appendingPathComponent("dosdevices", isDirectory: true)
        try fm.createDirectory(at: dosDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: dosDir.appendingPathComponent("z:"), withDestinationURL: outsideDir)

        let config = ShaderCacheScanConfig(
            mesaCacheRoot: mesaPrimary,
            legacyMesaCacheRoots: [mesaLegacy, radvBuiltin],
            vkd3dCacheRoot: vkd3dRoot,
            prefixRoots: [prefixA, prefixB],
            d3dMetalCacheRoot: d3dMetalRoot
        )

        // When D3DMetal directory does not exist, only 3 categories are shown.
        let invWithoutD3DMetal = ShaderCacheManager.scanInventory(config: config)
        XCTAssertEqual(invWithoutD3DMetal.categories.map(\.category), [.mesaRADV, .vkd3dProton, .dxvk])
        XCTAssertNil(invWithoutD3DMetal.summary(for: .d3dMetal))

        let mesaSummary = try XCTUnwrap(invWithoutD3DMetal.summary(for: .mesaRADV))
        XCTAssertEqual(mesaSummary.entries.count, 3)
        XCTAssertEqual(mesaSummary.entries.filter(\.isLegacy).count, 2)
        XCTAssertEqual(mesaSummary.totalFileCount, 3)
        XCTAssertEqual(mesaSummary.totalBytes, UInt64("mesa-primary-blob".utf8.count + "legacy-mesa-blob".utf8.count + "radv-builtin-bin".utf8.count))

        let vkd3dSummary = try XCTUnwrap(invWithoutD3DMetal.summary(for: .vkd3dProton))
        XCTAssertEqual(vkd3dSummary.entries.count, 2)
        let b1Entry = try XCTUnwrap(vkd3dSummary.entries.first(where: { $0.name == "b1-Win64-Shipping.exe" }))
        XCTAssertEqual(b1Entry.fileCount, 2)
        XCTAssertEqual(b1Entry.associatedPaths.count, 2)
        XCTAssertEqual(b1Entry.sizeBytes, UInt64("vkd3d-main".utf8.count + "write".utf8.count))

        let dxvkSummary = try XCTUnwrap(invWithoutD3DMetal.summary(for: .dxvk))
        XCTAssertEqual(dxvkSummary.entries.count, 2, "Must skip dosdevices/z: symlink outside prefix")
        XCTAssertEqual(Set(dxvkSummary.entries.map(\.name)), ["Alpha.dxvk-cache", "Beta.dxvk-cache"])
        XCTAssertEqual(Set(dxvkSummary.entries.compactMap(\.containerName)), ["Steam", "Games"])

        // Populate D3DMetal with non-v138 files to confirm no AIRCONV v138 hardcoding.
        try writeBytes("d3dm-v204", to: d3dMetalRoot.appendingPathComponent("MetalGame.exe/shaders_310.v204.db"))
        try writeBytes("metallib-data", to: d3dMetalRoot.appendingPathComponent("MetalGame.exe/pipelines_custom.metallib"))

        let invWithD3DMetal = ShaderCacheManager.scanInventory(config: config)
        XCTAssertEqual(invWithD3DMetal.categories.map(\.category), [.mesaRADV, .vkd3dProton, .dxvk, .d3dMetal])
        let d3dSummary = try XCTUnwrap(invWithD3DMetal.summary(for: .d3dMetal))
        XCTAssertEqual(d3dSummary.entries.count, 1)
        XCTAssertEqual(d3dSummary.entries[0].name, "MetalGame.exe")
        XCTAssertEqual(d3dSummary.entries[0].fileCount, 2)
        XCTAssertEqual(d3dSummary.totalBytes, UInt64("d3dm-v204".utf8.count + "metallib-data".utf8.count))
    }

    func testCleanSingleEntryCategoryAndCleanAllWithImmediateRescan() throws {
        let tmp = try makeTempDir("shader-clean")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let mesaPrimary = tmp.appendingPathComponent("mesa-shader-cache", isDirectory: true)
        let mesaLegacy = tmp.appendingPathComponent("mesa_shader_cache", isDirectory: true)
        let vkd3dRoot = tmp.appendingPathComponent("vkd3d-proton", isDirectory: true)
        let prefix = tmp.appendingPathComponent("PrefixA", isDirectory: true)
        let d3dRoot = tmp.appendingPathComponent("shaders", isDirectory: true)

        try writeBytes("1234567890", to: mesaPrimary.appendingPathComponent("01/a"))
        try writeBytes("12345", to: mesaLegacy.appendingPathComponent("02/b"))
        try writeBytes("vk1", to: vkd3dRoot.appendingPathComponent("vkd3d-proton.GameA.exe.cache"))
        try writeBytes("vk1w", to: vkd3dRoot.appendingPathComponent("vkd3d-proton.GameA.exe.cache.write"))
        try writeBytes("vk2", to: vkd3dRoot.appendingPathComponent("vkd3d-proton.GameB.exe.cache"))
        try writeBytes("dxvk-bytes", to: prefix.appendingPathComponent("drive_c/App/app.dxvk-cache"))
        try writeBytes("metal-bytes", to: d3dRoot.appendingPathComponent("M.exe/cache.db"))

        let config = ShaderCacheScanConfig(
            mesaCacheRoot: mesaPrimary,
            legacyMesaCacheRoots: [mesaLegacy],
            vkd3dCacheRoot: vkd3dRoot,
            prefixRoots: [prefix],
            d3dMetalCacheRoot: d3dRoot
        )

        // 1. Single-entry clean (GameA grouped .cache + .cache.write)
        let initial = ShaderCacheManager.scanInventory(config: config)
        let gameA = try XCTUnwrap(initial.summary(for: .vkd3dProton)?.entries.first(where: { $0.name == "GameA.exe" }))
        let singleRes = try ShaderCacheManager.cleanEntry(gameA, config: config)
        XCTAssertEqual(singleRes.removedCount, 2)
        XCTAssertEqual(singleRes.freedBytes, UInt64("vk1".utf8.count + "vk1w".utf8.count))

        let afterSingle = ShaderCacheManager.scanInventory(config: config)
        XCTAssertEqual(afterSingle.summary(for: .vkd3dProton)?.entries.map(\.name), ["GameB.exe"])

        // 2. Category clean (Mesa RADV cleans both primary & legacy)
        let mesaRes = try ShaderCacheManager.cleanCategory(.mesaRADV, config: config)
        XCTAssertEqual(mesaRes.freedBytes, 15)
        let afterMesa = ShaderCacheManager.scanInventory(config: config)
        XCTAssertEqual(afterMesa.summary(for: .mesaRADV)?.entries.count, 0)
        XCTAssertEqual(afterMesa.summary(for: .mesaRADV)?.totalBytes, 0)
        XCTAssertEqual(afterMesa.summary(for: .dxvk)?.entries.count, 1)

        // 3. Clean All wipes remaining categories and hides empty D3DMetal
        let allRes = try ShaderCacheManager.cleanAll(config: config)
        XCTAssertEqual(allRes.freedBytes, UInt64("vk2".utf8.count + "dxvk-bytes".utf8.count + "metal-bytes".utf8.count))
        let afterAll = ShaderCacheManager.scanInventory(config: config)
        XCTAssertEqual(afterAll.totalBytes, 0)
        XCTAssertEqual(afterAll.totalEntryCount, 0)
        XCTAssertNil(afterAll.summary(for: .d3dMetal))
    }

    func testCleanEntryRejectsOutsideAndCrossOverPaths() throws {
        let tmp = try makeTempDir("shader-guard")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let config = ShaderCacheScanConfig(
            mesaCacheRoot: tmp.appendingPathComponent("mesa", isDirectory: true),
            legacyMesaCacheRoots: [],
            vkd3dCacheRoot: tmp.appendingPathComponent("vkd3d", isDirectory: true),
            prefixRoots: [tmp.appendingPathComponent("prefix", isDirectory: true)],
            d3dMetalCacheRoot: tmp.appendingPathComponent("shaders", isDirectory: true)
        )
        let outsideItem = ShaderCacheItem(
            category: .dxvk,
            name: "escape.dxvk-cache",
            path: tmp.appendingPathComponent("elsewhere/escape.dxvk-cache").path,
            isDirectory: false,
            fileCount: 1,
            sizeBytes: 10
        )
        XCTAssertThrowsError(try ShaderCacheManager.cleanEntry(outsideItem, config: config))

        let cxItem = ShaderCacheItem(
            category: .mesaRADV,
            name: "cx",
            path: "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver",
            isDirectory: true,
            fileCount: 1,
            sizeBytes: 10
        )
        XCTAssertThrowsError(try ShaderCacheManager.cleanEntry(cxItem, config: config))
    }

    // MARK: - 2. WineLaunchEnvironment AccelVK Shader Cache & DRIRC Injection

    func testAccelVKInjectsUnifiedCacheDefaultsWithoutDatabaseModeOrQuotes() throws {
        let tmp = try makeTempDir("env-defaults")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let accelNoDrirc = tmp.appendingPathComponent("AccelVK-NoDrirc", isDirectory: true)
        try FileManager.default.createDirectory(at: accelNoDrirc, withIntermediateDirectories: true)

        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/winecx/engine",
            frameworksDir: "/opt/winecx/frameworks",
            prefixPath: "/tmp/prefix",
            accelVKDir: accelNoDrirc.path
        ))

        XCTAssertEqual(env["MESA_SHADER_CACHE_DIR"], ShaderCacheManager.defaultMesaCacheRoot().path)
        XCTAssertEqual(env["MESA_SHADER_CACHE_MAX_SIZE"], "12G")
        XCTAssertEqual(env["VKD3D_SHADER_CACHE_PATH"], ShaderCacheManager.defaultVKD3DCacheRoot().path)
        XCTAssertNil(env["MESA_DISK_CACHE_DATABASE"], "Must follow Mesa upstream default multi-file cache mode")
        XCTAssertNil(env["DRIRC_CONFIGDIR"], "Must not inject DRIRC_CONFIGDIR when drirc.d/00-radv-defaults.conf is absent")

        for key in ["MESA_SHADER_CACHE_DIR", "MESA_SHADER_CACHE_MAX_SIZE", "VKD3D_SHADER_CACHE_PATH"] {
            let val = try XCTUnwrap(env[key])
            XCTAssertFalse(val.hasPrefix("\"") || val.hasSuffix("\""), "\(key) must not wrap value in double quotes")
            XCTAssertFalse(val.hasPrefix("'") || val.hasSuffix("'"), "\(key) must not wrap value in single quotes")
        }
    }

    func testAccelVKInjectsDrircConfigDirWhenDefaultsConfExists() throws {
        let tmp = try makeTempDir("env-drirc")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let accelWithDrirc = tmp.appendingPathComponent("AccelVK-WithDrirc", isDirectory: true)
        let drircConf = accelWithDrirc.appendingPathComponent("drirc.d/00-radv-defaults.conf")
        try writeBytes("<driconf></driconf>\n", to: drircConf)

        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/prefix",
            accelVKDir: accelWithDrirc.path
        ))
        let expectedDrircDir = accelWithDrirc.appendingPathComponent("drirc.d", isDirectory: true).standardizedFileURL.path
        XCTAssertEqual(env["DRIRC_CONFIGDIR"], expectedDrircDir)
        XCTAssertFalse(expectedDrircDir.hasPrefix("\"") || expectedDrircDir.hasPrefix("'"))

        // Empty drirc.d without 00-radv-defaults.conf must NOT trigger DRIRC_CONFIGDIR.
        let accelEmptyDrirc = tmp.appendingPathComponent("AccelVK-EmptyDrirc", isDirectory: true)
        try FileManager.default.createDirectory(at: accelEmptyDrirc.appendingPathComponent("drirc.d"), withIntermediateDirectories: true)
        XCTAssertNil(WineLaunchEnvironment.resolveAccelVKDrircConfigDir(accelVKDir: accelEmptyDrirc.path))
    }

    func testAccelVKPreservesUserAndBaseEnvOverridesAndStaysScopedToAccelVK() throws {
        let tmp = try makeTempDir("env-override")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let accelWithDrirc = tmp.appendingPathComponent("AccelVK", isDirectory: true)
        try writeBytes("<driconf/>\n", to: accelWithDrirc.appendingPathComponent("drirc.d/00-radv-defaults.conf"))

        // Per-app userEnv overrides must win untouched.
        let userOverridden = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/prefix",
            accelVKDir: accelWithDrirc.path,
            userEnv: [
                "MESA_SHADER_CACHE_DIR": "/Volumes/NVMe/custom-mesa",
                "MESA_SHADER_CACHE_MAX_SIZE": "24G",
                "VKD3D_SHADER_CACHE_PATH": "/Volumes/NVMe/custom-vkd3d",
                "DRIRC_CONFIGDIR": "/Volumes/NVMe/custom-drirc",
            ]
        ))
        XCTAssertEqual(userOverridden["MESA_SHADER_CACHE_DIR"], "/Volumes/NVMe/custom-mesa")
        XCTAssertEqual(userOverridden["MESA_SHADER_CACHE_MAX_SIZE"], "24G")
        XCTAssertEqual(userOverridden["VKD3D_SHADER_CACHE_PATH"], "/Volumes/NVMe/custom-vkd3d")
        XCTAssertEqual(userOverridden["DRIRC_CONFIGDIR"], "/Volumes/NVMe/custom-drirc")
        XCTAssertNil(userOverridden["MESA_DISK_CACHE_DATABASE"])

        // Inherited baseEnv overrides must not be overwritten either.
        let baseOverridden = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/prefix",
            accelVKDir: accelWithDrirc.path,
            baseEnv: [
                "MESA_SHADER_CACHE_DIR": "/opt/host-mesa",
                "MESA_SHADER_CACHE_MAX_SIZE": "32G",
                "VKD3D_SHADER_CACHE_PATH": "/opt/host-vkd3d",
                "DRIRC_CONFIGDIR": "/opt/host-drirc",
            ]
        ))
        XCTAssertEqual(baseOverridden["MESA_SHADER_CACHE_DIR"], "/opt/host-mesa")
        XCTAssertEqual(baseOverridden["MESA_SHADER_CACHE_MAX_SIZE"], "32G")
        XCTAssertEqual(baseOverridden["VKD3D_SHADER_CACHE_PATH"], "/opt/host-vkd3d")
        XCTAssertEqual(baseOverridden["DRIRC_CONFIGDIR"], "/opt/host-drirc")

        // Non-AccelVK backend must not inject AccelVK Mesa/DRIRC defaults.
        let wineEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/prefix",
            accelVKDir: accelWithDrirc.path
        ))
        XCTAssertNil(wineEnv["MESA_SHADER_CACHE_DIR"])
        XCTAssertNil(wineEnv["MESA_SHADER_CACHE_MAX_SIZE"])
        XCTAssertNil(wineEnv["VKD3D_SHADER_CACHE_PATH"])
        XCTAssertNil(wineEnv["DRIRC_CONFIGDIR"])

        // Shortcut export & command preview include the unified cache/drirc variables.
        let exported = DesktopAppShortcutBuilder.selectExportedEnvironment(from: userOverridden)
        XCTAssertEqual(exported["MESA_SHADER_CACHE_DIR"], "/Volumes/NVMe/custom-mesa")
        XCTAssertEqual(exported["MESA_SHADER_CACHE_MAX_SIZE"], "24G")
        XCTAssertEqual(exported["VKD3D_SHADER_CACHE_PATH"], "/Volumes/NVMe/custom-vkd3d")
        XCTAssertEqual(exported["DRIRC_CONFIGDIR"], "/Volumes/NVMe/custom-drirc")

        let preview = LaunchCommandPreviewBuilder.build(
            executablePath: "/opt/wine/bin/wine",
            arguments: ["game.exe"],
            environment: userOverridden
        )
        let keys = Set(preview.environmentEntries.map(\.key))
        XCTAssertTrue(keys.contains("MESA_SHADER_CACHE_DIR"))
        XCTAssertTrue(keys.contains("MESA_SHADER_CACHE_MAX_SIZE"))
        XCTAssertTrue(keys.contains("VKD3D_SHADER_CACHE_PATH"))
        XCTAssertTrue(keys.contains("VKD3D_CONFIG"))
        XCTAssertTrue(keys.contains("DRIRC_CONFIGDIR"))
    }

    func testAccelVKInjectsVKD3DConfigAllowFLWithoutSparseAndRespectsOverrides() throws {
        let accelEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/prefix",
            accelVKDir: "/tmp/accelvk"
        ))
        XCTAssertEqual(accelEnv["VKD3D_CONFIG"], "allow_fl_without_sparse")
        XCTAssertFalse((accelEnv["VKD3D_CONFIG"] ?? "").contains("nodxr"))
        XCTAssertFalse((accelEnv["VKD3D_CONFIG"] ?? "").contains("emulate_tiled_resources"))

        // Opt-in emulateTiledResources appends emulate_tiled_resources without injecting nodxr.
        let tiledEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/prefix",
            accelVKDir: "/tmp/accelvk",
            emulateTiledResources: true
        ))
        XCTAssertEqual(tiledEnv["VKD3D_CONFIG"], "allow_fl_without_sparse,emulate_tiled_resources")
        XCTAssertFalse((tiledEnv["VKD3D_CONFIG"] ?? "").contains("nodxr"))

        // Explicit user override replaces default cleanly.
        let userCustom = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/prefix",
            accelVKDir: "/tmp/accelvk",
            userEnv: ["VKD3D_CONFIG": "nodxr,force_static_cbv"]
        ))
        XCTAssertEqual(userCustom["VKD3D_CONFIG"], "nodxr,force_static_cbv")

        // Explicit empty string opts out without being overwritten by default.
        let userOptOut = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/prefix",
            accelVKDir: "/tmp/accelvk",
            userEnv: ["VKD3D_CONFIG": ""]
        ))
        XCTAssertEqual(userOptOut["VKD3D_CONFIG"], "")

        // Inherited baseEnv override is respected when userEnv omits VKD3D_CONFIG.
        let baseOverride = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/prefix",
            accelVKDir: "/tmp/accelvk",
            baseEnv: ["VKD3D_CONFIG": "force_static_cbv"]
        ))
        XCTAssertEqual(baseOverride["VKD3D_CONFIG"], "force_static_cbv")

        // Non-AccelVK backends must never auto-inject VKD3D_CONFIG.
        for backend in [GraphicsBackendKind.wine, .d3dmetal, .dxvk, .dxmt] {
            let nonAccelEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
                backend: backend,
                wineRoot: "/opt/winecx/engine",
                prefixPath: "/tmp/prefix",
                accelVKDir: "/tmp/accelvk"
            ))
            XCTAssertNil(nonAccelEnv["VKD3D_CONFIG"], "Backend \(backend.rawValue) must not inject VKD3D_CONFIG")
        }

        // Headless registry runner must strip VKD3D_CONFIG from inherited environment.
        let cleanRegEnv = WineRegistryCommandRunner.buildCleanEnvironment(
            prefixPath: "/tmp/prefix",
            baseEnv: ["VKD3D_CONFIG": "allow_fl_without_sparse", "PATH": "/usr/bin:/bin"]
        )
        XCTAssertNil(cleanRegEnv["VKD3D_CONFIG"])

        // Desktop shortcut export & command preview preserve VKD3D_CONFIG.
        let exported = DesktopAppShortcutBuilder.selectExportedEnvironment(from: accelEnv)
        XCTAssertEqual(exported["VKD3D_CONFIG"], "allow_fl_without_sparse")
        let preview = LaunchCommandPreviewBuilder.build(
            executablePath: "/opt/wine/bin/wine",
            arguments: ["game.exe"],
            environment: accelEnv
        )
        XCTAssertEqual(
            preview.environmentEntries.first(where: { $0.key == "VKD3D_CONFIG" })?.value,
            "allow_fl_without_sparse"
        )
    }

    func testColdStartWaitForConditionPollsDeterministically() {
        var fakeNow: TimeInterval = 100.0
        var sleeps: [TimeInterval] = []
        var calls = 0

        let readyAfterRetries = WineRegistryCommandRunner.waitForCondition(
            timeoutSeconds: 2.0,
            pollIntervalSeconds: 0.25,
            now: { fakeNow },
            sleep: { dt in
                sleeps.append(dt)
                fakeNow += dt
            },
            probe: {
                calls += 1
                return calls >= 3
            }
        )
        XCTAssertTrue(readyAfterRetries.satisfied)
        XCTAssertEqual(readyAfterRetries.attempts, 3)
        XCTAssertEqual(sleeps, [0.25, 0.25])
        XCTAssertEqual(readyAfterRetries.elapsedMilliseconds, 500)

        // Bounded timeout terminates cleanly without hanging.
        var fakeNow2: TimeInterval = 200.0
        var sleeps2: [TimeInterval] = []
        let timedOut = WineRegistryCommandRunner.waitForCondition(
            timeoutSeconds: 0.6,
            pollIntervalSeconds: 0.25,
            now: { fakeNow2 },
            sleep: { dt in
                sleeps2.append(dt)
                fakeNow2 += dt
            },
            probe: { false }
        )
        XCTAssertFalse(timedOut.satisfied)
        XCTAssertEqual(timedOut.attempts, 4)
        XCTAssertEqual(sleeps2.count, 3)
        XCTAssertGreaterThanOrEqual(timedOut.elapsedMilliseconds, 600)
    }

    func testContainerAccelVKPolicyDefaultsToFalseAndPersists() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-accelvk-policy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        XCTAssertFalse(ContainerAccelVKPolicy.readEmulateTiledResources(prefixPath: tmp.path))
        ContainerAccelVKPolicy.saveEmulateTiledResources(true, prefixPath: tmp.path)
        XCTAssertTrue(ContainerAccelVKPolicy.readEmulateTiledResources(prefixPath: tmp.path))
        ContainerAccelVKPolicy.saveEmulateTiledResources(false, prefixPath: tmp.path)
        XCTAssertFalse(ContainerAccelVKPolicy.readEmulateTiledResources(prefixPath: tmp.path))
    }

    // MARK: - 3. ContainerDisplayPolicy & RetinaMode / LogPixels Sync

    func testContainerRetinaDefaultsOffAndToggleSyncsUserRegAndMetadata() throws {
        XCTAssertFalse(ContainerDisplayPolicy.defaultRetinaMode)
        XCTAssertEqual(ContainerDisplayPolicy.defaultDPI, 96)
        XCTAssertFalse(ContainerDisplayPolicy.resolveConfiguredRetinaMode(metadata: [:], userReg: ""))

        let tmp = try makeTempDir("retina-toggle")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("GamePrefix", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        try "WINE REGISTRY Version 2\n\n[Control Panel\\\\Desktop]\n\"LogPixels\"=dword:00000060\n".write(
            to: prefix.appendingPathComponent("user.reg"),
            atomically: true,
            encoding: .utf8
        )

        // Toggle ON -> writes RetinaMode="Y", LogPixels=144, and persists metadata.
        let dpiOn = ContainerDisplayPolicy.desiredDPIOnRetinaToggle(enabled: true, currentDPI: 96)
        XCTAssertEqual(dpiOn, 144)
        try WineRegistryEditor.applyRetinaMode(prefixPath: prefix.path, enabled: true, dpi: dpiOn)
        var userReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        var meta = WineFontManager.readPrefixMetadata(root: prefix)
        XCTAssertEqual(ContainerDisplayPolicy.readRawRetinaModeValue(fromUserReg: userReg), "Y")
        XCTAssertEqual(meta["retina_mode"] as? Bool, true)
        XCTAssertEqual(SteamCompat.parsePrefixDisplaySettings(userReg: userReg), SteamPrefixDisplaySettings(retinaMode: true, dpi: 144))

        // Toggle OFF -> writes RetinaMode="N", restores LogPixels=96, and persists metadata.
        let dpiOff = ContainerDisplayPolicy.desiredDPIOnRetinaToggle(enabled: false, currentDPI: 144)
        XCTAssertEqual(dpiOff, 96)
        try WineRegistryEditor.applyRetinaMode(prefixPath: prefix.path, enabled: false, dpi: dpiOff)
        userReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        meta = WineFontManager.readPrefixMetadata(root: prefix)
        XCTAssertEqual(ContainerDisplayPolicy.readRawRetinaModeValue(fromUserReg: userReg), "N")
        XCTAssertEqual(meta["retina_mode"] as? Bool, false)
        XCTAssertEqual(SteamCompat.parsePrefixDisplaySettings(userReg: userReg), SteamPrefixDisplaySettings(retinaMode: false, dpi: 96))

        // Turning OFF from 192 resets to 96; custom 120 is preserved.
        XCTAssertEqual(ContainerDisplayPolicy.desiredDPIOnRetinaToggle(enabled: false, currentDPI: 192), 96)
        XCTAssertEqual(ContainerDisplayPolicy.desiredDPIOnRetinaToggle(enabled: false, currentDPI: 120), 120)
    }

    func testSyncRetinaModeOnLaunchWritesMissingOrDriftedValueWithoutMutatingLogPixels() throws {
        let tmp = try makeTempDir("retina-launch-sync")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("LaunchPrefix", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        let userRegURL = prefix.appendingPathComponent("user.reg")
        try "WINE REGISTRY Version 2\n\n[Control Panel\\\\Desktop]\n\"LogPixels\"=dword:00000060\n".write(
            to: userRegURL,
            atomically: true,
            encoding: .utf8
        )

        // First launch on prefix lacking RetinaMode writes RetinaMode="N" and preserves LogPixels=96.
        let first = try ContainerDisplayPolicy.syncRetinaModeOnLaunch(prefixPath: prefix.path)
        XCTAssertEqual(first, ContainerDisplayLaunchSyncResult(retinaMode: false, dpi: 96, didSyncRegistry: true))
        var userReg = try String(contentsOf: userRegURL, encoding: .utf8)
        XCTAssertEqual(ContainerDisplayPolicy.readRawRetinaModeValue(fromUserReg: userReg), "N")
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(in: userReg, section: "[Control Panel\\\\Desktop]", key: "\"LogPixels\""),
            "dword:00000060"
        )

        // Second launch is an idempotent no-op.
        let second = try ContainerDisplayPolicy.syncRetinaModeOnLaunch(prefixPath: prefix.path)
        XCTAssertEqual(second, ContainerDisplayLaunchSyncResult(retinaMode: false, dpi: 96, didSyncRegistry: false))

        // If metadata says retina_mode=true but user.reg drifted to N, launch restores Y without mutating LogPixels.
        WineFontManager.updatePrefixMetadata(root: prefix, fields: ["retina_mode": true])
        let third = try ContainerDisplayPolicy.syncRetinaModeOnLaunch(prefixPath: prefix.path)
        XCTAssertEqual(third, ContainerDisplayLaunchSyncResult(retinaMode: true, dpi: 96, didSyncRegistry: true))
        userReg = try String(contentsOf: userRegURL, encoding: .utf8)
        XCTAssertEqual(ContainerDisplayPolicy.readRawRetinaModeValue(fromUserReg: userReg), "Y")
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(in: userReg, section: "[Control Panel\\\\Desktop]", key: "\"LogPixels\""),
            "dword:00000060"
        )

        // Command plan for retinaModeOnlyPlan emits only Mac Driver\RetinaMode.
        let plan = WineRegistryCommandPlan.retinaModeOnlyPlan(enabled: false)
        XCTAssertEqual(plan.wineInvocations, [
            ["reg", "add", #"HKCU\Software\Wine\Mac Driver"#, "/v", "RetinaMode", "/t", "REG_SZ", "/d", "N", "/f"],
        ])
    }

    func testSteamLaunchNeverForcesLogPixels144WhenRetinaModeOff() {
        // When RetinaMode="N", launching Steam MUST NOT force LogPixels=144/192 into container registry.
        for mode in SteamUIScaleMode.allCases {
            XCTAssertNil(
                ContainerDisplayPolicy.resolvedSteamLaunchRegistryDPI(
                    retinaEnabled: false,
                    scaleMode: mode,
                    currentPrefixDPI: 96
                ),
                "Must not force container LogPixels for mode \(mode.rawValue) when RetinaMode=N"
            )
        }

        // Steam client UI scaling env/args remain controllable independently of container LogPixels.
        let scaled = SteamCompat.resolveSteamScalingEnvironment(
            exePath: "/prefix/drive_c/Program Files (x86)/Steam/steam.exe",
            existingArgs: ["-language", "schinese"],
            existingEnv: [:],
            scaleMode: .scale1_5,
            retinaEnabled: false,
            prefixDPI: 96
        )
        XCTAssertEqual(scaled.resolvedFactor, "1.5")
        XCTAssertEqual(scaled.env["STEAM_FORCE_DESKTOPUI_SCALING"], "1.5")
        XCTAssertEqual(scaled.args, ["-language", "schinese", "-forcedesktopscaling", "1.5"])

        // When RetinaMode="Y", explicit >1.0x modes still sync DPI when different from current prefix DPI.
        XCTAssertEqual(
            ContainerDisplayPolicy.resolvedSteamLaunchRegistryDPI(retinaEnabled: true, scaleMode: .scale1_5, currentPrefixDPI: 96),
            144
        )
        XCTAssertNil(
            ContainerDisplayPolicy.resolvedSteamLaunchRegistryDPI(retinaEnabled: true, scaleMode: .scale1_5, currentPrefixDPI: 144)
        )
        XCTAssertNil(
            ContainerDisplayPolicy.resolvedSteamLaunchRegistryDPI(retinaEnabled: true, scaleMode: .scale1_0, currentPrefixDPI: 144)
        )
        XCTAssertNil(
            ContainerDisplayPolicy.resolvedSteamLaunchRegistryDPI(retinaEnabled: true, scaleMode: .auto, currentPrefixDPI: 96)
        )
    }

    // MARK: - 3. Per-Process HiDPI Mode, Presets, Output Pixel Readout & AppDefaults Sync

    func testAppHiDPIModeAndLegacyCodableBackwardsCompatibility() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for mode in AppHiDPIMode.allCases {
            let data = try encoder.encode(mode)
            let decoded = try decoder.decode(AppHiDPIMode.self, from: data)
            XCTAssertEqual(decoded, mode)
        }

        XCTAssertTrue(AppHiDPIMode.followContainer.effectiveRetinaMode(containerRetinaMode: true))
        XCTAssertFalse(AppHiDPIMode.followContainer.effectiveRetinaMode(containerRetinaMode: false))
        XCTAssertTrue(AppHiDPIMode.forceRetina.effectiveRetinaMode(containerRetinaMode: false))
        XCTAssertFalse(AppHiDPIMode.logicalScale.effectiveRetinaMode(containerRetinaMode: true))
        XCTAssertNil(AppHiDPIMode.followContainer.registryRetinaValue)
        XCTAssertEqual(AppHiDPIMode.forceRetina.registryRetinaValue, "Y")
        XCTAssertEqual(AppHiDPIMode.logicalScale.registryRetinaValue, "N")

        // Legacy SteamClientConfig JSON without `hiDPIMode` must default to `.followContainer`.
        let legacySteamJSON = """
        {
          "graphicsBackend": "accelvk",
          "arguments": "-silent",
          "locale": "zh_CN.UTF-8"
        }
        """
        let decodedSteam = try decoder.decode(SteamClientConfig.self, from: Data(legacySteamJSON.utf8))
        XCTAssertEqual(decodedSteam.hiDPIMode, .followContainer)

        var explicitSteam = decodedSteam
        explicitSteam.hiDPIMode = .forceRetina
        let roundTrippedSteam = try decoder.decode(SteamClientConfig.self, from: try encoder.encode(explicitSteam))
        XCTAssertEqual(roundTrippedSteam.hiDPIMode, .forceRetina)

        // Legacy VulmetLibraryRecord JSON without `hiDPIMode` must decode cleanly as nil.
        let legacyItemJSON = """
        {
          "id": "1CD70E8E-F178-4D1D-B974-E7E761C3AA46",
          "title": "Monster Hunter Wilds",
          "exePath": "/prefix/drive_c/Program Files (x86)/Steam/Steam.exe",
          "steamAppID": "2246340"
        }
        """
        let decodedItem = try decoder.decode(VulmetLibraryRecord.self, from: Data(legacyItemJSON.utf8))
        XCTAssertNil(decodedItem.hiDPIMode)
    }

    func testContainerDisplayPresetsAndHostDisplayMetricsFormatting() {
        XCTAssertEqual(ContainerDisplayPreset.resolve(retinaMode: true, dpi: 144), .hidpiSharp)
        XCTAssertEqual(ContainerDisplayPreset.resolve(retinaMode: false, dpi: 96), .gamePerformance)
        XCTAssertEqual(ContainerDisplayPreset.resolve(retinaMode: true, dpi: 96), .custom)
        XCTAssertEqual(ContainerDisplayPreset.resolve(retinaMode: false, dpi: 144), .custom)
        XCTAssertEqual(ContainerDisplayPreset.resolve(retinaMode: true, dpi: 192), .custom)

        XCTAssertEqual(ContainerDisplayPreset.hidpiSharp.targetSettings?.retinaMode, true)
        XCTAssertEqual(ContainerDisplayPreset.hidpiSharp.targetSettings?.dpi, 144)
        XCTAssertEqual(ContainerDisplayPreset.gamePerformance.targetSettings?.retinaMode, false)
        XCTAssertEqual(ContainerDisplayPreset.gamePerformance.targetSettings?.dpi, 96)
        XCTAssertNil(ContainerDisplayPreset.custom.targetSettings)

        // Explorer Retina coordination invariant: only needed when container=N and >=1 app forces Retina.
        XCTAssertFalse(ContainerDisplayPolicy.shouldForceExplorerRetina(containerRetinaMode: true, appModesInContainer: [.logicalScale, .forceRetina]))
        XCTAssertFalse(ContainerDisplayPolicy.shouldForceExplorerRetina(containerRetinaMode: false, appModesInContainer: [.followContainer, .logicalScale]))
        XCTAssertTrue(ContainerDisplayPolicy.shouldForceExplorerRetina(containerRetinaMode: false, appModesInContainer: [.followContainer, .forceRetina]))

        // 2x HiDPI display formatting
        let hiDPI = HostDisplayMetrics(logicalWidth: 1680, logicalHeight: 945, backingScaleFactor: 2.0)
        XCTAssertTrue(hiDPI.isHiDPI)
        XCTAssertEqual(hiDPI.physicalWidth, 3360)
        XCTAssertEqual(hiDPI.physicalHeight, 1890)

        let zhRetinaOn = ContainerDisplayPolicy.effectiveOutputSummary(metrics: hiDPI, retinaEnabled: true, isChinese: true)
        XCTAssertTrue(zhRetinaOn.contains("3360×1890"))
        let zhRetinaOff = ContainerDisplayPolicy.effectiveOutputSummary(metrics: hiDPI, retinaEnabled: false, isChinese: true)
        XCTAssertTrue(zhRetinaOff.contains("1680×945"))
        XCTAssertTrue(zhRetinaOff.contains("2×"))

        // 1x non-HiDPI display formatting
        let standard1x = HostDisplayMetrics(logicalWidth: 1920, logicalHeight: 1080, backingScaleFactor: 1.0)
        XCTAssertFalse(standard1x.isHiDPI)
        let zh1x = ContainerDisplayPolicy.effectiveOutputSummary(metrics: standard1x, retinaEnabled: false, isChinese: true)
        XCTAssertTrue(zh1x.contains("1920×1080"))
        XCTAssertTrue(zh1x.contains("1×"))
    }

    func testResolveTargetExecutablesForDirectAppSteamClientAndSteamGame() throws {
        let tmp = try makeTempDir("hidpi-exe-resolve")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("DailyApps", isDirectory: true)
        let steamRoot = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
        let steamApps = steamRoot.appendingPathComponent("steamapps", isDirectory: true)
        let gameDir = steamApps.appendingPathComponent("common/MonsterHunterWilds", isDirectory: true)
        try FileManager.default.createDirectory(at: gameDir, withIntermediateDirectories: true)

        // Minimal valid PE header (`MZ` + PE offset 0x40 + `PE\0\0`)
        var fakePE = Data(count: 128)
        fakePE[0] = 0x4d; fakePE[1] = 0x5a // MZ
        fakePE[0x3c] = 0x40
        fakePE[0x40] = 0x50; fakePE[0x41] = 0x45; fakePE[0x42] = 0x00; fakePE[0x43] = 0x00 // PE\0\0

        try fakePE.write(to: steamRoot.appendingPathComponent("Steam.exe"))
        try fakePE.write(to: gameDir.appendingPathComponent("MonsterHunterWilds.exe"))
        try fakePE.write(to: gameDir.appendingPathComponent("CrashReport.exe"))
        try fakePE.write(to: gameDir.appendingPathComponent("InstallerMessage.exe"))

        let acf = """
        "AppState"
        {
            "appid"     "2246340"
            "name"      "Monster Hunter Wilds"
            "installdir" "MonsterHunterWilds"
        }
        """
        try Data(acf.utf8).write(to: steamApps.appendingPathComponent("appmanifest_2246340.acf"))

        // 1. Steam game resolves game executable only, NEVER steam.exe / CrashReport.exe / InstallerMessage.exe.
        let gameTargets = ContainerDisplayPolicy.resolveTargetExecutableNames(
            exePath: steamRoot.appendingPathComponent("Steam.exe").path,
            steamAppID: "2246340",
            prefixPath: prefix.path
        )
        XCTAssertEqual(gameTargets, ["MonsterHunterWilds.exe"])

        // 2. Steam client entry targets steam.exe + steamwebhelper.exe.
        let steamClientTargets = ContainerDisplayPolicy.resolveTargetExecutableNames(
            exePath: "C:\\Program Files (x86)\\Steam\\Steam.exe",
            steamAppID: nil,
            prefixPath: prefix.path
        )
        XCTAssertEqual(steamClientTargets, ["steam.exe", "steamwebhelper.exe"])

        // 3. Regular standalone app targets its own exe basename.
        let regularTargets = ContainerDisplayPolicy.resolveTargetExecutableNames(
            exePath: "C:\\Games\\CyberGame\\GameMain.exe",
            steamAppID: "",
            prefixPath: prefix.path
        )
        XCTAssertEqual(regularTargets, ["GameMain.exe"])
    }

    func testAppDefaultsRetinaModeRegistrySyncAndCleanup() throws {
        let tmp = try makeTempDir("appdefaults-retina")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        try WineRegistryEditor.applyRetinaMode(prefixPath: prefix.path, enabled: true, dpi: 144)

        // 1. Apply per-app logicalScale (RetinaMode="N") for MonsterHunterWilds.exe.
        let synced = try WineRegistryEditor.syncAppRetinaMode(
            prefixPath: prefix.path,
            executableNames: ["MonsterHunterWilds.exe"],
            mode: .logicalScale,
            ensureExplorerRetina: false
        )
        XCTAssertEqual(synced, ["MonsterHunterWilds.exe"])

        let userRegURL = prefix.appendingPathComponent("user.reg")
        var userReg = try String(contentsOf: userRegURL, encoding: .utf8)
        XCTAssertEqual(ContainerDisplayPolicy.readRawRetinaModeValue(fromUserReg: userReg), "Y", "Global RetinaMode must remain Y")
        XCTAssertEqual(
            ContainerDisplayPolicy.readAppRetinaModeValue(fromUserReg: userReg, executableName: "MonsterHunterWilds.exe"),
            "N"
        )
        XCTAssertNil(
            ContainerDisplayPolicy.readAppRetinaModeValue(fromUserReg: userReg, executableName: "explorer.exe")
        )

        // 2. Apply forceRetina with ensureExplorerRetina=true (e.g. container=N hosting a forceRetina app).
        try WineRegistryEditor.syncAppRetinaMode(
            prefixPath: prefix.path,
            executableNames: ["ReaderApp.exe"],
            mode: .forceRetina,
            ensureExplorerRetina: true
        )
        userReg = try String(contentsOf: userRegURL, encoding: .utf8)
        XCTAssertEqual(
            ContainerDisplayPolicy.readAppRetinaModeValue(fromUserReg: userReg, executableName: "ReaderApp.exe"),
            "Y"
        )
        XCTAssertEqual(
            ContainerDisplayPolicy.readAppRetinaModeValue(fromUserReg: userReg, executableName: "explorer.exe"),
            "Y"
        )

        // 3. Reset back to followContainer cleans up both the app override and explorer.exe override.
        try WineRegistryEditor.syncAppRetinaMode(
            prefixPath: prefix.path,
            executableNames: ["MonsterHunterWilds.exe", "ReaderApp.exe"],
            mode: .followContainer,
            ensureExplorerRetina: false
        )
        userReg = try String(contentsOf: userRegURL, encoding: .utf8)
        XCTAssertNil(
            ContainerDisplayPolicy.readAppRetinaModeValue(fromUserReg: userReg, executableName: "MonsterHunterWilds.exe")
        )
        XCTAssertNil(
            ContainerDisplayPolicy.readAppRetinaModeValue(fromUserReg: userReg, executableName: "ReaderApp.exe")
        )
        XCTAssertNil(
            ContainerDisplayPolicy.readAppRetinaModeValue(fromUserReg: userReg, executableName: "explorer.exe")
        )
        XCTAssertEqual(ContainerDisplayPolicy.readRawRetinaModeValue(fromUserReg: userReg), "Y")

        // 4. Verify WineRegistryCommandPlan output & benign missing-delete flag.
        let addPlan = WineRegistryCommandPlan.appDefaultRetinaModePlan(
            executableNames: ["MonsterHunterWilds.exe"],
            mode: .logicalScale,
            ensureExplorerRetina: false
        )
        XCTAssertTrue(addPlan.ignoreMissingDeleteErrors)
        XCTAssertEqual(addPlan.wineInvocations, [
            ["reg", "add", #"HKCU\Software\Wine\AppDefaults\MonsterHunterWilds.exe\Mac Driver"#, "/v", "RetinaMode", "/t", "REG_SZ", "/d", "N", "/f"],
            ["reg", "delete", #"HKCU\Software\Wine\AppDefaults\explorer.exe\Mac Driver"#, "/v", "RetinaMode", "/f"],
        ])

        let deletePlan = WineRegistryCommandPlan.appDefaultRetinaModePlan(
            executableNames: ["MonsterHunterWilds.exe"],
            mode: .followContainer,
            ensureExplorerRetina: nil
        )
        XCTAssertEqual(deletePlan.wineInvocations, [
            ["reg", "delete", #"HKCU\Software\Wine\AppDefaults\MonsterHunterWilds.exe\Mac Driver"#, "/v", "RetinaMode", "/f"],
        ])
    }
}
