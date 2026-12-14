import Foundation
import XCTest
@testable import VulmetKit

final class PureSwiftCoreDecouplingTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-unit-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. DefaultEngineConfigStore

    func testDefaultEngineConfigStoreAtomicWritePreservesKeysAndSyncsLegacy() throws {
        let tmp = try makeTempDir("engine-cfg")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let supportDir = tmp.appendingPathComponent("Support", isDirectory: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

        // Seed an unrelated key in config.json to verify preservation.
        let cfgURL = DefaultEngineConfigStore.configURL(supportDir: supportDir)
        try Data("{\"theme\":\"system\"}\n".utf8).write(to: cfgURL)

        // Create a valid mock Wine engine directory.
        let wineRoot = tmp.appendingPathComponent("Engines/winecx/engine", isDirectory: true)
        let wineBin = wineRoot.appendingPathComponent("bin/wine")
        try FileManager.default.createDirectory(at: wineBin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: wineBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wineBin.path)

        let saved = try DefaultEngineConfigStore.writeDefaultWineRoot(wineRoot.path, supportDir: supportDir)
        XCTAssertEqual(saved, wineRoot.standardizedFileURL.path)
        XCTAssertEqual(DefaultEngineConfigStore.readDefaultWineRoot(supportDir: supportDir), wineRoot.standardizedFileURL.path)

        // Verify config.json kept existing keys and wrote wine_root.
        let cfgObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: cfgURL)) as? [String: Any])
        XCTAssertEqual(cfgObj["theme"] as? String, "system")
        XCTAssertEqual(cfgObj["wine_root"] as? String, wineRoot.standardizedFileURL.path)

        // Verify legacy default-engine.json fallback works even if config.json is removed.
        try FileManager.default.removeItem(at: cfgURL)
        XCTAssertEqual(DefaultEngineConfigStore.readDefaultWineRoot(supportDir: supportDir), wineRoot.standardizedFileURL.path)

        // Clearing default removes both.
        let cleared = try DefaultEngineConfigStore.writeDefaultWineRoot(nil, supportDir: supportDir)
        XCTAssertNil(cleared)
        XCTAssertNil(DefaultEngineConfigStore.readDefaultWineRoot(supportDir: supportDir))

        // Protected CrossOver bundle path is rejected.
        XCTAssertThrowsError(try DefaultEngineConfigStore.writeDefaultWineRoot(
            "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver",
            supportDir: supportDir
        ))
        // Non-existent wine root is rejected when validation is enabled.
        XCTAssertThrowsError(try DefaultEngineConfigStore.writeDefaultWineRoot(
            tmp.appendingPathComponent("MissingWine").path,
            supportDir: supportDir
        ))
    }

    // MARK: - 2. ShaderCacheManager (Scan / Clean / Export / Safe Import)

    func testShaderCacheScanCleanExportAndSafeImport() throws {
        let tmp = try makeTempDir("cache")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fm = FileManager.default
        let cacheRoot = tmp.appendingPathComponent("shaders", isDirectory: true)
        let gameA = cacheRoot.appendingPathComponent("GameA.exe", isDirectory: true)
        let gameB = cacheRoot.appendingPathComponent("GameB.exe", isDirectory: true)
        let metalArchiver = gameA.appendingPathComponent("com.apple.metal/gpuarchiver-old", isDirectory: true)
        try fm.createDirectory(at: metalArchiver, withIntermediateDirectories: true)
        try fm.createDirectory(at: gameB, withIntermediateDirectories: true)

        let v138DB = gameA.appendingPathComponent("shaders_310.v138.db")
        let v138Lib = gameA.appendingPathComponent("pipelines_310_v138_00.metallib")
        let staleDB = gameA.appendingPathComponent("shaders_310.v135.db")
        let staleLib = gameA.appendingPathComponent("pipelines_310_v135_00.metallib")
        let lockFile = gameA.appendingPathComponent("mullion.lock")
        try Data("current-db".utf8).write(to: v138DB)
        try Data("current-lib".utf8).write(to: v138Lib)
        try Data("old-db".utf8).write(to: staleDB)
        try Data("old-lib".utf8).write(to: staleLib)
        try Data("lock".utf8).write(to: lockFile)
        try Data("archiver".utf8).write(to: metalArchiver.appendingPathComponent("blob.bin"))
        try Data("game-b-db".utf8).write(to: gameB.appendingPathComponent("shaders_310.v138.db"))

        // Scan detects stale vs current accurately.
        let snap1 = ShaderCacheManager.scan(cacheRoot: cacheRoot, airconvVersion: 138)
        XCTAssertEqual(snap1.entries.count, 2)
        let entryA = try XCTUnwrap(snap1.entries.first(where: { $0.name == "GameA.exe" }))
        XCTAssertEqual(entryA.dbFiles.map(\.name), ["shaders_310.v138.db"])
        XCTAssertEqual(entryA.metallibs.map(\.name), ["pipelines_310_v138_00.metallib"])
        XCTAssertEqual(Set(entryA.staleFiles.map(\.name)), ["shaders_310.v135.db", "pipelines_310_v135_00.metallib"])
        XCTAssertEqual(entryA.gpuarchiverDirs.count, 1)

        // Clean staleOnly preserves v138 files and removes v135 + gpuarchiver dir.
        let staleClean = try ShaderCacheManager.clean(cacheRoot: cacheRoot, exe: nil, staleOnly: true, all: false, airconvVersion: 138)
        XCTAssertEqual(staleClean.removedCount, 3)
        XCTAssertTrue(fm.fileExists(atPath: v138DB.path))
        XCTAssertTrue(fm.fileExists(atPath: v138Lib.path))
        XCTAssertFalse(fm.fileExists(atPath: staleDB.path))
        XCTAssertFalse(fm.fileExists(atPath: metalArchiver.path))

        // Export GameA cache and import into GameC.
        let archiveURL = tmp.appendingPathComponent("gamea-cache.tar.gz")
        let exported = try ShaderCacheManager.exportCache(cacheRoot: cacheRoot, exe: "GameA.exe", destinationURL: archiveURL)
        XCTAssertEqual(Set(exported.exportedFiles), ["shaders_310.v138.db", "pipelines_310_v138_00.metallib"])
        XCTAssertTrue(fm.fileExists(atPath: archiveURL.path))

        let imported = try ShaderCacheManager.importCache(cacheRoot: cacheRoot, archiveURL: archiveURL, exe: "GameC.exe")
        XCTAssertEqual(Set(imported.importedFiles), ["shaders_310.v138.db", "pipelines_310_v138_00.metallib"])
        let restoredData = try Data(contentsOf: cacheRoot.appendingPathComponent("GameC.exe/shaders_310.v138.db"))
        XCTAssertEqual(restoredData, Data("current-db".utf8))

        // Clean specific exe removes only GameB.
        let exeClean = try ShaderCacheManager.clean(cacheRoot: cacheRoot, exe: "GameB.exe", staleOnly: false, all: false)
        XCTAssertGreaterThan(exeClean.removedCount, 0)
        XCTAssertFalse(fm.fileExists(atPath: gameB.path))
        XCTAssertTrue(fm.fileExists(atPath: v138DB.path))

        // Clean all keeps mullion.lock and removes everything else.
        let allClean = try ShaderCacheManager.clean(cacheRoot: cacheRoot, exe: nil, staleOnly: false, all: true)
        XCTAssertGreaterThan(allClean.removedCount, 0)
        XCTAssertTrue(fm.fileExists(atPath: lockFile.path))
        XCTAssertFalse(fm.fileExists(atPath: v138DB.path))
    }

    func testShaderCacheImportRejectsPathTraversalAndSymlinks() throws {
        let tmp = try makeTempDir("cache-sec")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fm = FileManager.default
        let cacheRoot = tmp.appendingPathComponent("shaders", isDirectory: true)
        try fm.createDirectory(at: cacheRoot, withIntermediateDirectories: true)

        // 1. Reject traversal in exe name.
        XCTAssertThrowsError(try ShaderCacheManager.validateExeName("../escape"))
        XCTAssertThrowsError(try ShaderCacheManager.sanitizeArchiveMemberPath("../evil.db"))
        XCTAssertThrowsError(try ShaderCacheManager.sanitizeArchiveMemberPath("/etc/passwd"))
        XCTAssertThrowsError(try ShaderCacheManager.sanitizeArchiveMemberPath("sub/shaders_310.v138.db"))

        // 2. Reject tar containing a symlink member.
        let stage = tmp.appendingPathComponent("bad-stage", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            atPath: stage.appendingPathComponent("shaders_310.v138.db").path,
            withDestinationPath: "/etc/hosts"
        )
        let badTar = tmp.appendingPathComponent("symlink.tar.gz")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        proc.arguments = ["-czf", badTar.path, "-C", stage.path, "shaders_310.v138.db"]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        XCTAssertThrowsError(try ShaderCacheManager.importCache(cacheRoot: cacheRoot, archiveURL: badTar, exe: "Victim.exe"))
    }

    // MARK: - 3. WineRegistryEditor (DPI / RetinaMode / Winver / DllOverrides / Templates)

    func testWineRegistryEditorUpdatesSectionsWithoutClobberingSiblings() throws {
        let tmp = try makeTempDir("registry")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("PrefixA", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        let initialUserReg = """
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\Mac Driver] 1700000000
        #time=1db000000000000
        "RetinaMode"="N"

        [Control Panel\\\\Desktop] 1700000000
        "LogPixels"=dword:00000060
        """
        try initialUserReg.write(to: prefix.appendingPathComponent("user.reg"), atomically: true, encoding: .utf8)
        try "WINE REGISTRY Version 2\n".write(to: prefix.appendingPathComponent("system.reg"), atomically: true, encoding: .utf8)

        // Apply DPI 120
        try WineRegistryEditor.applyDPI(prefixPath: prefix.path, dpi: 120)
        var ureg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        var sreg = try String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        XCTAssertEqual(WineRegistryEditor.readRegValue(in: ureg, section: "[Control Panel\\\\Desktop]", key: "\"LogPixels\""), "dword:00000078")
        XCTAssertEqual(WineRegistryEditor.readRegValue(in: sreg, section: "[System\\\\ControlSet001\\\\Hardware Profiles\\\\Current\\\\Software\\\\Fonts]", key: "\"LogPixels\""), "dword:00000078")

        // Apply RetinaMode ON (sync DPI 144)
        try WineRegistryEditor.applyRetinaMode(prefixPath: prefix.path, enabled: true, dpi: 144)
        ureg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        XCTAssertEqual(WineRegistryEditor.readRegValue(in: ureg, section: "[Software\\\\Wine\\\\Mac Driver]", key: "\"RetinaMode\""), "\"Y\"")
        XCTAssertEqual(WineRegistryEditor.readRegValue(in: ureg, section: "[Control Panel\\\\Desktop]", key: "\"LogPixels\""), "dword:00000090")

        // Apply Winver win11 (must NOT overwrite [Software\\Wine\\Mac Driver]!)
        let spec11 = try WineRegistryEditor.applyWinver(prefixPath: prefix.path, version: "win11")
        XCTAssertEqual(spec11.currentBuild, "22000")
        ureg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        sreg = try String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        XCTAssertEqual(WineRegistryEditor.readRegValue(in: ureg, section: "[Software\\\\Wine]", key: "\"Version\""), "\"win11\"")
        XCTAssertEqual(WineRegistryEditor.readRegValue(in: ureg, section: "[Software\\\\Wine\\\\Mac Driver]", key: "\"RetinaMode\""), "\"Y\"")
        XCTAssertEqual(WineRegistryEditor.parseWinver(userReg: ureg, systemReg: sreg), "win11")

        // Switch Winver to win7 and back to win10
        _ = try WineRegistryEditor.applyWinver(prefixPath: prefix.path, version: "win7")
        ureg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        sreg = try String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        XCTAssertEqual(WineRegistryEditor.parseWinver(userReg: ureg, systemReg: sreg), "win7")

        _ = try WineRegistryEditor.applyWinver(prefixPath: prefix.path, version: "win10")
        ureg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        sreg = try String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        XCTAssertEqual(WineRegistryEditor.parseWinver(userReg: ureg, systemReg: sreg), "win10")

        // Apply DLL Overrides
        let applied = try WineRegistryEditor.applyDLLOverrides(
            prefixPath: prefix.path,
            specifications: "d3d11.dll=n,b;vcruntime140=native;winevulkan="
        )
        XCTAssertEqual(applied["d3d11"], "n,b")
        XCTAssertEqual(applied["vcruntime140"], "native")
        XCTAssertEqual(applied["winevulkan"], "")
        ureg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        let overrides = WineRegistryEditor.readSectionValues(in: ureg, section: "[Software\\\\Wine\\\\DllOverrides]")
        XCTAssertEqual(overrides["d3d11"], "n,b")
        XCTAssertEqual(overrides["vcruntime140"], "native")
        XCTAssertEqual(overrides["winevulkan"], "")

        // Reject invalid DLL override spec
        XCTAssertThrowsError(try WineRegistryEditor.applyDLLOverrides(prefixPath: prefix.path, specifications: "badspec"))

        // Clean Templates directory
        let templatesDir = tmp.appendingPathComponent("Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templatesDir.appendingPathComponent("tpl1"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: templatesDir.appendingPathComponent("tpl2"), withIntermediateDirectories: true)
        let removed = try WineRegistryEditor.cleanTemplates(supportDir: tmp)
        XCTAssertEqual(removed, 2)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: templatesDir.path)
        XCTAssertTrue(remaining.isEmpty)
    }

    // MARK: - 4. WindowsAppDiscovery (Green Folder / Heuristic Exe Scan / MS-SHLLINK .lnk)

    func testGreenFolderLinkAndHeuristicExecutableScan() throws {
        let tmp = try makeTempDir("green-scan")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fm = FileManager.default
        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_c"), withIntermediateDirectories: true)

        let gameSrc = tmp.appendingPathComponent("MyAwesomeGame", isDirectory: true)
        let redistDir = gameSrc.appendingPathComponent("_CommonRedist", isDirectory: true)
        let binDir = gameSrc.appendingPathComponent("Binaries/Win64", isDirectory: true)
        try fm.createDirectory(at: redistDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        let mzHeader = Data([0x4D, 0x5A, 0x90, 0x00] + [UInt8](repeating: 0, count: 60))
        try mzHeader.write(to: gameSrc.appendingPathComponent("MyAwesomeGame.exe"))
        try mzHeader.write(to: gameSrc.appendingPathComponent("unins000.exe"))
        try mzHeader.write(to: gameSrc.appendingPathComponent("CrashHandler64.exe"))
        try mzHeader.write(to: gameSrc.appendingPathComponent("vcredist_x64.exe"))
        try mzHeader.write(to: redistDir.appendingPathComponent("DXSETUP.exe"))
        try mzHeader.write(to: binDir.appendingPathComponent("HelperTool.exe"))
        try Data("not-a-pe".utf8).write(to: gameSrc.appendingPathComponent("Fake.exe"))

        // First link creates VulmetApps/MyAwesomeGame
        let linked = try WindowsAppDiscovery.linkGreenFolder(prefixPath: prefix.path, sourceURL: gameSrc)
        XCTAssertTrue(linked.ok)
        XCTAssertEqual(linked.windowsDir, "C:\\VulmetApps\\MyAwesomeGame")
        XCTAssertEqual(linked.recommended?.name, "MyAwesomeGame.exe")
        XCTAssertEqual(linked.recommended?.windowsPath, "C:\\VulmetApps\\MyAwesomeGame\\MyAwesomeGame.exe")
        XCTAssertTrue(linked.autoSelect)
        // Noise / non-PE / pruned executables must be excluded.
        let names = Set(linked.candidates.map(\.name))
        XCTAssertEqual(names, ["MyAwesomeGame.exe", "HelperTool.exe"])

        // Linking a different folder with the same customName resolves collision with -2 suffix.
        let gameSrc2 = tmp.appendingPathComponent("AnotherSource", isDirectory: true)
        try fm.createDirectory(at: gameSrc2, withIntermediateDirectories: true)
        try mzHeader.write(to: gameSrc2.appendingPathComponent("Run.exe"))
        let linked2 = try WindowsAppDiscovery.linkGreenFolder(
            prefixPath: prefix.path,
            sourceURL: gameSrc2,
            customName: "MyAwesomeGame"
        )
        XCTAssertTrue(linked2.linkPath.hasSuffix("VulmetApps/MyAwesomeGame-2"))
    }

    func testBinaryLnkParserAndShortcutScanner() throws {
        let tmp = try makeTempDir("lnk-parse")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fm = FileManager.default
        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        let driveC = prefix.appendingPathComponent("drive_c", isDirectory: true)
        let appDir = driveC.appendingPathComponent("Program Files/SampleApp", isDirectory: true)
        let desktopDir = driveC.appendingPathComponent("users/crossover/Desktop", isDirectory: true)
        try fm.createDirectory(at: appDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: desktopDir, withIntermediateDirectories: true)

        let exeURL = appDir.appendingPathComponent("SampleApp.exe")
        try Data([0x4D, 0x5A, 0x90, 0x00]).write(to: exeURL)

        // Build a valid MS-SHLLINK binary with LinkInfo + Unicode StringData (WorkingDir + Arguments).
        let lnkData = buildSyntheticLnk(
            localBasePath: "C:\\Program Files\\SampleApp\\SampleApp.exe",
            workingDir: "C:\\Program Files\\SampleApp",
            arguments: "--fullscreen --lang=zh"
        )
        let mainLnk = desktopDir.appendingPathComponent("Sample App.lnk")
        try lnkData.write(to: mainLnk)

        // Also write an Uninstall shortcut that scanShortcuts should filter out.
        let uninsLnk = desktopDir.appendingPathComponent("Uninstall Sample App.lnk")
        try lnkData.write(to: uninsLnk)

        let parsed = try WindowsAppDiscovery.parseLnkFile(lnkURL: mainLnk, driveC: driveC)
        XCTAssertEqual(parsed.title, "Sample App")
        XCTAssertEqual(parsed.targetWinPath, "C:\\Program Files\\SampleApp\\SampleApp.exe")
        XCTAssertEqual(parsed.targetHostPath, exeURL.path)
        XCTAssertEqual(parsed.workingDir, "C:\\Program Files\\SampleApp")
        XCTAssertEqual(parsed.arguments, "--fullscreen --lang=zh")

        let shortcuts = WindowsAppDiscovery.scanShortcuts(prefixPath: prefix.path)
        XCTAssertEqual(shortcuts.count, 1)
        XCTAssertEqual(shortcuts.first?.title, "Sample App")
    }

    // MARK: - 5. PEIconExtractor (PNG Frame & DIB/BMP Frame)

    func testPEIconExtractorHandlesPNGAndDIBFramesAndFailsCleanlyOnNonPE() throws {
        let tmp = try makeTempDir("pe-icon")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 1. Minimal valid 1x1 PNG blob inside a synthetic PE32+ .rsrc
        let png1x1Base64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let pngBlob = try XCTUnwrap(Data(base64Encoded: png1x1Base64))
        let peWithPNG = buildSyntheticPE32PlusWithIcon(iconBlob: pngBlob, width: 0, height: 0, bpp: 32)
        let exePNGURL = tmp.appendingPathComponent("with_png.exe")
        let outPNGURL = tmp.appendingPathComponent("out_png.png")
        try peWithPNG.write(to: exePNGURL)

        XCTAssertTrue(PEIconExtractor.extractIconPNG(from: exePNGURL, to: outPNGURL))
        let extractedPNG = try Data(contentsOf: outPNGURL)
        XCTAssertEqual(extractedPNG, pngBlob)

        // 2. Minimal valid 2x2 32-bit DIB/BMP icon frame inside a synthetic PE32+ .rsrc
        let dibBlob = buildMinimal2x2DIBIconBlob()
        let peWithDIB = buildSyntheticPE32PlusWithIcon(iconBlob: dibBlob, width: 2, height: 2, bpp: 32)
        let exeDIBURL = tmp.appendingPathComponent("with_dib.exe")
        let outDIBPNGURL = tmp.appendingPathComponent("out_dib.png")
        try peWithDIB.write(to: exeDIBURL)

        XCTAssertTrue(PEIconExtractor.extractIconPNG(from: exeDIBURL, to: outDIBPNGURL))
        let convertedPNG = try Data(contentsOf: outDIBPNGURL)
        XCTAssertTrue(convertedPNG.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))

        // 3. Non-PE file returns false cleanly
        let nonPE = tmp.appendingPathComponent("plain.txt")
        try Data("hello".utf8).write(to: nonPE)
        XCTAssertFalse(PEIconExtractor.extractIconPNG(from: nonPE, to: tmp.appendingPathComponent("none.png")))
    }

    // MARK: - 6. DesktopAppShortcutBuilder & Pure-Swift TerminalLaunchScript

    func testDesktopAppShortcutBuilderHasZeroGptkX86Reference() {
        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/Users/test/Library/Application Support/Port86/RuntimeCache/AccelVK-abc/runtime/engine",
            frameworksDir: "/Users/test/Library/Application Support/Port86/RuntimeCache/AccelVK-abc/runtime/frameworks",
            prefixPath: "/Users/test/Library/Application Support/Port86/Prefixes/Games",
            accelVKDir: "/Users/test/Library/Application Support/Port86/Layers/AccelVK/v0.1.0",
            vkd3dCacheDir: "/Users/test/Library/Caches/Port86/vkd3d-proton",
            hudEnabled: true
        ))
        let selectedEnv = DesktopAppShortcutBuilder.selectExportedEnvironment(from: env)
        let script = DesktopAppShortcutBuilder.buildLauncherScript(DesktopAppShortcutInput(
            title: "Demo Game",
            wineBinary: "/Users/test/Library/Application Support/Port86/RuntimeCache/AccelVK-abc/runtime/engine/bin/wine",
            exePath: "C:\\Games\\Demo\\Demo.exe",
            workingDir: "/Users/test/Games/Demo",
            arguments: ["-windowed"],
            preLaunchCommand: "",
            virtualDesktopResolution: nil,
            environment: selectedEnv
        ))

        XCTAssertTrue(script.hasPrefix("#!/bin/zsh\n"))
        XCTAssertFalse(script.contains("gptk-x86"), "Desktop shortcut must not reference gptk-x86 CLI")
        XCTAssertTrue(script.contains("VK_ICD_FILENAMES"))
        XCTAssertTrue(script.contains("VK_INSTANCE_LAYERS='VK_LAYER_MESA_overlay'"))
        XCTAssertTrue(script.contains("VK_LAYER_MESA_OVERLAY_CONFIG="))
        XCTAssertTrue(script.contains("exec \"$WINE_BIN\" 'C:\\Games\\Demo\\Demo.exe' '-windowed'"))

        // Pure-Swift TerminalLaunchScript (cliPath == "") must also have zero gptk-x86 references.
        let termScript = TerminalLaunchScript(
            containerName: "DailyApps",
            prefixPath: "/Users/test/Prefixes/DailyApps",
            wineRoot: "/Users/test/Engines/winecx/engine",
            runtimePath: nil,
            cliPath: "",
            frameworksDir: "/Users/test/RuntimeCache/WineNoMVK-1234"
        ).script
        XCTAssertFalse(termScript.contains("gptk-x86"))
        XCTAssertTrue(termScript.contains("WineNoMVK-1234"))
        XCTAssertTrue(termScript.contains("WINEDLLOVERRIDES="))
        XCTAssertTrue(termScript.contains("exec '/Users/test/Engines/winecx/engine/bin/wine' cmd"))
    }

    // MARK: - Synthetic Binary Fixture Helpers

    private func buildSyntheticLnk(localBasePath: String, workingDir: String, arguments: String) -> Data {
        var out = Data()
        // ShellLinkHeader (76 bytes)
        appendUInt32LE(&out, 0x4C) // HeaderSize
        out.append(Data(repeating: 0, count: 16)) // LinkCLSID
        // Flags: HasLinkInfo (0x02) | HasWorkingDir (0x10) | HasArguments (0x20) | IsUnicode (0x80)
        appendUInt32LE(&out, 0x02 | 0x10 | 0x20 | 0x80)
        out.append(Data(repeating: 0, count: 76 - 24))

        // LinkInfo (VolumeIDAndLocalBasePath = 0x01, ANSI offsets)
        let localBaseBytes = Data(localBasePath.utf8) + Data([0])
        let commonSuffixBytes = Data([0])
        let liHdrSize: UInt32 = 0x1C
        let volIDOff: UInt32 = liHdrSize
        let volIDBytes = Data([0x10, 0x00, 0x00, 0x00] + [UInt8](repeating: 0, count: 12)) // 16-byte dummy VolumeID
        let lbOff: UInt32 = volIDOff + UInt32(volIDBytes.count)
        let suffixOff: UInt32 = lbOff + UInt32(localBaseBytes.count)
        let liSize: UInt32 = suffixOff + UInt32(commonSuffixBytes.count)

        appendUInt32LE(&out, liSize)
        appendUInt32LE(&out, liHdrSize)
        appendUInt32LE(&out, 0x01) // VolumeIDAndLocalBasePath
        appendUInt32LE(&out, volIDOff)
        appendUInt32LE(&out, lbOff)
        appendUInt32LE(&out, 0) // CommonNetworkRelativeLinkOffset
        appendUInt32LE(&out, suffixOff)
        out.append(volIDBytes)
        out.append(localBaseBytes)
        out.append(commonSuffixBytes)

        // StringData (UTF-16LE counted strings)
        appendCountedUTF16(&out, workingDir)
        appendCountedUTF16(&out, arguments)
        return out
    }

    private func buildSyntheticPE32PlusWithIcon(iconBlob: Data, width: UInt8, height: UInt8, bpp: UInt16) -> Data {
        let rsrcRVA: UInt32 = 0x2000
        let rsrcFileOff: UInt32 = 0x200

        // Build .rsrc layout:
        // 0x000: root dir (2 entries: type 3 RT_ICON, type 14 RT_GROUP_ICON) -> 16 + 16 = 32 bytes
        // 0x020: type3 dir (1 entry: id 1) -> 16 + 8 = 24 bytes
        // 0x038: type14 dir (1 entry: id 1) -> 16 + 8 = 24 bytes
        // 0x050: icon1 lang dir (1 entry -> data entry at 0x080) -> 24 bytes
        // 0x068: grp1 lang dir (1 entry -> data entry at 0x090) -> 24 bytes
        // 0x080: icon1 data entry (16 bytes) -> points to 0x0C0
        // 0x090: grp1 data entry (16 bytes) -> points to 0x0A0
        // 0x0A0: GRPICONDIR (6 + 14 = 20 bytes, padded to 0x0C0)
        // 0x0C0: iconBlob
        var rsrc = Data(repeating: 0, count: 0x0C0)
        // Root dir @ 0x000
        writeUInt16LE(&rsrc, at: 0x000 + 14, 2)
        writeUInt32LE(&rsrc, at: 0x000 + 16, 3)
        writeUInt32LE(&rsrc, at: 0x000 + 20, 0x8000_0000 | 0x020)
        writeUInt32LE(&rsrc, at: 0x000 + 24, 14)
        writeUInt32LE(&rsrc, at: 0x000 + 28, 0x8000_0000 | 0x038)

        // Type 3 dir @ 0x020
        writeUInt16LE(&rsrc, at: 0x020 + 14, 1)
        writeUInt32LE(&rsrc, at: 0x020 + 16, 1)
        writeUInt32LE(&rsrc, at: 0x020 + 20, 0x8000_0000 | 0x050)

        // Type 14 dir @ 0x038
        writeUInt16LE(&rsrc, at: 0x038 + 14, 1)
        writeUInt32LE(&rsrc, at: 0x038 + 16, 1)
        writeUInt32LE(&rsrc, at: 0x038 + 20, 0x8000_0000 | 0x068)

        // Icon1 lang dir @ 0x050
        writeUInt16LE(&rsrc, at: 0x050 + 14, 1)
        writeUInt32LE(&rsrc, at: 0x050 + 16, 0x0409)
        writeUInt32LE(&rsrc, at: 0x050 + 20, 0x080)

        // Grp1 lang dir @ 0x068
        writeUInt16LE(&rsrc, at: 0x068 + 14, 1)
        writeUInt32LE(&rsrc, at: 0x068 + 16, 0x0409)
        writeUInt32LE(&rsrc, at: 0x068 + 20, 0x090)

        // Icon1 data entry @ 0x080
        writeUInt32LE(&rsrc, at: 0x080, rsrcRVA + 0x0C0)
        writeUInt32LE(&rsrc, at: 0x080 + 4, UInt32(iconBlob.count))

        // Grp1 data entry @ 0x090
        writeUInt32LE(&rsrc, at: 0x090, rsrcRVA + 0x0A0)
        writeUInt32LE(&rsrc, at: 0x090 + 4, 20)

        // GRPICONDIR @ 0x0A0 (6 bytes) + GRPICONDIRENTRY (14 bytes)
        writeUInt16LE(&rsrc, at: 0x0A0, 0)
        writeUInt16LE(&rsrc, at: 0x0A0 + 2, 1)
        writeUInt16LE(&rsrc, at: 0x0A0 + 4, 1)
        rsrc[0x0A0 + 6] = width
        rsrc[0x0A0 + 7] = height
        rsrc[0x0A0 + 8] = 0
        rsrc[0x0A0 + 9] = 0
        writeUInt16LE(&rsrc, at: 0x0A0 + 10, 1)
        writeUInt16LE(&rsrc, at: 0x0A0 + 12, bpp)
        writeUInt32LE(&rsrc, at: 0x0A0 + 14, UInt32(iconBlob.count))
        writeUInt16LE(&rsrc, at: 0x0A0 + 18, 1) // iconID = 1

        rsrc.append(iconBlob)

        // Build PE32+ headers (0x200 bytes)
        var pe = Data(repeating: 0, count: Int(rsrcFileOff))
        pe[0] = 0x4D; pe[1] = 0x5A // MZ
        let eLfanew = 0x80
        writeUInt32LE(&pe, at: 0x3C, UInt32(eLfanew))
        pe[eLfanew] = 0x50; pe[eLfanew + 1] = 0x45 // PE\0\0

        let coffOff = eLfanew + 4
        writeUInt16LE(&pe, at: coffOff + 2, 1) // NumberOfSections = 1
        let sizeOpt = 0xF0
        writeUInt16LE(&pe, at: coffOff + 16, UInt16(sizeOpt))

        let optOff = coffOff + 20
        writeUInt16LE(&pe, at: optOff, 0x20B) // PE32+
        let ddOff = optOff + 112
        writeUInt32LE(&pe, at: ddOff + 16, rsrcRVA)
        writeUInt32LE(&pe, at: ddOff + 20, UInt32(rsrc.count))

        let secOff = optOff + sizeOpt
        // Section name ".rsrc"
        let secName = Array(".rsrc".utf8)
        for (i, b) in secName.enumerated() { pe[secOff + i] = b }
        writeUInt32LE(&pe, at: secOff + 8, UInt32(rsrc.count))
        writeUInt32LE(&pe, at: secOff + 12, rsrcRVA)
        writeUInt32LE(&pe, at: secOff + 16, UInt32(rsrc.count))
        writeUInt32LE(&pe, at: secOff + 20, rsrcFileOff)

        pe.append(rsrc)
        return pe
    }

    private func buildMinimal2x2DIBIconBlob() -> Data {
        // BITMAPINFOHEADER (40 bytes) for 2x2 32-bit BGRA icon (biHeight = 4 = 2*height for XOR+AND)
        var dib = Data()
        appendUInt32LE(&dib, 40) // biSize
        appendUInt32LE(&dib, 2) // biWidth
        appendUInt32LE(&dib, 4) // biHeight (2 * 2)
        appendUInt16LE(&dib, 1) // biPlanes
        appendUInt16LE(&dib, 32) // biBitCount
        appendUInt32LE(&dib, 0) // biCompression (BI_RGB)
        appendUInt32LE(&dib, 16) // biSizeImage (4 pixels * 4 bytes)
        appendUInt32LE(&dib, 0) // biXPelsPerMeter
        appendUInt32LE(&dib, 0) // biYPelsPerMeter
        appendUInt32LE(&dib, 0) // biClrUsed
        appendUInt32LE(&dib, 0) // biClrImportant
        // XOR mask: 4 opaque blue pixels (BGRA)
        for _ in 0..<4 {
            dib.append(contentsOf: [0xFF, 0x80, 0x20, 0xFF])
        }
        // AND mask: 2 rows, each 4-byte aligned (8 bytes of zeros = fully opaque)
        dib.append(Data(repeating: 0, count: 8))
        return dib
    }

    private func appendUInt16LE(_ data: inout Data, _ v: UInt16) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
    }

    private func appendUInt32LE(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 24) & 0xFF))
    }

    private func writeUInt16LE(_ data: inout Data, at off: Int, _ v: UInt16) {
        data[off] = UInt8(v & 0xFF)
        data[off + 1] = UInt8((v >> 8) & 0xFF)
    }

    private func writeUInt32LE(_ data: inout Data, at off: Int, _ v: UInt32) {
        data[off] = UInt8(v & 0xFF)
        data[off + 1] = UInt8((v >> 8) & 0xFF)
        data[off + 2] = UInt8((v >> 16) & 0xFF)
        data[off + 3] = UInt8((v >> 24) & 0xFF)
    }

    private func appendCountedUTF16(_ data: inout Data, _ text: String) {
        let units = Array(text.utf16)
        appendUInt16LE(&data, UInt16(units.count))
        for u in units {
            appendUInt16LE(&data, u)
        }
    }
}
