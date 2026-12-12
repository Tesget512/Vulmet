import Foundation

public enum CJKFontRole: String, Codable, CaseIterable, Hashable, Sendable {
    case sans
    case serif
    case mono
    case lxgwSingle
}

public struct ManagedCJKFontWeight: Hashable, Codable, Sendable {
    public let filename: String
    public let archiveEntryName: String?
    public let registryDisplayName: String
    public let subfamilyName: String
    public let isPrimary: Bool

    /// Filename used when packaged as a zero-duplication TrueType Collection (`.ttc`)
    /// exposing genuine Windows CJK family aliases inside a Wine prefix.
    public var ttcFilename: String {
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        return "\(stem).ttc"
    }

    public init(
        filename: String,
        archiveEntryName: String? = nil,
        registryDisplayName: String,
        subfamilyName: String = "Regular",
        isPrimary: Bool = false
    ) {
        self.filename = filename
        self.archiveEntryName = archiveEntryName
        self.registryDisplayName = registryDisplayName
        self.subfamilyName = subfamilyName
        self.isPrimary = isPrimary
    }
}

public struct FontFamilyAlias: Hashable, Codable, Sendable {
    public let englishName: String
    public let localizedName: String?
    public let localizedLangID: UInt16
    public let postScriptBase: String

    public init(
        englishName: String,
        localizedName: String? = nil,
        localizedLangID: UInt16 = 0x0409,
        postScriptBase: String
    ) {
        self.englishName = englishName
        self.localizedName = localizedName
        self.localizedLangID = localizedLangID
        self.postScriptBase = postScriptBase
    }
}

public struct ManagedCJKFontAsset: Identifiable, Hashable, Codable, Sendable {
    public let role: CJKFontRole
    public let filename: String
    public let familyName: String
    public let downloadURLString: String
    public let archiveEntryName: String?
    public let expectedDownloadBytes: Int64
    public let license: String
    public let zhRoleTitle: String
    public let enRoleTitle: String
    public let weightEntries: [ManagedCJKFontWeight]
    /// Optional pinned SHA-256 digest of the downloaded artifact (`.zip` or `.ttf`).
    /// When `nil`, downloads MUST NOT route through untrusted third-party proxy mirrors.
    public let sha256: String?

    public var id: String { role.rawValue }

    public var downloadURL: URL {
        URL(string: downloadURLString)!
    }

    public var isArchive: Bool {
        archiveEntryName != nil
    }

    public var hasPinnedSha256: Bool {
        DownloadSourceResolver.isValidSHA256Hex(sha256)
    }

    /// Returns integrity-enforced download candidates: third-party mirrors are excluded whenever `sha256` is absent.
    public func downloadCandidates(preferMirrorsFirst: Bool = true) -> [DownloadSourceCandidate] {
        DownloadSourceResolver.candidateURLs(
            for: downloadURL,
            expectedSha256: sha256,
            preferMirrorsFirst: preferMirrorsFirst
        )
    }

    public var allFilenames: [String] {
        weightEntries.map(\.filename)
    }

    public var companionWeights: [ManagedCJKFontWeight] {
        weightEntries.filter { !$0.isPrimary }
    }

    public init(
        role: CJKFontRole,
        filename: String,
        familyName: String,
        downloadURLString: String,
        archiveEntryName: String?,
        expectedDownloadBytes: Int64,
        license: String,
        zhRoleTitle: String,
        enRoleTitle: String,
        weightEntries: [ManagedCJKFontWeight]? = nil,
        sha256: String? = nil
    ) {
        self.role = role
        self.filename = filename
        self.familyName = familyName
        self.downloadURLString = downloadURLString
        self.archiveEntryName = archiveEntryName
        self.expectedDownloadBytes = expectedDownloadBytes
        self.license = license
        self.zhRoleTitle = zhRoleTitle
        self.enRoleTitle = enRoleTitle
        if let weightEntries, !weightEntries.isEmpty {
            self.weightEntries = weightEntries
        } else {
            self.weightEntries = [
                ManagedCJKFontWeight(
                    filename: filename,
                    archiveEntryName: archiveEntryName,
                    registryDisplayName: "\(familyName) (TrueType)",
                    isPrimary: true
                ),
            ]
        }
        self.sha256 = sha256
    }
}

public struct FontScriptPack: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let zhTitle: String
    public let enTitle: String
    public let sampleText: String
    public let windowsFamilies: [String]
    public let bundledByDefault: Bool

    public init(
        id: String,
        zhTitle: String,
        enTitle: String,
        sampleText: String,
        windowsFamilies: [String],
        bundledByDefault: Bool
    ) {
        self.id = id
        self.zhTitle = zhTitle
        self.enTitle = enTitle
        self.sampleText = sampleText
        self.windowsFamilies = windowsFamilies
        self.bundledByDefault = bundledByDefault
    }
}

public enum FontValidationResult: Equatable, Sendable {
    case valid(format: String, sizeBytes: Int)
    case invalid(reason: String)

    public var isValid: Bool {
        if case .valid = self { return true }
        return false
    }
}

public enum FontCatalog {
    public static let supportedExtensions: Set<String> = ["ttf", "otf", "ttc"]

    /// Verified SIL OFL 1.1 open-source static TrueType (`.ttf`, magic `00 01 00 00`, no `7z`)
    /// CJK font assets cached in `~/Library/Application Support/Vulmet/Cache/Fonts/`.
    public static let sansAsset = ManagedCJKFontAsset(
        role: .sans,
        filename: "SourceHanSansCN-Regular.ttf",
        familyName: "Source Han Sans CN",
        downloadURLString: "https://github.com/Pal3love/Source-Han-TrueType/releases/download/2.005-2.003-1.002-R/SourceHanSansCN.zip",
        archiveEntryName: "SourceHanSansCN-Regular.ttf",
        expectedDownloadBytes: 46_660_882,
        license: "SIL OFL 1.1",
        zhRoleTitle: "思源黑体 (Sans)",
        enRoleTitle: "Source Han Sans CN (Sans)",
        weightEntries: [
            ManagedCJKFontWeight(
                filename: "SourceHanSansCN-Regular.ttf",
                archiveEntryName: "SourceHanSansCN-Regular.ttf",
                registryDisplayName: "Source Han Sans CN (TrueType)",
                subfamilyName: "Regular",
                isPrimary: true
            ),
            ManagedCJKFontWeight(
                filename: "SourceHanSansCN-Medium.ttf",
                archiveEntryName: "SourceHanSansCN-Medium.ttf",
                registryDisplayName: "Source Han Sans CN Medium (TrueType)",
                subfamilyName: "Medium",
                isPrimary: false
            ),
            ManagedCJKFontWeight(
                filename: "SourceHanSansCN-Bold.ttf",
                archiveEntryName: "SourceHanSansCN-Bold.ttf",
                registryDisplayName: "Source Han Sans CN Bold (TrueType)",
                subfamilyName: "Bold",
                isPrimary: false
            ),
        ]
    )

    public static let serifAsset = ManagedCJKFontAsset(
        role: .serif,
        filename: "SourceHanSerifCN-Regular.ttf",
        familyName: "Source Han Serif CN",
        downloadURLString: "https://github.com/Pal3love/Source-Han-TrueType/releases/download/2.005-2.003-1.002-R/SourceHanSerifCN.zip",
        archiveEntryName: "SourceHanSerifCN-Regular.ttf",
        expectedDownloadBytes: 63_328_813,
        license: "SIL OFL 1.1",
        zhRoleTitle: "思源宋体 (Serif)",
        enRoleTitle: "Source Han Serif CN (Serif)",
        weightEntries: [
            ManagedCJKFontWeight(
                filename: "SourceHanSerifCN-Regular.ttf",
                archiveEntryName: "SourceHanSerifCN-Regular.ttf",
                registryDisplayName: "Source Han Serif CN (TrueType)",
                subfamilyName: "Regular",
                isPrimary: true
            ),
            ManagedCJKFontWeight(
                filename: "SourceHanSerifCN-Bold.ttf",
                archiveEntryName: "SourceHanSerifCN-Bold.ttf",
                registryDisplayName: "Source Han Serif CN Bold (TrueType)",
                subfamilyName: "Bold",
                isPrimary: false
            ),
        ]
    )

    public static let monoAsset = ManagedCJKFontAsset(
        role: .mono,
        filename: "LXGWWenKaiMono-Regular.ttf",
        familyName: "LXGW WenKai Mono",
        downloadURLString: "https://github.com/lxgw/LxgwWenKai/releases/download/v1.530/LXGWWenKaiMono-Regular.ttf",
        archiveEntryName: nil,
        expectedDownloadBytes: 25_957_300,
        license: "SIL OFL 1.1",
        zhRoleTitle: "等宽 CJK / 韩文 (Mono)",
        enRoleTitle: "LXGW WenKai Mono (Mono/KR)"
    )

    public static let lxgwSingleAsset = ManagedCJKFontAsset(
        role: .lxgwSingle,
        filename: "LXGWNeoXiHeiPlus.ttf",
        familyName: "LXGW Neo XiHei Plus",
        downloadURLString: "https://github.com/lxgw/LxgwNeoXiHei/releases/download/v1.309/LXGWNeoXiHeiPlus.ttf",
        archiveEntryName: nil,
        expectedDownloadBytes: 9_029_950,
        license: "SIL OFL 1.1",
        zhRoleTitle: "霞鹜新晰黑 (轻量单字库)",
        enRoleTitle: "LXGW Neo XiHei Plus (Single Font)"
    )

    public static let managedCJKAssets: [ManagedCJKFontAsset] = [
        sansAsset,
        serifAsset,
        monoAsset,
        lxgwSingleAsset,
    ]

    public static func managedAsset(for role: CJKFontRole) -> ManagedCJKFontAsset {
        switch role {
        case .sans: return sansAsset
        case .serif: return serifAsset
        case .mono: return monoAsset
        case .lxgwSingle: return lxgwSingleAsset
        }
    }

    public static let allManagedCJKWeights: [ManagedCJKFontWeight] = managedCJKAssets.flatMap(\.weightEntries)

    public static func managedWeight(forFilename filename: String) -> ManagedCJKFontWeight? {
        let low = URL(fileURLWithPath: filename).lastPathComponent.lowercased()
        return allManagedCJKWeights.first {
            $0.filename.lowercased() == low || $0.ttcFilename.lowercased() == low
        }
    }

    public static let managedCJKFilenames: Set<String> = Set(
        managedCJKAssets.flatMap { $0.allFilenames.map { $0.lowercased() } }
    )

    /// Includes both raw static `.ttf` filenames and generated zero-duplication `.ttc` alias collections.
    public static let managedCJKInstalledFilenames: Set<String> = Set(
        allManagedCJKWeights.flatMap { [$0.filename.lowercased(), $0.ttcFilename.lowercased()] }
    )

    /// Native SFNT family aliases embedded into zero-duplication `.ttc` collections so
    /// Chromium/Electron's sandboxed DirectWrite proxy (`DWriteFontCollectionProxy`) and
    /// Blink `FontCache::CreateTypeface` match requested Windows CJK families by their
    /// genuine `name` table instead of rejecting `Software\Wine\Fonts\Replacements` entries.
    public static let standardSansAliases: [FontFamilyAlias] = [
        FontFamilyAlias(englishName: "SimHei", localizedName: "\u{9ED1}\u{4F53}", localizedLangID: 0x0804, postScriptBase: "VulmetSimHei"),
        FontFamilyAlias(englishName: "Microsoft YaHei", localizedName: "\u{5FAE}\u{8F6F}\u{96C5}\u{9ED1}", localizedLangID: 0x0804, postScriptBase: "VulmetMSYH"),
        FontFamilyAlias(englishName: "Microsoft YaHei UI", localizedName: "\u{5FAE}\u{8F6F}\u{96C5}\u{9ED1} UI", localizedLangID: 0x0804, postScriptBase: "VulmetMSYHUI"),
        FontFamilyAlias(englishName: "Microsoft JhengHei", localizedName: "\u{5FAE}\u{8EDF}\u{6B63}\u{9ED1}\u{9AD4}", localizedLangID: 0x0404, postScriptBase: "VulmetMSJH"),
        FontFamilyAlias(englishName: "Microsoft JhengHei UI", localizedName: "\u{5FAE}\u{8EDF}\u{6B63}\u{9ED1}\u{9AD4} UI", localizedLangID: 0x0404, postScriptBase: "VulmetMSJHUI"),
        FontFamilyAlias(englishName: "Meiryo", localizedName: "\u{30E1}\u{30A4}\u{30EA}\u{30AA}", localizedLangID: 0x0411, postScriptBase: "VulmetMeiryo"),
        FontFamilyAlias(englishName: "Meiryo UI", localizedName: nil, localizedLangID: 0x0411, postScriptBase: "VulmetMeiryoUI"),
        FontFamilyAlias(englishName: "Yu Gothic", localizedName: "\u{6E38}\u{30B4}\u{30B7}\u{30C3}\u{30AF}", localizedLangID: 0x0411, postScriptBase: "VulmetYuGothic"),
        FontFamilyAlias(englishName: "Yu Gothic UI", localizedName: nil, localizedLangID: 0x0411, postScriptBase: "VulmetYuGothicUI"),
        FontFamilyAlias(englishName: "MS PGothic", localizedName: "\u{FF2D}\u{FF33} \u{FF30}\u{30B4}\u{30B7}\u{30C3}\u{30AF}", localizedLangID: 0x0411, postScriptBase: "VulmetMSPGothic"),
        FontFamilyAlias(englishName: "MS UI Gothic", localizedName: nil, localizedLangID: 0x0411, postScriptBase: "VulmetMSUIGothic"),
    ]

    public static let standardSerifAliases: [FontFamilyAlias] = [
        FontFamilyAlias(englishName: "SimSun", localizedName: "\u{5B8B}\u{4F53}", localizedLangID: 0x0804, postScriptBase: "VulmetSimSun"),
        FontFamilyAlias(englishName: "NSimSun", localizedName: "\u{65B0}\u{5B8B}\u{4F53}", localizedLangID: 0x0804, postScriptBase: "VulmetNSimSun"),
        FontFamilyAlias(englishName: "FangSong", localizedName: "\u{4EFF}\u{5B8B}", localizedLangID: 0x0804, postScriptBase: "VulmetFangSong"),
        FontFamilyAlias(englishName: "FangSong_GB2312", localizedName: nil, localizedLangID: 0x0804, postScriptBase: "VulmetFangSongGB"),
        FontFamilyAlias(englishName: "KaiTi", localizedName: "\u{6977}\u{4F53}", localizedLangID: 0x0804, postScriptBase: "VulmetKaiTi"),
        FontFamilyAlias(englishName: "KaiTi_GB2312", localizedName: nil, localizedLangID: 0x0804, postScriptBase: "VulmetKaiTiGB"),
        FontFamilyAlias(englishName: "MingLiU", localizedName: "\u{7D30}\u{660E}\u{9AD4}", localizedLangID: 0x0404, postScriptBase: "VulmetMingLiU"),
        FontFamilyAlias(englishName: "PMingLiU", localizedName: "\u{65B0}\u{7D30}\u{660E}\u{9AD4}", localizedLangID: 0x0404, postScriptBase: "VulmetPMingLiU"),
        FontFamilyAlias(englishName: "MS Mincho", localizedName: "\u{FF2D}\u{FF33} \u{660E}\u{671D}", localizedLangID: 0x0411, postScriptBase: "VulmetMSMincho"),
        FontFamilyAlias(englishName: "MS PMincho", localizedName: "\u{FF2D}\u{FF33} \u{FF30}\u{660E}\u{671D}", localizedLangID: 0x0411, postScriptBase: "VulmetMSPMincho"),
        FontFamilyAlias(englishName: "Yu Mincho", localizedName: "\u{6E38}\u{660E}\u{671D}", localizedLangID: 0x0411, postScriptBase: "VulmetYuMincho"),
    ]

    public static let standardMonoAndKRAliases: [FontFamilyAlias] = [
        FontFamilyAlias(englishName: "MS Gothic", localizedName: "\u{FF2D}\u{FF33} \u{30B4}\u{30B7}\u{30C3}\u{30AF}", localizedLangID: 0x0411, postScriptBase: "VulmetMSGothic"),
        FontFamilyAlias(englishName: "Consolas", localizedName: nil, localizedLangID: 0x0409, postScriptBase: "VulmetConsolas"),
        FontFamilyAlias(englishName: "Malgun Gothic", localizedName: "\u{B9D1}\u{C740} \u{ACE0}\u{B515}", localizedLangID: 0x0412, postScriptBase: "VulmetMalgunGothic"),
        FontFamilyAlias(englishName: "Gulim", localizedName: "\u{AD74}\u{B9BC}", localizedLangID: 0x0412, postScriptBase: "VulmetGulim"),
        FontFamilyAlias(englishName: "GulimChe", localizedName: nil, localizedLangID: 0x0412, postScriptBase: "VulmetGulimChe"),
        FontFamilyAlias(englishName: "Dotum", localizedName: "\u{B3CB}\u{C6C0}", localizedLangID: 0x0412, postScriptBase: "VulmetDotum"),
        FontFamilyAlias(englishName: "DotumChe", localizedName: nil, localizedLangID: 0x0412, postScriptBase: "VulmetDotumChe"),
        FontFamilyAlias(englishName: "Batang", localizedName: "\u{BC14}\u{D0D5}", localizedLangID: 0x0412, postScriptBase: "VulmetBatang"),
        FontFamilyAlias(englishName: "BatangChe", localizedName: nil, localizedLangID: 0x0412, postScriptBase: "VulmetBatangChe"),
    ]

    /// Unified sans-only alias set for `galgame-cn`: routes all Sans, Serif, and Japanese Gothic
    /// families onto the multi-weight Source Han Sans CN skeleton so visual novels never mix styles.
    public static var galgameCNSansAliases: [FontFamilyAlias] {
        standardSansAliases + standardSerifAliases + [standardMonoAndKRAliases[0]]
    }

    /// Full CJK alias set for lightweight single-font `lxgw` mode.
    public static var lxgwSingleAliases: [FontFamilyAlias] {
        standardSansAliases + standardSerifAliases + standardMonoAndKRAliases
    }

    /// Determines whether Wine's SFNT `OS/2` patch should normalize `xAvgCharWidth` to `upem / 2`.
    ///
    /// Windows CJK fonts (`SimSun`, `NSimSun`, `MS Gothic`, `MS Mincho`) report `xAvgCharWidth = upem / 2`
    /// together with `usWinAscent + usWinDescent == upem`. Source Han Sans/Serif ship with full-em
    /// `xAvgCharWidth` (~2025/2048) AND inflated `usWinAscent + usWinDescent` (~2943/2048), causing
    /// Wine GDI `CreateFontW(+H, H/2)` to squish glyphs to 0.72x width (or stretch to 1.44x if only
    /// `xAvgCharWidth` is patched without aligning `usWinAscent`/`usWinDescent`). Normalizing both
    /// together restores exact 1:1 aspect ratio for every managed CJK font.
    public static func shouldNormalizeAvgCharWidth(forFilename filename: String) -> Bool {
        let low = URL(fileURLWithPath: filename).lastPathComponent.lowercased()
        if low.contains("mono") {
            return false
        }
        return low.hasPrefix("sourcehan")
            || low == lxgwSingleAsset.filename.lowercased()
            || low == lxgwSingleAsset.weightEntries.first?.ttcFilename.lowercased()
    }

    public static let scriptPacks: [FontScriptPack] = [
        FontScriptPack(
            id: "sc",
            zhTitle: "简体中文 (SC)",
            enTitle: "Simplified Chinese (SC)",
            sampleText: "简体中文界面与游戏字幕渲染正常 0123456789",
            windowsFamilies: ["Microsoft YaHei", "SimSun", "SimHei", "KaiTi", "FangSong"],
            bundledByDefault: true
        ),
        FontScriptPack(
            id: "tc",
            zhTitle: "繁體中文 (TC)",
            enTitle: "Traditional Chinese (TC)",
            sampleText: "繁體中文介面與遊戲字幕渲染正常 0123456789",
            windowsFamilies: ["Microsoft JhengHei", "MingLiU", "PMingLiU"],
            bundledByDefault: true
        ),
        FontScriptPack(
            id: "jp",
            zhTitle: "日本語 (JP)",
            enTitle: "Japanese (JP)",
            sampleText: "日本語メニューとテキスト表示テスト 0123456789",
            windowsFamilies: ["Meiryo", "Yu Gothic", "MS Gothic", "MS Mincho"],
            bundledByDefault: true
        ),
        FontScriptPack(
            id: "kr",
            zhTitle: "한국어 (KR)",
            enTitle: "Korean (KR)",
            sampleText: "한국어 인터페이스 및 자막 표시 테스트 0123456789",
            windowsFamilies: ["Malgun Gothic", "Gulim", "Dotum", "Batang"],
            bundledByDefault: true
        ),
    ]

    /// Strictly validates a static TrueType (`.ttf`) binary with exact SFNT magic `00 01 00 00`.
    /// Rejects CFF OpenType (`OTTO` / `.otf`), TTC collections (`ttcf`), and malformed headers.
    /// When `expectedFilename` is provided (for example while validating a `.tmp` staged download),
    /// checks the `.ttf` extension against `expectedFilename` while inspecting the SFNT magic bytes
    /// of the file at `url`.
    public static func validateStaticTrueTypeFile(
        at url: URL,
        expectedFilename: String? = nil
    ) -> FontValidationResult {
        let trimmedExpected = expectedFilename?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let displayName = trimmedExpected.isEmpty ? url.lastPathComponent : trimmedExpected
        let ext = URL(fileURLWithPath: displayName).pathExtension.lowercased()
        guard ext == "ttf" else {
            return .invalid(reason: "Unsupported extension .\(ext); auto-downloaded Wine CJK fonts must be static .ttf")
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .invalid(reason: "Cannot open font file \(displayName)")
        }
        defer { try? handle.close() }
        let attrs = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard size >= 12 else {
            return .invalid(reason: "Font file \(displayName) is too small (\(size) bytes)")
        }
        let header = (try? handle.read(upToCount: 4)) ?? Data()
        let bytes = [UInt8](header)
        guard bytes.count == 4 else {
            return .invalid(reason: "Font file \(displayName) header is truncated")
        }
        if bytes == [0x00, 0x01, 0x00, 0x00] {
            return .valid(format: "Static TrueType", sizeBytes: size)
        }
        if bytes == [0x4F, 0x54, 0x54, 0x4F] {
            return .invalid(reason: "\(displayName) is OpenType CFF (OTTO); static TrueType (00 01 00 00) is required")
        }
        return .invalid(reason: "\(displayName) magic bytes are not static TrueType (00 01 00 00)")
    }

    public static func validateFontFile(at url: URL) -> FontValidationResult {
        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else {
            return .invalid(reason: "Unsupported extension .\(ext); expected .ttf, .otf, or .ttc")
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .invalid(reason: "Cannot open font file \(url.lastPathComponent)")
        }
        defer { try? handle.close() }
        let attrs = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard size >= 12 else {
            return .invalid(reason: "Font file \(url.lastPathComponent) is too small (\(size) bytes)")
        }
        let header = (try? handle.read(upToCount: 4)) ?? Data()
        let bytes = [UInt8](header)
        guard bytes.count == 4 else {
            return .invalid(reason: "Font file \(url.lastPathComponent) header is truncated")
        }
        if bytes == [0x00, 0x01, 0x00, 0x00] || bytes == [0x74, 0x72, 0x75, 0x65] {
            return .valid(format: "TrueType", sizeBytes: size)
        }
        if bytes == [0x4F, 0x54, 0x54, 0x4F] {
            return .valid(format: "OpenType", sizeBytes: size)
        }
        if bytes == [0x74, 0x74, 0x63, 0x66] {
            return .valid(format: "TrueType Collection", sizeBytes: size)
        }
        return .invalid(reason: "\(url.lastPathComponent) is not a valid TrueType/OpenType/TTC font binary")
    }
}
