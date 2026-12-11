import Foundation
import VulmetKit

// MARK: - CrossOver Bottle & Wine Engine Models

/// Per-bottle graphics, sync, and diagnostic toggles persisted in `cxbottle.conf`.
struct BottleOptions: Codable, Equatable {
    var hud: Bool = false
    var extendedHud: Bool = LibraryItemDefaultOptions.standard.extendedHUD
    var metalfx: Bool = false
    var metalfxSpatial: Bool = false
    var metalfxSpatialFactor: Double = 2.0
    var syncMode: WineSyncMode = .auto
    var msync: Bool = false
    var esync: Bool = false
    var dxrEnabled: Bool = LibraryItemDefaultOptions.standard.dxrRaytracing
    var gpuErrors: Bool = false
    var debugMetal: Bool = false
    var nativeVcruntime: Bool = false
    var cacheDir: String = ""
    var logDir: String = ""

    init() {
        extendedHud = LibraryItemDefaultOptions.standard.extendedHUD
        dxrEnabled = LibraryItemDefaultOptions.standard.dxrRaytracing
        debugMetal = LibraryItemDefaultOptions.standard.mtlDebugLayer
        gpuErrors = LibraryItemDefaultOptions.standard.amdGPUErrors
    }

    enum CodingKeys: String, CodingKey {
        case hud
        case extendedHud = "extended_hud"
        case metalfx
        case metalfxSpatial = "metalfx_spatial"
        case metalfxSpatialFactor = "metalfx_spatial_factor"
        case syncMode = "sync_mode"
        case msync
        case esync
        case dxrEnabled = "dxr_enabled"
        case gpuErrors = "gpu_errors"
        case debugMetal = "debug_metal"
        case nativeVcruntime = "native_vcruntime"
        case cacheDir = "cache_dir"
        case logDir = "log_dir"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hud = try c.decodeIfPresent(Bool.self, forKey: .hud) ?? false
        extendedHud = try c.decodeIfPresent(Bool.self, forKey: .extendedHud)
            ?? LibraryItemDefaultOptions.standard.extendedHUD
        metalfx = try c.decodeIfPresent(Bool.self, forKey: .metalfx) ?? false
        metalfxSpatial = try c.decodeIfPresent(Bool.self, forKey: .metalfxSpatial) ?? false
        metalfxSpatialFactor = try c.decodeIfPresent(Double.self, forKey: .metalfxSpatialFactor) ?? 2.0
        syncMode = try c.decodeIfPresent(WineSyncMode.self, forKey: .syncMode) ?? .auto
        msync = try c.decodeIfPresent(Bool.self, forKey: .msync) ?? false
        esync = try c.decodeIfPresent(Bool.self, forKey: .esync) ?? false
        dxrEnabled = try c.decodeIfPresent(Bool.self, forKey: .dxrEnabled)
            ?? LibraryItemDefaultOptions.standard.dxrRaytracing
        gpuErrors = try c.decodeIfPresent(Bool.self, forKey: .gpuErrors)
            ?? LibraryItemDefaultOptions.standard.amdGPUErrors
        debugMetal = try c.decodeIfPresent(Bool.self, forKey: .debugMetal)
            ?? LibraryItemDefaultOptions.standard.mtlDebugLayer
        nativeVcruntime = try c.decodeIfPresent(Bool.self, forKey: .nativeVcruntime) ?? false
        cacheDir = try c.decodeIfPresent(String.self, forKey: .cacheDir) ?? ""
        logDir = try c.decodeIfPresent(String.self, forKey: .logDir) ?? ""
    }
}

struct BottleInfo: Codable, Identifiable, Equatable {
    let bottle: String
    let bottlePath: String
    let installed: Bool
    let cxRoot: String?
    let cxGraphicsBackend: String?
    let backupPresent: Bool
    let checksumOk: Bool?
    let mismatches: [String]
    let nativeVcruntimeDllsPresent: Bool?
    let options: BottleOptions
    let env: [String: String]

    var id: String { bottlePath }

    enum CodingKeys: String, CodingKey {
        case bottle
        case bottlePath = "bottle_path"
        case installed
        case cxRoot = "cx_root"
        case cxGraphicsBackend = "cx_graphics_backend"
        case backupPresent = "backup_present"
        case checksumOk = "checksum_ok"
        case mismatches
        case nativeVcruntimeDllsPresent = "native_vcruntime_dlls_present"
        case options
        case env
    }
}

struct CrossOverInfo: Codable, Equatable {
    let installed: Bool
    let path: String?
    let version: String?
}

struct RuntimeSummary: Codable, Equatable {
    let ok: Bool
    let runtimeDir: String?
    let error: String?
    let missing: [String]?
    let badArch: [String]?

    enum CodingKeys: String, CodingKey {
        case ok
        case runtimeDir = "runtime_dir"
        case error
        case missing
        case badArch = "bad_arch"
    }
}

/// Discovered or managed Wine engine installation paired with resolved capability flags.
struct WineEngineInfo: Codable, Identifiable, Equatable {
    let name: String
    let appPath: String?
    let wineRoot: String
    let runner: String
    let version: String
    let hasWineserver: Bool
    let hasUnixLibs: Bool
    let source: String
    let flavor: String
    let recommended: Bool
    let isDefault: Bool
    let frameworksDir: String?
    let license: String?
    let sha256: String?
    let engineId: String?
    let isReadOnly: Bool
    let capabilities: WineEngineCapabilities?

    var id: String { wineRoot }

    var resolvedCapabilities: WineEngineCapabilities {
        capabilities ?? WineEngineCapabilities.detect(
            name: name,
            version: version,
            wineRoot: wineRoot,
            frameworksDir: frameworksDir,
            appPath: appPath,
            explicitFlavor: flavor
        )
    }

    var engineFlavor: WineEngineFlavor {
        WineEngineCatalog.classifyFlavor(
            explicit: flavor,
            name: name,
            wineRoot: wineRoot,
            appPath: appPath
        )
    }

    var isReadOnlyCrossOver: Bool {
        engineFlavor == .crossoverReadOnly
            || source == WineEngineCatalog.crossOverReadOnlySource
            || WineEngineCatalog.isCrossOverBundlePath(wineRoot)
    }

    var canDelete: Bool {
        WineEngineCatalog.canDeleteEngine(source: source, wineRoot: wineRoot, isReadOnly: isReadOnly)
    }

    var requiresIsolatedAccelVKRuntime: Bool {
        WineEngineCatalog.requiresIsolatedAccelVKRuntime(wineRoot: wineRoot, isReadOnly: isReadOnly)
    }

    @MainActor
    func flavorBadge(_ l10n: L10n) -> String {
        switch engineFlavor {
        case .winecx:
            return "WineCX"
        case .gcenx:
            return "Gcenx"
        case .crossoverReadOnly:
            return l10n.t("CrossOver · 只读复用", "CrossOver · Read-Only")
        case .custom:
            return l10n.t("导入", "Imported")
        }
    }

    @MainActor
    func pickerLabel(_ l10n: L10n) -> String {
        let tag: String
        switch engineFlavor {
        case .winecx:
            if resolvedCapabilities.channel == .winecxPatched {
                tag = "WineCX Rebased"
            } else {
                tag = l10n.t("WineCX 推荐", "WineCX Recommended")
            }
        case .gcenx: tag = "Gcenx"
        case .crossoverReadOnly: tag = l10n.t("CrossOver 只读复用", "CrossOver Read-Only")
        case .custom: tag = l10n.t("自定义", "Custom")
        }
        let defaultMark = isDefault ? l10n.t(" · 默认", " · Default") : ""
        let trimmedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let verLabel = trimmedVersion.lowercased().hasPrefix("wine-") || trimmedVersion.lowercased().hasPrefix("v")
            ? trimmedVersion
            : "v\(trimmedVersion)"
        return "\(name) (\(verLabel) · \(tag)\(defaultMark))"
    }

    enum CodingKeys: String, CodingKey {
        case name
        case appPath = "app_path"
        case wineRoot = "wine_root"
        case runner
        case version
        case hasWineserver = "has_wineserver"
        case hasUnixLibs = "has_unix_libs"
        case source
        case flavor
        case recommended
        case isDefault = "is_default"
        case frameworksDir = "frameworks_dir"
        case license
        case sha256
        case engineId = "engine_id"
        case isReadOnly = "is_read_only"
        case capabilities
    }

    init(
        name: String,
        appPath: String?,
        wineRoot: String,
        runner: String,
        version: String,
        hasWineserver: Bool,
        hasUnixLibs: Bool,
        source: String,
        flavor: String,
        recommended: Bool,
        isDefault: Bool,
        frameworksDir: String?,
        license: String? = nil,
        sha256: String? = nil,
        engineId: String? = nil,
        isReadOnly: Bool = false,
        capabilities: WineEngineCapabilities? = nil
    ) {
        self.name = name
        self.appPath = appPath
        self.wineRoot = wineRoot
        self.runner = runner
        self.version = version
        self.hasWineserver = hasWineserver
        self.hasUnixLibs = hasUnixLibs
        self.source = source
        self.flavor = flavor
        self.recommended = recommended
        self.isDefault = isDefault
        self.frameworksDir = frameworksDir
        self.license = license
        self.sha256 = sha256
        self.engineId = engineId
        self.isReadOnly = isReadOnly
        self.capabilities = capabilities
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        appPath = try c.decodeIfPresent(String.self, forKey: .appPath)
        wineRoot = try c.decode(String.self, forKey: .wineRoot)
        runner = try c.decode(String.self, forKey: .runner)
        version = try c.decode(String.self, forKey: .version)
        hasWineserver = try c.decodeIfPresent(Bool.self, forKey: .hasWineserver) ?? false
        hasUnixLibs = try c.decodeIfPresent(Bool.self, forKey: .hasUnixLibs) ?? false
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "unknown"
        let rawFlavor = try c.decodeIfPresent(String.self, forKey: .flavor)
        let inferred = WineEngineCatalog.classifyFlavor(
            explicit: rawFlavor,
            name: name,
            wineRoot: wineRoot,
            appPath: appPath
        )
        flavor = inferred.rawValue
        recommended = try c.decodeIfPresent(Bool.self, forKey: .recommended) ?? (inferred == .winecx)
        isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        frameworksDir = try c.decodeIfPresent(String.self, forKey: .frameworksDir)
        license = try c.decodeIfPresent(String.self, forKey: .license)
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        engineId = try c.decodeIfPresent(String.self, forKey: .engineId)
        isReadOnly = try c.decodeIfPresent(Bool.self, forKey: .isReadOnly)
            ?? (inferred == .crossoverReadOnly
                || source == WineEngineCatalog.crossOverReadOnlySource
                || WineEngineCatalog.isCrossOverBundlePath(wineRoot))
        capabilities = try c.decodeIfPresent(WineEngineCapabilities.self, forKey: .capabilities)
    }
}

struct BottlesResponse: Codable {
    let toolVersion: String
    let airconvVersion: Int
    let bottlesDir: String
    let crossover: CrossOverInfo
    let wineEngines: [WineEngineInfo]
    let runtime: RuntimeSummary
    let bottles: [BottleInfo]

    init(
        toolVersion: String,
        airconvVersion: Int,
        bottlesDir: String,
        crossover: CrossOverInfo,
        wineEngines: [WineEngineInfo],
        runtime: RuntimeSummary,
        bottles: [BottleInfo]
    ) {
        self.toolVersion = toolVersion
        self.airconvVersion = airconvVersion
        self.bottlesDir = bottlesDir
        self.crossover = crossover
        self.wineEngines = wineEngines
        self.runtime = runtime
        self.bottles = bottles
    }

    enum CodingKeys: String, CodingKey {
        case toolVersion = "tool_version"
        case airconvVersion = "airconv_version"
        case bottlesDir = "bottles_dir"
        case crossover
        case wineEngines = "wine_engines"
        case runtime
        case bottles
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        toolVersion = try c.decode(String.self, forKey: .toolVersion)
        airconvVersion = try c.decode(Int.self, forKey: .airconvVersion)
        bottlesDir = try c.decode(String.self, forKey: .bottlesDir)
        crossover = try c.decode(CrossOverInfo.self, forKey: .crossover)
        wineEngines = try c.decodeIfPresent([WineEngineInfo].self, forKey: .wineEngines) ?? []
        runtime = try c.decode(RuntimeSummary.self, forKey: .runtime)
        bottles = try c.decode([BottleInfo].self, forKey: .bottles)
    }
}


// MARK: - Font Policy & Windows Version Options

enum FontSmoothMode: String, Codable, CaseIterable, Identifiable {
    case rgb = "rgb"
    case gray = "gray"
    case none = "none"

    var id: String { rawValue }

    var labelZh: String {
        switch self {
        case .rgb: return "RGB 次像素（推荐）"
        case .gray: return "灰度平滑"
        case .none: return "关闭"
        }
    }

    var labelEn: String {
        switch self {
        case .rgb: return "RGB (Recommended)"
        case .gray: return "Grayscale"
        case .none: return "Off"
        }
    }
}

enum FontPolicyMode: String, Codable, CaseIterable, Identifiable {
    case noto = "noto"
    case lxgw = "lxgw"
    case galgameCN = "galgame-cn"
    case windowsNative = "windows-native"
    case reset = "reset"

    var id: String { rawValue }

    static func fromCLI(_ raw: String) -> FontPolicyMode {
        switch raw.lowercased() {
        case "lxgw": return .lxgw
        case "galgame-cn": return .galgameCN
        case "windows-native": return .windowsNative
        case "reset": return .reset
        case "noto", "standard-cjk", "clean", "sc-compat", "jp-native": return .noto
        default: return .noto
        }
    }

    var labelZh: String {
        switch self {
        case .noto: return "全能标准 CJK（推荐）· 思源黑体 / 思源宋体 / 等宽 CJK"
        case .lxgw: return "霞鹜新晰黑（轻量单字库）· LXGWNeoXiHeiPlus.ttf"
        case .galgameCN: return "Galgame-CN 统一黑体 · 日/中全家族统一思源黑体"
        case .windowsNative: return "Windows 原生字体（零覆写）"
        case .reset: return "Windows 原生字体（完整清除覆写）"
        }
    }

    var labelEn: String {
        switch self {
        case .noto: return "All-Round Standard CJK (Recommended) · Sans / Serif / Mono"
        case .lxgw: return "LXGW Neo XiHei (Lightweight Single Font)"
        case .galgameCN: return "Galgame-CN Unified Sans (All CJK -> Source Han Sans)"
        case .windowsNative: return "Windows Native Fonts (No Overrides)"
        case .reset: return "Windows Native Fonts (Clear All Overrides)"
        }
    }

    var shortZh: String {
        switch self {
        case .noto: return "全能标准 CJK"
        case .lxgw: return "霞鹜新晰黑"
        case .galgameCN: return "Galgame-CN 统一黑体"
        case .windowsNative: return "Windows 原生"
        case .reset: return "Windows 原生"
        }
    }

    var shortEn: String {
        switch self {
        case .noto: return "Standard CJK"
        case .lxgw: return "LXGW Single"
        case .galgameCN: return "Galgame-CN Sans"
        case .windowsNative: return "Win Native"
        case .reset: return "Win Native"
        }
    }

    var presetTitleZh: String {
        switch self {
        case .noto: return "全能标准 CJK（推荐）"
        case .lxgw: return "霞鹜新晰黑（轻量）"
        case .galgameCN: return "Galgame-CN 统一黑体"
        case .windowsNative, .reset: return "Windows 原生字体"
        }
    }

    var presetTitleEn: String {
        switch self {
        case .noto: return "Standard CJK (Recommended)"
        case .lxgw: return "LXGW Neo XiHei (Light)"
        case .galgameCN: return "Galgame-CN Unified Sans"
        case .windowsNative, .reset: return "Windows Native Fonts"
        }
    }

    var presetBadgeZh: String {
        switch self {
        case .noto: return "黑体 / 宋体 / 等宽"
        case .lxgw: return "单文件 9 MB"
        case .galgameCN: return "日/中全黑体"
        case .windowsNative, .reset: return "清除全部覆写"
        }
    }

    var presetBadgeEn: String {
        switch self {
        case .noto: return "Sans / Serif / Mono"
        case .lxgw: return "Single 9 MB"
        case .galgameCN: return "All CJK -> Sans"
        case .windowsNative, .reset: return "No Overrides"
        }
    }

    var presetSubtitleZh: String {
        switch self {
        case .noto:
            return "思源黑/宋体 + 霞鹜等宽，内置原生别名与比例修正，适配游戏与 Electron。"
        case .lxgw:
            return "单个 9 MB 字库承载全部 CJK 别名与比例修正，体积最小。"
        case .galgameCN:
            return "将日文与宋体/黑体统一为多字重思源黑体，消除视觉小说混杂与压扁。"
        case .windowsNative, .reset:
            return "清除全部别名集合、替换表与回退链，仅用容器原生或手动导入字体。"
        }
    }

    var presetSubtitleEn: String {
        switch self {
        case .noto:
            return "Source Han Sans/Serif + LXGW Mono with native CJK aliases and Windows-matched metrics."
        case .lxgw:
            return "Single 9 MB font with full CJK aliases and corrected aspect-ratio metrics."
        case .galgameCN:
            return "Unifies Japanese, Serif, and Sans families onto multi-weight Source Han Sans CN."
        case .windowsNative, .reset:
            return "Removes all managed alias collections, replacements, and fallback links."
        }
    }

    var applyButtonTitleZh: String {
        switch self {
        case .noto: return "应用全能标准 CJK"
        case .lxgw: return "应用霞鹜新晰黑"
        case .galgameCN: return "应用 Galgame-CN 统一黑体"
        case .windowsNative, .reset: return "恢复 Windows 原生字体"
        }
    }

    var applyButtonTitleEn: String {
        switch self {
        case .noto: return "Apply Standard CJK"
        case .lxgw: return "Apply LXGW Single Font"
        case .galgameCN: return "Apply Galgame-CN Sans"
        case .windowsNative, .reset: return "Reset to Windows Native"
        }
    }
}


enum PrefixWinverOption: String, CaseIterable, Identifiable {
    case win11
    case win10
    case win81
    case win7
    case winxp

    var id: String { rawValue }

    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .win11: return "Windows 11"
        case .win10: return l10n.t("Windows 10（推荐）", "Windows 10 (Recommended)")
        case .win81: return "Windows 8.1"
        case .win7: return "Windows 7"
        case .winxp: return "Windows XP"
        }
    }
}

// MARK: - Wine Prefix Inventory & Drive Models

struct PrefixDriveItem: Codable, Identifiable, Equatable {
    let letter: String
    let linkName: String
    let target: String
    let resolved: String
    let isSymlink: Bool
    let exists: Bool
    let protected: Bool

    var id: String { letter }

    enum CodingKeys: String, CodingKey {
        case letter, target, resolved, exists, protected
        case linkName = "link_name"
        case isSymlink = "is_symlink"
    }
}

struct PrefixDrivesResponse: Codable {
    let ok: Bool
    let root: String
    let zDriveEnabled: Bool
    let drives: [PrefixDriveItem]

    enum CodingKeys: String, CodingKey {
        case ok, root, drives
        case zDriveEnabled = "z_drive_enabled"
    }
}

struct PrefixCloneResponse: Codable {
    let ok: Bool
    let cowUsed: Bool
    let elapsedMs: Int?
    let source: String
    let dest: String
    let prefix: PrefixSummary?

    enum CodingKeys: String, CodingKey {
        case ok, source, dest, prefix
        case cowUsed = "cow_used"
        case elapsedMs = "elapsed_ms"
    }
}

struct ClonePerformance: Equatable {
    let dest: String
    let cowUsed: Bool
    let elapsedMs: Int?
}

/// Snapshot of a managed or externally mounted Wine prefix displayed in Containers and pickers.
struct PrefixSummary: Codable, Identifiable, Equatable {
    let name: String
    let path: String
    let exists: Bool
    let initialized: Bool
    let cjkFontsPresent: Bool
    let cjkFontsFiles: [String]
    let fontMode: String
    let fontSmooth: String
    let retinaMode: Bool
    let winver: String
    let zDriveEnabled: Bool
    let drives: [PrefixDriveItem]
    let customFonts: [String]
    let dpi: Int
    let wineRoot: String?
    let followGlobalEngine: Bool
    let lastBootedWineRoot: String?
    let winetricksApplied: [String]
    let presetsApplied: [String]
    let accelvkDeployed: Bool
    let accelvkVersion: String?

    var id: String { path }
    var resolvedFontMode: FontPolicyMode { FontPolicyMode.fromCLI(fontMode) }
    var resolvedFontSmooth: FontSmoothMode { FontSmoothMode(rawValue: fontSmooth) ?? .rgb }
    var resolvedWinver: PrefixWinverOption { PrefixWinverOption(rawValue: winver) ?? .win10 }

    enum CodingKeys: String, CodingKey {
        case name
        case path
        case exists
        case initialized
        case cjkFontsPresent = "cjk_fonts_present"
        case cjkFontsFiles = "cjk_fonts_files"
        case fontMode = "font_mode"
        case fontSmooth = "font_smooth"
        case retinaMode = "retina_mode"
        case winver
        case zDriveEnabled = "z_drive_enabled"
        case drives
        case customFonts = "custom_fonts"
        case dpi
        case wineRoot = "wine_root"
        case followGlobalEngine = "follow_global_engine"
        case lastBootedWineRoot = "last_booted_wine_root"
        case winetricksApplied = "winetricks_applied"
        case presetsApplied = "presets_applied"
        case accelvkDeployed = "accelvk_deployed"
        case accelvkVersion = "accelvk_version"
    }

    init(
        name: String,
        path: String,
        exists: Bool,
        initialized: Bool,
        cjkFontsPresent: Bool,
        cjkFontsFiles: [String],
        fontMode: String,
        fontSmooth: String,
        retinaMode: Bool,
        winver: String,
        zDriveEnabled: Bool,
        drives: [PrefixDriveItem],
        customFonts: [String],
        dpi: Int,
        wineRoot: String?,
        followGlobalEngine: Bool? = nil,
        lastBootedWineRoot: String? = nil,
        winetricksApplied: [String],
        presetsApplied: [String],
        accelvkDeployed: Bool = false,
        accelvkVersion: String? = nil
    ) {
        self.name = name
        self.path = path
        self.exists = exists
        self.initialized = initialized
        self.cjkFontsPresent = cjkFontsPresent
        self.cjkFontsFiles = cjkFontsFiles
        self.fontMode = fontMode
        self.fontSmooth = fontSmooth
        self.retinaMode = retinaMode
        self.winver = winver
        self.zDriveEnabled = zDriveEnabled
        self.drives = drives
        self.customFonts = customFonts
        self.dpi = dpi
        self.wineRoot = wineRoot
        let normRoot = ContainerEnginePolicy.normalizeWineRoot(wineRoot)
        self.followGlobalEngine = followGlobalEngine ?? normRoot.isEmpty
        self.lastBootedWineRoot = lastBootedWineRoot ?? (normRoot.isEmpty ? nil : normRoot)
        self.winetricksApplied = winetricksApplied
        self.presetsApplied = presetsApplied
        self.accelvkDeployed = accelvkDeployed
        self.accelvkVersion = accelvkVersion
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        path = try c.decode(String.self, forKey: .path)
        exists = try c.decodeIfPresent(Bool.self, forKey: .exists) ?? false
        initialized = try c.decodeIfPresent(Bool.self, forKey: .initialized) ?? false
        cjkFontsPresent = try c.decodeIfPresent(Bool.self, forKey: .cjkFontsPresent) ?? false
        cjkFontsFiles = try c.decodeIfPresent([String].self, forKey: .cjkFontsFiles) ?? []
        fontMode = try c.decodeIfPresent(String.self, forKey: .fontMode) ?? "noto"
        fontSmooth = try c.decodeIfPresent(String.self, forKey: .fontSmooth) ?? "rgb"
        retinaMode = try c.decodeIfPresent(Bool.self, forKey: .retinaMode) ?? false
        winver = try c.decodeIfPresent(String.self, forKey: .winver) ?? "win10"
        zDriveEnabled = try c.decodeIfPresent(Bool.self, forKey: .zDriveEnabled) ?? true
        drives = try c.decodeIfPresent([PrefixDriveItem].self, forKey: .drives) ?? []
        customFonts = try c.decodeIfPresent([String].self, forKey: .customFonts) ?? []
        dpi = try c.decodeIfPresent(Int.self, forKey: .dpi) ?? 96
        wineRoot = try c.decodeIfPresent(String.self, forKey: .wineRoot)
        let normRoot = ContainerEnginePolicy.normalizeWineRoot(wineRoot)
        followGlobalEngine = try c.decodeIfPresent(Bool.self, forKey: .followGlobalEngine) ?? normRoot.isEmpty
        let decodedLastBooted = ContainerEnginePolicy.normalizeWineRoot(
            try c.decodeIfPresent(String.self, forKey: .lastBootedWineRoot)
        )
        lastBootedWineRoot = !decodedLastBooted.isEmpty
            ? decodedLastBooted
            : (normRoot.isEmpty ? nil : normRoot)
        winetricksApplied = try c.decodeIfPresent([String].self, forKey: .winetricksApplied) ?? []
        presetsApplied = try c.decodeIfPresent([String].self, forKey: .presetsApplied) ?? []
        accelvkDeployed = try c.decodeIfPresent(Bool.self, forKey: .accelvkDeployed) ?? false
        accelvkVersion = try c.decodeIfPresent(String.self, forKey: .accelvkVersion)
    }
}

struct PrefixFontItem: Codable, Identifiable, Equatable {
    let filename: String
    let path: String
    let families: [String]
    let sizeBytes: UInt64
    let isSymlink: Bool
    let builtin: Bool
    let custom: Bool

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case filename
        case path
        case families
        case sizeBytes = "size_bytes"
        case isSymlink = "is_symlink"
        case builtin
        case custom
    }
}

struct PrefixFontsResponse: Codable {
    let ok: Bool
    let root: String
    let fontsDir: String
    let fontMode: String
    let fontSmooth: String?
    let importedCount: Int?
    let removedLegacySymlinks: [String]?
    let fonts: [PrefixFontItem]

    enum CodingKeys: String, CodingKey {
        case ok
        case root
        case fontsDir = "fonts_dir"
        case fontMode = "font_mode"
        case fontSmooth = "font_smooth"
        case importedCount = "imported_count"
        case removedLegacySymlinks = "removed_legacy_symlinks"
        case fonts
    }
}

struct PrefixListResponse: Codable {
    let prefixesDir: String
    let prefixes: [PrefixSummary]

    enum CodingKeys: String, CodingKey {
        case prefixesDir = "prefixes_dir"
        case prefixes
    }
}

