import Foundation
import XCTest
@testable import Port86Kit

final class PEDependencyScannerTests: XCTestCase {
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

    /// Builds a minimal valid PE32 or PE32+ executable with a single `.idata` section containing
    /// an `IMAGE_IMPORT_DESCRIPTOR` table for `dllNames`.
    private func synthesizePE(is64Bit: Bool, dllNames: [String]) -> Data {
        let eLfanew: UInt32 = 0x80
        let optHeaderSize: UInt16 = is64Bit ? 240 : 224
        let idataRVA: UInt32 = 0x2000
        let idataRawPtr: UInt32 = 0x400

        var idata = Data()
        let descriptorTableBytes = (dllNames.count + 1) * 20
        var stringCursor = UInt32(descriptorTableBytes)
        var nameRVAs: [UInt32] = []
        var stringBlob = Data()
        for name in dllNames {
            nameRVAs.append(idataRVA + stringCursor)
            let bytes = Array(name.utf8) + [0]
            stringBlob.append(contentsOf: bytes)
            stringCursor += UInt32(bytes.count)
        }

        for rva in nameRVAs {
            appendUInt32LE(&idata, 0)     // OriginalFirstThunk
            appendUInt32LE(&idata, 0)     // TimeDateStamp
            appendUInt32LE(&idata, 0)     // ForwarderChain
            appendUInt32LE(&idata, rva)   // Name RVA
            appendUInt32LE(&idata, 0)     // FirstThunk
        }
        // Null sentinel descriptor (20 zero bytes)
        idata.append(Data(repeating: 0, count: 20))
        idata.append(stringBlob)

        var pe = Data(repeating: 0, count: Int(idataRawPtr) + idata.count)
        // DOS header
        pe[0] = 0x4D // 'M'
        pe[1] = 0x5A // 'Z'
        pe.replaceSubrange(0x3C..<0x40, with: withUnsafeBytes(of: eLfanew.littleEndian) { Data($0) })

        // PE\0\0
        let peOff = Int(eLfanew)
        pe[peOff] = 0x50
        pe[peOff + 1] = 0x45
        pe[peOff + 2] = 0x00
        pe[peOff + 3] = 0x00

        // COFF header (20 bytes)
        let coffOff = peOff + 4
        let machine: UInt16 = is64Bit ? 0x8664 : 0x014C
        let numSections: UInt16 = 1
        pe.replaceSubrange(coffOff..<(coffOff + 2), with: withUnsafeBytes(of: machine.littleEndian) { Data($0) })
        pe.replaceSubrange((coffOff + 2)..<(coffOff + 4), with: withUnsafeBytes(of: numSections.littleEndian) { Data($0) })
        pe.replaceSubrange((coffOff + 16)..<(coffOff + 18), with: withUnsafeBytes(of: optHeaderSize.littleEndian) { Data($0) })

        // Optional header
        let optOff = coffOff + 20
        let magic: UInt16 = is64Bit ? 0x20B : 0x10B
        pe.replaceSubrange(optOff..<(optOff + 2), with: withUnsafeBytes(of: magic.littleEndian) { Data($0) })
        let numRvaOff = optOff + (is64Bit ? 108 : 92)
        let ddOff = optOff + (is64Bit ? 112 : 96)
        let numDirs: UInt32 = 16
        pe.replaceSubrange(numRvaOff..<(numRvaOff + 4), with: withUnsafeBytes(of: numDirs.littleEndian) { Data($0) })
        // DataDirectory[1] = Import Table (RVA, Size)
        let importDirSize = UInt32(descriptorTableBytes)
        pe.replaceSubrange((ddOff + 8)..<(ddOff + 12), with: withUnsafeBytes(of: idataRVA.littleEndian) { Data($0) })
        pe.replaceSubrange((ddOff + 12)..<(ddOff + 16), with: withUnsafeBytes(of: importDirSize.littleEndian) { Data($0) })

        // Section Header[0] = .idata
        let secOff = optOff + Int(optHeaderSize)
        let secName = Array(".idata\0\0".utf8)
        pe.replaceSubrange(secOff..<(secOff + 8), with: secName)
        let rawSize = UInt32(idata.count)
        pe.replaceSubrange((secOff + 8)..<(secOff + 12), with: withUnsafeBytes(of: rawSize.littleEndian) { Data($0) })
        pe.replaceSubrange((secOff + 12)..<(secOff + 16), with: withUnsafeBytes(of: idataRVA.littleEndian) { Data($0) })
        pe.replaceSubrange((secOff + 16)..<(secOff + 20), with: withUnsafeBytes(of: rawSize.littleEndian) { Data($0) })
        pe.replaceSubrange((secOff + 20)..<(secOff + 24), with: withUnsafeBytes(of: idataRawPtr.littleEndian) { Data($0) })

        // Section body
        pe.replaceSubrange(Int(idataRawPtr)..<(Int(idataRawPtr) + idata.count), with: idata)
        return pe
    }

    func testScansSynthesizedPE32AndPE32PlusImportsAndSuggestsMissingRuntimes() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
            .appendingPathComponent("port86-pescan-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("prefix", isDirectory: true)
        let sys32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let syswow = prefix.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
        try fm.createDirectory(at: sys32, withIntermediateDirectories: true)
        try fm.createDirectory(at: syswow, withIntermediateDirectories: true)
        // Simulate d3dcompiler_47 already installed in system32
        try Data("stub".utf8).write(to: sys32.appendingPathComponent("d3dcompiler_47.dll"))

        // 1. PE32+ (64-bit) with vcruntime140, d3dcompiler_47 (present), xaudio2_7, mfplat
        let pe64Data = synthesizePE(is64Bit: true, dllNames: [
            "KERNEL32.dll",
            "VCRUNTIME140.dll",
            "MSVCP140.dll",
            "d3dcompiler_47.dll",
            "XAudio2_7.dll",
            "mfplat.dll",
        ])
        let report64 = try PEDependencyScanner.scanData(
            pe64Data,
            executablePath: "/tmp/game64.exe",
            containerRoot: prefix.path
        )
        XCTAssertEqual(report64.architecture, .pe32Plus)
        XCTAssertEqual(report64.importedDLLs.count, 6)
        XCTAssertTrue(report64.presentDLLs.contains("d3dcompiler_47.dll"))
        XCTAssertTrue(report64.missingDLLs.contains("VCRUNTIME140.dll"))
        XCTAssertTrue(report64.missingDLLs.contains("XAudio2_7.dll"))

        let verbs64 = Set(report64.recommendations.compactMap(\.verb))
        XCTAssertEqual(verbs64, Set(["vcrun2022", "xact"]))
        XCTAssertTrue(report64.recommendations.contains(where: { $0.isMediaAdvisory && $0.dllName.lowercased() == "mfplat.dll" }))

        // 2. PE32 (32-bit) with d3dx9_43.dll and d3dcompiler_47.dll (missing in syswow64? note PE32 checks syswow64 + system32)
        let pe32Data = synthesizePE(is64Bit: false, dllNames: [
            "USER32.dll",
            "d3dx9_43.dll",
            "XACTENGINE3_7.dll",
        ])
        let report32 = try PEDependencyScanner.scanData(
            pe32Data,
            executablePath: "/tmp/game32.exe",
            containerRoot: prefix.path
        )
        XCTAssertEqual(report32.architecture, .pe32)
        let verbs32 = Set(report32.recommendations.compactMap(\.verb))
        XCTAssertEqual(verbs32, Set(["d3dx9", "xact"]))
    }
}
