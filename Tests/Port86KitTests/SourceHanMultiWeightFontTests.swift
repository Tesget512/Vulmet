import Foundation
import XCTest
@testable import Port86Kit

final class SourceHanMultiWeightFontTests: XCTestCase {
    private var tempRoot: URL!

    private static let systemRegFontsSection = "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\Fonts]"

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-sourcehan-multiweight-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    private func makeSyntheticTTF(
        unitsPerEm: UInt16 = 2048,
        xAvgCharWidth: Int16 = 2025,
        ulCodePageRange1: UInt32 = 0x00000001
    ) -> Data {
        var head = Data(repeating: 0, count: 54)
        head[18] = UInt8((unitsPerEm >> 8) & 0xFF)
        head[19] = UInt8(unitsPerEm & 0xFF)

        var os2 = Data(repeating: 0, count: 96)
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

    private func readOS2AvgCharWidth(from data: Data) -> Int16 {
        // In our synthetic TTF, OS/2 starts at offset 100 and xAvgCharWidth is at OS/2 + 2.
        let bits = (UInt16(data[102]) << 8) | UInt16(data[103])
        return Int16(bitPattern: bits)
    }

    func testShouldNormalizeAvgCharWidthPolicy() {
        for preserved in [
            "SourceHanSansCN-Regular.ttf",
            "SourceHanSansCN-Medium.ttf",
            "SourceHanSansCN-Bold.ttf",
            "SourceHanSerifCN-Regular.ttf",
            "SourceHanSerifCN-Bold.ttf",
            "LXGWWenKaiMono-Regular.ttf",
            "JetBrainsMono-Regular.ttf",
        ] {
            XCTAssertFalse(
                FontCatalog.shouldNormalizeAvgCharWidth(forFilename: preserved),
                "\(preserved) must not have OS/2.xAvgCharWidth squashed"
            )
            XCTAssertFalse(WineFontManager.shouldNormalizeAvgCharWidth(forFilename: preserved))
        }

        XCTAssertTrue(FontCatalog.shouldNormalizeAvgCharWidth(forFilename: "LXGWNeoXiHeiPlus.ttf"))
        XCTAssertTrue(WineFontManager.shouldNormalizeAvgCharWidth(forFilename: "LXGWNeoXiHeiPlus.ttf"))
    }

    func testCatalogTracksAllManagedMultiWeightFilenames() {
        let expected: Set<String> = [
            "sourcehansanscn-regular.ttf",
            "sourcehansanscn-medium.ttf",
            "sourcehansanscn-bold.ttf",
            "sourcehanserifcn-regular.ttf",
            "sourcehanserifcn-bold.ttf",
            "lxgwwenkaimono-regular.ttf",
            "lxgwneoxiheiplus.ttf",
        ]
        XCTAssertEqual(FontCatalog.managedCJKFilenames, expected)
        XCTAssertEqual(FontCatalog.sansAsset.filename, "SourceHanSansCN-Regular.ttf")
        XCTAssertEqual(FontCatalog.serifAsset.filename, "SourceHanSerifCN-Regular.ttf")
        XCTAssertEqual(
            FontCatalog.sansAsset.allFilenames,
            ["SourceHanSansCN-Regular.ttf", "SourceHanSansCN-Medium.ttf", "SourceHanSansCN-Bold.ttf"]
        )
        XCTAssertEqual(
            FontCatalog.serifAsset.allFilenames,
            ["SourceHanSerifCN-Regular.ttf", "SourceHanSerifCN-Bold.ttf"]
        )
    }

    func testPatchPreservesAvgCharWidthOnSourceHanAndMonoWeights() throws {
        let filenames = [
            "SourceHanSansCN-Regular.ttf",
            "SourceHanSansCN-Medium.ttf",
            "SourceHanSansCN-Bold.ttf",
            "SourceHanSerifCN-Regular.ttf",
            "SourceHanSerifCN-Bold.ttf",
            "LXGWWenKaiMono-Regular.ttf",
        ]

        for filename in filenames {
            let url = tempRoot.appendingPathComponent(filename)
            let raw = makeSyntheticTTF(unitsPerEm: 2048, xAvgCharWidth: 2025, ulCodePageRange1: 0x00000001)
            try raw.write(to: url)
            XCTAssertTrue(WineFontManager.verifySFNTChecksums(data: raw))

            let res = try WineFontManager.patchPanCJKTTFForWine(at: url)
            XCTAssertTrue(res.patched, "\(filename) should patch missing JIS/GB2312 code page bits")
            XCTAssertEqual(res.unitsPerEm, 2048)
            XCTAssertEqual(res.oldAvgCharWidth, 2025)
            XCTAssertEqual(res.newAvgCharWidth, 2025, "\(filename) must strictly preserve xAvgCharWidth")
            XCTAssertNotEqual(res.newCodePageRange1 & WineFontManager.jisCodePageBit, 0)
            XCTAssertNotEqual(res.newCodePageRange1 & WineFontManager.gb2312CodePageBit, 0)

            let patchedData = try Data(contentsOf: url)
            XCTAssertEqual(readOS2AvgCharWidth(from: patchedData), 2025)
            XCTAssertTrue(WineFontManager.verifySFNTChecksums(data: patchedData))

            // Second pass must be a no-op.
            let second = try WineFontManager.patchPanCJKTTFForWine(at: url)
            XCTAssertFalse(second.patched)
            XCTAssertEqual(second.newAvgCharWidth, 2025)
        }

        // A native Source Han font that already has JIS + GB2312 bits (0x60060107) must not be rewritten.
        let cleanURL = tempRoot.appendingPathComponent("SourceHanSansCN-Clean.ttf")
        let cleanRaw = makeSyntheticTTF(unitsPerEm: 2048, xAvgCharWidth: 2025, ulCodePageRange1: 0x60060107)
        try cleanRaw.write(to: cleanURL)
        let cleanRes = try WineFontManager.patchPanCJKTTFForWine(at: cleanURL)
        XCTAssertFalse(cleanRes.patched)
        XCTAssertEqual(cleanRes.oldAvgCharWidth, 2025)
        XCTAssertEqual(cleanRes.newAvgCharWidth, 2025)
        XCTAssertEqual(try Data(contentsOf: cleanURL), cleanRaw)
    }

    func testPatchStillNormalizesAvgCharWidthOnLXGWNeoXiHeiPlus() throws {
        let url = tempRoot.appendingPathComponent("LXGWNeoXiHeiPlus.ttf")
        let raw = makeSyntheticTTF(unitsPerEm: 2048, xAvgCharWidth: 1978, ulCodePageRange1: 0x00000001)
        try raw.write(to: url)

        let res = try WineFontManager.patchPanCJKTTFForWine(at: url)
        XCTAssertTrue(res.patched)
        XCTAssertEqual(res.unitsPerEm, 2048)
        XCTAssertEqual(res.oldAvgCharWidth, 1978)
        XCTAssertEqual(res.newAvgCharWidth, 1024)
        XCTAssertNotEqual(res.newCodePageRange1 & WineFontManager.jisCodePageBit, 0)
        XCTAssertNotEqual(res.newCodePageRange1 & WineFontManager.gb2312CodePageBit, 0)

        let patchedData = try Data(contentsOf: url)
        XCTAssertEqual(readOS2AvgCharWidth(from: patchedData), 1024)
        XCTAssertTrue(WineFontManager.verifySFNTChecksums(data: patchedData))

        let second = try WineFontManager.patchPanCJKTTFForWine(at: url)
        XCTAssertFalse(second.patched)
    }

    func testApplyNotoMultiWeightInstallsAllSixFilesRegistersWeightsAndOverwritesCorruptedPrefixCopy() throws {
        let fm = FileManager.default
        let cacheDir = tempRoot.appendingPathComponent("cache", isDirectory: true)
        let prefix = tempRoot.appendingPathComponent("multiweight-prefix", isDirectory: true)
        let prefixFontsDir = prefix.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: prefixFontsDir, withIntermediateDirectories: true)

        let sansRegular = cacheDir.appendingPathComponent("SourceHanSansCN-Regular.ttf")
        let sansMedium = cacheDir.appendingPathComponent("SourceHanSansCN-Medium.ttf")
        let sansBold = cacheDir.appendingPathComponent("SourceHanSansCN-Bold.ttf")
        let serifRegular = cacheDir.appendingPathComponent("SourceHanSerifCN-Regular.ttf")
        let serifBold = cacheDir.appendingPathComponent("SourceHanSerifCN-Bold.ttf")
        let monoRegular = cacheDir.appendingPathComponent("LXGWWenKaiMono-Regular.ttf")

        try makeSyntheticTTF(unitsPerEm: 2048, xAvgCharWidth: 2025, ulCodePageRange1: 0x60060107).write(to: sansRegular)
        try makeSyntheticTTF(unitsPerEm: 2048, xAvgCharWidth: 2025, ulCodePageRange1: 0x00000001).write(to: sansMedium)
        try makeSyntheticTTF(unitsPerEm: 2048, xAvgCharWidth: 2025, ulCodePageRange1: 0x00000001).write(to: sansBold)
        try makeSyntheticTTF(unitsPerEm: 2048, xAvgCharWidth: 2028, ulCodePageRange1: 0x60060107).write(to: serifRegular)
        try makeSyntheticTTF(unitsPerEm: 2048, xAvgCharWidth: 2028, ulCodePageRange1: 0x00000001).write(to: serifBold)
        try makeSyntheticTTF(unitsPerEm: 2048, xAvgCharWidth: 1024, ulCodePageRange1: 0x00000001).write(to: monoRegular)

        // Seed pre-existing corrupted (squashed xAvgCharWidth=1024) Source Han fonts in the prefix.
        let corruptedSansDest = prefixFontsDir.appendingPathComponent("SourceHanSansCN-Regular.ttf")
        let corruptedSerifDest = prefixFontsDir.appendingPathComponent("SourceHanSerifCN-Regular.ttf")
        try makeSyntheticTTF(unitsPerEm: 2048, xAvgCharWidth: 1024, ulCodePageRange1: 0x60060107).write(to: corruptedSansDest)
        try makeSyntheticTTF(unitsPerEm: 2048, xAvgCharWidth: 1024, ulCodePageRange1: 0x60060107).write(to: corruptedSerifDest)

        let sources = CJKFontSourceSet(
            sans: sansRegular,
            serif: serifRegular,
            mono: monoRegular,
            additionalWeights: [
                .sans: [sansMedium, sansBold],
                .serif: [serifBold],
            ]
        )

        let result = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "noto",
            panCJKFontSource: sansRegular,
            fontSources: sources,
            smooth: "rgb",
            dpi: 96
        )

        let expectedFiles = [
            "SourceHanSansCN-Regular.ttf",
            "SourceHanSansCN-Medium.ttf",
            "SourceHanSansCN-Bold.ttf",
            "SourceHanSerifCN-Regular.ttf",
            "SourceHanSerifCN-Bold.ttf",
            "LXGWWenKaiMono-Regular.ttf",
        ]
        XCTAssertTrue(result.panCJKFontInstalled)
        XCTAssertTrue(result.degradedRoles.isEmpty)
        XCTAssertEqual(Set(result.installedManagedFiles), Set(expectedFiles))

        for filename in expectedFiles {
            let dest = prefixFontsDir.appendingPathComponent(filename)
            XCTAssertTrue(fm.fileExists(atPath: dest.path), "Expected \(filename) to be copied into prefix Fonts")
            let data = try Data(contentsOf: dest)
            XCTAssertTrue(WineFontManager.verifySFNTChecksums(data: data), "SFNT checksums must validate for \(filename)")
        }

        // Verify previously corrupted prefix TTFs were cleanly overwritten with native xAvgCharWidth.
        XCTAssertEqual(readOS2AvgCharWidth(from: try Data(contentsOf: corruptedSansDest)), 2025)
        XCTAssertEqual(readOS2AvgCharWidth(from: try Data(contentsOf: corruptedSerifDest)), 2028)
        XCTAssertEqual(
            readOS2AvgCharWidth(from: try Data(contentsOf: prefixFontsDir.appendingPathComponent("SourceHanSansCN-Medium.ttf"))),
            2025
        )
        XCTAssertEqual(
            readOS2AvgCharWidth(from: try Data(contentsOf: prefixFontsDir.appendingPathComponent("SourceHanSansCN-Bold.ttf"))),
            2025
        )
        XCTAssertEqual(
            readOS2AvgCharWidth(from: try Data(contentsOf: prefixFontsDir.appendingPathComponent("SourceHanSerifCN-Bold.ttf"))),
            2028
        )

        // Verify system.reg registers all 6 font weights.
        let sysReg = try String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        let registered = WineRegistryEditor.readSectionValues(in: sysReg, section: Self.systemRegFontsSection)
        XCTAssertEqual(registered["Source Han Sans CN (TrueType)"], "SourceHanSansCN-Regular.ttf")
        XCTAssertEqual(registered["Source Han Sans CN Medium (TrueType)"], "SourceHanSansCN-Medium.ttf")
        XCTAssertEqual(registered["Source Han Sans CN Bold (TrueType)"], "SourceHanSansCN-Bold.ttf")
        XCTAssertEqual(registered["Source Han Serif CN (TrueType)"], "SourceHanSerifCN-Regular.ttf")
        XCTAssertEqual(registered["Source Han Serif CN Bold (TrueType)"], "SourceHanSerifCN-Bold.ttf")
        XCTAssertEqual(registered["LXGW WenKai Mono (TrueType)"], "LXGWWenKaiMono-Regular.ttf")

        // Cleanup must keep all 6 managed multi-weight fonts.
        let cleanup = try WineFontManager.cleanConflictingFonts(prefixPath: prefix.path)
        XCTAssertTrue(cleanup.removedFiles.isEmpty)
        XCTAssertEqual(Set(cleanup.keptFiles), Set(expectedFiles))

        // Reset removes all multi-weight registrations from system.reg.
        _ = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "reset",
            panCJKFontSource: nil
        )
        let sysRegReset = try String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        let registeredAfterReset = WineRegistryEditor.readSectionValues(in: sysRegReset, section: Self.systemRegFontsSection)
        for key in [
            "Source Han Sans CN (TrueType)",
            "Source Han Sans CN Medium (TrueType)",
            "Source Han Sans CN Bold (TrueType)",
            "Source Han Serif CN (TrueType)",
            "Source Han Serif CN Bold (TrueType)",
            "LXGW WenKai Mono (TrueType)",
        ] {
            XCTAssertNil(registeredAfterReset[key], "Reset should remove \(key) from system.reg")
        }
    }

    func testApplyNotoAutoDiscoversSiblingMultiWeightFilesFromSameDirectory() throws {
        let fm = FileManager.default
        let cacheDir = tempRoot.appendingPathComponent("sibling-cache", isDirectory: true)
        let prefix = tempRoot.appendingPathComponent("sibling-prefix", isDirectory: true)
        let prefixFontsDir = prefix.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: prefixFontsDir, withIntermediateDirectories: true)

        let sansRegular = cacheDir.appendingPathComponent("SourceHanSansCN-Regular.ttf")
        let sansMedium = cacheDir.appendingPathComponent("SourceHanSansCN-Medium.ttf")
        let sansBold = cacheDir.appendingPathComponent("SourceHanSansCN-Bold.ttf")
        let serifRegular = cacheDir.appendingPathComponent("SourceHanSerifCN-Regular.ttf")
        let serifBold = cacheDir.appendingPathComponent("SourceHanSerifCN-Bold.ttf")
        let monoRegular = cacheDir.appendingPathComponent("LXGWWenKaiMono-Regular.ttf")

        for url in [sansRegular, sansMedium, sansBold, serifRegular, serifBold, monoRegular] {
            try makeSyntheticTTF(unitsPerEm: 2048, xAvgCharWidth: 2025, ulCodePageRange1: 0x00000001).write(to: url)
        }

        // Pass only primary URLs without explicit additionalWeights; sibling weights must be discovered.
        let result = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "noto",
            panCJKFontSource: sansRegular,
            fontSources: CJKFontSourceSet(sans: sansRegular, serif: serifRegular, mono: monoRegular)
        )

        XCTAssertEqual(
            Set(result.installedManagedFiles),
            Set([
                "SourceHanSansCN-Regular.ttf",
                "SourceHanSansCN-Medium.ttf",
                "SourceHanSansCN-Bold.ttf",
                "SourceHanSerifCN-Regular.ttf",
                "SourceHanSerifCN-Bold.ttf",
                "LXGWWenKaiMono-Regular.ttf",
            ])
        )
        let sysReg = try String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        let registered = WineRegistryEditor.readSectionValues(in: sysReg, section: Self.systemRegFontsSection)
        XCTAssertEqual(registered["Source Han Sans CN Medium (TrueType)"], "SourceHanSansCN-Medium.ttf")
        XCTAssertEqual(registered["Source Han Sans CN Bold (TrueType)"], "SourceHanSansCN-Bold.ttf")
        XCTAssertEqual(registered["Source Han Serif CN Bold (TrueType)"], "SourceHanSerifCN-Bold.ttf")
    }
}
