import Foundation
import XCTest
@testable import VulmetKit

final class Round2PureSwiftModulesTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-r2-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: - Synthetic Valid SFNT TTF Builder

    private func makeSyntheticTTF(unitsPerEm: UInt16 = 1000, xAvgCharWidth: Int16 = 1000, ulCodePageRange1: UInt32 = 0x00000001) -> Data {
        // Header (12 bytes) + 2 table records ("OS/2", "head") = 44 bytes
        // head table: 54 bytes (padded to 56) at offset 44
        // OS/2 table: 96 bytes at offset 100
        var head = Data(repeating: 0, count: 54)
        head[18] = UInt8((unitsPerEm >> 8) & 0xFF)
        head[19] = UInt8(unitsPerEm & 0xFF)

        var os2 = Data(repeating: 0, count: 96)
        // version = 4
        os2[0] = 0x00
        os2[1] = 0x04
        let avgBits = UInt16(bitPattern: xAvgCharWidth)
        os2[2] = UInt8((avgBits >> 8) & 0xFF)
        os2[3] = UInt8(avgBits & 0xFF)
        os2[78] = UInt8((ulCodePageRange1 >> 24) & 0xFF)
        os2[79] = UInt8((ulCodePageRange1 >> 16) & 0xFF)
        os2[80] = UInt8((ulCodePageRange1 >> 8) & 0xFF)
        os2[81] = UInt8(ulCodePageRange1 & 0xFF)

        let headChecksum = WineFontManager.calcSFNTChecksum(head)
        let os2Checksum = WineFontManager.calcSFNTChecksum(os2)

        var data = Data()
        // sfntVersion = 0x00010000, numTables = 2
        data.append(contentsOf: [0x00, 0x01, 0x00, 0x00, 0x00, 0x02, 0x00, 0x20, 0x00, 0x01, 0x00, 0x00])

        func appendUInt32(_ v: UInt32) {
            data.append(UInt8((v >> 24) & 0xFF))
            data.append(UInt8((v >> 16) & 0xFF))
            data.append(UInt8((v >> 8) & 0xFF))
            data.append(UInt8(v & 0xFF))
        }

        // Record 1: OS/2 at offset 100, length 96
        data.append(contentsOf: Array("OS/2".utf8))
        appendUInt32(os2Checksum)
        appendUInt32(100)
        appendUInt32(UInt32(os2.count))

        // Record 2: head at offset 44, length 54
        data.append(contentsOf: Array("head".utf8))
        appendUInt32(headChecksum)
        appendUInt32(44)
        appendUInt32(UInt32(head.count))

        data.append(head)
        data.append(contentsOf: [0x00, 0x00]) // 4-byte align to 100
        data.append(os2)

        let wholeSum = WineFontManager.calcSFNTChecksum(data)
        let adj: UInt32 = 0xB1B0AFBA &- wholeSum
        data[44 + 8] = UInt8((adj >> 24) & 0xFF)
        data[44 + 9] = UInt8((adj >> 16) & 0xFF)
        data[44 + 10] = UInt8((adj >> 8) & 0xFF)
        data[44 + 11] = UInt8(adj & 0xFF)
        return data
    }

    // MARK: - 1. WineFontManager Tests

    func testFontSmoothingModesRoundTripAndValidation() throws {
        let prefix = tempRoot.appendingPathComponent("font-smooth-prefix", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)

        for mode in ["none", "gray", "rgb", "bgr"] {
            try WineFontManager.applyFontSmoothing(prefixPath: prefix.path, mode: mode)
            let userReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
            XCTAssertEqual(WineFontManager.parseFontSmoothing(userReg: userReg), mode)
        }

        let userRegBGR = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(in: userRegBGR, section: "[Control Panel\\\\Desktop]", key: "\"FontSmoothingOrientation\""),
            "dword:00000000"
        )
        XCTAssertThrowsError(try WineFontManager.applyFontSmoothing(prefixPath: prefix.path, mode: "invalid-mode"))
    }

    func testTTFPanCJKOS2PatchNormalizesWidthSetsJISBitAndPreservesChecksums() throws {
        let ttfURL = tempRoot.appendingPathComponent("LXGWNeoXiHeiPlus.ttf")
        let raw = makeSyntheticTTF(unitsPerEm: 1000, xAvgCharWidth: 1000, ulCodePageRange1: 0x00000001)
        try raw.write(to: ttfURL)
        XCTAssertTrue(WineFontManager.verifySFNTChecksums(data: raw))

        let first = try WineFontManager.patchPanCJKTTFForWine(at: ttfURL)
        XCTAssertTrue(first.patched)
        XCTAssertEqual(first.unitsPerEm, 1000)
        XCTAssertEqual(first.oldAvgCharWidth, 1000)
        XCTAssertEqual(first.newAvgCharWidth, 500)
        XCTAssertNotEqual(first.newCodePageRange1 & WineFontManager.jisCodePageBit, 0)
        XCTAssertNotEqual(first.newCodePageRange1 & WineFontManager.gb2312CodePageBit, 0)

        let patchedData = try Data(contentsOf: ttfURL)
        XCTAssertTrue(WineFontManager.verifySFNTChecksums(data: patchedData), "SFNT table & head checksums must validate after OS/2 patch")

        // Second pass must be idempotent.
        let second = try WineFontManager.patchPanCJKTTFForWine(at: ttfURL)
        XCTAssertFalse(second.patched)
    }

    func testFontAddRemoveCleanupAndCJKGalgameRegistration() throws {
        let prefix = tempRoot.appendingPathComponent("fonts-prefix", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_c/windows/Fonts"), withIntermediateDirectories: true)

        let customA = tempRoot.appendingPathComponent("CustomSans.ttf")
        let conflictB = tempRoot.appendingPathComponent("LegacyConflict.ttf")
        let panCJK = tempRoot.appendingPathComponent("LXGWNeoXiHeiPlus.ttf")
        let validData = makeSyntheticTTF(unitsPerEm: 1000, xAvgCharWidth: 900, ulCodePageRange1: 0)
        try validData.write(to: customA)
        try validData.write(to: conflictB)
        try validData.write(to: panCJK)

        // Add custom fonts
        let afterAdd = try WineFontManager.addCustomFonts(prefixPath: prefix.path, urls: [customA, conflictB])
        XCTAssertEqual(Set(afterAdd.map(\.filename)), Set(["CustomSans.ttf", "LegacyConflict.ttf"]))

        // Apply Galgame-CN with pan-CJK source
        let applied = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "galgame-cn",
            panCJKFontSource: panCJK,
            smooth: "rgb",
            dpi: 120
        )
        XCTAssertEqual(applied.normalizedMode, "galgame-cn")
        XCTAssertTrue(applied.panCJKFontInstalled)
        XCTAssertTrue(applied.ttfPatched)

        let sysReg = try String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        let userReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        XCTAssertTrue(sysReg.contains("\"Tahoma\"=str(7):\"SourceHanSansCN-Regular.ttf\\0\""))
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(in: sysReg, section: "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontSubstitutes]", key: "\"MS Shell Dlg\""),
            "\"Tahoma\""
        )
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(in: userReg, section: "[Software\\\\Wine\\\\Fonts\\\\Replacements]", key: "\"MS Gothic\""),
            "\"Source Han Sans CN\""
        )

        // Clean conflicting fonts preserves managed CJK fonts and removes CustomSans/LegacyConflict
        let cleanup = try WineFontManager.cleanConflictingFonts(prefixPath: prefix.path)
        XCTAssertEqual(Set(cleanup.removedFiles), Set(["CustomSans.ttf", "LegacyConflict.ttf"]))
        XCTAssertTrue(cleanup.keptFiles.contains("SourceHanSansCN-Regular.ttf"))

        // Remove font rejects traversal
        XCTAssertThrowsError(try WineFontManager.removeCustomFont(prefixPath: prefix.path, filename: "../user.reg"))

        // Reset clears Replacements and SystemLink
        _ = try WineFontManager.applyCJKFontConfiguration(prefixPath: prefix.path, mode: "reset", panCJKFontSource: nil)
        let userRegReset = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        XCTAssertFalse(userRegReset.contains("[Software\\\\Wine\\\\Fonts\\\\Replacements]"))
    }

    func testWineRegistryEditorEscapesUnescapesAndDeduplicatesCJKKeys() {
        let yahei = "\u{5FAE}\u{8F6F}\u{96C5}\u{9ED1}"
        let escaped = WineRegistryEditor.escapeRegString(yahei)
        XCTAssertEqual(escaped, "\\x5fae\\x8f6f\\x96c5\\x9ed1")
        XCTAssertEqual(WineRegistryEditor.unescapeRegString(escaped), yahei)

        let special = "C:\\Fonts\\\"Test\"\n\r\t\u{5B8B}\u{4F53}"
        let escapedSpecial = WineRegistryEditor.escapeRegString(special)
        XCTAssertEqual(escapedSpecial, "C:\\\\Fonts\\\\\\\"Test\\\"\\n\\r\\t\\x5b8b\\x4f53")
        XCTAssertEqual(WineRegistryEditor.unescapeRegString(escapedSpecial), special)

        // Legacy raw-UTF8 entry and escaped \xXXXX entry in the same section must collapse into one escaped entry.
        let legacyReg = """
        WINE REGISTRY Version 2

        [Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontSubstitutes] 1700000000
        "\(yahei)"="LegacyFont"
        "\\x5fae\\x8f6f\\x96c5\\x9ed1"="OlderFont"
        "OtherFont"="KeepMe"
        """

        let mutated = WineRegistryEditor.applySectionMutations(
            in: legacyReg,
            section: "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontSubstitutes]",
            updates: [
                (
                    key: "\"\(WineRegistryEditor.escapeRegString(yahei))\"",
                    value: "\"LXGW Neo XiHei Plus\""
                )
            ]
        )

        let lines = mutated.components(separatedBy: "\n")
        let yaheiMatches = lines.filter {
            $0.contains(yahei) || $0.contains("\\x5fae\\x8f6f\\x96c5\\x9ed1")
        }
        XCTAssertEqual(yaheiMatches.count, 1, "CJK key must not be duplicated between raw UTF-8 and \\xXXXX forms")
        XCTAssertEqual(yaheiMatches.first, "\"\\x5fae\\x8f6f\\x96c5\\x9ed1\"=\"LXGW Neo XiHei Plus\"")
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: mutated,
                section: "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontSubstitutes]",
                key: "\"\(yahei)\""
            ),
            "\"LXGW Neo XiHei Plus\""
        )
        let sectionMap = WineRegistryEditor.readSectionValues(
            in: mutated,
            section: "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontSubstitutes]"
        )
        XCTAssertEqual(sectionMap[yahei], "LXGW Neo XiHei Plus")
        XCTAssertEqual(sectionMap["OtherFont"], "KeepMe")
    }

    func testNotoModeWritesTahomaSystemLinkSubstitutesAndEscapedCJKKeys() throws {
        let prefix = tempRoot.appendingPathComponent("noto-cjk-prefix", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_c/windows/Fonts"), withIntermediateDirectories: true)

        let panCJK = tempRoot.appendingPathComponent("LXGWNeoXiHeiPlus.ttf")
        try makeSyntheticTTF(unitsPerEm: 1000, xAvgCharWidth: 900, ulCodePageRange1: 0).write(to: panCJK)

        let applied = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "noto",
            panCJKFontSource: panCJK,
            smooth: "rgb",
            dpi: 96
        )
        XCTAssertEqual(applied.normalizedMode, "noto")
        XCTAssertTrue(applied.panCJKFontInstalled)

        let sysReg = try String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        let sysLinkSection = "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontLink\\\\SystemLink]"
        let subSection = "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontSubstitutes]"
        let expectedMultiSz = "str(7):\"SourceHanSansCN-Regular.ttf\\0\""

        for family in [
            "Tahoma", "MS Shell Dlg", "MS Shell Dlg 2", "Microsoft Sans Serif", "Segoe UI", "Arial",
            "SimSun", "NSimSun", "SimHei", "Microsoft YaHei", "Microsoft YaHei UI",
            "Microsoft JhengHei", "MingLiU", "PMingLiU",
            "MS Gothic", "MS PGothic", "MS UI Gothic", "Meiryo", "Yu Gothic", "Malgun Gothic",
        ] {
            XCTAssertEqual(
                WineRegistryEditor.readRegValue(in: sysReg, section: sysLinkSection, key: "\"\(family)\""),
                expectedMultiSz,
                "SystemLink must include \(family)"
            )
        }

        // Real installed UI/Latin fonts must NOT be in FontSubstitutes (Wine ignores SystemLink for substituted fonts).
        for uiFont in ["Tahoma", "Microsoft Sans Serif", "Segoe UI", "Arial", "System", "Fixedsys"] {
            XCTAssertNil(
                WineRegistryEditor.readRegValue(in: sysReg, section: subSection, key: "\"\(uiFont)\""),
                "\(uiFont) must stay out of FontSubstitutes so Wine honors SystemLink"
            )
        }
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(in: sysReg, section: subSection, key: "\"MS Shell Dlg\""),
            "\"Tahoma\""
        )
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(in: sysReg, section: subSection, key: "\"MS Shell Dlg 2\""),
            "\"Tahoma\""
        )
        for cjkFamily in [
            "SimSun", "NSimSun", "SimHei", "Microsoft YaHei", "Microsoft YaHei UI",
            "Microsoft JhengHei", "MingLiU", "PMingLiU",
            "MS Gothic", "MS PGothic", "MS UI Gothic", "Meiryo", "Yu Gothic", "Malgun Gothic",
        ] {
            XCTAssertEqual(
                WineRegistryEditor.readRegValue(in: sysReg, section: subSection, key: "\"\(cjkFamily)\""),
                "\"Source Han Sans CN\"",
                "FontSubstitutes must include \(cjkFamily)"
            )
        }

        // Non-ASCII CJK font keys must be emitted as \xXXXX escapes in system.reg (never raw UTF-8).
        XCTAssertTrue(sysReg.contains("\"\\x5fae\\x8f6f\\x96c5\\x9ed1\"=\"Source Han Sans CN\""))
        XCTAssertTrue(sysReg.contains("\"\\x5b8b\\x4f53\"=\"Source Han Sans CN\""))
        XCTAssertTrue(sysReg.contains("\"\\x9ed1\\x4f53\"=\"Source Han Sans CN\""))
        XCTAssertFalse(sysReg.contains("\"\u{5FAE}\u{8F6F}\u{96C5}\u{9ED1}\""))
        XCTAssertFalse(sysReg.contains("\"\u{5B8B}\u{4F53}\""))
    }

    // MARK: - 2. Prefix Clone & Drives Tests

    func testPrefixCloneAndDriveMappingsProtectCAndZ() throws {
        let fm = FileManager.default
        let srcPrefix = tempRoot.appendingPathComponent("SourcePrefix", isDirectory: true)
        let driveC = srcPrefix.appendingPathComponent("drive_c", isDirectory: true)
        let dosDir = srcPrefix.appendingPathComponent("dosdevices", isDirectory: true)
        let appsDir = driveC.appendingPathComponent("Port86Apps", isDirectory: true)
        let externalDir = tempRoot.appendingPathComponent("ExternalGames", isDirectory: true)
        try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dosDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: externalDir, withIntermediateDirectories: true)
        try "WINE REGISTRY Version 2\n".write(to: srcPrefix.appendingPathComponent("system.reg"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: dosDir.appendingPathComponent("c:").path, withDestinationPath: "../drive_c")
        try fm.createSymbolicLink(atPath: dosDir.appendingPathComponent("z:").path, withDestinationPath: "/")
        try fm.createSymbolicLink(atPath: appsDir.appendingPathComponent("MyGame").path, withDestinationPath: externalDir.path)

        // Clone prefix
        let cloned = try PrefixCloneAndDrives.clonePrefix(sourcePath: srcPrefix.path, newName: "ClonedPrefix")
        let dstURL = URL(fileURLWithPath: cloned.destination, isDirectory: true)
        XCTAssertTrue(fm.fileExists(atPath: dstURL.appendingPathComponent("system.reg").path))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: dstURL.appendingPathComponent("dosdevices/c:").path), "../drive_c")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: dstURL.appendingPathComponent("dosdevices/z:").path), "/")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: dstURL.appendingPathComponent("drive_c/Port86Apps/MyGame").path), externalDir.path)

        // Manage drives: add D:, verify, remove D:, protect C:/Z:
        let added = try PrefixCloneAndDrives.manageDrives(
            prefixPath: dstURL.path,
            setMapping: (letter: "d", directory: externalDir)
        )
        XCTAssertTrue(added.zDriveEnabled)
        XCTAssertTrue(added.drives.contains(where: { $0.letter == "D" && $0.resolved == externalDir.resolvingSymlinksInPath().path }))

        XCTAssertThrowsError(try PrefixCloneAndDrives.manageDrives(prefixPath: dstURL.path, removeLetter: "C"))
        XCTAssertThrowsError(try PrefixCloneAndDrives.manageDrives(prefixPath: dstURL.path, removeLetter: "z"))
        XCTAssertThrowsError(try PrefixCloneAndDrives.manageDrives(prefixPath: dstURL.path, setMapping: (letter: "1", directory: externalDir)))

        let removed = try PrefixCloneAndDrives.manageDrives(prefixPath: dstURL.path, removeLetter: "D:", zDriveEnabled: false)
        XCTAssertFalse(removed.zDriveEnabled)
        XCTAssertFalse(removed.drives.contains(where: { $0.letter == "D" }))
    }

    // MARK: - 3. WinetricksRunner Tests

    func testWinetricksCommandSelectionEnvironmentAndHostCheck() throws {
        let fm = FileManager.default
        let supportDir = tempRoot.appendingPathComponent("Support", isDirectory: true)
        let toolsDir = supportDir.appendingPathComponent("Tools", isDirectory: true)
        let fakeBin = tempRoot.appendingPathComponent("FakeBin", isDirectory: true)
        let prefix = tempRoot.appendingPathComponent("WTPfx", isDirectory: true)
        try fm.createDirectory(at: toolsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        try fm.createDirectory(at: prefix, withIntermediateDirectories: true)

        let wtScript = toolsDir.appendingPathComponent("winetricks")
        let scriptBytes = Data("#!/bin/sh\n# winetricks stub for Port86 tests — enough bytes to pass header validation\necho ok\n".utf8)
        try scriptBytes.write(to: wtScript)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wtScript.path)
        XCTAssertTrue(WinetricksRunner.isValidWinetricksScript(scriptBytes))

        let check = WinetricksRunner.inspectHostTools(supportDir: supportDir, environment: ["PATH": fakeBin.path])
        XCTAssertEqual(check.winetricksPath, wtScript.path)
        XCTAssertEqual(check.cabextractInstallHint, "brew install cabextract")

        try "vcrun2022\nd3dcompiler_47\n".write(to: prefix.appendingPathComponent("winetricks.log"), atomically: true, encoding: .utf8)
        let installed = WinetricksRunner.readInstalledVerbs(prefixPath: prefix.path, recorded: ["corefonts"])
        XCTAssertEqual(installed, ["corefonts", "vcrun2022", "d3dcompiler_47"])

        let sel = WinetricksRunner.selectVerbs(preset: "game", verbs: ["xinput"], alreadyApplied: installed, force: false)
        XCTAssertEqual(sel.selected, ["d3dcompiler_43", "d3dx9", "xinput"])
        XCTAssertEqual(sel.skipped, ["vcrun2022", "d3dcompiler_47"])

        let forced = WinetricksRunner.selectVerbs(preset: nil, verbs: ["vcrun2022"], alreadyApplied: installed, force: true)
        XCTAssertEqual(forced.selected, ["vcrun2022"])
        XCTAssertEqual(
            WinetricksRunner.buildShellArguments(winetricksPath: wtScript.path, verb: "vcrun2022", force: true),
            [wtScript.path, "-q", "--force", "vcrun2022"]
        )

        let env = WinetricksRunner.buildEnvironment(
            wineEnv: ["WINEPREFIX": prefix.path, "WINETRICKS_DIR": "/stale"],
            wineBinary: "/opt/wine/bin/wine",
            wineRoot: "/opt/wine",
            supportDir: supportDir,
            proxyURL: "http://127.0.0.1:7890"
        )
        XCTAssertEqual(env["WINE"], "/opt/wine/bin/wine")
        XCTAssertNil(env["WINETRICKS_DIR"])
        XCTAssertTrue(env["PATH"]?.contains("/opt/homebrew/bin") == true)
        XCTAssertEqual(env["https_proxy"], "http://127.0.0.1:7890")
        XCTAssertTrue(env["NO_PROXY"]?.contains("127.0.0.1") == true)
    }

    // MARK: - 4. SteamIsolationManager Tests

    func testSteamBuiltinTagStripAppDefaultsIsolationAndLaunchArgs() throws {
        let fm = FileManager.default
        // Build fake PE with "Wine builtin DLL" at 0x40
        var fakePE = Data(repeating: 0xAA, count: 128)
        fakePE[0] = 0x4D // 'M'
        fakePE[1] = 0x5A // 'Z'
        fakePE.replaceSubrange(0x40..<(0x40 + 16), with: Data("Wine builtin DLL".utf8))

        let stripped = SteamIsolationManager.stripWineBuiltinTag(fakePE)
        XCTAssertEqual(stripped[0x40..<(0x40 + 16)], Data(repeating: 0, count: 16))
        XCTAssertEqual(stripped[0], 0x4D)
        XCTAssertEqual(stripped[1], 0x5A)

        let prefix = tempRoot.appendingPathComponent("SteamPfx", isDirectory: true)
        let cefDir = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/bin/cef/cef.win7x64", isDirectory: true)
        let dxvkSrc = tempRoot.appendingPathComponent("dxvk-src", isDirectory: true)
        try fm.createDirectory(at: cefDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dxvkSrc, withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe"))
        try Data("MZ".utf8).write(to: prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steamui.dll"))
        try Data("MZ".utf8).write(to: cefDir.appendingPathComponent("steamwebhelper.exe"))

        for dll in ["d3d10core.dll", "d3d11.dll", "dxgi.dll"] {
            try fakePE.write(to: dxvkSrc.appendingPathComponent(dll))
        }
        let sources = SteamDXVKSources(
            d3d11: dxvkSrc.appendingPathComponent("d3d11.dll"),
            d3d10core: dxvkSrc.appendingPathComponent("d3d10core.dll"),
            dxgi: dxvkSrc.appendingPathComponent("dxgi.dll")
        )
        let res = try SteamIsolationManager.patchSteamWebHelper(
            prefixPath: prefix.path,
            mode: .inProcessDisableGPU,
            resumeUpdates: false,
            dxvkSources: sources
        )
        XCTAssertTrue(res.dxvkIsolated)
        XCTAssertTrue(res.updatesPaused)
        XCTAssertTrue(SteamIsolationManager.isDXVKIsolated(prefixPath: prefix.path))

        let deployedD3D11 = try Data(contentsOf: cefDir.appendingPathComponent("d3d11.dll"))
        XCTAssertEqual(deployedD3D11[0x40..<(0x40 + 16)], Data(repeating: 0, count: 16))

        let userReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        let appOverrides = WineRegistryEditor.readSectionValues(in: userReg, section: SteamIsolationManager.appDefaultsSection)
        XCTAssertEqual(appOverrides["d3d11"], "native,builtin")
        XCTAssertEqual(appOverrides["d3d10core"], "native,builtin")
        XCTAssertEqual(appOverrides["dxgi"], "native,builtin")

        let steamArgs = SteamIsolationManager.buildSteamLaunchArguments(
            mode: .inProcessDisableGPU,
            language: .simplifiedChinese,
            appID: "570",
            antiFlickerEnabled: true,
            retinaEnabled: true,
            prefixDPI: 144,
            dxvkIsolated: true
        )
        XCTAssertFalse(steamArgs.contains("-cef-disable-gpu"))
        XCTAssertFalse(steamArgs.contains("-cef-disable-gpu-compositing"))
        XCTAssertTrue(steamArgs.contains("-forcedesktopscaling"))
        XCTAssertTrue(steamArgs.contains("1.5"))
        XCTAssertTrue(steamArgs.contains("-language"))
        XCTAssertTrue(steamArgs.contains("schinese"))
        XCTAssertTrue(steamArgs.contains("-applaunch"))
        XCTAssertTrue(steamArgs.contains("570"))

        let d3dMetalFallbackArgs = SteamIsolationManager.buildSteamLaunchArguments(
            mode: .inProcessDisableGPU,
            language: .simplifiedChinese,
            appID: nil,
            antiFlickerEnabled: true,
            retinaEnabled: false,
            prefixDPI: 96,
            dxvkIsolated: false,
            backend: .d3dmetal
        )
        XCTAssertFalse(d3dMetalFallbackArgs.contains("-cef-disable-gpu"))
        XCTAssertFalse(d3dMetalFallbackArgs.contains("-cef-disable-gpu-compositing"))
        XCTAssertEqual(d3dMetalFallbackArgs, ["-language", "schinese"])
    }

    // MARK: - 5. CrossOverBottleManager Tests

    func testCrossOverBottleConfigOverlayRestoreAndLaunchCommand() throws {
        let fm = FileManager.default
        let bottleURL = tempRoot.appendingPathComponent("MockBottle", isDirectory: true)
        let fakeCXApp = tempRoot.appendingPathComponent("MockCrossOver.app", isDirectory: true)
        let cxShared = fakeCXApp.appendingPathComponent("Contents/SharedSupport/CrossOver", isDirectory: true)
        let fakeRuntime = tempRoot.appendingPathComponent("MockD3DMetal", isDirectory: true)
        let supportDir = tempRoot.appendingPathComponent("Support", isDirectory: true)

        try fm.createDirectory(at: bottleURL.appendingPathComponent("drive_c/windows/system32"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cxShared.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cxShared.appendingPathComponent("lib/wine"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cxShared.appendingPathComponent("lib/dxvk/i386-windows"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cxShared.appendingPathComponent("lib/dxvk/x86_64-windows"), withIntermediateDirectories: true)
        try Data("d3d9".utf8).write(to: cxShared.appendingPathComponent("lib/dxvk/x86_64-windows/d3d9.dll"))

        try fm.createDirectory(at: fakeRuntime.appendingPathComponent("x86_64-windows"), withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeRuntime.appendingPathComponent("x86_64-unix"), withIntermediateDirectories: true)
        try Data("d3d12".utf8).write(to: fakeRuntime.appendingPathComponent("x86_64-windows/d3d12.dll"))
        try Data("winemetal".utf8).write(to: fakeRuntime.appendingPathComponent("x86_64-unix/winemetal.so"))

        let initialConf = """
        [Bottle]
        "MenuRoot" = "MockBottle"

        [EnvironmentVariables]
        "EXISTING_VAR" = "keep"
        """
        try initialConf.write(to: bottleURL.appendingPathComponent("cxbottle.conf"), atomically: true, encoding: .utf8)
        try "WINE REGISTRY Version 2\n".write(to: bottleURL.appendingPathComponent("user.reg"), atomically: true, encoding: .utf8)

        var opts = CrossOverBottleEnvOptions()
        opts.hud = true
        opts.metalfx = true
        opts.msync = true
        opts.nativeVcruntime = true

        let inspected = try CrossOverBottleManager.applyOverlayAndOptions(
            bottleURL: bottleURL,
            options: opts,
            runtimeDir: fakeRuntime,
            supportDir: supportDir,
            crossoverAppPath: fakeCXApp.path
        )
        XCTAssertTrue(inspected.installed)
        XCTAssertTrue(inspected.backupPresent)
        XCTAssertEqual(inspected.checksumOK, true)
        XCTAssertEqual(inspected.cxGraphicsBackend, "dxvk")
        XCTAssertEqual(inspected.env["EXISTING_VAR"], "keep")
        XCTAssertTrue(inspected.options.hud)
        XCTAssertTrue(inspected.options.metalfx)
        XCTAssertTrue(inspected.options.msync)
        XCTAssertTrue(inspected.options.nativeVcruntime)

        let overlayRoot = try XCTUnwrap(inspected.cxRoot)
        XCTAssertTrue(fm.fileExists(atPath: overlayRoot + "/lib/vkd3d-proton/x86_64-windows/d3d12.dll"))
        XCTAssertTrue(fm.fileExists(atPath: overlayRoot + "/lib/dxvk/x86_64-windows/d3d9.dll"))

        // Protected CrossOver.app guard
        XCTAssertThrowsError(try CrossOverBottleManager.assertNotProtectedApp(URL(fileURLWithPath: "/Applications/CrossOver.app/Contents/SharedSupport")))

        // Build direct launch command
        let launchCmd = CrossOverBottleManager.buildLaunchCommand(
            bottleName: "MockBottle",
            bottlePath: bottleURL.path,
            cxRoot: overlayRoot,
            exePath: "C:\\game.exe",
            arguments: ["-windowed"],
            virtualDesktopResolution: "1280x720",
            locale: "zh_CN.UTF-8",
            hudEnabled: true,
            customEnv: ["FOO": "BAR"],
            baseEnv: ["https_proxy": "http://127.0.0.1:7890"]
        )
        XCTAssertEqual(launchCmd.executable, overlayRoot + "/bin/wine")
        XCTAssertEqual(launchCmd.arguments, ["--bottle", "MockBottle", "explorer", "/desktop=Vulmet,1280x720", "C:\\game.exe", "-windowed"])
        XCTAssertEqual(launchCmd.environment["CX_BOTTLE"], "MockBottle")
        XCTAssertEqual(launchCmd.environment["MTL_HUD_ENABLED"], "1")
        XCTAssertNil(launchCmd.environment["https_proxy"])
        XCTAssertNil(launchCmd.environment["NO_PROXY"])

        let explicitProxyCmd = CrossOverBottleManager.buildLaunchCommand(
            bottleName: "MockBottle",
            bottlePath: bottleURL.path,
            cxRoot: overlayRoot,
            exePath: "C:\\game.exe",
            customEnv: ["http_proxy": "http://127.0.0.1:7890"],
            baseEnv: ["HTTPS_PROXY": "http://127.0.0.1:9999"]
        )
        XCTAssertEqual(explicitProxyCmd.environment["http_proxy"], "http://127.0.0.1:7890")
        XCTAssertNil(explicitProxyCmd.environment["HTTPS_PROXY"])
        XCTAssertEqual(explicitProxyCmd.environment["NO_PROXY"], "localhost,127.0.0.1,[::1],*.local,<local>")
        XCTAssertEqual(explicitProxyCmd.environment["no_proxy"], "localhost,127.0.0.1,[::1],*.local,<local>")

        // Restore bottle
        let restored = try CrossOverBottleManager.restoreBottle(at: bottleURL)
        XCTAssertEqual(restored.removedOverlay, overlayRoot)
        XCTAssertFalse(fm.fileExists(atPath: overlayRoot))
        let restoredConf = try String(contentsOf: bottleURL.appendingPathComponent("cxbottle.conf"), encoding: .utf8)
        XCTAssertEqual(restoredConf, initialConf)
    }

    // MARK: - 6. DesktopAppShortcutBuilder Round 1 Polish Test

    func testDesktopAppShortcutBuilderExportsAccelVKAndDXVKEnvKeys() {
        let fullEnv: [String: String] = [
            "WINEPREFIX": "/tmp/pfx",
            "VKD3D_CONFIG": "force_static_cbv",
            "DXVK_STATE_CACHE_PATH": "/tmp/dxvk-cache",
            "ACCELVK_GPU_INDEX": "0",
            "UNRELATED_SECRET": "skip-me",
        ]
        let exported = DesktopAppShortcutBuilder.selectExportedEnvironment(from: fullEnv)
        XCTAssertEqual(exported["VKD3D_CONFIG"], "force_static_cbv")
        XCTAssertEqual(exported["DXVK_STATE_CACHE_PATH"], "/tmp/dxvk-cache")
        XCTAssertEqual(exported["ACCELVK_GPU_INDEX"], "0")
        XCTAssertNil(exported["UNRELATED_SECRET"])
    }
}
