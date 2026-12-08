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
    public let isPrimary: Bool

    public init(
        filename: String,
        archiveEntryName: String? = nil,
        registryDisplayName: String,
        isPrimary: Bool = false
    ) {
        self.filename = filename
        self.archiveEntryName = archiveEntryName
        self.registryDisplayName = registryDisplayName
        self.isPrimary = isPrimary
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

    public var id: String { role.rawValue }

    public var downloadURL: URL {
        URL(string: downloadURLString)!
    }

    public var isArchive: Bool {
        archiveEntryName != nil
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
        weightEntries: [ManagedCJKFontWeight]? = nil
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
    /// CJK font assets cached in `~/Library/Application Support/Port86/Cache/Fonts/`.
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
                isPrimary: true
            ),
            ManagedCJKFontWeight(
                filename: "SourceHanSansCN-Medium.ttf",
                archiveEntryName: "SourceHanSansCN-Medium.ttf",
                registryDisplayName: "Source Han Sans CN Medium (TrueType)",
                isPrimary: false
            ),
            ManagedCJKFontWeight(
                filename: "SourceHanSansCN-Bold.ttf",
                archiveEntryName: "SourceHanSansCN-Bold.ttf",
                registryDisplayName: "Source Han Sans CN Bold (TrueType)",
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
                isPrimary: true
            ),
            ManagedCJKFontWeight(
                filename: "SourceHanSerifCN-Bold.ttf",
                archiveEntryName: "SourceHanSerifCN-Bold.ttf",
                registryDisplayName: "Source Han Serif CN Bold (TrueType)",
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
        return allManagedCJKWeights.first { $0.filename.lowercased() == low }
    }

    public static let managedCJKFilenames: Set<String> = Set(
        managedCJKAssets.flatMap { $0.allFilenames.map { $0.lowercased() } }
    )

    /// Determines whether Wine's SFNT `OS/2` patch should normalize `xAvgCharWidth` to `upem / 2`.
    ///
    /// Source Han Sans/Serif (`sourcehan*`) and monospace CJK fonts (`*mono*`) carry calibrated
    /// horizontal metrics that must remain intact; forcing `xAvgCharWidth = upem / 2` squashes or
    /// widens rendered glyphs under Wine GDI/DirectWrite. Only `LXGWNeoXiHeiPlus.ttf` genuinely
    /// requires width normalization unless explicitly overridden by the caller.
    public static func shouldNormalizeAvgCharWidth(forFilename filename: String) -> Bool {
        let low = URL(fileURLWithPath: filename).lastPathComponent.lowercased()
        if low.hasPrefix("sourcehan") || low.contains("mono") {
            return false
        }
        return low == lxgwSingleAsset.filename.lowercased()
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
    public static func validateStaticTrueTypeFile(at url: URL) -> FontValidationResult {
        let ext = url.pathExtension.lowercased()
        guard ext == "ttf" else {
            return .invalid(reason: "Unsupported extension .\(ext); auto-downloaded Wine CJK fonts must be static .ttf")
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
        if bytes == [0x00, 0x01, 0x00, 0x00] {
            return .valid(format: "Static TrueType", sizeBytes: size)
        }
        if bytes == [0x4F, 0x54, 0x54, 0x4F] {
            return .invalid(reason: "\(url.lastPathComponent) is OpenType CFF (OTTO); static TrueType (00 01 00 00) is required")
        }
        return .invalid(reason: "\(url.lastPathComponent) magic bytes are not static TrueType (00 01 00 00)")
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
