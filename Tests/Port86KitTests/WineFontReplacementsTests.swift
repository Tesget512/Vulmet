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
        let (prefix, panCJK) = try makePrefixWithPanCJKSource(name: "noto-replacements")

        let result = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "noto",
            panCJKFontSource: panCJK,
            smooth: "rgb",
            dpi: 96
        )
        XCTAssertEqual(result.normalizedMode, "noto")
        XCTAssertTrue(result.panCJKFontInstalled)

        let userReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        XCTAssertTrue(userReg.contains(Self.replacementsSection))

        // Verify literal \xXXXX UTF-16 escapes in raw user.reg for non-ASCII keys.
        let expectedTarget = WineFontManager.defaultPanCJKFamily
        XCTAssertEqual(expectedTarget, "LXGW Neo XiHei Plus")
        for escapedKey in [
            "\\x5fae\\x8f6f\\x96c5\\x9ed1",
            "\\x30e1\\x30a4\\x30ea\\x30aa",
            "\\xff2d\\xff33 \\x30b4\\x30b7\\x30c3\\x30af",
            "\\x6e38\\x30b4\\x30b7\\x30c3\\x30af",
            "\\x6e38\\x660e\\x671d",
            "\\x5fae\\x8edf\\x6b63\\x9ed1\\x9ad4",
            "\\x65b0\\x7d30\\x660e\\x9ad4",
            "\\x7d30\\x660e\\x9ad4",
        ] {
            XCTAssertTrue(
                userReg.contains("\"\(escapedKey)\"=\"\(expectedTarget)\""),
                "Raw user.reg must contain escaped entry for \(escapedKey)"
            )
        }

        // Raw UTF-8 CJK/JP characters must never be written unescaped into user.reg.
        for scalar in userReg.unicodeScalars {
            XCTAssertLessThanOrEqual(scalar.value, 0x7F, "user.reg should only contain ASCII bytes after \\xXXXX escaping")
        }

        // Verify complete round-trip through WineRegistryEditor.readSectionValues.
        let parsed = WineRegistryEditor.readSectionValues(in: userReg, section: Self.replacementsSection)
        XCTAssertEqual(parsed.count, Self.expectedReplacementFamilies.count)
        for family in Self.expectedReplacementFamilies {
            XCTAssertEqual(
                parsed[family],
                expectedTarget,
                "Replacements section in noto mode must map '\(family)' to '\(expectedTarget)'"
            )
        }
    }

    func testGalgameCNModeWritesFullUnifiedReplacementsSet() throws {
        let (prefix, panCJK) = try makePrefixWithPanCJKSource(name: "galgame-cn-replacements")

        let result = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "galgame-cn",
            panCJKFontSource: panCJK,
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
                WineFontManager.defaultPanCJKFamily,
                "Replacements section in galgame-cn mode must map '\(family)' to '\(WineFontManager.defaultPanCJKFamily)'"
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
