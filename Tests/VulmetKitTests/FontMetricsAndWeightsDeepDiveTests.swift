import Foundation
import XCTest
@testable import VulmetKit

final class FontMetricsAndWeightsDeepDiveTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-font-deep-dive-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    /// Builds a valid static TrueType binary containing `OS/2`, `glyf`, `head`, `hhea`, and `name` tables,
    /// mirroring real Source Han Sans/Serif SFNT metrics (`upem=2048`, `xAvgCharWidth=2028`,
    /// `typo=1802/-246`, `win=2357/586`).
    private func makeRichSyntheticTTF(
        familyName: String = "Source Han Sans CN",
        subfamily: String = "Regular",
        unitsPerEm: UInt16 = 2048,
        xAvgCharWidth: Int16 = 2028,
        typoAscender: Int16 = 1802,
        typoDescender: Int16 = -246,
        winAscent: UInt16 = 2357,
        winDescent: UInt16 = 586,
        ulCodePageRange1: UInt32 = 0x60060107
    ) -> Data {
        func putU16(_ v: UInt16, into d: inout Data, at off: Int) {
            d[off] = UInt8((v >> 8) & 0xFF)
            d[off + 1] = UInt8(v & 0xFF)
        }
        func putI16(_ v: Int16, into d: inout Data, at off: Int) {
            putU16(UInt16(bitPattern: v), into: &d, at: off)
        }
        func putU32(_ v: UInt32, into d: inout Data, at off: Int) {
            d[off] = UInt8((v >> 24) & 0xFF)
            d[off + 1] = UInt8((v >> 16) & 0xFF)
            d[off + 2] = UInt8((v >> 8) & 0xFF)
            d[off + 3] = UInt8(v & 0xFF)
        }
        func appendU16(_ v: UInt16, to d: inout Data) {
            d.append(UInt8((v >> 8) & 0xFF))
            d.append(UInt8(v & 0xFF))
        }
        func appendU32(_ v: UInt32, to d: inout Data) {
            d.append(UInt8((v >> 24) & 0xFF))
            d.append(UInt8((v >> 16) & 0xFF))
            d.append(UInt8((v >> 8) & 0xFF))
            d.append(UInt8(v & 0xFF))
        }

        var head = Data(repeating: 0, count: 54)
        putU16(unitsPerEm, into: &head, at: 18)

        var hhea = Data(repeating: 0, count: 36)
        putI16(Int16(clamping: Int(winAscent)), into: &hhea, at: 4)
        putI16(Int16(clamping: -Int(winDescent)), into: &hhea, at: 6)
        putI16(0, into: &hhea, at: 8)

        var os2 = Data(repeating: 0, count: 96)
        putU16(3, into: &os2, at: 0)
        putI16(xAvgCharWidth, into: &os2, at: 2)
        putI16(typoAscender, into: &os2, at: 68)
        putI16(typoDescender, into: &os2, at: 70)
        putU16(winAscent, into: &os2, at: 74)
        putU16(winDescent, into: &os2, at: 76)
        putU32(ulCodePageRange1, into: &os2, at: 78)

        let name = WineFontManager.buildAliasNameTable(
            alias: FontFamilyAlias(englishName: familyName, localizedName: nil, localizedLangID: 0x0409, postScriptBase: "SynthFont"),
            subfamily: subfamily
        )
        let glyf = Data(repeating: 0xAB, count: 64)

        let entries: [(tag: String, payload: Data)] = [
            ("OS/2", os2),
            ("glyf", glyf),
            ("head", head),
            ("hhea", hhea),
            ("name", name),
        ]

        let numTables = entries.count
        var data = Data([0x00, 0x01, 0x00, 0x00])
        appendU16(UInt16(numTables), to: &data)
        appendU16(64, to: &data) // searchRange
        appendU16(2, to: &data)  // entrySelector
        appendU16(UInt16(numTables * 16 - 64), to: &data) // rangeShift

        let dataStart = 12 + numTables * 16
        var blob = Data()
        var headOffset = 0
        for entry in entries {
            let off = dataStart + blob.count
            if entry.tag == "head" { headOffset = off }
            data.append(contentsOf: entry.tag.utf8)
            appendU32(WineFontManager.calcSFNTChecksum(entry.payload), to: &data)
            appendU32(UInt32(off), to: &data)
            appendU32(UInt32(entry.payload.count), to: &data)
            blob.append(entry.payload)
            let pad = (4 - (entry.payload.count & 3)) & 3
            if pad > 0 { blob.append(contentsOf: repeatElement(UInt8(0), count: pad)) }
        }
        data.append(blob)

        let wholeSum = WineFontManager.calcSFNTChecksum(data)
        let adj: UInt32 = 0xB1B0AFBA &- wholeSum
        putU32(adj, into: &data, at: headOffset + 8)
        return data
    }

    private func readU16(_ d: Data, at off: Int) -> UInt16 {
        (UInt16(d[off]) << 8) | UInt16(d[off + 1])
    }

    private func readI16(_ d: Data, at off: Int) -> Int16 {
        Int16(bitPattern: readU16(d, at: off))
    }

    private func readU32(_ d: Data, at off: Int) -> UInt32 {
        (UInt32(d[off]) << 24) | (UInt32(d[off + 1]) << 16) | (UInt32(d[off + 2]) << 8) | UInt32(d[off + 3])
    }

    private func decodeWinNameRecords(from nameTable: Data) -> [String: String] {
        let count = Int(readU16(nameTable, at: 2))
        let strOff = Int(readU16(nameTable, at: 4))
        var out: [String: String] = [:]
        for i in 0..<count {
            let ro = 6 + i * 12
            let pid = readU16(nameTable, at: ro)
            let lid = readU16(nameTable, at: ro + 4)
            let nid = readU16(nameTable, at: ro + 6)
            let len = Int(readU16(nameTable, at: ro + 8))
            let off = Int(readU16(nameTable, at: ro + 10))
            if pid == 3, strOff + off + len <= nameTable.count {
                let slice = Data(nameTable[(strOff + off)..<(strOff + off + len)])
                if let s = String(data: slice, encoding: .utf16BigEndian) {
                    out["\(nid)@\(String(format: "%04x", lid))"] = s
                }
            }
        }
        return out
    }

    /// Reproduces the exact `tenmao2_Gemini4neon.exe` Wine GDI math:
    /// `CreateFontW(+26, 13, ..., "NSimSun", Bold)` and `CreateFontW(-26, 13, ...)` MUST both
    /// resolve to `ppem == 26`, `unscaledAvgW == 13`, `scale_x == 1.0` after SFNT patching.
    func testJointOS2NormalizationRestoresExactSquareAspectRatioForPositiveAndNegativeLfHeight() throws {
        let raw = makeRichSyntheticTTF(
            familyName: "Source Han Serif CN",
            subfamily: "Bold",
            unitsPerEm: 2048,
            xAvgCharWidth: 2028,
            typoAscender: 1802,
            typoDescender: -246,
            winAscent: 2357,
            winDescent: 586
        )
        XCTAssertTrue(WineFontManager.verifySFNTChecksums(data: raw))

        let (patched, res) = WineFontManager.patchPanCJKTTFDataForWine(raw, filename: "SourceHanSerifCN-Bold.ttf")
        XCTAssertTrue(res.patched)
        XCTAssertEqual(res.unitsPerEm, 2048)
        XCTAssertEqual(res.oldAvgCharWidth, 2028)
        XCTAssertEqual(res.newAvgCharWidth, 1024)
        XCTAssertEqual(res.oldWinAscent, 2357)
        XCTAssertEqual(res.newWinAscent, 1802)
        XCTAssertEqual(res.oldWinDescent, 586)
        XCTAssertEqual(res.newWinDescent, 246)
        XCTAssertTrue(WineFontManager.verifySFNTChecksums(data: patched))

        // Simulate Wine win32u/freetype.c for CreateFontW(+26, 13) AND CreateFontW(-26, 13).
        let upem = Double(res.unitsPerEm)
        let winSpan = Double(res.newWinAscent) + Double(res.newWinDescent)
        let avgW = Double(res.newAvgCharWidth)

        let ppemPositive = (26.0 * upem / winSpan).rounded()
        let unscaledAvgPositive = (ppemPositive * avgW / upem).rounded()
        let scaleXPositive = 13.0 / unscaledAvgPositive
        XCTAssertEqual(ppemPositive, 26.0)
        XCTAssertEqual(unscaledAvgPositive, 13.0)
        XCTAssertEqual(scaleXPositive, 1.0, accuracy: 0.001)

        let ppemNegative = 26.0
        let unscaledAvgNegative = (ppemNegative * avgW / upem).rounded()
        let scaleXNegative = 13.0 / unscaledAvgNegative
        XCTAssertEqual(unscaledAvgNegative, 13.0)
        XCTAssertEqual(scaleXNegative, 1.0, accuracy: 0.001)
    }

    /// Verifies that zero-duplication `.ttc` alias collections share `glyf`/`OS/2`/`head`/`hhea` by offset
    /// while exposing genuine Windows CJK family names (e.g. `SimHei` / `黑体`) so Chromium's sandboxed
    /// DirectWrite proxy accepts them natively without falling back to subset webfonts or Arial Unicode MS.
    func testBuildAliasedTTCSharesGlyphTablesAndExposesGenuineMultiWeightAliases() throws {
        let mediumTTF = makeRichSyntheticTTF(
            familyName: "Source Han Sans CN",
            subfamily: "Medium",
            unitsPerEm: 2048,
            xAvgCharWidth: 2025,
            typoAscender: 1802,
            typoDescender: -246,
            winAscent: 2376,
            winDescent: 590
        )
        let (patched, _) = WineFontManager.patchPanCJKTTFDataForWine(mediumTTF, filename: "SourceHanSansCN-Medium.ttf")
        let ttc = try XCTUnwrap(
            WineFontManager.buildAliasedTTCData(
                fromPatchedTTF: patched,
                aliases: FontCatalog.standardSansAliases,
                subfamily: "Medium"
            )
        )

        // Validate TTC header (`ttcf` v1.0, 1 + 11 = 12 faces)
        XCTAssertEqual(String(decoding: ttc[0..<4], as: UTF8.self), "ttcf")
        XCTAssertEqual(readU16(ttc, at: 4), 1)
        XCTAssertEqual(readU16(ttc, at: 6), 0)
        let numFonts = Int(readU32(ttc, at: 8))
        XCTAssertEqual(numFonts, 1 + FontCatalog.standardSansAliases.count)

        // Verify every face shares the exact same `glyf` offset (zero duplication) and valid table checksums.
        var glyfOffsets = Set<UInt32>()
        var simHeiNames: [String: String] = [:]
        for fi in 0..<numFonts {
            let dirOff = Int(readU32(ttc, at: 12 + fi * 4))
            XCTAssertEqual(readU32(ttc, at: dirOff), 0x00010000)
            let nt = Int(readU16(ttc, at: dirOff + 4))
            for ti in 0..<nt {
                let recOff = dirOff + 12 + ti * 16
                let tag = String(decoding: ttc[recOff..<(recOff + 4)], as: UTF8.self)
                let recordedSum = readU32(ttc, at: recOff + 4)
                let toff = Int(readU32(ttc, at: recOff + 8))
                let tlen = Int(readU32(ttc, at: recOff + 12))
                let slice = Data(ttc[toff..<(toff + tlen)])
                XCTAssertEqual(WineFontManager.calcSFNTChecksum(slice), recordedSum, "Checksum mismatch for \(tag) face \(fi)")
                if tag == "glyf" {
                    glyfOffsets.insert(UInt32(toff))
                }
                if tag == "name" && fi == 1 {
                    simHeiNames = decodeWinNameRecords(from: slice)
                }
            }
        }
        XCTAssertEqual(glyfOffsets.count, 1, "All TTC faces must share the single glyf table offset")

        // Face 1 must be SimHei / 黑体 with Medium typographic metadata (ID 16 = SimHei, ID 17 = Medium).
        XCTAssertEqual(simHeiNames["1@0409"], "SimHei Medium")
        XCTAssertEqual(simHeiNames["2@0409"], "Regular")
        XCTAssertEqual(simHeiNames["16@0409"], "SimHei")
        XCTAssertEqual(simHeiNames["17@0409"], "Medium")
        XCTAssertEqual(simHeiNames["16@0804"], "\u{9ED1}\u{4F53}")
    }

    /// End-to-end preset switching test: `noto` -> `galgame-cn` -> `lxgw` -> `reset` must generate
    /// `.ttc` collections for rich TTFs and cleanly remove inactive roles' `.ttc` files on mode switch.
    func testPresetSwitchingGeneratesAndCleansManagedTTCCollections() throws {
        let fm = FileManager.default
        let cacheDir = tempRoot.appendingPathComponent("cache", isDirectory: true)
        let prefix = tempRoot.appendingPathComponent("prefix", isDirectory: true)
        let fontsDir = prefix.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)

        let sansReg = cacheDir.appendingPathComponent("SourceHanSansCN-Regular.ttf")
        let sansMed = cacheDir.appendingPathComponent("SourceHanSansCN-Medium.ttf")
        let sansBold = cacheDir.appendingPathComponent("SourceHanSansCN-Bold.ttf")
        let serifReg = cacheDir.appendingPathComponent("SourceHanSerifCN-Regular.ttf")
        let serifBold = cacheDir.appendingPathComponent("SourceHanSerifCN-Bold.ttf")
        let monoReg = cacheDir.appendingPathComponent("LXGWWenKaiMono-Regular.ttf")
        let lxgwSingle = cacheDir.appendingPathComponent("LXGWNeoXiHeiPlus.ttf")

        try makeRichSyntheticTTF(familyName: "Source Han Sans CN", subfamily: "Regular").write(to: sansReg)
        try makeRichSyntheticTTF(familyName: "Source Han Sans CN", subfamily: "Medium").write(to: sansMed)
        try makeRichSyntheticTTF(familyName: "Source Han Sans CN", subfamily: "Bold").write(to: sansBold)
        try makeRichSyntheticTTF(familyName: "Source Han Serif CN", subfamily: "Regular").write(to: serifReg)
        try makeRichSyntheticTTF(familyName: "Source Han Serif CN", subfamily: "Bold").write(to: serifBold)
        try makeRichSyntheticTTF(familyName: "LXGW WenKai Mono", subfamily: "Regular", unitsPerEm: 1000, xAvgCharWidth: 500, typoAscender: 880, typoDescender: -120, winAscent: 928, winDescent: 241).write(to: monoReg)
        try makeRichSyntheticTTF(familyName: "LXGW Neo XiHei Plus", subfamily: "Regular", unitsPerEm: 2048, xAvgCharWidth: 1978, typoAscender: 1802, typoDescender: -246, winAscent: 1876, winDescent: 571).write(to: lxgwSingle)

        let sources = CJKFontSourceSet(sans: sansReg, serif: serifReg, mono: monoReg, lxgwSingle: lxgwSingle)

        // 1. noto -> 6 .ttc collections installed
        let notoRes = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "noto",
            panCJKFontSource: sansReg,
            fontSources: sources
        )
        XCTAssertEqual(
            Set(notoRes.installedManagedFiles),
            Set([
                "SourceHanSansCN-Regular.ttc",
                "SourceHanSansCN-Medium.ttc",
                "SourceHanSansCN-Bold.ttc",
                "SourceHanSerifCN-Regular.ttc",
                "SourceHanSerifCN-Bold.ttc",
                "LXGWWenKaiMono-Regular.ttc",
            ])
        )
        XCTAssertTrue(fm.fileExists(atPath: fontsDir.appendingPathComponent("SourceHanSansCN-Regular.ttc").path))
        XCTAssertFalse(fm.fileExists(atPath: fontsDir.appendingPathComponent("SourceHanSansCN-Regular.ttf").path))

        // 2. galgame-cn -> serif .ttc must be removed so NSimSun/SimSun resolve to Source Han Sans CN
        let galRes = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "galgame-cn",
            panCJKFontSource: sansReg,
            fontSources: sources
        )
        XCTAssertFalse(fm.fileExists(atPath: fontsDir.appendingPathComponent("SourceHanSerifCN-Regular.ttc").path))
        XCTAssertFalse(fm.fileExists(atPath: fontsDir.appendingPathComponent("SourceHanSerifCN-Bold.ttc").path))
        XCTAssertTrue(galRes.installedManagedFiles.contains("SourceHanSansCN-Regular.ttc"))

        // 3. lxgw -> only LXGWNeoXiHeiPlus.ttc remains
        let lxgwRes = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "lxgw",
            panCJKFontSource: lxgwSingle,
            fontSources: sources
        )
        XCTAssertEqual(lxgwRes.installedManagedFiles, ["LXGWNeoXiHeiPlus.ttc"])
        XCTAssertFalse(fm.fileExists(atPath: fontsDir.appendingPathComponent("SourceHanSansCN-Regular.ttc").path))

        // 4. reset -> generated .ttc alias collection removed so native Windows fonts are unshadowed
        _ = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefix.path,
            mode: "reset",
            panCJKFontSource: nil
        )
        XCTAssertFalse(fm.fileExists(atPath: fontsDir.appendingPathComponent("LXGWNeoXiHeiPlus.ttc").path))
    }
}
