import Foundation

/// Pure-Swift binary SFNT / TrueType (`.ttf`) / TrueType Collection (`.ttc`) parser, OS/2 patcher,
/// alias `name` table builder, and checksum verifier.
public enum SFNTFontPacker {
    // MARK: - SFNT / TrueType OS/2 Patching

    public static func calcSFNTChecksum(_ data: Data) -> UInt32 {
        var sum: UInt32 = 0
        let count = data.count
        var offset = 0
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            while offset + 4 <= count {
                let word = (UInt32(base[offset]) << 24)
                    | (UInt32(base[offset + 1]) << 16)
                    | (UInt32(base[offset + 2]) << 8)
                    | UInt32(base[offset + 3])
                sum = sum &+ word
                offset += 4
            }
            if offset < count {
                var tail: UInt32 = 0
                for i in 0..<(count - offset) {
                    tail |= UInt32(base[offset + i]) << UInt32((3 - i) * 8)
                }
                sum = sum &+ tail
            }
        }
        return sum
    }

    private static func readUInt16BE(_ data: Data, at offset: Int) -> UInt16 {
        (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }

    private static func readInt16BE(_ data: Data, at offset: Int) -> Int16 {
        Int16(bitPattern: readUInt16BE(data, at: offset))
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    private static func writeInt16BE(_ value: Int16, into data: inout Data, at offset: Int) {
        let bits = UInt16(bitPattern: value)
        data[offset] = UInt8((bits >> 8) & 0xFF)
        data[offset + 1] = UInt8(bits & 0xFF)
    }

    private static func writeUInt16BE(_ value: UInt16, into data: inout Data, at offset: Int) {
        data[offset] = UInt8((value >> 8) & 0xFF)
        data[offset + 1] = UInt8(value & 0xFF)
    }

    private static func writeUInt32BE(_ value: UInt32, into data: inout Data, at offset: Int) {
        data[offset] = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }

    private static func appendUInt16BE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    /// Patches a pan-CJK static TrueType font's `OS/2` table for Wine GDI matching:
    /// 1. Sets JIS (bit 17), GB2312 (bit 18), Wansung (bit 19), and Big5 (bit 20) in `OS/2.ulCodePageRange1`.
    /// 2. Normalizes `OS/2.xAvgCharWidth` to `unitsPerEm / 2` when `xAvgCharWidth > 0.75 * unitsPerEm`
    ///    (matching Windows `SimSun`/`NSimSun`/`MS Gothic` half-width average character width).
    /// 3. Normalizes inflated `OS/2.usWinAscent`/`usWinDescent` (and matching `hhea` ascender/descender)
    ///    to the font's own ~1.0x em `sTypoAscender`/`-sTypoDescender` so positive `lfHeight` requests
    ///    such as `CreateFontW(+26, 13, ...)` produce exact `ppem == lfHeight` and `scale_x == 1.0`.
    /// 4. Recomputes `OS/2`, `hhea`, `head`, and whole-file `checkSumAdjustment` (`0xB1B0AFBA - wholeSum`).
    @discardableResult
    public static func patchPanCJKTTFForWine(
        at url: URL,
        normalizeAvgCharWidth: Bool? = nil
    ) throws -> FontTTFPatchResult {
        let raw = try Data(contentsOf: url)
        let (patchedData, result) = patchPanCJKTTFDataForWine(
            raw,
            filename: url.lastPathComponent,
            normalizeAvgCharWidth: normalizeAvgCharWidth
        )
        if result.patched {
            try patchedData.write(to: url, options: .atomic)
        }
        return result
    }

    /// Pure in-memory variant of `patchPanCJKTTFForWine(at:normalizeAvgCharWidth:)`.
    public static func patchPanCJKTTFDataForWine(
        _ rawData: Data,
        filename: String,
        normalizeAvgCharWidth: Bool? = nil
    ) -> (data: Data, result: FontTTFPatchResult) {
        var data = rawData
        guard data.count >= 12,
              data[0] == 0x00, data[1] == 0x01, data[2] == 0x00, data[3] == 0x00 else {
            return (data, FontTTFPatchResult(patched: false, reason: "not-single-ttf"))
        }
        let numTables = Int(readUInt16BE(data, at: 4))
        guard 12 + numTables * 16 <= data.count else {
            return (data, FontTTFPatchResult(patched: false, reason: "truncated-table-directory"))
        }

        struct TableRec {
            let recordOffset: Int
            let tableOffset: Int
            let tableLength: Int
        }
        var tables: [String: TableRec] = [:]
        for i in 0..<numTables {
            let recOff = 12 + i * 16
            let tag = String(decoding: data[recOff..<(recOff + 4)], as: UTF8.self)
            let toff = Int(readUInt32BE(data, at: recOff + 8))
            let tlen = Int(readUInt32BE(data, at: recOff + 12))
            tables[tag] = TableRec(recordOffset: recOff, tableOffset: toff, tableLength: tlen)
        }

        guard let os2 = tables["OS/2"], let head = tables["head"] else {
            return (data, FontTTFPatchResult(patched: false, reason: "missing-os2-or-head"))
        }
        guard os2.tableLength >= 86,
              head.tableLength >= 20,
              os2.tableOffset + os2.tableLength <= data.count,
              head.tableOffset + head.tableLength <= data.count else {
            return (data, FontTTFPatchResult(patched: false, reason: "short-os2-or-head"))
        }

        let upem = readUInt16BE(data, at: head.tableOffset + 18)
        let oldAvg = readInt16BE(data, at: os2.tableOffset + 2)
        let typoAscender = readInt16BE(data, at: os2.tableOffset + 68)
        let typoDescender = readInt16BE(data, at: os2.tableOffset + 70)
        let oldWinAscent = readUInt16BE(data, at: os2.tableOffset + 74)
        let oldWinDescent = readUInt16BE(data, at: os2.tableOffset + 76)
        let oldCP1 = readUInt32BE(data, at: os2.tableOffset + 78)

        let newCP1 = oldCP1 | WineFontManager.jisCodePageBit | WineFontManager.gb2312CodePageBit | WineFontManager.wansungCodePageBit | WineFontManager.big5CodePageBit
        let shouldNormalize = normalizeAvgCharWidth ?? FontCatalog.shouldNormalizeAvgCharWidth(forFilename: filename)
        let newAvg: Int16
        if shouldNormalize && upem > 0 && oldAvg > Int16(clamping: Int(upem) * 3 / 4) {
            newAvg = Int16(clamping: Int(upem) / 2)
        } else {
            newAvg = oldAvg
        }

        // Align inflated winAscent/winDescent (>1.15 * upem) to the font's ~1.0x em typographic box
        // (e.g. Source Han 2376+590=2966 -> 1802+246=2048) so GDI positive lfHeight matches ppem 1:1.
        let typoSpan = Int(typoAscender) - Int(typoDescender)
        let oldWinSpan = Int(oldWinAscent) + Int(oldWinDescent)
        let shouldNormalizeWinVertical = upem > 0
            && typoAscender > 0
            && typoDescender < 0
            && oldWinSpan > (Int(upem) * 115) / 100
            && typoSpan >= (Int(upem) * 95) / 100
            && typoSpan <= (Int(upem) * 105) / 100

        let newWinAscent: UInt16 = shouldNormalizeWinVertical ? UInt16(typoAscender) : oldWinAscent
        let newWinDescent: UInt16 = shouldNormalizeWinVertical ? UInt16(-Int(typoDescender)) : oldWinDescent

        if newCP1 == oldCP1
            && newAvg == oldAvg
            && newWinAscent == oldWinAscent
            && newWinDescent == oldWinDescent {
            return (data, FontTTFPatchResult(
                patched: false,
                oldCodePageRange1: oldCP1,
                newCodePageRange1: newCP1,
                oldAvgCharWidth: oldAvg,
                newAvgCharWidth: newAvg,
                unitsPerEm: upem,
                oldWinAscent: oldWinAscent,
                newWinAscent: newWinAscent,
                oldWinDescent: oldWinDescent,
                newWinDescent: newWinDescent
            ))
        }

        if newAvg != oldAvg {
            writeInt16BE(newAvg, into: &data, at: os2.tableOffset + 2)
        }
        if shouldNormalizeWinVertical {
            writeUInt16BE(newWinAscent, into: &data, at: os2.tableOffset + 74)
            writeUInt16BE(newWinDescent, into: &data, at: os2.tableOffset + 76)
            if let hhea = tables["hhea"],
               hhea.tableLength >= 10,
               hhea.tableOffset + hhea.tableLength <= data.count {
                writeInt16BE(typoAscender, into: &data, at: hhea.tableOffset + 4)
                writeInt16BE(typoDescender, into: &data, at: hhea.tableOffset + 6)
                writeInt16BE(0, into: &data, at: hhea.tableOffset + 8)
                let newHheaChecksum = calcSFNTChecksum(Data(data[hhea.tableOffset..<(hhea.tableOffset + hhea.tableLength)]))
                writeUInt32BE(newHheaChecksum, into: &data, at: hhea.recordOffset + 4)
            }
        }
        writeUInt32BE(newCP1, into: &data, at: os2.tableOffset + 78)

        let newOS2Checksum = calcSFNTChecksum(Data(data[os2.tableOffset..<(os2.tableOffset + os2.tableLength)]))
        writeUInt32BE(newOS2Checksum, into: &data, at: os2.recordOffset + 4)

        // Zero head.checkSumAdjustment before computing head & whole-font checksums.
        writeUInt32BE(0, into: &data, at: head.tableOffset + 8)
        let newHeadChecksum = calcSFNTChecksum(Data(data[head.tableOffset..<(head.tableOffset + head.tableLength)]))
        writeUInt32BE(newHeadChecksum, into: &data, at: head.recordOffset + 4)

        let wholeChecksum = calcSFNTChecksum(data)
        let adjustment: UInt32 = 0xB1B0AFBA &- wholeChecksum
        writeUInt32BE(adjustment, into: &data, at: head.tableOffset + 8)

        return (data, FontTTFPatchResult(
            patched: true,
            oldCodePageRange1: oldCP1,
            newCodePageRange1: newCP1,
            oldAvgCharWidth: oldAvg,
            newAvgCharWidth: newAvg,
            unitsPerEm: upem,
            oldWinAscent: oldWinAscent,
            newWinAscent: newWinAscent,
            oldWinDescent: oldWinDescent,
            newWinDescent: newWinDescent
        ))
    }

    /// Builds an OpenType SFNT `name` table for a Windows CJK family alias face.
    /// Follows standard RIBBI (Regular/Bold/Italic/Bold Italic) vs Typographic (ID 16/17)
    /// conventions so both GDI and DirectWrite group multi-weight faces (`Regular`, `Medium`, `Bold`)
    /// cleanly under the aliased family name.
    public static func buildAliasNameTable(
        alias: FontFamilyAlias,
        subfamily: String
    ) -> Data {
        let ribbiSubfamilies: Set<String> = ["Regular", "Bold", "Italic", "Bold Italic"]
        let isRIBBI = ribbiSubfamilies.contains(subfamily)
        let legacyFamilyEn = isRIBBI ? alias.englishName : "\(alias.englishName) \(subfamily)"
        let legacySub = isRIBBI ? subfamily : "Regular"
        let fullEn = subfamily == "Regular" ? alias.englishName : "\(alias.englishName) \(subfamily)"
        let psSuffix = subfamily.replacingOccurrences(of: " ", with: "")
        let postScript = "\(alias.postScriptBase)-\(psSuffix)"

        struct NameRec {
            let platformID: UInt16
            let encodingID: UInt16
            let languageID: UInt16
            let nameID: UInt16
            let payload: Data
        }

        func utf16BE(_ text: String) -> Data {
            var out = Data()
            out.reserveCapacity(text.utf16.count * 2)
            for unit in text.utf16 {
                out.append(UInt8((unit >> 8) & 0xFF))
                out.append(UInt8(unit & 0xFF))
            }
            return out
        }

        var records: [NameRec] = []
        let enEntries: [(UInt16, String)] = [
            (1, legacyFamilyEn),
            (2, legacySub),
            (3, "Vulmet:\(postScript)"),
            (4, fullEn),
            (5, "Version 2.005"),
            (6, postScript),
            (16, alias.englishName),
            (17, subfamily),
        ]
        for (nid, text) in enEntries {
            if text.allSatisfy(\.isASCII), let ascii = text.data(using: .ascii) {
                records.append(NameRec(platformID: 1, encodingID: 0, languageID: 0, nameID: nid, payload: ascii))
            }
            records.append(NameRec(platformID: 3, encodingID: 1, languageID: 0x0409, nameID: nid, payload: utf16BE(text)))
        }

        if let localized = alias.localizedName, localized != alias.englishName {
            let legacyFamilyLoc = isRIBBI ? localized : "\(localized) \(subfamily)"
            let fullLoc = subfamily == "Regular" ? localized : "\(localized) \(subfamily)"
            let locEntries: [(UInt16, String)] = [
                (1, legacyFamilyLoc),
                (2, legacySub),
                (4, fullLoc),
                (16, localized),
                (17, subfamily),
            ]
            for (nid, text) in locEntries {
                records.append(NameRec(
                    platformID: 3,
                    encodingID: 1,
                    languageID: alias.localizedLangID,
                    nameID: nid,
                    payload: utf16BE(text)
                ))
            }
        }

        records.sort { lhs, rhs in
            if lhs.platformID != rhs.platformID { return lhs.platformID < rhs.platformID }
            if lhs.encodingID != rhs.encodingID { return lhs.encodingID < rhs.encodingID }
            if lhs.languageID != rhs.languageID { return lhs.languageID < rhs.languageID }
            return lhs.nameID < rhs.nameID
        }

        var stringBlob = Data()
        var recordBlob = Data()
        recordBlob.reserveCapacity(records.count * 12)
        for rec in records {
            let offset = UInt16(stringBlob.count)
            let length = UInt16(rec.payload.count)
            stringBlob.append(rec.payload)
            appendUInt16BE(rec.platformID, to: &recordBlob)
            appendUInt16BE(rec.encodingID, to: &recordBlob)
            appendUInt16BE(rec.languageID, to: &recordBlob)
            appendUInt16BE(rec.nameID, to: &recordBlob)
            appendUInt16BE(length, to: &recordBlob)
            appendUInt16BE(offset, to: &recordBlob)
        }

        var table = Data()
        table.reserveCapacity(6 + recordBlob.count + stringBlob.count)
        appendUInt16BE(0, to: &table) // format 0
        appendUInt16BE(UInt16(records.count), to: &table)
        appendUInt16BE(UInt16(6 + recordBlob.count), to: &table)
        table.append(recordBlob)
        table.append(stringBlob)
        return table
    }

    /// Packages a patched static TrueType font (`.ttf`) into a zero-duplication TrueType Collection
    /// (`.ttc`) where Face 0 keeps the original font's `name` table and Faces 1...N expose genuine
    /// Windows CJK family aliases while sharing all glyph/outline/metric tables by offset.
    ///
    /// Returns `nil` when `aliases` is empty or the input binary is not a static TTF containing a `name` table.
    public static func buildAliasedTTCData(
        fromPatchedTTF raw: Data,
        aliases: [FontFamilyAlias],
        subfamily: String
    ) -> Data? {
        guard !aliases.isEmpty,
              raw.count >= 12,
              raw[0] == 0x00, raw[1] == 0x01, raw[2] == 0x00, raw[3] == 0x00 else {
            return nil
        }
        let numTables = Int(readUInt16BE(raw, at: 4))
        guard numTables > 0, 12 + numTables * 16 <= raw.count else {
            return nil
        }

        var tables: [String: Data] = [:]
        tables.reserveCapacity(numTables)
        for i in 0..<numTables {
            let recOff = 12 + i * 16
            let tag = String(decoding: raw[recOff..<(recOff + 4)], as: UTF8.self)
            let toff = Int(readUInt32BE(raw, at: recOff + 8))
            let tlen = Int(readUInt32BE(raw, at: recOff + 12))
            guard toff >= 0, tlen >= 0, toff + tlen <= raw.count else {
                return nil
            }
            tables[tag] = Data(raw[toff..<(toff + tlen)])
        }

        guard let originalNameTable = tables["name"],
              var headTable = tables["head"],
              headTable.count >= 12 else {
            return nil
        }

        // Per OpenType TTC spec, head.checkSumAdjustment is zeroed for shared TTC faces.
        writeUInt32BE(0, into: &headTable, at: 8)
        tables["head"] = headTable

        var faceNameTables: [Data] = [originalNameTable]
        faceNameTables.reserveCapacity(1 + aliases.count)
        for alias in aliases {
            faceNameTables.append(buildAliasNameTable(alias: alias, subfamily: subfamily))
        }

        let numFonts = faceNameTables.count
        let allTags = tables.keys.sorted()
        let sharedTags = allTags.filter { $0 != "name" }
        let nt = allTags.count

        var maxPow2 = 1
        var entrySelector: UInt16 = 0
        while maxPow2 * 2 <= nt {
            maxPow2 *= 2
            entrySelector += 1
        }
        let searchRange = UInt16(maxPow2 * 16)
        let rangeShift = UInt16(nt * 16) - searchRange

        let ttcHeaderSize = 12 + 4 * numFonts
        let dirSize = 12 + 16 * nt
        let dataStart = ttcHeaderSize + numFonts * dirSize

        struct TableLoc {
            let offset: UInt32
            let length: UInt32
            let checksum: UInt32
        }

        var blob = Data()
        blob.reserveCapacity(raw.count + aliases.count * 2048)
        var sharedLocs: [String: TableLoc] = [:]
        sharedLocs.reserveCapacity(sharedTags.count)
        for tag in sharedTags {
            guard let tdata = tables[tag] else { continue }
            let off = UInt32(dataStart + blob.count)
            let csum = calcSFNTChecksum(tdata)
            sharedLocs[tag] = TableLoc(offset: off, length: UInt32(tdata.count), checksum: csum)
            blob.append(tdata)
            let pad = (4 - (tdata.count & 3)) & 3
            if pad > 0 { blob.append(contentsOf: repeatElement(UInt8(0), count: pad)) }
        }

        var nameLocs: [TableLoc] = []
        nameLocs.reserveCapacity(numFonts)
        for ndata in faceNameTables {
            let off = UInt32(dataStart + blob.count)
            let csum = calcSFNTChecksum(ndata)
            nameLocs.append(TableLoc(offset: off, length: UInt32(ndata.count), checksum: csum))
            blob.append(ndata)
            let pad = (4 - (ndata.count & 3)) & 3
            if pad > 0 { blob.append(contentsOf: repeatElement(UInt8(0), count: pad)) }
        }

        var out = Data()
        out.reserveCapacity(dataStart + blob.count)
        out.append(contentsOf: [0x74, 0x74, 0x63, 0x66]) // "ttcf"
        appendUInt16BE(1, to: &out) // majorVersion
        appendUInt16BE(0, to: &out) // minorVersion
        appendUInt32BE(UInt32(numFonts), to: &out)
        for fi in 0..<numFonts {
            appendUInt32BE(UInt32(ttcHeaderSize + fi * dirSize), to: &out)
        }

        for fi in 0..<numFonts {
            appendUInt32BE(0x00010000, to: &out)
            appendUInt16BE(UInt16(nt), to: &out)
            appendUInt16BE(searchRange, to: &out)
            appendUInt16BE(entrySelector, to: &out)
            appendUInt16BE(rangeShift, to: &out)
            for tag in allTags {
                let loc = (tag == "name") ? nameLocs[fi] : sharedLocs[tag]!
                out.append(contentsOf: tag.utf8)
                appendUInt32BE(loc.checksum, to: &out)
                appendUInt32BE(loc.offset, to: &out)
                appendUInt32BE(loc.length, to: &out)
            }
        }
        out.append(blob)
        return out
    }

    /// Verifies that the SFNT `OS/2` table checksum, `head` table checksum (with adjustment zeroed),
    /// and whole-font checksum adjustment (`sum == 0xB1B0AFBA`) all validate.
    public static func verifySFNTChecksums(data: Data) -> Bool {
        guard data.count >= 12,
              data[0] == 0x00, data[1] == 0x01, data[2] == 0x00, data[3] == 0x00 else {
            return false
        }
        let numTables = Int(readUInt16BE(data, at: 4))
        guard 12 + numTables * 16 <= data.count else { return false }
        var headOffset = -1
        var headLength = 0
        var headRecordedChecksum: UInt32 = 0

        for i in 0..<numTables {
            let recOff = 12 + i * 16
            let tag = String(decoding: data[recOff..<(recOff + 4)], as: UTF8.self)
            let recorded = readUInt32BE(data, at: recOff + 4)
            let toff = Int(readUInt32BE(data, at: recOff + 8))
            let tlen = Int(readUInt32BE(data, at: recOff + 12))
            guard toff + tlen <= data.count else { return false }
            if tag == "head" {
                headOffset = toff
                headLength = tlen
                headRecordedChecksum = recorded
            } else {
                let actual = calcSFNTChecksum(Data(data[toff..<(toff + tlen)]))
                if actual != recorded { return false }
            }
        }
        guard headOffset >= 0, headLength >= 12 else { return false }
        var headCopy = Data(data[headOffset..<(headOffset + headLength)])
        writeUInt32BE(0, into: &headCopy, at: 8)
        if calcSFNTChecksum(headCopy) != headRecordedChecksum { return false }

        return calcSFNTChecksum(data) == 0xB1B0AFBA
    }

}
