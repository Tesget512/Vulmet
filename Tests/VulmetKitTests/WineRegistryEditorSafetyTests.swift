import Foundation
import XCTest
@testable import VulmetKit

final class WineRegistryEditorSafetyTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-reg-safety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testReadRegistryFileInitializesOnlyWhenMissing() throws {
        let missing = tempRoot.appendingPathComponent("user.reg")
        let snapshot = try WineRegistryEditor.readRegistryFileWithEncoding(at: missing)
        XCTAssertFalse(snapshot.existedOnDisk)
        XCTAssertEqual(snapshot.text, WineRegistryEditor.defaultRegistryHeader)
        XCTAssertEqual(snapshot.encoding, .utf8)
    }

    func testReadRegistryFileThrowsOnDirectoryOrBrokenSymlink() throws {
        let dirAsReg = tempRoot.appendingPathComponent("user.reg", isDirectory: true)
        try FileManager.default.createDirectory(at: dirAsReg, withIntermediateDirectories: true)
        XCTAssertThrowsError(try WineRegistryEditor.readRegistryFile(at: dirAsReg))

        let brokenLink = tempRoot.appendingPathComponent("system.reg")
        try FileManager.default.createSymbolicLink(
            atPath: brokenLink.path,
            withDestinationPath: tempRoot.appendingPathComponent("nonexistent.reg").path
        )
        XCTAssertThrowsError(try WineRegistryEditor.readRegistryFile(at: brokenLink))
    }

    func testNonUTF8RegistryFileIsPreservedLosslesslyWithoutWiping() throws {
        let prefixDir = tempRoot.appendingPathComponent("legacy-gbk-prefix", isDirectory: true)
        try FileManager.default.createDirectory(at: prefixDir, withIntermediateDirectories: true)
        let userRegURL = prefixDir.appendingPathComponent("user.reg")

        // Construct raw bytes containing invalid UTF-8 sequences (e.g., Shift-JIS / GBK bytes 0x82 0xA0 and 0xB0 0xA1).
        var raw = Data("WINE REGISTRY Version 2\n\n[Software\\\\LegacyGame]\n\"SaveName\"=\"".utf8)
        let legacyBytes = Data([0x82, 0xA0, 0xB0, 0xA1, 0xFF])
        raw.append(legacyBytes)
        raw.append(Data("\"\n".utf8))
        try raw.write(to: userRegURL)

        // Verify Foundation UTF-8 decoding indeed fails on these bytes.
        XCTAssertNil(String(data: raw, encoding: .utf8))

        // Updating DPI must preserve the existing section and raw non-UTF-8 bytes instead of wiping user.reg.
        try WineRegistryEditor.applyDPI(prefixPath: prefixDir.path, dpi: 144)

        let afterData = try Data(contentsOf: userRegURL)
        XCTAssertTrue(
            afterData.range(of: legacyBytes) != nil,
            "Existing non-UTF-8 bytes must be preserved 1:1 without wiping or corrupting user.reg"
        )
        let afterText = try WineRegistryEditor.readRegistryFile(at: userRegURL)
        XCTAssertTrue(afterText.contains("[Software\\\\LegacyGame]"))
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: afterText,
                section: "[Control Panel\\\\Desktop]",
                key: "\"LogPixels\""
            ),
            "dword:00000090"
        )
    }

    func testUpsertRegValueReplacesMultilineHexContinuationCleanly() {
        let initial = """
        WINE REGISTRY Version 2

        [Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Internet Settings\\\\Connections] 1700000000
        "DefaultConnectionSettings"=hex:46,00,00,00,01,00,00,00,\\
          01,00,00,00,00,00,00,00,\\
          00,00,00,00
        "SavedLegacySettings"=hex:46,00,00,00,02,00,00,00,\\
          aa,bb,cc,dd
        "OtherKey"="keep"

        """

        let updated = WineRegistryEditor.upsertRegValue(
            in: initial,
            section: "[Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Internet Settings\\\\Connections]",
            key: "\"DefaultConnectionSettings\"",
            value: "hex:46,00,00,00,09,00,00,00"
        )

        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: updated,
                section: "[Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Internet Settings\\\\Connections]",
                key: "\"DefaultConnectionSettings\""
            ),
            "hex:46,00,00,00,09,00,00,00"
        )
        XCTAssertFalse(
            updated.contains("01,00,00,00,00,00,00,00"),
            "Orphaned continuation lines from previous hex value must be removed"
        )
        XCTAssertEqual(
            WineRegistryEditor.normalizeHexRegValue(
                WineRegistryEditor.readRegValue(
                    in: updated,
                    section: "[Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Internet Settings\\\\Connections]",
                    key: "\"SavedLegacySettings\""
                )
            ),
            "hex:46,00,00,00,02,00,00,00,aa,bb,cc,dd",
            "Unrelated multiline hex value in the same section must remain intact"
        )
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: updated,
                section: "[Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Internet Settings\\\\Connections]",
                key: "\"OtherKey\""
            ),
            "\"keep\""
        )
    }

    func testApplyDPIWritesToPhysicalControlSet001SectionInSystemReg() throws {
        let prefixDir = tempRoot.appendingPathComponent("dpi-prefix", isDirectory: true)
        try FileManager.default.createDirectory(at: prefixDir, withIntermediateDirectories: true)
        let sysRegURL = prefixDir.appendingPathComponent("system.reg")
        try "WINE REGISTRY Version 2\n".write(to: sysRegURL, atomically: true, encoding: .utf8)

        try WineRegistryEditor.applyDPI(prefixPath: prefixDir.path, dpi: 192)

        let sysReg = try WineRegistryEditor.readRegistryFile(at: sysRegURL)
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: sysReg,
                section: "[System\\\\ControlSet001\\\\Hardware Profiles\\\\Current\\\\Software\\\\Fonts]",
                key: "\"LogPixels\""
            ),
            "dword:000000c0"
        )
        XCTAssertFalse(
            sysReg.contains("[System\\\\CurrentControlSet\\\\Hardware Profiles\\\\Current\\\\Software\\\\Fonts]"),
            "Direct system.reg edit must target physical ControlSet001 instead of runtime symlink CurrentControlSet"
        )
    }

    func testApplyDLLOverridesEscapesSpecialCharactersInKeyNames() throws {
        let prefixDir = tempRoot.appendingPathComponent("dll-escape-prefix", isDirectory: true)
        try FileManager.default.createDirectory(at: prefixDir, withIntermediateDirectories: true)

        let applied = try WineRegistryEditor.applyDLLOverrides(
            prefixPath: prefixDir.path,
            specifications: #"C:\Game\custom"mod=native,builtin;dxgi=native,builtin"#
        )
        XCTAssertEqual(applied[#"C:\Game\custom"mod"#], "native,builtin")
        XCTAssertEqual(applied["dxgi"], "native,builtin")

        let userReg = try WineRegistryEditor.readRegistryFile(at: prefixDir.appendingPathComponent("user.reg"))
        XCTAssertTrue(
            userReg.contains(#""C:\\Game\\custom\"mod"="native,builtin""#),
            "Backslashes and quotes in DLL override keys must be escaped for Wine registry syntax"
        )
        let parsed = WineRegistryEditor.readSectionValues(in: userReg, section: "[Software\\\\Wine\\\\DllOverrides]")
        XCTAssertEqual(parsed[#"C:\Game\custom"mod"#], "native,builtin")
        XCTAssertEqual(parsed["dxgi"], "native,builtin")
    }
}
