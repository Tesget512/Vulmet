import Foundation
import XCTest
@testable import Port86Kit

final class WineFontReplacementsTests: XCTestCase {
    private var tempRoot: URL!

    private static let replacementsSection = "[Software\\\\Wine\\\\Fonts\\\\Replacements]"
    private static let desktopSection = "[Control Panel\\\\Desktop]"

    private static let expectedReplacementFamilies: [String] = [
        // Simplified Chinese
        "SimHei", "\u{9ED1}\u{4F53}",
        "SimSun", "\u{5B8B}\u{4F53}",
        "NSimSun", "\u{65B0}\u{5B8B}\u{4F53}",
        "Microsoft YaHei", "Microsoft YaHei UI", "\u{5FAE}\u{8F6F}\u{96C5}\u{9ED1}",
        "FangSong", "\u{4EFF}\u{5B8B}", "FangSong_GB2312",
        "KaiTi", "\u{6977}\u{4F53}", "KaiTi_GB2312",
        // Traditional Chinese
        "PMingLiU", "\u{65B0}\u{7D30}\u{660E}\u{9AD4}",
        "MingLiU", "\u{7D30}\u{660E}\u{9AD4}",
        "Microsoft JhengHei", "Microsoft JhengHei UI", "\u{5FAE}\u{8EDF}\u{6B63}\u{9ED1}\u{9AD4}",
        // Japanese
        "MS Gothic", "\u{FF2D}\u{FF33} \u{30B4}\u{30B7}\u{30C3}\u{30AF}",
        "MS PGothic", "\u{FF2D}\u{FF33} \u{FF30}\u{30B4}\u{30B7}\u{30C3}\u{30AF}",
        "MS UI Gothic",
        "MS Mincho", "\u{FF2D}\u{FF33} \u{660E}\u{671D}",
        "MS PMincho", "\u{FF2D}\u{FF33} \u{FF30}\u{660E}\u{671D}",
        "Meiryo", "\u{30E1}\u{30A4}\u{30EA}\u{30AA}", "Meiryo UI",
        "Yu Gothic", "\u{6E38}\u{30B4}\u{30B7}\u{30C3}\u{30AF}", "Yu Gothic UI",
        "Yu Mincho", "\u{6E38}\u{660E}\u{671D}",
        // Noto CJK
        "Noto Sans JP", "Noto Sans CJK JP",
        "Noto Sans SC", "Noto Sans CJK SC",
        "Noto Serif JP", "Noto Serif CJK JP",
        "Noto Serif SC", "Noto Serif CJK SC",
        // Mono
        "Consolas", "Courier New",
        // Korean
        "Gulim", "GulimChe", "Dotum", "DotumChe", "Batang", "BatangChe", "Malgun Gothic",
        "\u{AD74}\u{B9BC}", "\u{B3CB}\u{C6C0}", "\u{BC14}\u{D0D5}", "\u{B9D1}\u{C740} \u{ACE0}\u{B515}",
    ]

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-font-repl-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    private func makeSyntheticTTF(unitsPerEm: UInt16 = 1000, xAvgCharWidth: Int16 = 900) -> Data {
        var head = Data(repeating: 0, count: 54)
        head[18] = UInt8((unitsPerEm >> 8) & 0xFF)
        head[19] = UInt8(unitsPerEm & 0xFF)

        var os2 = Data(repeating: 0, count: 96)
        os2[0] = 0x00
        os2[1] = 0x04
        let avgBits = UInt16(bitPattern: xAvgCharWidth)
        os2[2] = UInt8((avgBits >> 8) & 0xFF)
        os2[3] = UInt8(avgBits & 0xFF)

        let headChecksum = WineFontManager.calcSFNTChecksum(head)
        let os2Checksum = WineFontManager.calcSFNTChecksum(os2)

        var data = Data([0x00, 0x01, 0x00, 0x00, 0x00, 0x02, 0x00, 0x20, 0x00, 0x01, 0x00, 0x00])
        func appendUInt32(_ v: UInt32) {
            data.append(UInt8((v >> 24) & 0xFF))
            data.append(UInt8((v >> 16) & 0xFF))
            data.append(UInt8((v >> 8) & 0xFF))
            data.append(UInt8(v & 0xFF))
        }

        data.append(contentsOf: Array("OS/2".utf8))
        appendUInt32(os2Checksum)
        appendUInt32(100)
        appendUInt32(UInt32(os2.count))

        data.append(contentsOf: Array("head".utf8))
        appendUInt32(headChecksum)
        appendUInt32(44)
        appendUInt32(UInt32(head.count))

        data.append(head)
        data.append(contentsOf: [0x00, 0x00])
        data.append(os2)

        let wholeSum = WineFontManager.calcSFNTChecksum(data)
        let adj: UInt32 = 0xB1B0AFBA &- wholeSum
        data[44 + 8] = UInt8((adj >> 24) & 0xFF)
        data[44 + 9] = UInt8((adj >> 16) & 0xFF)
        data[44 + 10] = UInt8((adj >> 8) & 0xFF)
        data[44 + 11] = UInt8(adj & 0xFF)
        return data
    }

    private func makePrefixWithPanCJKSource(name: String) throws -> (prefix: URL, panCJKSource: URL) {
        let fm = FileManager.default
        let prefix = tempRoot.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_c/windows/Fonts"), withIntermediateDirectories: true)
        let panCJK = tempRoot.appendingPathComponent("LXGWNeoXiHeiPlus.ttf")
        if !fm.fileExists(atPath: panCJK.path) {
            try makeSyntheticTTF().write(to: panCJK)
        }
        return (prefix, panCJK)
    }

    private func makeMultiStyleSources() throws -> CJKFontSourceSet {
        let fm = FileManager.default
        let sans = tempRoot.appendingPathComponent(FontCatalog.sansAsset.filename)
        let serif = tempRoot.appendingPathComponent(FontCatalog.serifAsset.filename)
        let mono = tempRoot.appendingPathComponent(FontCatalog.monoAsset.filename)
        let lxgw = tempRoot.appendingPathComponent(FontCatalog.lxgwSingleAsset.filename)
        for url in [sans, serif, mono, lxgw] where !fm.fileExists(atPath: url.path) {
            try makeSyntheticTTF().write(to: url)
        }
        return CJKFontSourceSet(sans: sans, serif: serif, mono: mono, lxgwSingle: lxgw)
    }

    func testPanCJKReplacementKeysAreCompleteAndDeterministicallyDeduplicated() {
        let keys = WineFontManager.panCJKReplacementKeys
        let lowered = keys.map { $0.lowercased() }
        XCTAssertEqual(keys.count, Set(lowered).count, "panCJKReplacementKeys must not contain duplicate keys")
        XCTAssertEqual(keys, WineFontManager.panCJKReplacementKeys, "panCJKReplacementKeys order must be deterministic")

        let keySet = Set(keys)
        for family in Self.expectedReplacementFamilies {
            XCTAssertTrue(keySet.contains(family), "Missing expected replacement family: \(family)")
        }
        XCTAssertEqual(keySet, Set(Self.expectedReplacementFamilies))
    }

    func testNotoModeWritesUnifiedReplacementsAndEscapesNonASCIIKeys() throws {
        let (prefix, _) = try makePrefixWithPanCJKSource(name: "noto-replacements")
        let sources = try makeMultiStyleSources()

        let result = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "noto",
            panCJKFontSource: sources.sans,
            fontSources: sources,
            smooth: "rgb",
            dpi: 96
        )
        XCTAssertEqual(result.normalizedMode, "noto")
        XCTAssertTrue(result.panCJKFontInstalled)
        XCTAssertTrue(result.degradedRoles.isEmpty)
        XCTAssertEqual(
            Set(result.installedManagedFiles),
            Set([
                FontCatalog.sansAsset.filename,
                FontCatalog.serifAsset.filename,
                FontCatalog.monoAsset.filename,
            ])
        )

        let userReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        XCTAssertTrue(userReg.contains(Self.replacementsSection))
        let sysReg = try String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        let sysLinkSection = "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontLink\\\\SystemLink]"

        // Verify categorized Sans / Serif / Mono mapping with literal \xXXXX UTF-16 escapes in user.reg.
        let expectedEscapedMappings: [(String, String)] = [
            ("\\x5fae\\x8f6f\\x96c5\\x9ed1", WineFontManager.defaultSansFamily),
            ("\\x30e1\\x30a4\\x30ea\\x30aa", WineFontManager.defaultSansFamily),
            ("\\x6e38\\x30b4\\x30b7\\x30c3\\x30af", WineFontManager.defaultSansFamily),
            ("\\x5fae\\x8edf\\x6b63\\x9ed1\\x9ad4", WineFontManager.defaultSansFamily),
            ("\\x5b8b\\x4f53", WineFontManager.defaultSerifFamily),
            ("\\x65b0\\x5b8b\\x4f53", WineFontManager.defaultSerifFamily),
            ("\\x6e38\\x660e\\x671d", WineFontManager.defaultSerifFamily),
            ("\\x65b0\\x7d30\\x660e\\x9ad4", WineFontManager.defaultSerifFamily),
            ("\\x7d30\\x660e\\x9ad4", WineFontManager.defaultSerifFamily),
            ("\\x4eff\\x5b8b", WineFontManager.defaultSerifFamily),
            ("\\xff2d\\xff33 \\x30b4\\x30b7\\x30c3\\x30af", WineFontManager.defaultMonoFamily),
            ("\\xb9d1\\xc740 \\xace0\\xb515", WineFontManager.defaultMonoFamily),
        ]
        for (escapedKey, expectedFamily) in expectedEscapedMappings {
            XCTAssertTrue(
                userReg.contains("\"\(escapedKey)\"=\"\(expectedFamily)\""),
                "Raw user.reg must contain escaped entry for \(escapedKey) -> \(expectedFamily)"
            )
        }

        // Raw UTF-8 CJK/JP characters must never be written unescaped into user.reg.
        for scalar in userReg.unicodeScalars {
            XCTAssertLessThanOrEqual(scalar.value, 0x7F, "user.reg should only contain ASCII bytes after \\xXXXX escaping")
        }
        for scalar in sysReg.unicodeScalars {
            XCTAssertLessThanOrEqual(scalar.value, 0x7F, "system.reg should only contain ASCII bytes after \\xXXXX escaping")
        }

        // Verify categorized round-trip through WineRegistryEditor.readSectionValues.
        let parsed = WineRegistryEditor.readSectionValues(in: userReg, section: Self.replacementsSection)
        XCTAssertEqual(parsed.count, Self.expectedReplacementFamilies.count)
        XCTAssertEqual(parsed["Microsoft YaHei"], WineFontManager.defaultSansFamily)
        XCTAssertEqual(parsed["Meiryo"], WineFontManager.defaultSansFamily)
        XCTAssertEqual(parsed["SimSun"], WineFontManager.defaultSerifFamily)
        XCTAssertEqual(parsed["MS Mincho"], WineFontManager.defaultSerifFamily)
        XCTAssertEqual(parsed["FangSong"], WineFontManager.defaultSerifFamily)
        XCTAssertEqual(parsed["Consolas"], WineFontManager.defaultMonoFamily)
        XCTAssertEqual(parsed["Courier New"], WineFontManager.defaultMonoFamily)
        XCTAssertEqual(parsed["MS Gothic"], WineFontManager.defaultMonoFamily)
        XCTAssertEqual(parsed["Malgun Gothic"], WineFontManager.defaultMonoFamily)

        // Verify categorized SystemLink fallback chains in system.reg.
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(in: sysReg, section: sysLinkSection, key: "\"Tahoma\""),
            "str(7):\"SourceHanSansCN-Regular.ttf\\0LXGWWenKaiMono-Regular.ttf\\0\""
        )
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(in: sysReg, section: sysLinkSection, key: "\"SimSun\""),
            "str(7):\"SourceHanSerifCN-Regular.ttf\\0SourceHanSansCN-Regular.ttf\\0LXGWWenKaiMono-Regular.ttf\\0\""
        )
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(in: sysReg, section: sysLinkSection, key: "\"Consolas\""),
            "str(7):\"LXGWWenKaiMono-Regular.ttf\\0SourceHanSansCN-Regular.ttf\\0\""
        )
    }

    func testStandardModeGracefullyDegradesWhenSerifOrMonoUnavailable() throws {
        let (prefix, _) = try makePrefixWithPanCJKSource(name: "noto-degraded")
        let sources = try makeMultiStyleSources()

        let result = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "noto",
            panCJKFontSource: sources.sans,
            fontSources: CJKFontSourceSet(sans: sources.sans, serif: nil, mono: nil)
        )
        XCTAssertTrue(result.panCJKFontInstalled)
        XCTAssertEqual(Set(result.degradedRoles), Set(["serif", "mono"]))

        let userReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        let parsed = WineRegistryEditor.readSectionValues(in: userReg, section: Self.replacementsSection)
        XCTAssertEqual(parsed["SimSun"], WineFontManager.defaultSansFamily)
        XCTAssertEqual(parsed["Consolas"], WineFontManager.defaultSansFamily)
    }

    func testLXGWSingleFontPresetMapsAllFamiliesToLXGWNeoXiHeiPlus() throws {
        let (prefix, panCJK) = try makePrefixWithPanCJKSource(name: "lxgw-single")
        let result = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "lxgw",
            panCJKFontSource: panCJK
        )
        XCTAssertEqual(result.normalizedMode, "lxgw")
        XCTAssertTrue(result.panCJKFontInstalled)
        XCTAssertEqual(result.installedManagedFiles, [FontCatalog.lxgwSingleAsset.filename])

        let userReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        let sysReg = try String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        let parsed = WineRegistryEditor.readSectionValues(in: userReg, section: Self.replacementsSection)
        for family in ["Microsoft YaHei", "SimSun", "Consolas", "MS Gothic"] {
            XCTAssertEqual(parsed[family], FontCatalog.lxgwSingleAsset.familyName)
        }
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: sysReg,
                section: "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontLink\\\\SystemLink]",
                key: "\"Tahoma\""
            ),
            "str(7):\"LXGWNeoXiHeiPlus.ttf\\0\""
        )
    }

    func testGalgameCNModeWritesFullUnifiedReplacementsSet() throws {
        let (prefix, _) = try makePrefixWithPanCJKSource(name: "galgame-cn-replacements")
        let sources = try makeMultiStyleSources()

        let result = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "galgame-cn",
            panCJKFontSource: sources.sans,
            fontSources: CJKFontSourceSet(sans: sources.sans, mono: sources.mono),
            smooth: "rgb",
            dpi: 120
        )
        XCTAssertEqual(result.normalizedMode, "galgame-cn")
        XCTAssertTrue(result.panCJKFontInstalled)

        let userReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        let parsed = WineRegistryEditor.readSectionValues(in: userReg, section: Self.replacementsSection)
        XCTAssertEqual(parsed.count, Self.expectedReplacementFamilies.count)
        for family in Self.expectedReplacementFamilies {
            XCTAssertEqual(
                parsed[family],
                WineFontManager.defaultSansFamily,
                "Replacements section in galgame-cn mode must map '\(family)' to '\(WineFontManager.defaultSansFamily)'"
            )
        }
    }

    func testResetAndWindowsNativeRemoveReplacementsWhilePreservingOtherSections() throws {
        for restoreMode in ["reset", "windows-native"] {
            let (prefix, panCJK) = try makePrefixWithPanCJKSource(name: "restore-\(restoreMode)")

            // Seed unrelated [Control Panel\\Desktop] settings and apply Pan-CJK replacements first.
            try WineFontManager.applyFontSmoothing(prefixPath: prefix.path, mode: "bgr")
            try WineRegistryEditor.applyDPI(prefixPath: prefix.path, dpi: 120)
            _ = try WineFontManager.applyCJKFontConfiguration(
                prefixPath: prefix.path,
                mode: "noto",
                panCJKFontSource: panCJK
            )

            let userRegURL = prefix.appendingPathComponent("user.reg")
            let beforeRestore = try String(contentsOf: userRegURL, encoding: .utf8)
            XCTAssertTrue(beforeRestore.contains(Self.replacementsSection))
            XCTAssertEqual(
                WineRegistryEditor.readSectionValues(in: beforeRestore, section: Self.replacementsSection).count,
                Self.expectedReplacementFamilies.count
            )

            // Restore native fonts.
            let restoreResult = try WineFontManager.applyCJKFontConfiguration(
                prefixPath: prefix.path,
                mode: restoreMode,
                panCJKFontSource: nil
            )
            XCTAssertEqual(restoreResult.normalizedMode, restoreMode)

            let afterRestore = try String(contentsOf: userRegURL, encoding: .utf8)
            XCTAssertFalse(
                afterRestore.contains(Self.replacementsSection),
                "Mode '\(restoreMode)' must completely remove [Software\\\\Wine\\\\Fonts\\\\Replacements]"
            )
            XCTAssertTrue(
                WineRegistryEditor.readSectionValues(in: afterRestore, section: Self.replacementsSection).isEmpty
            )

            // Unrelated [Control Panel\\Desktop] values must remain intact.
            XCTAssertEqual(
                WineRegistryEditor.readRegValue(in: afterRestore, section: Self.desktopSection, key: "\"FontSmoothingOrientation\""),
                "dword:00000000",
                "Mode '\(restoreMode)' must preserve unrelated [Control Panel\\\\Desktop] settings"
            )
            XCTAssertEqual(
                WineRegistryEditor.readRegValue(in: afterRestore, section: Self.desktopSection, key: "\"LogPixels\""),
                "dword:00000078",
                "Mode '\(restoreMode)' must preserve LogPixels in [Control Panel\\\\Desktop]"
            )
        }
    }

    func testImportWindowsFontsDirectoryClearsReplacementsSection() throws {
        let (prefix, panCJK) = try makePrefixWithPanCJKSource(name: "import-win-fonts")
        let winFontsDir = tempRoot.appendingPathComponent("win-fonts-src", isDirectory: true)
        try FileManager.default.createDirectory(at: winFontsDir, withIntermediateDirectories: true)
        try makeSyntheticTTF().write(to: winFontsDir.appendingPathComponent("simsun.ttf"))

        try WineFontManager.applyFontSmoothing(prefixPath: prefix.path, mode: "gray")
        _ = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "noto",
            panCJKFontSource: panCJK
        )

        let imported = try WineFontManager.importWindowsFontsDirectory(prefixPath: prefix.path, directoryURL: winFontsDir)
        XCTAssertEqual(imported.importedCount, 1)

        let userReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        XCTAssertFalse(userReg.contains(Self.replacementsSection))
        XCTAssertEqual(WineFontManager.parseFontSmoothing(userReg: userReg), "gray")
    }
}
