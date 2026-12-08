import XCTest
@testable import Port86Kit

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
}
