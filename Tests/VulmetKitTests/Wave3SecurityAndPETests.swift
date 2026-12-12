import CryptoKit
import Foundation
import XCTest
@testable import VulmetKit

final class Wave3SecurityAndPETests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-wave3-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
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

    private func writeUInt16LE(_ data: inout Data, at offset: Int, _ v: UInt16) {
        data.replaceSubrange(offset..<(offset + 2), with: withUnsafeBytes(of: v.littleEndian) { Data($0) })
    }

    private func writeUInt32LE(_ data: inout Data, at offset: Int, _ v: UInt32) {
        data.replaceSubrange(offset..<(offset + 4), with: withUnsafeBytes(of: v.littleEndian) { Data($0) })
    }

    private func writeUInt64LE(_ data: inout Data, at offset: Int, _ v: UInt64) {
        data.replaceSubrange(offset..<(offset + 8), with: withUnsafeBytes(of: v.littleEndian) { Data($0) })
    }

    /// Builds a PE32 or PE32+ binary with optional standard imports and optional delay-load imports
    /// (supporting both v1 VA format with `attrs == 0` and v2 RVA format with `attrs == 1`).
    private func synthesizePE(
        is64Bit: Bool,
        imageBase: UInt64? = nil,
        importDLLs: [String] = [],
        delayLoadV1DLLs: [String] = [],
        delayLoadV2DLLs: [String] = []
    ) -> Data {
        let eLfanew: UInt32 = 0x80
        let optHeaderSize: UInt16 = is64Bit ? 240 : 224
        let idataRVA: UInt32 = 0x2000
        let idataRawPtr: UInt32 = 0x400
        let resolvedImageBase: UInt64 = imageBase ?? (is64Bit ? 0x0000_0001_4000_0000 : 0x0040_0000)

        var idata = Data()
        let importTableOffset: UInt32 = 0
        let importDescriptorBytes = importDLLs.isEmpty ? 0 : (importDLLs.count + 1) * 20
        let delayTableOffset = UInt32(importDescriptorBytes)
        let delayCount = delayLoadV1DLLs.count + delayLoadV2DLLs.count
        let delayDescriptorBytes = delayCount == 0 ? 0 : (delayCount + 1) * 32

        var stringCursor = UInt32(importDescriptorBytes + delayDescriptorBytes)
        var stringBlob = Data()

        func appendString(_ name: String) -> UInt32 {
            let rva = idataRVA + stringCursor
            let bytes = Array(name.utf8) + [0]
            stringBlob.append(contentsOf: bytes)
            stringCursor += UInt32(bytes.count)
            return rva
        }

        let importNameRVAs = importDLLs.map(appendString)
        let delayV1RVAs = delayLoadV1DLLs.map(appendString)
        let delayV2RVAs = delayLoadV2DLLs.map(appendString)

        if !importDLLs.isEmpty {
            for rva in importNameRVAs {
                appendUInt32LE(&idata, 0)   // OriginalFirstThunk
                appendUInt32LE(&idata, 0)   // TimeDateStamp
                appendUInt32LE(&idata, 0)   // ForwarderChain
                appendUInt32LE(&idata, rva) // Name RVA
                appendUInt32LE(&idata, 0)   // FirstThunk
            }
            idata.append(Data(repeating: 0, count: 20))
        }

        if delayCount > 0 {
            for rva in delayV1RVAs {
                let va = UInt32(truncatingIfNeeded: resolvedImageBase + UInt64(rva))
                appendUInt32LE(&idata, 0)          // attrs == 0 (v1 VA format)
                appendUInt32LE(&idata, va)         // szName VA
                appendUInt32LE(&idata, va + 0x100) // phmod VA (non-zero)
                appendUInt32LE(&idata, va + 0x200) // pIAT VA (non-zero)
                appendUInt32LE(&idata, 0)
                appendUInt32LE(&idata, 0)
                appendUInt32LE(&idata, 0)
                appendUInt32LE(&idata, 0)
            }
            for rva in delayV2RVAs {
                appendUInt32LE(&idata, 1)   // attrs == 1 (v2 RVA format)
                appendUInt32LE(&idata, rva) // rvaDLLName
                appendUInt32LE(&idata, 0)
                appendUInt32LE(&idata, 0)
                appendUInt32LE(&idata, 0)
                appendUInt32LE(&idata, 0)
                appendUInt32LE(&idata, 0)
                appendUInt32LE(&idata, 0)
            }
            idata.append(Data(repeating: 0, count: 32))
        }

        idata.append(stringBlob)
        if idata.isEmpty {
            idata.append(Data(repeating: 0, count: 32))
        }

        var pe = Data(repeating: 0, count: Int(idataRawPtr) + idata.count)
        pe[0] = 0x4D // 'M'
        pe[1] = 0x5A // 'Z'
        writeUInt32LE(&pe, at: 0x3C, eLfanew)

        let peOff = Int(eLfanew)
        pe[peOff] = 0x50
        pe[peOff + 1] = 0x45
        pe[peOff + 2] = 0x00
        pe[peOff + 3] = 0x00

        let coffOff = peOff + 4
        writeUInt16LE(&pe, at: coffOff, is64Bit ? 0x8664 : 0x014C)
        writeUInt16LE(&pe, at: coffOff + 2, 1) // NumberOfSections
        writeUInt16LE(&pe, at: coffOff + 16, optHeaderSize)

        let optOff = coffOff + 20
        writeUInt16LE(&pe, at: optOff, is64Bit ? 0x20B : 0x10B)
        if is64Bit {
            writeUInt64LE(&pe, at: optOff + 24, resolvedImageBase)
        } else {
            writeUInt32LE(&pe, at: optOff + 28, UInt32(truncatingIfNeeded: resolvedImageBase))
        }

        let numRvaOff = optOff + (is64Bit ? 108 : 92)
        let ddOff = optOff + (is64Bit ? 112 : 96)
        writeUInt32LE(&pe, at: numRvaOff, 16)

        if !importDLLs.isEmpty {
            writeUInt32LE(&pe, at: ddOff + 8, idataRVA + importTableOffset)
            writeUInt32LE(&pe, at: ddOff + 12, UInt32(importDescriptorBytes))
        }
        if delayCount > 0 {
            writeUInt32LE(&pe, at: ddOff + 104, idataRVA + delayTableOffset)
            writeUInt32LE(&pe, at: ddOff + 108, UInt32(delayDescriptorBytes))
        }

        let secOff = optOff + Int(optHeaderSize)
        pe.replaceSubrange(secOff..<(secOff + 8), with: Array(".idata\0\0".utf8))
        let rawSize = UInt32(idata.count)
        writeUInt32LE(&pe, at: secOff + 8, rawSize)      // VirtualSize
        writeUInt32LE(&pe, at: secOff + 12, idataRVA)    // VirtualAddress
        writeUInt32LE(&pe, at: secOff + 16, rawSize)     // SizeOfRawData
        writeUInt32LE(&pe, at: secOff + 20, idataRawPtr) // PointerToRawData

        pe.replaceSubrange(Int(idataRawPtr)..<(Int(idataRawPtr) + idata.count), with: idata)
        return pe
    }

    // MARK: - 1. LayerCatalog.parseSha256 Strict Matching

    func testParseSha256MatchesExactFilenameAndNeverFallsBackToFirstHex() {
        let hashA = String(repeating: "a", count: 64)
        let hashB = String(repeating: "b", count: 64)
        let multiFile = """
        # SHA256SUMS
        \(hashA)  other-linux.tar.gz
        \(hashB)  *dir/AccelVK-v1.0.0-macos-x86_64.tar.gz
        """

        // Exact basename match (case-insensitive, stripping leading '*' and path prefix)
        XCTAssertEqual(
            LayerCatalog.parseSha256(from: multiFile, expectedFilename: "accelvk-v1.0.0-macos-x86_64.tar.gz"),
            hashB
        )

        // Missing filename in multi-file SHA256SUMS MUST return nil (never fall back to hashA)
        XCTAssertNil(
            LayerCatalog.parseSha256(from: multiFile, expectedFilename: "missing-artifact.tar.gz")
        )

        // Single-line hash with a DIFFERENT filename MUST return nil
        let singleOtherFile = "\(hashA)  completely-different.tar.gz\n"
        XCTAssertNil(
            LayerCatalog.parseSha256(from: singleOtherFile, expectedFilename: "expected.tar.gz")
        )

        // Bare single-line 64-hex hash (no filename column) succeeds
        let bareSingle = "# checksum\n  \(hashB.uppercased())  \n"
        XCTAssertEqual(
            LayerCatalog.parseSha256(from: bareSingle, expectedFilename: "expected.tar.gz"),
            hashB
        )

        // Multiple bare hashes without filenames are ambiguous -> nil when expectedFilename is set
        let twoBareHashes = "\(hashA)\n\(hashB)\n"
        XCTAssertNil(
            LayerCatalog.parseSha256(from: twoBareHashes, expectedFilename: "expected.tar.gz")
        )
    }

    // MARK: - 2. DownloadSourceResolver Integrity & Mirror Policy

    func testDownloadSourceResolverExcludesThirdPartyMirrorsWithoutTrustedHash() throws {
        let releaseURL = URL(string: "https://github.com/dappermint/winecx-gptk/releases/download/runtime-v4.9.0/Libraries.tar.gz")!
        let rawURL = URL(string: "https://raw.githubusercontent.com/Winetricks/winetricks/master/src/winetricks")!
        let validHash = String(repeating: "f", count: 64)

        // Explicit allowThirdPartyMirrors: false -> official HTTPS only
        let officialOnlyRelease = DownloadSourceResolver.candidateURLs(
            for: releaseURL,
            preferMirrorsFirst: true,
            allowThirdPartyMirrors: false
        )
        XCTAssertEqual(officialOnlyRelease.count, 1)
        XCTAssertEqual(officialOnlyRelease.first?.url, releaseURL)
        XCTAssertEqual(officialOnlyRelease.first?.isMirror, false)

        // Integrity-aware overload with nil or malformed hash -> official HTTPS only
        let nilHashRaw = DownloadSourceResolver.candidateURLs(
            for: rawURL,
            expectedSha256: nil,
            preferMirrorsFirst: true
        )
        XCTAssertEqual(nilHashRaw.map(\.url), [rawURL])
        XCTAssertTrue(nilHashRaw.allSatisfy { !$0.isMirror })

        let badHashRaw = DownloadSourceResolver.candidateURLs(
            for: rawURL,
            expectedSha256: "not-a-valid-sha256",
            preferMirrorsFirst: true
        )
        XCTAssertEqual(badHashRaw.map(\.url), [rawURL])

        // With valid SHA-256 (or allowThirdPartyMirrors: true) -> mirrors enabled
        let verifiedRelease = DownloadSourceResolver.candidateURLs(
            for: releaseURL,
            expectedSha256: validHash,
            preferMirrorsFirst: true
        )
        XCTAssertGreaterThan(verifiedRelease.count, 1)
        XCTAssertEqual(verifiedRelease.first?.isMirror, true)
        XCTAssertEqual(verifiedRelease.last?.url, releaseURL)
        XCTAssertEqual(verifiedRelease.last?.isMirror, false)

        // Official Valve multi-CDN endpoints are official (isMirror == false) and stay available
        let steamURL = URL(string: "https://cdn.fastly.steamstatic.com/client/installer/SteamSetup.exe")!
        let steamCandidates = DownloadSourceResolver.candidateURLs(
            for: steamURL,
            expectedSha256: nil,
            preferMirrorsFirst: true
        )
        XCTAssertEqual(steamCandidates.count, DownloadSourceResolver.steamSetupCDNURLs.count)
        XCTAssertTrue(steamCandidates.allSatisfy { !$0.isMirror })

        // validateExpectedSHA256 helper enforces required & format checks
        XCTAssertThrowsError(
            try DownloadSourceResolver.validateExpectedSHA256(nil, filename: "Libraries.tar.gz", required: true)
        ) { error in
            XCTAssertEqual(error as? DownloadChecksumError, .missingRequiredHash(filename: "Libraries.tar.gz"))
        }
        XCTAssertThrowsError(
            try DownloadSourceResolver.validateExpectedSHA256("1234", filename: "Libraries.tar.gz", required: false)
        ) { error in
            XCTAssertEqual(error as? DownloadChecksumError, .invalidExpectedHash("1234"))
        }
        XCTAssertNil(
            try DownloadSourceResolver.validateExpectedSHA256(nil, filename: "Libraries.tar.gz", required: false)
        )
        XCTAssertEqual(
            try DownloadSourceResolver.validateExpectedSHA256(" \(validHash.uppercased())\n", filename: "Libraries.tar.gz", required: true),
            validHash
        )
    }

    func testAtomicReplaceFileAndFailedStagingPreservesExistingCache() throws {
        let tmp = try makeTempDir("atomic-replace")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let destURL = tmp.appendingPathComponent("cached.bin")
        let goodPayload = Data("original-valid-cache".utf8)
        try goodPayload.write(to: destURL)

        // Simulating a tampered staged download: verification fails & removes staged file,
        // while leaving the pre-existing cached file completely intact.
        let badStaged = tmp.appendingPathComponent(".cached.bin.bad.tmp")
        try Data("tampered-payload".utf8).write(to: badStaged)
        let expectedGoodHash = SHA256.hash(data: goodPayload).map { String(format: "%02x", $0) }.joined()
        XCTAssertThrowsError(
            try DownloadSourceResolver.verifyFileSHA256(at: badStaged, expectedHex: expectedGoodHash, removeOnMismatch: true)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: badStaged.path))
        XCTAssertEqual(try Data(contentsOf: destURL), goodPayload)

        // Valid staged file atomically replaces existing file
        let newPayload = Data("updated-valid-cache".utf8)
        let newStaged = tmp.appendingPathComponent(".cached.bin.new.tmp")
        try newPayload.write(to: newStaged)
        try DownloadSourceResolver.atomicReplaceFile(at: destURL, with: newStaged)
        XCTAssertEqual(try Data(contentsOf: destURL), newPayload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: newStaged.path))

        // Atomic move when destination does not yet exist
        let brandNewDest = tmp.appendingPathComponent("nested/new.bin")
        let freshStaged = tmp.appendingPathComponent(".new.bin.tmp")
        try Data("fresh-content".utf8).write(to: freshStaged)
        try DownloadSourceResolver.atomicReplaceFile(at: brandNewDest, with: freshStaged)
        XCTAssertEqual(try Data(contentsOf: brandNewDest), Data("fresh-content".utf8))
    }

    func testFontCatalogUnpinnedAssetsRejectThirdPartyMirrorsAndPinnedAssetsAllowMirrors() {
        for asset in FontCatalog.managedCJKAssets {
            let candidates = asset.downloadCandidates(preferMirrorsFirst: true)
            if asset.hasPinnedSha256 {
                XCTAssertGreaterThan(candidates.count, 1)
            } else {
                XCTAssertEqual(candidates.count, 1, "Unpinned font \(asset.filename) must not use third-party mirrors")
                XCTAssertEqual(candidates.first?.url, asset.downloadURL)
                XCTAssertEqual(candidates.first?.isMirror, false)
            }
        }

        let pinnedFont = ManagedCJKFontAsset(
            role: .mono,
            filename: "Pinned.ttf",
            familyName: "Pinned Font",
            downloadURLString: "https://github.com/lxgw/LxgwWenKai/releases/download/v1.530/LXGWWenKaiMono-Regular.ttf",
            archiveEntryName: nil,
            expectedDownloadBytes: 1024,
            license: "SIL OFL 1.1",
            zhRoleTitle: "Test",
            enRoleTitle: "Test",
            sha256: String(repeating: "c", count: 64)
        )
        XCTAssertTrue(pinnedFont.hasPinnedSha256)
        let pinnedCandidates = pinnedFont.downloadCandidates(preferMirrorsFirst: true)
        XCTAssertGreaterThan(pinnedCandidates.count, 1)
        XCTAssertEqual(pinnedCandidates.first?.isMirror, true)
        XCTAssertEqual(pinnedCandidates.last?.url, pinnedFont.downloadURL)
    }

    // MARK: - 3. PEDependencyScanner Architecture Isolation, Bounds, Delay-Load v1 & FileHandle I/O

    func testPE32AndPE32PlusStrictSystemDirectoryIsolation() throws {
        let tmp = try makeTempDir("pe-isolation")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 1. Standard 64-bit (WOW64) prefix: system32 has msvcp140.dll, syswow64 is EMPTY
        let wow64Prefix = tmp.appendingPathComponent("wow64-prefix", isDirectory: true)
        let sys32 = wow64Prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let syswow64 = wow64Prefix.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
        try FileManager.default.createDirectory(at: sys32, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: syswow64, withIntermediateDirectories: true)
        try Data("x64-dll".utf8).write(to: sys32.appendingPathComponent("msvcp140.dll"))

        // 32-bit PE32 MUST report msvcp140.dll as MISSING because syswow64 is empty
        let pe32 = synthesizePE(is64Bit: false, importDLLs: ["KERNEL32.dll", "MSVCP140.dll"])
        let report32Wow64 = try PEDependencyScanner.scanData(
            pe32,
            executablePath: "/tmp/app32.exe",
            containerRoot: wow64Prefix.path
        )
        XCTAssertEqual(report32Wow64.architecture, .pe32)
        XCTAssertTrue(report32Wow64.missingDLLs.contains("MSVCP140.dll"))
        XCTAssertFalse(report32Wow64.presentDLLs.contains("MSVCP140.dll"))
        XCTAssertTrue(report32Wow64.recommendations.contains(where: { $0.verb == "vcrun2022" && !$0.isPresent }))

        // 64-bit PE32+ checks system32 (NOT syswow64), so msvcp140.dll is PRESENT
        let pe64 = synthesizePE(is64Bit: true, importDLLs: ["KERNEL32.dll", "MSVCP140.dll"])
        let report64System32 = try PEDependencyScanner.scanData(
            pe64,
            executablePath: "/tmp/app64.exe",
            containerRoot: wow64Prefix.path
        )
        XCTAssertEqual(report64System32.architecture, .pe32Plus)
        XCTAssertTrue(report64System32.presentDLLs.contains("MSVCP140.dll"))
        XCTAssertFalse(report64System32.missingDLLs.contains("MSVCP140.dll"))

        // 64-bit PE32+ must NOT treat a DLL that exists ONLY in syswow64 as present
        try Data("x86-only-dll".utf8).write(to: syswow64.appendingPathComponent("d3dcompiler_47.dll"))
        let pe64D3D = synthesizePE(is64Bit: true, importDLLs: ["d3dcompiler_47.dll"])
        let report64SyswowOnly = try PEDependencyScanner.scanData(
            pe64D3D,
            executablePath: "/tmp/app64-d3d.exe",
            containerRoot: wow64Prefix.path
        )
        XCTAssertTrue(report64SyswowOnly.missingDLLs.contains("d3dcompiler_47.dll"))
        XCTAssertFalse(report64SyswowOnly.presentDLLs.contains("d3dcompiler_47.dll"))

        // 2. Pure 32-bit (win32) prefix: NO syswow64 directory, only system32 containing msvcp140.dll
        let win32Prefix = tmp.appendingPathComponent("win32-prefix", isDirectory: true)
        let win32Sys32 = win32Prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        try FileManager.default.createDirectory(at: win32Sys32, withIntermediateDirectories: true)
        try Data("x86-dll".utf8).write(to: win32Sys32.appendingPathComponent("msvcp140.dll"))

        let report32Pure = try PEDependencyScanner.scanData(
            pe32,
            executablePath: "/tmp/app32-win32.exe",
            containerRoot: win32Prefix.path
        )
        XCTAssertTrue(report32Pure.presentDLLs.contains("MSVCP140.dll"))
        XCTAssertFalse(report32Pure.missingDLLs.contains("MSVCP140.dll"))
    }

    func testPERVAWraparoundAndBSSOutOfBoundsAreSafelyRejected() throws {
        // Construct a crafted PE32 with two sections:
        // Section 0 (.wrap): VirtualAddress = 0xFFFFF000, VirtualSize = 0x2000, SizeOfRawData = 0x2000
        // Section 1 (.bss):  VirtualAddress = 0x00002000, VirtualSize = 0x4000, SizeOfRawData = 0x1000, RawPtr = 0x400
        // Adjacent bytes sit at RawPtr(0x400) + 0x2000 = 0x2400 containing "adjacent_secret.dll\0".
        // Import Table lives at start of .bss (RVA 0x2000) with three descriptors:
        //   1. nameRVA = 0x2000 + 0x2000 = 0x4000 (inside BSS tail where delta >= SizeOfRawData)
        //   2. nameRVA = 0x00000100 (would match wrapped UInt32 span 0xFFFFF000 &+ 0x2000 = 0x1000 if buggy)
        //   3. nameRVA = 0x2000 + 0x0100 = 0x2100 (legitimate in-bounds string "valid_in_bounds.dll")
        let eLfanew: UInt32 = 0x80
        let optHeaderSize: UInt16 = 224
        let bssRawPtr: UInt32 = 0x400
        let bssRawSize: UInt32 = 0x1000
        let adjacentRawPtr: UInt32 = bssRawPtr + 0x2000 // 0x2400

        var pe = Data(repeating: 0, count: Int(adjacentRawPtr) + 0x200)
        pe[0] = 0x4D
        pe[1] = 0x5A
        writeUInt32LE(&pe, at: 0x3C, eLfanew)

        let peOff = Int(eLfanew)
        pe[peOff] = 0x50
        pe[peOff + 1] = 0x45
        let coffOff = peOff + 4
        writeUInt16LE(&pe, at: coffOff, 0x014C)
        writeUInt16LE(&pe, at: coffOff + 2, 2) // 2 sections
        writeUInt16LE(&pe, at: coffOff + 16, optHeaderSize)

        let optOff = coffOff + 20
        writeUInt16LE(&pe, at: optOff, 0x10B)
        writeUInt32LE(&pe, at: optOff + 92, 16)
        let ddOff = optOff + 96
        writeUInt32LE(&pe, at: ddOff + 8, 0x2000) // Import Table RVA
        writeUInt32LE(&pe, at: ddOff + 12, 80)    // Import Table Size (4 * 20)

        let sec0 = optOff + Int(optHeaderSize)
        pe.replaceSubrange(sec0..<(sec0 + 8), with: Array(".wrap\0\0\0".utf8))
        writeUInt32LE(&pe, at: sec0 + 8, 0x2000)      // VirtualSize
        writeUInt32LE(&pe, at: sec0 + 12, 0xFFFFF000) // VirtualAddress (near UInt32.max)
        writeUInt32LE(&pe, at: sec0 + 16, 0x2000)     // SizeOfRawData
        writeUInt32LE(&pe, at: sec0 + 20, 0x400)      // PointerToRawData

        let sec1 = sec0 + 40
        pe.replaceSubrange(sec1..<(sec1 + 8), with: Array(".bss\0\0\0\0".utf8))
        writeUInt32LE(&pe, at: sec1 + 8, 0x4000)      // VirtualSize > SizeOfRawData
        writeUInt32LE(&pe, at: sec1 + 12, 0x2000)     // VirtualAddress
        writeUInt32LE(&pe, at: sec1 + 16, bssRawSize) // SizeOfRawData = 0x1000
        writeUInt32LE(&pe, at: sec1 + 20, bssRawPtr)  // PointerToRawData = 0x400

        // Place poison string at bssRawPtr + 0x2000 (where an unchecked BSS RVA 0x4000 would read)
        let poisonBytes = Array("adjacent_secret.dll\0".utf8)
        pe.replaceSubrange(Int(adjacentRawPtr)..<(Int(adjacentRawPtr) + poisonBytes.count), with: poisonBytes)

        // Place valid string at bssRawPtr + 0x100 (RVA 0x2100)
        let validBytes = Array("valid_in_bounds.dll\0".utf8)
        pe.replaceSubrange(Int(bssRawPtr + 0x100)..<(Int(bssRawPtr + 0x100) + validBytes.count), with: validBytes)

        // Import descriptors at bssRawPtr
        let d0 = Int(bssRawPtr)
        writeUInt32LE(&pe, at: d0 + 12, 0x4000) // BSS tail RVA (+0x2000 >= rawSize 0x1000) -> MUST reject
        let d1 = d0 + 20
        writeUInt32LE(&pe, at: d1 + 12, 0x0100) // Below 0xFFFFF000 -> MUST reject
        let d2 = d0 + 40
        writeUInt32LE(&pe, at: d2 + 12, 0x2100) // Valid in-bounds RVA -> MUST parse
        // d3 at d0 + 60 is all zeros (sentinel)

        let parsed = try PEDependencyScanner.parseImportedDLLs(from: pe)
        XCTAssertEqual(parsed.architecture, .pe32)
        XCTAssertEqual(parsed.dlls, ["valid_in_bounds.dll"])
        XCTAssertFalse(parsed.dlls.contains("adjacent_secret.dll"))
    }

    func testDelayLoadV1VAFormatAndV2RVAFormatAreBothParsed() throws {
        let pe32 = synthesizePE(
            is64Bit: false,
            imageBase: 0x0040_0000,
            importDLLs: ["KERNEL32.dll"],
            delayLoadV1DLLs: ["d3dx9_43.dll"],
            delayLoadV2DLLs: ["XAudio2_7.dll"]
        )
        let parsed = try PEDependencyScanner.parseImportedDLLs(from: pe32)
        XCTAssertEqual(parsed.architecture, .pe32)
        XCTAssertEqual(parsed.dlls, ["KERNEL32.dll", "d3dx9_43.dll", "XAudio2_7.dll"])

        // Verify underflow VA (szName < ImageBase) in v1 delay-load does not crash
        var badV1 = synthesizePE(
            is64Bit: false,
            imageBase: 0x1000_0000,
            delayLoadV1DLLs: ["bad_underflow.dll"]
        )
        // Overwrite szName VA in the first delay descriptor (at idataRawPtr 0x400 + 4) with a value < ImageBase
        writeUInt32LE(&badV1, at: 0x400 + 4, 0x0000_1000)
        let parsedBad = try PEDependencyScanner.parseImportedDLLs(from: badV1)
        XCTAssertTrue(parsedBad.dlls.isEmpty)
    }

    func testBoundedFileHandleScanHandlesLargeSparseDiskFileWithoutMmap() throws {
        let tmp = try makeTempDir("pe-sparse-file")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("prefix", isDirectory: true)
        let sys32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let syswow64 = prefix.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
        try FileManager.default.createDirectory(at: sys32, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: syswow64, withIntermediateDirectories: true)

        let pe64 = synthesizePE(
            is64Bit: true,
            importDLLs: ["KERNEL32.dll", "VCRUNTIME140.dll"],
            delayLoadV2DLLs: ["d3dcompiler_47.dll"]
        )
        let exeURL = tmp.appendingPathComponent("large_installer.exe")
        try pe64.write(to: exeURL)

        // Extend the file to 32 MiB sparsely so we verify bounded FileHandle/pread scanning
        // works cleanly on large on-disk files without reading the entire body.
        let fh = try FileHandle(forUpdating: exeURL)
        defer { try? fh.close() }
        try fh.truncate(atOffset: 32 * 1024 * 1024)

        let report = try PEDependencyScanner.scan(
            executablePath: exeURL.path,
            containerRoot: prefix.path
        )
        XCTAssertEqual(report.architecture, .pe32Plus)
        XCTAssertEqual(report.importedDLLs, ["KERNEL32.dll", "VCRUNTIME140.dll", "d3dcompiler_47.dll"])
        XCTAssertEqual(Set(report.recommendations.compactMap(\.verb)), Set(["vcrun2022", "d3dcompiler_47"]))
    }
}
