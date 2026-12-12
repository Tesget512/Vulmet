import Foundation

public struct ManagedPrefixFontItem: Codable, Equatable, Sendable {
    public let filename: String
    public let path: String
    public let families: [String]
    public let sizeBytes: UInt64
    public let isSymlink: Bool
    public let builtin: Bool
    public let custom: Bool

    public init(
        filename: String,
        path: String,
        families: [String],
        sizeBytes: UInt64,
        isSymlink: Bool,
        builtin: Bool,
        custom: Bool
    ) {
        self.filename = filename
        self.path = path
        self.families = families
        self.sizeBytes = sizeBytes
        self.isSymlink = isSymlink
        self.builtin = builtin
        self.custom = custom
    }
}

public struct FontTTFPatchResult: Equatable, Sendable {
    public let patched: Bool
    public let reason: String?
    public let oldCodePageRange1: UInt32
    public let newCodePageRange1: UInt32
    public let oldAvgCharWidth: Int16
    public let newAvgCharWidth: Int16
    public let unitsPerEm: UInt16
    public let oldWinAscent: UInt16
    public let newWinAscent: UInt16
    public let oldWinDescent: UInt16
    public let newWinDescent: UInt16

    public init(
        patched: Bool,
        reason: String? = nil,
        oldCodePageRange1: UInt32 = 0,
        newCodePageRange1: UInt32 = 0,
        oldAvgCharWidth: Int16 = 0,
        newAvgCharWidth: Int16 = 0,
        unitsPerEm: UInt16 = 0,
        oldWinAscent: UInt16 = 0,
        newWinAscent: UInt16 = 0,
        oldWinDescent: UInt16 = 0,
        newWinDescent: UInt16 = 0
    ) {
        self.patched = patched
        self.reason = reason
        self.oldCodePageRange1 = oldCodePageRange1
        self.newCodePageRange1 = newCodePageRange1
        self.oldAvgCharWidth = oldAvgCharWidth
        self.newAvgCharWidth = newAvgCharWidth
        self.unitsPerEm = unitsPerEm
        self.oldWinAscent = oldWinAscent
        self.newWinAscent = newWinAscent
        self.oldWinDescent = oldWinDescent
        self.newWinDescent = newWinDescent
    }
}

public struct FontCleanupResult: Equatable, Sendable {
    public let removedFiles: [String]
    public let keptFiles: [String]
    public let freedBytes: UInt64
    public let removedRegistryEntries: [String]

    public init(
        removedFiles: [String],
        keptFiles: [String],
        freedBytes: UInt64,
        removedRegistryEntries: [String]
    ) {
        self.removedFiles = removedFiles
        self.keptFiles = keptFiles
        self.freedBytes = freedBytes
        self.removedRegistryEntries = removedRegistryEntries
    }
}

public struct CJKFontSourceSet: Equatable, Sendable {
    public let sans: URL?
    public let serif: URL?
    public let mono: URL?
    public let lxgwSingle: URL?
    public let additionalWeights: [CJKFontRole: [URL]]

    public init(
        sans: URL? = nil,
        serif: URL? = nil,
        mono: URL? = nil,
        lxgwSingle: URL? = nil,
        additionalWeights: [CJKFontRole: [URL]] = [:]
    ) {
        self.sans = sans
        self.serif = serif
        self.mono = mono
        self.lxgwSingle = lxgwSingle
        self.additionalWeights = additionalWeights
    }
}

public struct FontApplyResult: Equatable, Sendable {
    public let normalizedMode: String
    public let smoothMode: String?
    public let panCJKFontInstalled: Bool
    public let ttfPatched: Bool
    public let fonts: [ManagedPrefixFontItem]
    public let installedManagedFiles: [String]
    public let degradedRoles: [String]

    public init(
        normalizedMode: String,
        smoothMode: String?,
        panCJKFontInstalled: Bool,
        ttfPatched: Bool,
        fonts: [ManagedPrefixFontItem],
        installedManagedFiles: [String] = [],
        degradedRoles: [String] = []
    ) {
        self.normalizedMode = normalizedMode
        self.smoothMode = smoothMode
        self.panCJKFontInstalled = panCJKFontInstalled
        self.ttfPatched = ttfPatched
        self.fonts = fonts
        self.installedManagedFiles = installedManagedFiles
        self.degradedRoles = degradedRoles
    }
}

public enum WineFontError: LocalizedError, Equatable {
    case unsupportedSmoothMode(String)
    case unsupportedFontMode(String)
    case invalidFontFilename(String)
    case directoryNotFound(String)
    case noValidFontsFound(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSmoothMode(let mode):
            return "Unsupported font smoothing mode '\(mode)'. Expected one of: rgb, bgr, gray, none."
        case .unsupportedFontMode(let mode):
            return "Unsupported font mode '\(mode)'. Expected one of: noto, lxgw, galgame-cn, windows-native, reset."
        case .invalidFontFilename(let name):
            return "Invalid font filename '\(name)'."
        case .directoryNotFound(let path):
            return "Font source directory does not exist: \(path)"
        case .noValidFontsFound(let path):
            return "No valid .ttf/.otf/.ttc font files found in: \(path)"
        }
    }
}

/// Pure-Swift Wine font manager aligned with Vulmet font policy contracts:
/// - Font inventory & registry registration (`system.reg` / `user.reg`)
/// - ClearType / grayscale / disabled smoothing (`rgb`, `bgr`, `gray`, `none`)
/// - Custom font import/remove & Windows Fonts directory import
/// - Conflicting font cleanup & legacy macOS symlink removal
/// - CJK / Galgame-CN substitution + `FontLink\SystemLink` + SFNT `OS/2` table patching
public enum WineFontManager {
    /// Primary open-source Sans / Hei static TrueType base (Source Han Sans CN).
    public static let defaultSansFilename = FontCatalog.sansAsset.filename
    public static let defaultSansFamily = FontCatalog.sansAsset.familyName
    /// Open-source Serif / Song / Mincho static TrueType (Source Han Serif CN).
    public static let defaultSerifFilename = FontCatalog.serifAsset.filename
    public static let defaultSerifFamily = FontCatalog.serifAsset.familyName
    /// Open-source fixed-width Mono CJK + Korean Hangul static TrueType (LXGW WenKai Mono).
    public static let defaultMonoFilename = FontCatalog.monoAsset.filename
    public static let defaultMonoFamily = FontCatalog.monoAsset.familyName
    /// Lightweight single-font preset (LXGW Neo XiHei Plus).
    public static let lxgwSingleFilename = FontCatalog.lxgwSingleAsset.filename
    public static let lxgwSingleFamily = FontCatalog.lxgwSingleAsset.familyName
    public static let lxgwSingleDownloadURL = FontCatalog.lxgwSingleAsset.downloadURL

    /// Legacy aliases retained for callers referencing the lightweight single-font filename/URL.
    public static let defaultPanCJKFilename = FontCatalog.lxgwSingleAsset.filename
    public static let defaultPanCJKFamily = FontCatalog.lxgwSingleAsset.familyName
    public static let defaultPanCJKDownloadURL = FontCatalog.lxgwSingleAsset.downloadURL

    public static let managedCJKKeepFiles: [String] = FontCatalog.allManagedCJKWeights.flatMap {
        [$0.filename, $0.ttcFilename]
    }

    public static let jisCodePageBit: UInt32 = 1 << 17
    public static let gb2312CodePageBit: UInt32 = 1 << 18
    public static let wansungCodePageBit: UInt32 = 1 << 19
    public static let big5CodePageBit: UInt32 = 1 << 20

    public static let corefontsBasenames: Set<String> = [
        "andalemo.ttf", "arial.ttf", "arialbd.ttf", "arialbi.ttf", "ariali.ttf", "ariblk.ttf",
        "comic.ttf", "comicbd.ttf",
        "cour.ttf", "courbd.ttf", "courbi.ttf", "couri.ttf",
        "georgia.ttf", "georgiab.ttf", "georgiai.ttf", "georgiaz.ttf",
        "impact.ttf",
        "times.ttf", "timesbd.ttf", "timesbi.ttf", "timesi.ttf",
        "trebuc.ttf", "trebucbd.ttf", "trebucbi.ttf", "trebucit.ttf",
        "verdana.ttf", "verdanab.ttf", "verdanai.ttf", "verdanaz.ttf",
        "webdings.ttf",
    ]

    static let conflictingExtensions: Set<String> = ["ttf", "otf", "ttc", "otc"]
    static let legacyMacOSSymlinkNames: Set<String> = [
        "PingFang.ttc",
        "Hiragino Sans GB.ttc",
        "HiraginoSansW3.ttc",
        "STHeiti Medium.ttc",
        "STHeiti Light.ttc",
        "Songti.ttc",
        "Arial Unicode.ttf",
        "Kaiti.ttc",
        "Fangsong.ttc",
    ]

    public static let baseSystemMacOSFonts: [(regName: String, filename: String)] = [
        ("Arial (TrueType)", "Arial.ttf"),
        ("Arial Black (TrueType)", "Arial Black.ttf"),
        ("Arial Bold (TrueType)", "Arial Bold.ttf"),
        ("Arial Bold Italic (TrueType)", "Arial Bold Italic.ttf"),
        ("Arial Italic (TrueType)", "Arial Italic.ttf"),
        ("Comic Sans MS (TrueType)", "Comic Sans MS.ttf"),
        ("Comic Sans MS Bold (TrueType)", "Comic Sans MS Bold.ttf"),
        ("Courier New (TrueType)", "Courier New.ttf"),
        ("Courier New Bold (TrueType)", "Courier New Bold.ttf"),
        ("Courier New Bold Italic (TrueType)", "Courier New Bold Italic.ttf"),
        ("Courier New Italic (TrueType)", "Courier New Italic.ttf"),
        ("Georgia (TrueType)", "Georgia.ttf"),
        ("Georgia Bold (TrueType)", "Georgia Bold.ttf"),
        ("Georgia Bold Italic (TrueType)", "Georgia Bold Italic.ttf"),
        ("Georgia Italic (TrueType)", "Georgia Italic.ttf"),
        ("Impact (TrueType)", "Impact.ttf"),
        ("Microsoft Sans Serif (TrueType)", "Microsoft Sans Serif.ttf"),
        ("Tahoma (TrueType)", "Tahoma.ttf"),
        ("Tahoma Bold (TrueType)", "Tahoma Bold.ttf"),
        ("Times New Roman (TrueType)", "Times New Roman.ttf"),
        ("Times New Roman Bold (TrueType)", "Times New Roman Bold.ttf"),
        ("Times New Roman Bold Italic (TrueType)", "Times New Roman Bold Italic.ttf"),
        ("Times New Roman Italic (TrueType)", "Times New Roman Italic.ttf"),
        ("Trebuchet MS (TrueType)", "Trebuchet MS.ttf"),
        ("Trebuchet MS Bold (TrueType)", "Trebuchet MS Bold.ttf"),
        ("Trebuchet MS Bold Italic (TrueType)", "Trebuchet MS Bold Italic.ttf"),
        ("Trebuchet MS Italic (TrueType)", "Trebuchet MS Italic.ttf"),
        ("Verdana (TrueType)", "Verdana.ttf"),
        ("Verdana Bold (TrueType)", "Verdana Bold.ttf"),
        ("Verdana Bold Italic (TrueType)", "Verdana Bold Italic.ttf"),
        ("Verdana Italic (TrueType)", "Verdana Italic.ttf"),
    ]

    public static let baseSystemWineFonts: [(regName: String, filename: String)] = [
        ("Marlett (TrueType)", "marlett.ttf"),
        ("Symbol (TrueType)", "symbol.ttf"),
    ]

    public static let dialogFontKeys: [String] = ["MS Shell Dlg", "MS Shell Dlg 2"]
    public static let uiFallbackFontKeys: [String] = [
        "Tahoma", "Microsoft Sans Serif", "Segoe UI", "Arial", "Lucida Sans Unicode",
    ]
    public static let systemUIFontKeys: [String] = ["System", "Fixedsys"]
    public static let cjkSansKeys: [String] = [
        "Microsoft YaHei", "Microsoft YaHei UI", "\u{5FAE}\u{8F6F}\u{96C5}\u{9ED1}",
        "Microsoft JhengHei", "Microsoft JhengHei UI", "\u{5FAE}\u{8EDF}\u{6B63}\u{9ED1}\u{9AD4}",
        "SimHei", "\u{9ED1}\u{4F53}",
    ]
    public static let cjkSongtiKeys: [String] = [
        "SimSun", "NSimSun", "\u{5B8B}\u{4F53}", "\u{65B0}\u{5B8B}\u{4F53}",
        "MingLiU", "\u{7D30}\u{660E}\u{9AD4}",
        "PMingLiU", "\u{65B0}\u{7D30}\u{660E}\u{9AD4}",
    ]
    public static let cjkKaitiKeys: [String] = ["KaiTi", "\u{6977}\u{4F53}", "KaiTi_GB2312"]
    public static let cjkFangsongKeys: [String] = ["FangSong", "\u{4EFF}\u{5B8B}", "FangSong_GB2312"]
    public static let jpSerifKeys: [String] = [
        "MS Mincho", "MS PMincho", "Yu Mincho",
        "\u{FF2D}\u{FF33} \u{660E}\u{671D}", "\u{FF2D}\u{FF33} \u{FF30}\u{660E}\u{671D}",
        "\u{6E38}\u{660E}\u{671D}",
    ]
    public static let jpGothicKeys: [String] = [
        "MS Gothic", "MS PGothic", "MS UI Gothic",
        "Meiryo", "Meiryo UI", "Yu Gothic", "Yu Gothic UI",
        "\u{FF2D}\u{FF33} \u{30B4}\u{30B7}\u{30C3}\u{30AF}",
        "\u{FF2D}\u{FF33} \u{FF30}\u{30B4}\u{30B7}\u{30C3}\u{30AF}",
        "\u{30E1}\u{30A4}\u{30EA}\u{30AA}",
        "\u{6E38}\u{30B4}\u{30B7}\u{30C3}\u{30AF}",
    ]
    public static let jpProportionalGothicKeys: [String] = [
        "MS PGothic", "MS UI Gothic",
        "Meiryo", "Meiryo UI", "Yu Gothic", "Yu Gothic UI",
        "\u{FF2D}\u{FF33} \u{FF30}\u{30B4}\u{30B7}\u{30C3}\u{30AF}",
        "\u{30E1}\u{30A4}\u{30EA}\u{30AA}",
        "\u{6E38}\u{30B4}\u{30B7}\u{30C3}\u{30AF}",
    ]
    public static let monoCJKFontKeys: [String] = [
        "Consolas", "Courier New",
        "MS Gothic", "\u{FF2D}\u{FF33} \u{30B4}\u{30B7}\u{30C3}\u{30AF}",
    ]
    public static let notoCJKKeys: [String] = [
        "Noto Sans JP", "Noto Sans CJK JP",
        "Noto Sans SC", "Noto Sans CJK SC",
    ]
    public static let notoSerifCJKKeys: [String] = [
        "Noto Serif JP", "Noto Serif CJK JP",
        "Noto Serif SC", "Noto Serif CJK SC",
    ]
    public static let krFontKeys: [String] = [
        "Gulim", "GulimChe", "Dotum", "DotumChe", "Batang", "BatangChe", "Malgun Gothic",
        "\u{AD74}\u{B9BC}", "\u{B3CB}\u{C6C0}", "\u{BC14}\u{D0D5}", "\u{B9D1}\u{C740} \u{ACE0}\u{B515}",
    ]

    /// Categorized Sans / Hei family list for multi-style Standard CJK mapping.
    public static var standardSansReplacementKeys: [String] {
        deduplicatedKeys(cjkSansKeys + jpProportionalGothicKeys + notoCJKKeys)
    }

    /// Categorized Serif / Song / Mincho family list for multi-style Standard CJK mapping.
    public static var standardSerifReplacementKeys: [String] {
        deduplicatedKeys(cjkSongtiKeys + cjkFangsongKeys + cjkKaitiKeys + jpSerifKeys + notoSerifCJKKeys)
    }

    /// Categorized Mono / Fixed-Width CJK + Korean family list for multi-style Standard CJK mapping.
    public static var standardMonoAndKRReplacementKeys: [String] {
        deduplicatedKeys(monoCJKFontKeys + krFontKeys)
    }

    private static func deduplicatedKeys(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(raw.count)
        for key in raw {
            if seen.insert(key.lowercased()).inserted {
                result.append(key)
            }
        }
        return result
    }

    public static var managedFontSubstitutes: [String] {
        cjkSansKeys
            + cjkSongtiKeys
            + cjkKaitiKeys
            + cjkFangsongKeys
            + jpSerifKeys
            + jpGothicKeys
            + krFontKeys
            + ["Consolas"]
    }

    /// Installed Latin/system UI fonts that must stay out of `FontSubstitutes` so Wine's
    /// `load_system_links` / `populate_system_links` does not discard their `FontLink\SystemLink`
    /// entries ("SystemLink entry for substituted font, ignoring").
    public static var systemLinkOnlyUIFonts: [String] {
        uiFallbackFontKeys + systemUIFontKeys
    }

    public static var shiftJISToGB2312Keys: [String] {
        dialogFontKeys + cjkSansKeys + cjkSongtiKeys + cjkKaitiKeys + cjkFangsongKeys + jpSerifKeys + jpGothicKeys
    }

    public static var galgameCNReplacementKeys: [String] {
        jpGothicKeys + jpSerifKeys + cjkSongtiKeys
    }

    /// Unified `Software\Wine\Fonts\Replacements` family list applied whenever the
    /// Pan-CJK font library is active (`noto` or `galgame-cn`) so DirectWrite resolves
    /// common Chinese, Japanese, and Noto families to one consistent typeface without
    /// mixed-size glyph splitting across Wine fallback fonts.
    public static var panCJKReplacementKeys: [String] {
        deduplicatedKeys(
            cjkSansKeys
            + cjkSongtiKeys
            + cjkFangsongKeys
            + cjkKaitiKeys
            + jpGothicKeys
            + jpSerifKeys
            + notoCJKKeys
            + notoSerifCJKKeys
            + monoCJKFontKeys
            + krFontKeys
        )
    }

    public static let fontLinkTargets: [String] = [
        "Tahoma", "Segoe UI", "Microsoft Sans Serif", "Arial", "Lucida Sans Unicode",
        "MS Shell Dlg", "MS Shell Dlg 2", "System", "Fixedsys",
        "Consolas", "Courier New",
        "SimSun", "NSimSun", "Microsoft YaHei", "Microsoft YaHei UI",
        "Microsoft JhengHei", "MingLiU", "PMingLiU", "SimHei", "KaiTi", "FangSong",
        "\u{5FAE}\u{8F6F}\u{96C5}\u{9ED1}", "\u{5FAE}\u{8EDF}\u{6B63}\u{9ED1}\u{9AD4}",
        "\u{5B8B}\u{4F53}", "\u{65B0}\u{5B8B}\u{4F53}", "\u{7D30}\u{660E}\u{9AD4}", "\u{65B0}\u{7D30}\u{660E}\u{9AD4}",
        "\u{9ED1}\u{4F53}", "\u{4EFF}\u{5B8B}", "\u{6977}\u{4F53}",
        "MS Gothic", "MS PGothic", "MS UI Gothic", "MS Mincho", "MS PMincho",
        "Meiryo", "Meiryo UI", "Yu Gothic", "Yu Gothic UI", "Yu Mincho",
        "\u{FF2D}\u{FF33} \u{30B4}\u{30B7}\u{30C3}\u{30AF}",
        "\u{FF2D}\u{FF33} \u{FF30}\u{30B4}\u{30B7}\u{30C3}\u{30AF}",
        "\u{FF2D}\u{FF33} \u{660E}\u{671D}",
        "\u{FF2D}\u{FF33} \u{FF30}\u{660E}\u{671D}",
        "\u{30E1}\u{30A4}\u{30EA}\u{30AA}", "\u{6E38}\u{30B4}\u{30B7}\u{30C3}\u{30AF}", "\u{6E38}\u{660E}\u{671D}",
        "Malgun Gothic", "Gulim", "Dotum", "Batang",
        "\u{B9D1}\u{C740} \u{ACE0}\u{B515}", "\u{AD74}\u{B9BC}", "\u{B3CB}\u{C6C0}", "\u{BC14}\u{D0D5}",
    ]

    static let systemRegFontsSection = "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\Fonts]"
    static let fontSubstitutesSection = "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontSubstitutes]"
    static let systemLinkSection = "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontLink\\\\SystemLink]"
    static let wineReplacementsSection = "[Software\\\\Wine\\\\Fonts\\\\Replacements]"
    static let desktopSection = "[Control Panel\\\\Desktop]"

    // MARK: - Normalization & Path Helpers

    public static func normalizeFontMode(_ raw: String?) throws -> String {
        let clean = (raw ?? "noto").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch clean {
        case "", "noto", "standard-cjk", "clean", "sc-compat", "jp-native":
            return "noto"
        case "lxgw":
            return "lxgw"
        case "galgame-cn", "windows-native", "reset":
            return clean
        default:
            throw WineFontError.unsupportedFontMode(raw ?? "")
        }
    }

    public static func unixPathToWineNTPath(_ url: URL) -> String {
        let posix = url.standardizedFileURL.path
        return "\\??\\unix" + posix.replacingOccurrences(of: "/", with: "\\")
    }

    public static func baseSystemFontEntries(
        wineRoot: String? = nil,
        macosFontsDir: URL = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental", isDirectory: true)
    ) -> [(regName: String, ntPath: String)] {
        let fm = FileManager.default
        var entries: [(regName: String, ntPath: String)] = []
        if fm.fileExists(atPath: macosFontsDir.path) {
            for spec in baseSystemMacOSFonts {
                let fileURL = macosFontsDir.appendingPathComponent(spec.filename)
                if fm.fileExists(atPath: fileURL.path) {
                    entries.append((spec.regName, unixPathToWineNTPath(fileURL)))
                }
            }
        }
        if let wineRoot, !wineRoot.isEmpty, !wineRoot.contains("CrossOver.app") {
            let wineFontsDir = URL(fileURLWithPath: wineRoot, isDirectory: true)
                .appendingPathComponent("share/wine/fonts", isDirectory: true)
            if fm.fileExists(atPath: wineFontsDir.path) {
                for spec in baseSystemWineFonts {
                    let fileURL = wineFontsDir.appendingPathComponent(spec.filename)
                    if fm.fileExists(atPath: fileURL.path) {
                        entries.append((spec.regName, unixPathToWineNTPath(fileURL)))
                    }
                }
            }
        }
        return entries.sorted { $0.regName.lowercased() < $1.regName.lowercased() }
    }

    public static func cjkFontSubstitutes(primaryFamily: String) -> [(key: String, value: String)] {
        cjkFontSubstitutes(
            sansFamily: primaryFamily,
            serifFamily: primaryFamily,
            monoFamily: primaryFamily
        )
    }

    public static func cjkFontSubstitutes(
        sansFamily: String,
        serifFamily: String,
        monoFamily: String
    ) -> [(key: String, value: String)] {
        var pairs: [(key: String, value: String)] = []
        var seen = Set<String>()
        // Map logical dialog shells to Tahoma so they inherit Tahoma's locale-independent
        // FontLink\SystemLink to the Pan-CJK TTF without being blocked by FontSubstitutes.
        for name in dialogFontKeys {
            if seen.insert(name).inserted {
                pairs.append((name, "Tahoma"))
            }
        }
        let serifSet = Set(standardSerifReplacementKeys.map { $0.lowercased() })
        let monoSet = Set(standardMonoAndKRReplacementKeys.map { $0.lowercased() })
        for name in managedFontSubstitutes {
            if seen.insert(name).inserted {
                let low = name.lowercased()
                let target: String
                if serifSet.contains(low) {
                    target = serifFamily
                } else if monoSet.contains(low) {
                    target = monoFamily
                } else {
                    target = sansFamily
                }
                pairs.append((name, target))
            }
        }
        for name in shiftJISToGB2312Keys {
            let key = "\(name),128"
            if seen.insert(key).inserted {
                let low = name.lowercased()
                let target: String
                if serifSet.contains(low) {
                    target = serifFamily
                } else if monoSet.contains(low) {
                    target = monoFamily
                } else {
                    target = sansFamily
                }
                pairs.append((key, "\(target),134"))
            }
        }
        return pairs
    }

    public static func cachedPanCJKFontURL(supportDir: URL) -> URL {
        cachedFontURL(for: FontCatalog.lxgwSingleAsset, supportDir: supportDir)
    }

    public static func cachedFontURL(for asset: ManagedCJKFontAsset, supportDir: URL) -> URL {
        cachedFontURL(forFilename: asset.filename, supportDir: supportDir)
    }

    public static func cachedFontURL(for weight: ManagedCJKFontWeight, supportDir: URL) -> URL {
        cachedFontURL(forFilename: weight.filename, supportDir: supportDir)
    }

    public static func cachedFontURL(forFilename filename: String, supportDir: URL) -> URL {
        supportDir
            .appendingPathComponent("Cache/Fonts", isDirectory: true)
            .appendingPathComponent(filename)
    }

    public static func shouldNormalizeAvgCharWidth(forFilename filename: String) -> Bool {
        FontCatalog.shouldNormalizeAvgCharWidth(forFilename: filename)
    }

    // MARK: - SFNT / TrueType OS/2 Patching (Delegated to SFNTFontPacker)

    public static func calcSFNTChecksum(_ data: Data) -> UInt32 {
        SFNTFontPacker.calcSFNTChecksum(data)
    }

    @discardableResult
    public static func patchPanCJKTTFForWine(
        at url: URL,
        normalizeAvgCharWidth: Bool? = nil
    ) throws -> FontTTFPatchResult {
        try SFNTFontPacker.patchPanCJKTTFForWine(at: url, normalizeAvgCharWidth: normalizeAvgCharWidth)
    }

    public static func patchPanCJKTTFDataForWine(
        _ rawData: Data,
        filename: String,
        normalizeAvgCharWidth: Bool? = nil
    ) -> (data: Data, result: FontTTFPatchResult) {
        SFNTFontPacker.patchPanCJKTTFDataForWine(rawData, filename: filename, normalizeAvgCharWidth: normalizeAvgCharWidth)
    }

    public static func buildAliasNameTable(
        alias: FontFamilyAlias,
        subfamily: String
    ) -> Data {
        SFNTFontPacker.buildAliasNameTable(alias: alias, subfamily: subfamily)
    }

    public static func buildAliasedTTCData(
        fromPatchedTTF raw: Data,
        aliases: [FontFamilyAlias],
        subfamily: String
    ) -> Data? {
        SFNTFontPacker.buildAliasedTTCData(fromPatchedTTF: raw, aliases: aliases, subfamily: subfamily)
    }

    public static func verifySFNTChecksums(data: Data) -> Bool {
        SFNTFontPacker.verifySFNTChecksums(data: data)
    }

    // MARK: - Font Smoothing

    public static func applyFontSmoothing(prefixPath: String, mode: String) throws {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let clean = mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let enableVal: String
        let typeVal: UInt32
        let orientVal: UInt32
        switch clean {
        case "rgb":
            enableVal = "2"
            typeVal = 2
            orientVal = 1
        case "bgr":
            enableVal = "2"
            typeVal = 2
            orientVal = 0
        case "gray":
            enableVal = "2"
            typeVal = 1
            orientVal = 1
        case "none":
            enableVal = "0"
            typeVal = 0
            orientVal = 1
        default:
            throw WineFontError.unsupportedSmoothMode(mode)
        }

        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            let userRegURL = root.appendingPathComponent("user.reg")
            try WineRegistryEditor.updateRegistryFile(at: userRegURL, createIfMissing: true) { userText in
                WineRegistryEditor.applySectionMutations(
                    in: userText,
                    section: desktopSection,
                    updates: [
                        ("\"FontSmoothing\"", "\"\(enableVal)\""),
                        ("\"FontSmoothingType\"", String(format: "dword:%08x", typeVal)),
                        ("\"FontSmoothingOrientation\"", String(format: "dword:%08x", orientVal)),
                        ("\"FontSmoothingGamma\"", "dword:00000578"),
                    ]
                )
            }
            updatePrefixMetadata(root: root, fields: ["font_smooth": clean])
        }
    }

    public static func parseFontSmoothing(userReg: String) -> String {
        let enable = WineRegistryEditor.readRegValue(in: userReg, section: desktopSection, key: "\"FontSmoothing\"")?
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        let type = WineRegistryEditor.readRegValue(in: userReg, section: desktopSection, key: "\"FontSmoothingType\"")?
            .lowercased()
        let orient = WineRegistryEditor.readRegValue(in: userReg, section: desktopSection, key: "\"FontSmoothingOrientation\"")?
            .lowercased()

        if enable == "0" || type == "dword:00000000" {
            return "none"
        }
        if type == "dword:00000001" {
            return "gray"
        }
        if type == "dword:00000002" {
            return orient == "dword:00000000" ? "bgr" : "rgb"
        }
        return "rgb"
    }

    // MARK: - Listing, Adding, Removing & Importing Fonts

    /// Returns `true` if `drive_c/windows/Fonts/` contains `LXGWNeoXiHeiPlus.ttf`
    /// or another valid non-corefonts `.ttf`/`.otf`/`.ttc` font file (e.g. CJK system/custom fonts).
    public static func hasPanCJKFontInstalled(prefixPath: String) -> Bool {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true).standardizedFileURL
        let fontsDir = root.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(
            at: fontsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey])
            if values?.isDirectory == true { continue }
            let low = entry.lastPathComponent.lowercased()
            if corefontsBasenames.contains(low) { continue }
            if FontCatalog.managedCJKInstalledFilenames.contains(low)
                || FontCatalog.supportedExtensions.contains(entry.pathExtension.lowercased()) {
                if FontCatalog.validateFontFile(at: entry).isValid {
                    return true
                }
            }
        }
        return false
    }

    public static func listPrefixFonts(prefixPath: String) -> [ManagedPrefixFontItem] {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true).standardizedFileURL
        let fontsDir = root.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        let sysRegURL = root.appendingPathComponent("system.reg")
        let sysRegText = WineRegistryEditor.readRegistryFileIfExists(at: sysRegURL)
        let registered = WineRegistryEditor.readSectionValues(in: sysRegText, section: systemRegFontsSection)

        var fileToFamilies: [String: [String]] = [:]
        for (regName, regVal) in registered {
            let normalizedFile = regVal
                .replacingOccurrences(of: "\\", with: "/")
                .split(separator: "/")
                .last
                .map(String.init)?
                .lowercased() ?? ""
            guard !normalizedFile.isEmpty else { continue }
            let family = regName
                .replacingOccurrences(of: " (TrueType)", with: "")
                .replacingOccurrences(of: " (OpenType)", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !family.isEmpty {
                fileToFamilies[normalizedFile, default: []].append(family)
            }
        }

        guard let entries = try? fm.contentsOfDirectory(
            at: fontsDir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var items: [ManagedPrefixFontItem] = []
        for entry in entries.sorted(by: { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }) {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
            if values?.isDirectory == true { continue }
            let ext = entry.pathExtension.lowercased()
            guard FontCatalog.supportedExtensions.contains(ext) else { continue }
            let filename = entry.lastPathComponent
            let low = filename.lowercased()
            let isBuiltin = FontCatalog.managedCJKInstalledFilenames.contains(low)
                || low.contains("lxgw")
                || low.contains("notosanscjk")
                || low.contains("sourcehan")
            let isCorefont = corefontsBasenames.contains(low)
            let families = (fileToFamilies[low] ?? [entry.deletingPathExtension().lastPathComponent]).sorted()
            let isSym = values?.isSymbolicLink == true
            let size = UInt64(max(0, values?.fileSize ?? 0))
            items.append(ManagedPrefixFontItem(
                filename: filename,
                path: entry.path,
                families: families,
                sizeBytes: size,
                isSymlink: isSym,
                builtin: isBuiltin,
                custom: !isBuiltin && !isCorefont
            ))
        }
        return items
    }

    @discardableResult
    public static func addCustomFonts(prefixPath: String, urls: [URL]) throws -> [ManagedPrefixFontItem] {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let fm = FileManager.default
        let fontsDir = root.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        try fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)

        var regUpdates: [(key: String, value: String)] = []
        var importedAny = false
        for src in urls {
            guard case .valid = FontCatalog.validateFontFile(at: src) else { continue }
            let filename = src.lastPathComponent
            let dst = fontsDir.appendingPathComponent(filename)
            if fm.fileExists(atPath: dst.path) || (try? fm.destinationOfSymbolicLink(atPath: dst.path)) != nil {
                try fm.removeItem(at: dst)
            }
            try fm.copyItem(at: src, to: dst)
            if FontCatalog.managedCJKFilenames.contains(filename.lowercased()) {
                _ = try? patchPanCJKTTFForWine(at: dst)
            }
            let stem = src.deletingPathExtension().lastPathComponent
            let matchedWeight = FontCatalog.managedWeight(forFilename: filename)
            let regName = matchedWeight?.registryDisplayName ?? "\(stem) (TrueType)"
            regUpdates.append((
                key: "\"\(WineRegistryEditor.escapeRegString(regName))\"",
                value: "\"\(WineRegistryEditor.escapeRegString(filename))\""
            ))
            importedAny = true
        }
        if !importedAny {
            throw WineFontError.noValidFontsFound(urls.first?.deletingLastPathComponent().path ?? "")
        }

        let sysRegURL = root.appendingPathComponent("system.reg")
        try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            try WineRegistryEditor.updateRegistryFile(at: sysRegURL, createIfMissing: true) { sysText in
                WineRegistryEditor.applySectionMutations(
                    in: sysText,
                    section: systemRegFontsSection,
                    updates: regUpdates
                )
            }
        }
        return listPrefixFonts(prefixPath: root.path)
    }

    @discardableResult
    public static func removeCustomFont(prefixPath: String, filename: String) throws -> [ManagedPrefixFontItem] {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let clean = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              !clean.contains("/"),
              !clean.contains("\\"),
              clean != ".",
              clean != ".." else {
            throw WineFontError.invalidFontFilename(filename)
        }
        let fm = FileManager.default
        let fontsDir = root.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        let target = fontsDir.appendingPathComponent(clean)
        if fm.fileExists(atPath: target.path) || (try? fm.destinationOfSymbolicLink(atPath: target.path)) != nil {
            try fm.removeItem(at: target)
        }

        let sysRegURL = root.appendingPathComponent("system.reg")
        try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            try WineRegistryEditor.updateRegistryFile(at: sysRegURL, createIfMissing: false) { sysText in
                let existing = WineRegistryEditor.readSectionValues(in: sysText, section: systemRegFontsSection)
                var removals = Set<String>()
                for (regName, regVal) in existing {
                    let filePart = regVal.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? regVal
                    if filePart.lowercased() == clean.lowercased() {
                        removals.insert("\"\(WineRegistryEditor.escapeRegString(regName))\"")
                    }
                }
                guard !removals.isEmpty else { return sysText }
                return WineRegistryEditor.applySectionMutations(
                    in: sysText,
                    section: systemRegFontsSection,
                    updates: [],
                    removals: removals
                )
            }
        }
        return listPrefixFonts(prefixPath: root.path)
    }

    public static func importWindowsFontsDirectory(
        prefixPath: String,
        directoryURL: URL,
        smooth: String? = nil
    ) throws -> (importedCount: Int, fonts: [ManagedPrefixFontItem]) {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directoryURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw WineFontError.directoryNotFound(directoryURL.path)
        }

        let entries = try fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        let validFiles = entries
            .filter { FontCatalog.validateFontFile(at: $0).isValid }
            .sorted { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
        guard !validFiles.isEmpty else {
            throw WineFontError.noValidFontsFound(directoryURL.path)
        }

        let fontsDir = root.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        _ = cleanupLegacyMacOSSymlinks(in: fontsDir)
        let updatedFonts = try addCustomFonts(prefixPath: root.path, urls: validFiles)
        _ = try applyCJKFontConfiguration(
            prefixPath: root.path,
            mode: "windows-native",
            panCJKFontSource: nil,
            wineRoot: nil,
            smooth: smooth,
            dpi: nil
        )
        return (validFiles.count, updatedFonts)
    }

}
