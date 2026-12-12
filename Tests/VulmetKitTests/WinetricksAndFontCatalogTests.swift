import XCTest
@testable import VulmetKit

final class WinetricksAndFontCatalogTests: XCTestCase {
    func testWinetricksCatalogCoversAllFiveCategoriesAndPresets() {
        for category in WinetricksCategory.allCases {
            XCTAssertFalse(WinetricksCatalog.items(in: category).isEmpty, "Category \(category.rawValue) should not be empty")
        }
        let presetIDs = Set(WinetricksCatalog.presets.map(\.id))
        XCTAssertTrue(presetIDs.isSuperset(of: ["standard", "game", "galgame", "app", "media"]))
        let installed = WinetricksCatalog.installedSet(from: [" VCRUN2022 ", "d3dcompiler_47", ""])
        XCTAssertTrue(installed.contains("vcrun2022"))
        XCTAssertTrue(installed.contains("d3dcompiler_47"))
        XCTAssertEqual(installed.count, 2)
    }

    func testFontCatalogDefinesFourScriptsAndValidatesMagicBytes() throws {
        let ids = FontCatalog.scriptPacks.map(\.id)
        XCTAssertEqual(ids, ["sc", "tc", "jp", "kr"])
        XCTAssertTrue(FontCatalog.scriptPacks.first(where: { $0.id == "kr" })?.bundledByDefault ?? false)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("port86-font-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let ttf = tmp.appendingPathComponent("good.ttf")
        try Data([0x00, 0x01, 0x00, 0x00] + Array(repeating: UInt8(0), count: 32)).write(to: ttf)
        XCTAssertTrue(FontCatalog.validateFontFile(at: ttf).isValid)

        let otf = tmp.appendingPathComponent("good.otf")
        try Data([0x4F, 0x54, 0x54, 0x4F] + Array(repeating: UInt8(0), count: 32)).write(to: otf)
        XCTAssertTrue(FontCatalog.validateFontFile(at: otf).isValid)

        let bad = tmp.appendingPathComponent("corrupt.ttf")
        try Data("not a real font".utf8).write(to: bad)
        XCTAssertFalse(FontCatalog.validateFontFile(at: bad).isValid)

        let wrongExt = tmp.appendingPathComponent("note.txt")
        try Data([0x00, 0x01, 0x00, 0x00] + Array(repeating: UInt8(0), count: 32)).write(to: wrongExt)
        XCTAssertFalse(FontCatalog.validateFontFile(at: wrongExt).isValid)

        // Strict static TrueType check must accept 00 01 00 00 .ttf and reject OTTO .otf / .ttc.
        XCTAssertTrue(FontCatalog.validateStaticTrueTypeFile(at: ttf).isValid)
        XCTAssertFalse(FontCatalog.validateStaticTrueTypeFile(at: otf).isValid)
        let fakeOtfNamedTTF = tmp.appendingPathComponent("disguised.ttf")
        try Data([0x4F, 0x54, 0x54, 0x4F] + Array(repeating: UInt8(0), count: 32)).write(to: fakeOtfNamedTTF)
        XCTAssertFalse(FontCatalog.validateStaticTrueTypeFile(at: fakeOtfNamedTTF).isValid)

        // Verify managed CJK catalog never uses .otf or .7z archives.
        for asset in FontCatalog.managedCJKAssets {
            XCTAssertTrue(asset.filename.lowercased().hasSuffix(".ttf"))
            XCTAssertFalse(asset.downloadURLString.lowercased().hasSuffix(".7z"))
            XCTAssertFalse(asset.downloadURLString.lowercased().hasSuffix(".otf"))
        }
    }

    func testHasPanCJKFontInstalledIgnoresCorefontsAndDetectsPanCJK() throws {
        let fm = FileManager.default
        let prefix = fm.temporaryDirectory.appendingPathComponent("port86-pancjk-test-\(UUID().uuidString)", isDirectory: true)
        let fontsDir = prefix.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        try fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: prefix) }

        let validTTF = Data([0x00, 0x01, 0x00, 0x00] + Array(repeating: UInt8(0), count: 32))

        // Empty prefix has no Pan-CJK font.
        XCTAssertFalse(WineFontManager.hasPanCJKFontInstalled(prefixPath: prefix.path))

        // Installing only Latin corefonts must NOT satisfy Pan-CJK coverage.
        try validTTF.write(to: fontsDir.appendingPathComponent("arial.ttf"))
        try validTTF.write(to: fontsDir.appendingPathComponent("times.ttf"))
        XCTAssertFalse(WineFontManager.hasPanCJKFontInstalled(prefixPath: prefix.path))

        // Corefonts should not be misclassified as builtin Pan-CJK or custom CJK fonts.
        let coreOnlyList = WineFontManager.listPrefixFonts(prefixPath: prefix.path)
        XCTAssertEqual(coreOnlyList.count, 2)
        XCTAssertTrue(coreOnlyList.allSatisfy { !$0.builtin && !$0.custom })

        // Installing LXGWNeoXiHeiPlus.ttf satisfies Pan-CJK coverage.
        try validTTF.write(to: fontsDir.appendingPathComponent(WineFontManager.defaultPanCJKFilename))
        XCTAssertTrue(WineFontManager.hasPanCJKFontInstalled(prefixPath: prefix.path))

        let withPanCJK = WineFontManager.listPrefixFonts(prefixPath: prefix.path)
        let panItem = try XCTUnwrap(withPanCJK.first(where: { $0.filename == WineFontManager.defaultPanCJKFilename }))
        XCTAssertTrue(panItem.builtin)
        XCTAssertFalse(panItem.custom)
    }

    func testOfflineWinetricksScriptCatalogParserCoversCategoriesSearchAndConflictHints() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scriptURL = repoRoot.appendingPathComponent("Resources/tools/winetricks")
        XCTAssertTrue(FileManager.default.fileExists(atPath: scriptURL.path))

        let entries = try WinetricksScriptCatalogParser.loadCachedCatalog(from: scriptURL.path)
        XCTAssertGreaterThan(entries.count, 500, "Bundled winetricks script should yield full offline catalog")

        // Cache hit must return identical entries without re-parsing errors
        let cached = try WinetricksScriptCatalogParser.loadCachedCatalog(from: scriptURL.path)
        XCTAssertEqual(cached.count, entries.count)

        let dlls = WinetricksScriptCatalogParser.filter(entries: entries, category: .dlls, query: "")
        let fonts = WinetricksScriptCatalogParser.filter(entries: entries, category: .fonts, query: "")
        let settings = WinetricksScriptCatalogParser.filter(entries: entries, category: .settings, query: "")
        XCTAssertGreaterThan(dlls.count, 250)
        XCTAssertGreaterThan(fonts.count, 30)
        XCTAssertGreaterThan(settings.count, 100)

        // Verify specific well-known entries and search filtering
        let vc2019 = try XCTUnwrap(entries.first(where: { $0.verb == "vcrun2019" }))
        XCTAssertEqual(vc2019.category, .dlls)
        XCTAssertFalse(vc2019.title.isEmpty)

        let corefontsHits = WinetricksScriptCatalogParser.filter(entries: entries, category: .fonts, query: "corefonts")
        XCTAssertTrue(corefontsHits.contains(where: { $0.verb == "corefonts" }))

        let lav702 = try XCTUnwrap(entries.first(where: { $0.verb == "lavfilters702" }))
        XCTAssertTrue(lav702.conflicts.contains("lavfilters"))

        // Conflict hints: vcrun2019 warns when native vcrun2022 is present
        let vcConflictHint = WinetricksScriptCatalogParser.conflictHint(
            for: vc2019,
            installedVerbs: [],
            selectedVerbs: [],
            hasNativeVC2022: true,
            isChinese: true
        )
        XCTAssertNotNil(vcConflictHint)
        XCTAssertTrue(vcConflictHint?.contains("vcrun2022") == true)

        // Conflict hints: declared conflicts in w_metadata are surfaced
        let lavConflictHint = WinetricksScriptCatalogParser.conflictHint(
            for: lav702,
            installedVerbs: ["lavfilters"],
            selectedVerbs: [],
            hasNativeVC2022: false,
            isChinese: false
        )
        XCTAssertNotNil(lavConflictHint)
        XCTAssertTrue(lavConflictHint?.contains("lavfilters") == true)
    }

    func testValidateStaticTrueTypeFileSupportsStagedTmpWithExpectedFilename() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-font-tmp-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let validTmp = tmp.appendingPathComponent(".SourceHanSansCN-Regular.ttf.download-1234.tmp")
        var ttfBytes = Data([0x00, 0x01, 0x00, 0x00])
        ttfBytes.append(Data(repeating: 0x00, count: 64))
        try ttfBytes.write(to: validTmp)

        // Without expectedFilename, .tmp is rejected as unsupported extension.
        XCTAssertFalse(FontCatalog.validateStaticTrueTypeFile(at: validTmp).isValid)
        // With expectedFilename ending in .ttf, valid 00 01 00 00 SFNT payload passes.
        XCTAssertTrue(
            FontCatalog.validateStaticTrueTypeFile(
                at: validTmp,
                expectedFilename: "SourceHanSansCN-Regular.ttf"
            ).isValid
        )
        // Non-.ttf expectedFilename is still rejected even with 00 01 00 00 bytes.
        XCTAssertFalse(
            FontCatalog.validateStaticTrueTypeFile(
                at: validTmp,
                expectedFilename: "SourceHanSansCN-Regular.otf"
            ).isValid
        )

        // OpenType CFF (OTTO) payload inside a .tmp file is still rejected even with .ttf expectedFilename.
        let otfTmp = tmp.appendingPathComponent(".Fake.ttf.download-5678.tmp")
        var otfBytes = Data([0x4F, 0x54, 0x54, 0x4F])
        otfBytes.append(Data(repeating: 0x00, count: 64))
        try otfBytes.write(to: otfTmp)
        XCTAssertFalse(
            FontCatalog.validateStaticTrueTypeFile(
                at: otfTmp,
                expectedFilename: "Fake.ttf"
            ).isValid
        )
    }
}
