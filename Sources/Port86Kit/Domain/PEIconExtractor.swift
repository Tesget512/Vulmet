import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pure-Swift PE32 / PE32+ icon extractor.
/// Parses `.rsrc` `RT_GROUP_ICON` (14) and `RT_ICON` (3) resources and writes the largest icon frame as PNG.
public enum PEIconExtractor {
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    private struct PESection {
        let virtualAddress: UInt32
        let virtualSize: UInt32
        let rawPointer: UInt32
        let rawSize: UInt32
    }

    private struct ResourceDirEntry {
        let nameOrID: UInt32
        let isDirectory: Bool
        let childRelativeOffset: Int
    }

    /// Extracts the highest-resolution icon from `exeURL` and writes it as PNG to `outPngURL`.
    /// Returns `true` on success, `false` if the file is not a valid PE, has no icon, or conversion fails.
    @discardableResult
    public static func extractIconPNG(from exeURL: URL, to outPngURL: URL) -> Bool {
        guard let data = try? Data(contentsOf: exeURL),
              let best = extractBestIconFrame(from: data) else {
            return false
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: outPngURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return false
        }

        if best.blob.starts(with: pngSignature) {
            do {
                try best.blob.write(to: outPngURL, options: .atomic)
                return fm.fileExists(atPath: outPngURL.path)
            } catch {
                return false
            }
        }

        let icoData = wrapDIBAsICO(
            blob: best.blob,
            width: best.width,
            height: best.height,
            colorCount: best.colorCount,
            bpp: best.bpp
        )
        return convertICODataToPNG(icoData, destinationURL: outPngURL)
    }

    public struct ExtractedIconFrame: Equatable, Sendable {
        public let width: Int
        public let height: Int
        public let bpp: Int
        public let colorCount: UInt8
        public let blob: Data
    }

    public static func extractBestIconFrame(from data: Data) -> ExtractedIconFrame? {
        guard data.count >= 0x40, data[0] == 0x4D, data[1] == 0x5A else { return nil } // "MZ"
        let eLfanew = Int(readUInt32LE(data, at: 0x3C))
        guard eLfanew >= 0, eLfanew + 24 <= data.count else { return nil }
        guard data[eLfanew] == 0x50, data[eLfanew + 1] == 0x45,
              data[eLfanew + 2] == 0x00, data[eLfanew + 3] == 0x00 else {
            return nil // "PE\0\0"
        }

        let coffOff = eLfanew + 4
        let numSections = Int(readUInt16LE(data, at: coffOff + 2))
        let sizeOpt = Int(readUInt16LE(data, at: coffOff + 16))
        let optOff = coffOff + 20
        guard sizeOpt >= 2, optOff + sizeOpt <= data.count else { return nil }

        let magic = readUInt16LE(data, at: optOff)
        let ddOff: Int
        if magic == 0x10B { // PE32
            ddOff = optOff + 96
        } else if magic == 0x20B { // PE32+
            ddOff = optOff + 112
        } else {
            return nil
        }
        guard ddOff + 24 <= optOff + sizeOpt else { return nil }

        let rsrcRVA = readUInt32LE(data, at: ddOff + 16)
        let rsrcSize = readUInt32LE(data, at: ddOff + 20)
        guard rsrcRVA != 0, rsrcSize != 0 else { return nil }

        let secOff = optOff + sizeOpt
        var sections: [PESection] = []
        sections.reserveCapacity(numSections)
        for i in 0..<numSections {
            let soff = secOff + i * 40
            guard soff + 40 <= data.count else { break }
            let vs = readUInt32LE(data, at: soff + 8)
            let va = readUInt32LE(data, at: soff + 12)
            let rs = readUInt32LE(data, at: soff + 16)
            let rp = readUInt32LE(data, at: soff + 20)
            sections.append(PESection(virtualAddress: va, virtualSize: vs, rawPointer: rp, rawSize: rs))
        }

        guard let rsrcOff = rvaToOffset(rsrcRVA, sections: sections) else { return nil }

        var rtIcons: [UInt16: Data] = [:]
        var groupBlobs: [Data] = []

        for typeEntry in parseResourceDir(data: data, rsrcOff: rsrcOff, dirRel: 0) {
            guard typeEntry.isDirectory, typeEntry.nameOrID == 3 || typeEntry.nameOrID == 14 else { continue }
            for itemEntry in parseResourceDir(data: data, rsrcOff: rsrcOff, dirRel: typeEntry.childRelativeOffset) {
                guard itemEntry.isDirectory else { continue }
                for langEntry in parseResourceDir(data: data, rsrcOff: rsrcOff, dirRel: itemEntry.childRelativeOffset) {
                    guard !langEntry.isDirectory else { continue }
                    let deOff = rsrcOff + langEntry.childRelativeOffset
                    guard deOff + 16 <= data.count else { continue }
                    let dataRVA = readUInt32LE(data, at: deOff)
                    let dataSz = Int(readUInt32LE(data, at: deOff + 4))
                    guard let rawOff = rvaToOffset(dataRVA, sections: sections),
                          rawOff >= 0, dataSz > 0, rawOff + dataSz <= data.count else {
                        continue
                    }
                    let blob = Data(data[rawOff..<(rawOff + dataSz)])
                    if typeEntry.nameOrID == 3 {
                        rtIcons[UInt16(truncatingIfNeeded: itemEntry.nameOrID)] = blob
                    } else {
                        groupBlobs.append(blob)
                    }
                    break
                }
            }
        }

        guard let grp = groupBlobs.first, !rtIcons.isEmpty, grp.count >= 6 else { return nil }
        let idType = readUInt16LE(grp, at: 2)
        let count = Int(readUInt16LE(grp, at: 4))
        guard idType == 1, count > 0 else { return nil }

        var best: ExtractedIconFrame? = nil
        var pos = 6
        for _ in 0..<count {
            guard pos + 14 <= grp.count else { break }
            let w = Int(grp[pos])
            let h = Int(grp[pos + 1])
            let colorCount = grp[pos + 2]
            let bpp = Int(readUInt16LE(grp, at: pos + 6))
            let iconID = readUInt16LE(grp, at: pos + 12)
            pos += 14

            guard let blob = rtIcons[iconID], !blob.isEmpty else { continue }
            let rw = w == 0 ? 256 : w
            let rh = h == 0 ? 256 : h
            let candidate = ExtractedIconFrame(width: rw, height: rh, bpp: bpp, colorCount: colorCount, blob: blob)
            if let cur = best {
                let curArea = cur.width * cur.height
                let newArea = rw * rh
                if newArea > curArea
                    || (newArea == curArea && bpp > cur.bpp)
                    || (newArea == curArea && bpp == cur.bpp && blob.count > cur.blob.count) {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }

        return best
    }

    public static func wrapDIBAsICO(
        blob: Data,
        width: Int,
        height: Int,
        colorCount: UInt8,
        bpp: Int
    ) -> Data {
        var ico = Data(capacity: 22 + blob.count)
        // ICONDIR: reserved(0), type(1), count(1)
        appendUInt16LE(&ico, 0)
        appendUInt16LE(&ico, 1)
        appendUInt16LE(&ico, 1)
        // ICONDIRENTRY (16 bytes)
        ico.append(width >= 256 ? 0 : UInt8(clamping: width))
        ico.append(height >= 256 ? 0 : UInt8(clamping: height))
        ico.append(colorCount)
        ico.append(0) // reserved
        appendUInt16LE(&ico, 1) // planes
        appendUInt16LE(&ico, UInt16(clamping: bpp > 0 ? bpp : 32))
        appendUInt32LE(&ico, UInt32(clamping: blob.count))
        appendUInt32LE(&ico, 22) // image offset = 6 + 16
        ico.append(blob)
        return ico
    }

    private static func convertICODataToPNG(_ icoData: Data, destinationURL: URL) -> Bool {
        let hints: CFDictionary = [kCGImageSourceTypeIdentifierHint: "com.microsoft.ico" as CFString] as CFDictionary
        // Primary: ImageIO (fast, thread-safe, handles ICO/DIB natively on macOS).
        if let src = CGImageSourceCreateWithData(icoData as CFData, hints),
           let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil),
           let dest = CGImageDestinationCreateWithURL(destinationURL as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, cgImage, nil)
            if CGImageDestinationFinalize(dest) {
                return FileManager.default.fileExists(atPath: destinationURL.path)
            }
        }

        // Fallback: AppKit NSImage -> PNG representation.
        if let nsImage = NSImage(data: icoData),
           let tiff = nsImage.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let pngData = rep.representation(using: .png, properties: [:]) {
            do {
                try pngData.write(to: destinationURL, options: .atomic)
                return FileManager.default.fileExists(atPath: destinationURL.path)
            } catch {
                return false
            }
        }

        // Direct 32-bit BI_RGB DIB fallback (handles uncommon ICO dimensions/headers).
        if icoData.count > 22 {
            let dib = Data(icoData[22...])
            if let cgImage = decode32BitDIB(dib),
               let dest = CGImageDestinationCreateWithURL(destinationURL as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, cgImage, nil)
                if CGImageDestinationFinalize(dest) {
                    return FileManager.default.fileExists(atPath: destinationURL.path)
                }
            }
        }
        return false
    }

    private static func decode32BitDIB(_ dib: Data) -> CGImage? {
        guard dib.count >= 40 else { return nil }
        let headerSize = Int(readUInt32LE(dib, at: 0))
        guard headerSize >= 40, dib.count >= headerSize else { return nil }
        let width = Int(Int32(bitPattern: readUInt32LE(dib, at: 4)))
        let rawHeight = Int(Int32(bitPattern: readUInt32LE(dib, at: 8)))
        let bitCount = Int(readUInt16LE(dib, at: 14))
        let compression = readUInt32LE(dib, at: 16)
        guard width > 0, width <= 1024, rawHeight != 0, bitCount == 32, compression == 0 else { return nil }
        let height = abs(rawHeight) / 2
        guard height > 0, height <= 1024 else { return nil }
        let pixelBytesCount = width * height * 4
        guard headerSize + pixelBytesCount <= dib.count else { return nil }

        let bottomUp = rawHeight > 0
        var rgba = Data(count: pixelBytesCount)
        rgba.withUnsafeMutableBytes { dstRaw in
            guard let dst = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return }
            for y in 0..<height {
                let srcRow = bottomUp ? (height - 1 - y) : y
                let srcRowOff = headerSize + srcRow * width * 4
                let dstRowOff = y * width * 4
                for x in 0..<width {
                    let s = srcRowOff + x * 4
                    let d = dstRowOff + x * 4
                    // DIB stores BGRA -> convert to RGBA
                    dst[d] = dib[s + 2]
                    dst[d + 1] = dib[s + 1]
                    dst[d + 2] = dib[s]
                    dst[d + 3] = dib[s + 3]
                }
            }
        }
        guard let provider = CGDataProvider(data: rgba as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private static func rvaToOffset(_ rva: UInt32, sections: [PESection]) -> Int? {
        for sec in sections {
            let span = max(sec.virtualSize, sec.rawSize)
            if rva >= sec.virtualAddress && rva < sec.virtualAddress &+ span {
                return Int(sec.rawPointer) + Int(rva - sec.virtualAddress)
            }
        }
        return nil
    }

    private static func parseResourceDir(data: Data, rsrcOff: Int, dirRel: Int) -> [ResourceDirEntry] {
        let off = rsrcOff + dirRel
        guard off >= 0, off + 16 <= data.count else { return [] }
        let nNamed = Int(readUInt16LE(data, at: off + 12))
        let nID = Int(readUInt16LE(data, at: off + 14))
        let total = nNamed + nID
        var entries: [ResourceDirEntry] = []
        entries.reserveCapacity(min(total, 512))
        var pos = off + 16
        for _ in 0..<total {
            guard pos + 8 <= data.count else { break }
            let nameOrID = readUInt32LE(data, at: pos)
            let offToData = readUInt32LE(data, at: pos + 4)
            pos += 8
            let isDir = (offToData & 0x8000_0000) != 0
            let childRel = Int(offToData & 0x7FFF_FFFF)
            entries.append(ResourceDirEntry(nameOrID: nameOrID, isDirectory: isDir, childRelativeOffset: childRel))
        }
        return entries
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func appendUInt16LE(_ data: inout Data, _ v: UInt16) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
    }

    private static func appendUInt32LE(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 24) & 0xFF))
    }
}
