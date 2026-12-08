import Foundation
import Port86Kit

enum PatcherTab: String, CaseIterable, Identifiable {
    case library = "Library"
    case containers = "Containers"
    case settings = "Settings"
    case cache = "Shader Cache"
    case doctor = "Hardware Doctor"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .library: return "square.grid.2x2.fill"
        case .containers: return "shippingbox.fill"
        case .settings: return "gearshape.fill"
        case .cache: return "internaldrive.fill"
        case .doctor: return "stethoscope"
        }
    }

    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .library: return l10n.t("应用与游戏库", "Library")
        case .containers: return l10n.t("容器", "Containers")
        case .settings: return l10n.t("设置", "Settings")
        case .cache: return l10n.t("着色器缓存", "Shader Cache")
        case .doctor: return l10n.t("硬件诊断", "Hardware Doctor")
        }
    }
}

struct AppLocaleOption: Identifiable, Hashable {
    let code: String
    let labelZh: String
    let labelEn: String
    var id: String { code }

    static let all: [AppLocaleOption] = [
        AppLocaleOption(code: "zh_CN.UTF-8", labelZh: "简体中文 (zh_CN.UTF-8)", labelEn: "Chinese Simplified (zh_CN.UTF-8)"),
        AppLocaleOption(code: "ja_JP.UTF-8", labelZh: "日语 (ja_JP.UTF-8)", labelEn: "Japanese (ja_JP.UTF-8)"),
        AppLocaleOption(code: "zh_TW.UTF-8", labelZh: "繁体中文 (zh_TW.UTF-8)", labelEn: "Chinese Traditional (zh_TW.UTF-8)"),
        AppLocaleOption(code: "en_US.UTF-8", labelZh: "英语 (en_US.UTF-8)", labelEn: "English (en_US.UTF-8)"),
    ]
}

struct MissingDllSuggestion: Identifiable, Equatable {
    let dllName: String
    let verb: String
    let reason: String
    var id: String { "\(dllName)->\(verb)" }
}

enum AppCategory: String, Codable, CaseIterable, Identifiable {
    case app
    case game

    var id: String { rawValue }

    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .app: return l10n.t("日常软件", "App")
        case .game: return l10n.t("游戏", "Game")
        }
    }
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all
    case app
    case game

    var id: String { rawValue }

    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .all: return l10n.t("全部", "All")
        case .app: return l10n.t("日常软件", "Apps")
        case .game: return l10n.t("游戏", "Games")
        }
    }
}

enum GraphicsBackend: String, Codable, CaseIterable, Identifiable {
    case accelvk
    case d3dmetal
    case dxvk
    case dxmt
    case wineNative = "wine"

    var id: String { rawValue }

    var requiresExternalLayer: Bool {
        self == .accelvk || self == .dxvk || self == .dxmt
    }

    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .accelvk: return "AccelVK (RADV)"
        case .d3dmetal: return "D3DMetal-x86"
        case .dxvk: return "DXVK-macOS"
        case .dxmt: return "DXMT"
        case .wineNative: return l10n.t("Wine 原生渲染", "WineD3D")
        }
    }

    @MainActor
    func shortDescription(_ l10n: L10n) -> String {
        switch self {
        case .accelvk:
            return l10n.t("AMD RDNA 推荐 · DX10/11/12 → Vulkan 1.4 (RADV + vkd3d-proton / DXVK)", "AMD RDNA Recommended · DX10/11/12 → Vulkan 1.4 (RADV + vkd3d-proton / DXVK)")
        case .d3dmetal:
            return l10n.t("主力 · DX10/11/12 → Metal 3", "Primary · DX10/11/12 → Metal 3")
        case .dxvk:
            return l10n.t("DX10/11 → Vulkan → MoltenVK（自动关闭 Argument Buffers）", "DX10/11 → Vulkan → MoltenVK (Argument Buffers off)")
        case .dxmt:
            return l10n.t("实验性 Intel Mac · DX10/11 → 原生 Metal", "Experimental Intel · DX10/11 → Native Metal")
        case .wineNative:
            return l10n.t("WineD3D · 2D 软件 / 视觉小说 / Electron 兜底", "WineD3D · 2D Apps / Visual Novel / Electron Fallback")
        }
    }
}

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

    var id: String { wineRoot }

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
        case .winecx: tag = l10n.t("WineCX 推荐", "WineCX Recommended")
        case .gcenx: tag = "Gcenx"
        case .crossoverReadOnly: tag = l10n.t("CrossOver 只读复用", "CrossOver Read-Only")
        case .custom: tag = l10n.t("自定义", "Custom")
        }
        let defaultMark = isDefault ? l10n.t(" · 默认", " · Default") : ""
        return "\(name) (v\(version) · \(tag)\(defaultMark))"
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
        isReadOnly: Bool = false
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

struct HostInfo: Codable {
    let arch: String
    let cpuBrand: String
    let osVersion: String
    let osVersionString: String
    let procTranslated: Int

    enum CodingKeys: String, CodingKey {
        case arch
        case cpuBrand = "cpu_brand"
        case osVersion = "os_version"
        case osVersionString = "os_version_string"
        case procTranslated = "proc_translated"
    }
}

struct GPUFamilies: Codable {
    let apple7: Bool
    let apple8: Bool
    let apple9: Bool
    let common3: Bool
    let mac2: Bool
    let metal3: Bool
    let metal4: Bool
}

struct CounterSamplingInfo: Codable {
    let atBlitBoundary: Bool
    let atDispatchBoundary: Bool
    let atDrawBoundary: Bool
    let atStageBoundary: Bool

    enum CodingKeys: String, CodingKey {
        case atBlitBoundary = "at_blit_boundary"
        case atDispatchBoundary = "at_dispatch_boundary"
        case atDrawBoundary = "at_draw_boundary"
        case atStageBoundary = "at_stage_boundary"
    }
}

struct GPUFeatures: Codable {
    let argumentBuffersTier: Int
    let readWriteTextureTier: Int
    let supportsResidencySet: Bool
    let supportsPlacementSparse: Bool
    let supportsRaytracing: Bool
    let supportsRaytracingFromRender: Bool
    let supportsDynamicLibraries: Bool
    let supportsFunctionPointers: Bool
    let supportsBarycentricCoordinates: Bool
    let supportsVrs1x: Bool?
    let residencyNote: String?
    let placementSparseNote: String?
    let counterSampling: CounterSamplingInfo?

    enum CodingKeys: String, CodingKey {
        case argumentBuffersTier = "argument_buffers_tier"
        case readWriteTextureTier = "read_write_texture_tier"
        case supportsResidencySet = "supports_residency_set"
        case supportsPlacementSparse = "supports_placement_sparse"
        case supportsRaytracing = "supports_raytracing"
        case supportsRaytracingFromRender = "supports_raytracing_from_render"
        case supportsDynamicLibraries = "supports_dynamic_libraries"
        case supportsFunctionPointers = "supports_function_pointers"
        case supportsBarycentricCoordinates = "supports_barycentric_coordinates"
        case supportsVrs1x = "supports_vrs_1x"
        case residencyNote = "residency_note"
        case placementSparseNote = "placement_sparse_note"
        case counterSampling = "counter_sampling"
    }
}

struct D3D12Summary: Codable {
    let ready: Bool
    let metalPath: String
    let memoryModel: String
    let residencyStrategy: String
    let dxrTier: String
    let advisories: [String]

    enum CodingKeys: String, CodingKey {
        case ready
        case metalPath = "metal_path"
        case memoryModel = "memory_model"
        case residencyStrategy = "residency_strategy"
        case dxrTier = "dxr_tier"
        case advisories
    }
}

struct MetalFXSupport: Codable {
    let spatialScaler: Bool
    let temporalScaler: Bool

    enum CodingKeys: String, CodingKey {
        case spatialScaler = "spatial_scaler"
        case temporalScaler = "temporal_scaler"
    }
}

struct BinaryArchiveInfo: Codable {
    let supported: Bool
    let error: String
}

struct GPUInfo: Codable, Identifiable {
    let name: String
    let vendorIdHex: String
    let deviceIdHex: String
    let registryId: UInt64
    let isDefault: Int
    let hasUnifiedMemory: Bool
    let recommendedMaxWorkingSetSize: UInt64
    let currentAllocatedSize: UInt64
    let maxBufferLength: UInt64
    let families: GPUFamilies
    let features: GPUFeatures
    let metalfx: MetalFXSupport
    let binaryArchive: BinaryArchiveInfo
    let d3d12Summary: D3D12Summary

    var id: UInt64 { registryId }

    enum CodingKeys: String, CodingKey {
        case name
        case vendorIdHex = "vendor_id_hex"
        case deviceIdHex = "device_id_hex"
        case registryId = "registry_id"
        case isDefault = "is_default"
        case hasUnifiedMemory = "has_unified_memory"
        case recommendedMaxWorkingSetSize = "recommended_max_working_set_size"
        case currentAllocatedSize = "current_allocated_size"
        case maxBufferLength = "max_buffer_length"
        case families
        case features
        case metalfx
        case binaryArchive = "binary_archive"
        case d3d12Summary = "d3d12_summary"
    }
}

struct HardwareInfo: Codable {
    let d3d12Ready: Bool
    let host: HostInfo
    let gpus: [GPUInfo]

    enum CodingKeys: String, CodingKey {
        case d3d12Ready = "d3d12_ready"
        case host
        case gpus
    }
}

struct DoctorShaderCacheSummary: Codable {
    let root: String
    let exeCount: Int
    let totalBytes: UInt64

    enum CodingKeys: String, CodingKey {
        case root
        case exeCount = "exe_count"
        case totalBytes = "total_bytes"
    }
}

struct DoctorHostToolStatus: Codable, Identifiable, Equatable {
    let name: String
    let found: Bool
    let path: String?
    let installHint: String

    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, found, path
        case installHint = "install_hint"
    }
}

struct DoctorHostTools: Codable, Equatable {
    let cabextract: DoctorHostToolStatus
    let sevenzip: DoctorHostToolStatus
    let winetricks: DoctorHostToolStatus

    var all: [DoctorHostToolStatus] {
        [cabextract, sevenzip, winetricks]
    }
}

struct DoctorResponse: Codable {
    let toolVersion: String
    let airconvVersion: Int
    let hardware: HardwareInfo
    let runtime: RuntimeSummary
    let crossover: CrossOverInfo
    let wineEngines: [WineEngineInfo]
    let hostTools: DoctorHostTools?
    let graphicsLayers: [GraphicsLayerStatus]
    let shaderCache: DoctorShaderCacheSummary

    enum CodingKeys: String, CodingKey {
        case toolVersion = "tool_version"
        case airconvVersion = "airconv_version"
        case hardware
        case runtime
        case crossover
        case wineEngines = "wine_engines"
        case hostTools = "host_tools"
        case graphicsLayers = "graphics_layers"
        case shaderCache = "shader_cache"
    }

    init(
        toolVersion: String,
        airconvVersion: Int,
        hardware: HardwareInfo,
        runtime: RuntimeSummary,
        crossover: CrossOverInfo,
        wineEngines: [WineEngineInfo],
        hostTools: DoctorHostTools?,
        graphicsLayers: [GraphicsLayerStatus],
        shaderCache: DoctorShaderCacheSummary
    ) {
        self.toolVersion = toolVersion
        self.airconvVersion = airconvVersion
        self.hardware = hardware
        self.runtime = runtime
        self.crossover = crossover
        self.wineEngines = wineEngines
        self.hostTools = hostTools
        self.graphicsLayers = graphicsLayers
        self.shaderCache = shaderCache
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        toolVersion = try c.decode(String.self, forKey: .toolVersion)
        airconvVersion = try c.decode(Int.self, forKey: .airconvVersion)
        hardware = try c.decode(HardwareInfo.self, forKey: .hardware)
        runtime = try c.decode(RuntimeSummary.self, forKey: .runtime)
        crossover = try c.decode(CrossOverInfo.self, forKey: .crossover)
        wineEngines = try c.decodeIfPresent([WineEngineInfo].self, forKey: .wineEngines) ?? []
        hostTools = try c.decodeIfPresent(DoctorHostTools.self, forKey: .hostTools)
        graphicsLayers = try c.decodeIfPresent([GraphicsLayerStatus].self, forKey: .graphicsLayers) ?? []
        shaderCache = try c.decode(DoctorShaderCacheSummary.self, forKey: .shaderCache)
    }
}

struct CacheFileItem: Codable, Hashable {
    let name: String
    let size: UInt64
}

struct CacheEntry: Codable, Identifiable, Hashable {
    let name: String
    let path: String
    let dbFiles: [CacheFileItem]
    let metallibs: [CacheFileItem]
    let staleFiles: [CacheFileItem]
    let gpuarchiverDirs: [String]
    let comAppleMetalBytes: UInt64
    let totalBytes: UInt64

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case name
        case path
        case dbFiles = "db_files"
        case metallibs
        case staleFiles = "stale_files"
        case gpuarchiverDirs = "gpuarchiver_dirs"
        case comAppleMetalBytes = "com_apple_metal_bytes"
        case totalBytes = "total_bytes"
    }
}

struct CacheStatusResponse: Codable {
    let cacheRoot: String
    let exists: Bool
    let airconvVersion: Int
    let entries: [CacheEntry]
    let totalBytes: UInt64

    enum CodingKeys: String, CodingKey {
        case cacheRoot = "cache_root"
        case exists
        case airconvVersion = "airconv_version"
        case entries
        case totalBytes = "total_bytes"
    }
}

enum LaunchTargetMode: String, Codable, CaseIterable, Identifiable {
    case crossoverBottle = "CrossOver Bottle"
    case customWine = "Custom Wine + Prefix"
    var id: String { rawValue }

    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .crossoverBottle: return l10n.t("CrossOver 容器 (隔离覆盖)", "CrossOver Bottle (Overlay)")
        case .customWine: return l10n.t("独立 Wine + 容器", "Standalone Wine + Prefix")
        }
    }
}

enum LibraryItemIssue: Equatable {
    case missingPrefix
    case missingBottle
    case missingExecutable

    @MainActor
    func badgeText(_ l10n: L10n) -> String {
        switch self {
        case .missingPrefix: return l10n.t("容器已缺失", "Prefix Missing")
        case .missingBottle: return l10n.t("瓶已缺失", "Bottle Missing")
        case .missingExecutable: return l10n.t(".exe 已失效", ".exe Missing")
        }
    }
}

struct LibraryItem: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var title: String
    var provider: ProductProvider = .manual
    var productID: String = ""
    var productKind: ProductKind = .game
    var containerID: String = ""
    var category: AppCategory = .game
    var exePath: String
    var workingDir: String = ""
    var arguments: String = ""
    var iconPath: String = ""
    var runnerMode: LaunchTargetMode = .customWine
    var selectedBottle: String = ""
    var wineRoot: String = ""
    var winePrefix: String = ""
    var graphicsBackend: GraphicsBackend = .d3dmetal
    var chromiumCompatMode: ChromiumCompatMode = .off
    var hudOverride: HUDOverride = .inherit
    var steamAntiFlicker: Bool = true
    var steamUIScaleOverride: SteamUIScaleMode? = nil
    var locale: String = "zh_CN.UTF-8"
    var dllOverrides: [String: String] = [:]
    var virtualDesktopEnabled: Bool = false
    var virtualDesktopResolution: String = "1280x720"
    var customEnv: [String: String] = [:]
    var options: BottleOptions = BottleOptions()
    var noCache: Bool = false
    var profile: Bool = false
    var dxvkHud: String = ""
    var dxvkFrameRate: Int = 0
    var dxvkDisableMetalArgBuffers: Bool = true
    var dxmtHud: Bool = false
    var preLaunchCommand: String = ""
    var linkedSourceFolder: String? = nil
    var createdAt: Date = Date()
    var lastLaunchedAt: Date? = nil
    var isFavorite: Bool = false
    var totalPlayTimeSeconds: Double = 0
    var customCoverPath: String = ""
    var steamAppID: String = ""

    enum CodingKeys: String, CodingKey {
        case id, title, category, exePath, workingDir, arguments, iconPath
        case provider, productID, productKind, containerID
        case runnerMode, selectedBottle, wineRoot, winePrefix, graphicsBackend
        case chromiumCompatMode, hudOverride, steamAntiFlicker, steamUIScaleOverride
        case locale, useChineseLocale, dllOverrides, virtualDesktopEnabled, virtualDesktopResolution
        case customEnv, options, noCache, profile
        case dxvkHud, dxvkFrameRate, dxvkDisableMetalArgBuffers, dxmtHud, preLaunchCommand
        case linkedSourceFolder, createdAt, lastLaunchedAt
        case isFavorite, totalPlayTimeSeconds, customCoverPath, steamAppID
    }

    init(
        id: UUID = UUID(),
        title: String,
        provider: ProductProvider = .manual,
        productID: String = "",
        productKind: ProductKind = .game,
        containerID: String = "",
        category: AppCategory = .game,
        exePath: String,
        workingDir: String = "",
        arguments: String = "",
        iconPath: String = "",
        runnerMode: LaunchTargetMode = .customWine,
        selectedBottle: String = "",
        wineRoot: String = "",
        winePrefix: String = "",
        graphicsBackend: GraphicsBackend = .d3dmetal,
        chromiumCompatMode: ChromiumCompatMode = .off,
        hudOverride: HUDOverride = .inherit,
        steamAntiFlicker: Bool = true,
        steamUIScaleOverride: SteamUIScaleMode? = nil,
        locale: String = "zh_CN.UTF-8",
        dllOverrides: [String: String] = [:],
        virtualDesktopEnabled: Bool = false,
        virtualDesktopResolution: String = "1280x720",
        customEnv: [String: String] = [:],
        options: BottleOptions = BottleOptions(),
        noCache: Bool = false,
        profile: Bool = false,
        dxvkHud: String = "",
        dxvkFrameRate: Int = 0,
        dxvkDisableMetalArgBuffers: Bool = true,
        dxmtHud: Bool = false,
        preLaunchCommand: String = "",
        linkedSourceFolder: String? = nil,
        createdAt: Date = Date(),
        lastLaunchedAt: Date? = nil,
        isFavorite: Bool = false,
        totalPlayTimeSeconds: Double = 0,
        customCoverPath: String = "",
        steamAppID: String = ""
    ) {
        self.id = id
        self.title = title
        self.provider = provider
        self.productID = productID
        self.productKind = productKind
        self.containerID = containerID
        self.category = category
        self.exePath = exePath
        self.workingDir = workingDir
        self.arguments = arguments
        self.iconPath = iconPath
        self.runnerMode = runnerMode
        self.selectedBottle = selectedBottle
        self.wineRoot = wineRoot
        self.winePrefix = winePrefix
        self.graphicsBackend = graphicsBackend
        self.chromiumCompatMode = chromiumCompatMode
        self.hudOverride = hudOverride
        self.steamAntiFlicker = steamAntiFlicker
        self.steamUIScaleOverride = steamUIScaleOverride
        self.locale = locale
        self.dllOverrides = dllOverrides
        self.virtualDesktopEnabled = virtualDesktopEnabled
        self.virtualDesktopResolution = virtualDesktopResolution
        self.customEnv = customEnv
        self.options = options
        self.noCache = noCache
        self.profile = profile
        self.dxvkHud = dxvkHud
        self.dxvkFrameRate = dxvkFrameRate
        self.dxvkDisableMetalArgBuffers = dxvkDisableMetalArgBuffers
        self.dxmtHud = dxmtHud
        self.preLaunchCommand = preLaunchCommand
        self.linkedSourceFolder = linkedSourceFolder
        self.createdAt = createdAt
        self.lastLaunchedAt = lastLaunchedAt
        self.isFavorite = isFavorite
        self.totalPlayTimeSeconds = totalPlayTimeSeconds
        self.customCoverPath = customCoverPath
        self.steamAppID = steamAppID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decode(String.self, forKey: .title)
        provider = try c.decodeIfPresent(ProductProvider.self, forKey: .provider) ?? .manual
        productID = try c.decodeIfPresent(String.self, forKey: .productID) ?? ""
        productKind = try c.decodeIfPresent(ProductKind.self, forKey: .productKind) ?? .game
        containerID = try c.decodeIfPresent(String.self, forKey: .containerID) ?? ""
        category = try c.decodeIfPresent(AppCategory.self, forKey: .category) ?? .game
        exePath = try c.decode(String.self, forKey: .exePath)
        workingDir = try c.decodeIfPresent(String.self, forKey: .workingDir) ?? ""
        arguments = try c.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        iconPath = try c.decodeIfPresent(String.self, forKey: .iconPath) ?? ""
        runnerMode = try c.decodeIfPresent(LaunchTargetMode.self, forKey: .runnerMode) ?? .customWine
        selectedBottle = try c.decodeIfPresent(String.self, forKey: .selectedBottle) ?? ""
        wineRoot = try c.decodeIfPresent(String.self, forKey: .wineRoot) ?? ""
        winePrefix = try c.decodeIfPresent(String.self, forKey: .winePrefix) ?? ""
        graphicsBackend = try c.decodeIfPresent(GraphicsBackend.self, forKey: .graphicsBackend) ?? .d3dmetal
        chromiumCompatMode = try c.decodeIfPresent(ChromiumCompatMode.self, forKey: .chromiumCompatMode) ?? .off
        hudOverride = try c.decodeIfPresent(HUDOverride.self, forKey: .hudOverride) ?? .inherit
        steamAntiFlicker = try c.decodeIfPresent(Bool.self, forKey: .steamAntiFlicker) ?? true
        steamUIScaleOverride = try c.decodeIfPresent(SteamUIScaleMode.self, forKey: .steamUIScaleOverride)
        if let loc = try c.decodeIfPresent(String.self, forKey: .locale) {
            locale = loc
        } else {
            let legacyZh = try c.decodeIfPresent(Bool.self, forKey: .useChineseLocale) ?? true
            locale = legacyZh ? "zh_CN.UTF-8" : "en_US.UTF-8"
        }
        dllOverrides = try c.decodeIfPresent([String: String].self, forKey: .dllOverrides) ?? [:]
        virtualDesktopEnabled = try c.decodeIfPresent(Bool.self, forKey: .virtualDesktopEnabled) ?? false
        virtualDesktopResolution = try c.decodeIfPresent(String.self, forKey: .virtualDesktopResolution) ?? "1280x720"
        customEnv = try c.decodeIfPresent([String: String].self, forKey: .customEnv) ?? [:]
        options = try c.decodeIfPresent(BottleOptions.self, forKey: .options) ?? BottleOptions()
        noCache = try c.decodeIfPresent(Bool.self, forKey: .noCache) ?? false
        profile = try c.decodeIfPresent(Bool.self, forKey: .profile) ?? false
        dxvkHud = try c.decodeIfPresent(String.self, forKey: .dxvkHud) ?? ""
        dxvkFrameRate = try c.decodeIfPresent(Int.self, forKey: .dxvkFrameRate) ?? 0
        dxvkDisableMetalArgBuffers = try c.decodeIfPresent(Bool.self, forKey: .dxvkDisableMetalArgBuffers) ?? true
        dxmtHud = try c.decodeIfPresent(Bool.self, forKey: .dxmtHud) ?? false
        preLaunchCommand = try c.decodeIfPresent(String.self, forKey: .preLaunchCommand) ?? ""
        linkedSourceFolder = try c.decodeIfPresent(String.self, forKey: .linkedSourceFolder)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        lastLaunchedAt = try c.decodeIfPresent(Date.self, forKey: .lastLaunchedAt)
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        totalPlayTimeSeconds = max(0, try c.decodeIfPresent(Double.self, forKey: .totalPlayTimeSeconds) ?? 0)
        customCoverPath = try c.decodeIfPresent(String.self, forKey: .customCoverPath) ?? ""
        steamAppID = try c.decodeIfPresent(String.self, forKey: .steamAppID) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(provider, forKey: .provider)
        try c.encode(productID, forKey: .productID)
        try c.encode(productKind, forKey: .productKind)
        try c.encode(containerID, forKey: .containerID)
        try c.encode(category, forKey: .category)
        try c.encode(exePath, forKey: .exePath)
        try c.encode(workingDir, forKey: .workingDir)
        try c.encode(arguments, forKey: .arguments)
        try c.encode(iconPath, forKey: .iconPath)
        try c.encode(runnerMode, forKey: .runnerMode)
        try c.encode(selectedBottle, forKey: .selectedBottle)
        try c.encode(wineRoot, forKey: .wineRoot)
        try c.encode(winePrefix, forKey: .winePrefix)
        try c.encode(graphicsBackend, forKey: .graphicsBackend)
        try c.encode(chromiumCompatMode, forKey: .chromiumCompatMode)
        try c.encode(hudOverride, forKey: .hudOverride)
        try c.encode(steamAntiFlicker, forKey: .steamAntiFlicker)
        try c.encodeIfPresent(steamUIScaleOverride, forKey: .steamUIScaleOverride)
        try c.encode(locale, forKey: .locale)
        try c.encode(dllOverrides, forKey: .dllOverrides)
        try c.encode(virtualDesktopEnabled, forKey: .virtualDesktopEnabled)
        try c.encode(virtualDesktopResolution, forKey: .virtualDesktopResolution)
        try c.encode(customEnv, forKey: .customEnv)
        try c.encode(options, forKey: .options)
        try c.encode(noCache, forKey: .noCache)
        try c.encode(profile, forKey: .profile)
        try c.encode(dxvkHud, forKey: .dxvkHud)
        try c.encode(dxvkFrameRate, forKey: .dxvkFrameRate)
        try c.encode(dxvkDisableMetalArgBuffers, forKey: .dxvkDisableMetalArgBuffers)
        try c.encode(dxmtHud, forKey: .dxmtHud)
        try c.encode(preLaunchCommand, forKey: .preLaunchCommand)
        try c.encodeIfPresent(linkedSourceFolder, forKey: .linkedSourceFolder)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(lastLaunchedAt, forKey: .lastLaunchedAt)
        try c.encode(isFavorite, forKey: .isFavorite)
        try c.encode(totalPlayTimeSeconds, forKey: .totalPlayTimeSeconds)
        try c.encode(customCoverPath, forKey: .customCoverPath)
        try c.encode(steamAppID, forKey: .steamAppID)
    }

    var resolvedProductID: String {
        productID.isEmpty ? ProductID.manual(path: exePath) : productID
    }

    var resolvedSteamAppID: String {
        SteamArtworkResolver.extractSteamAppID(
            explicitSteamAppID: steamAppID,
            productID: resolvedProductID,
            customEnv: customEnv,
            arguments: arguments
        ) ?? ""
    }

    var resolvedContainerID: ContainerID {
        if !containerID.isEmpty {
            return ContainerID(rawValue: containerID)
        }
        if runnerMode == .crossoverBottle {
            return .crossover(selectedBottle)
        }
        return .wine(winePrefix)
    }

    var isSteamProduct: Bool {
        provider == .steam
    }

    var isManagedSteamClient: Bool {
        provider == .steam && (productKind == .launcher || productID == ProductID.steamClient)
    }
}

extension LibraryItem: LibrarySortableItem {
    var sortableTitle: String { title }
    var sortableIsFavorite: Bool { isFavorite }
    var sortableLastLaunchedAt: Date? { lastLaunchedAt }
    var sortableTotalPlayTimeSeconds: Double { totalPlayTimeSeconds }
    var sortableCreatedAt: Date { createdAt }
}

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

extension ChromiumCompatMode {
    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .off:
            return l10n.t("关闭", "Off")
        case .disableDirectComposition:
            return l10n.t("禁用 DirectComposition", "Disable DirectComposition")
        case .softwareFallback:
            return l10n.t("软件渲染兜底（推荐）", "Software Rendering Fallback (Recommended)")
        }
    }

    @MainActor
    func shortTitle(_ l10n: L10n) -> String {
        switch self {
        case .off:
            return l10n.t("关闭", "Off")
        case .disableDirectComposition:
            return l10n.t("禁用 DirectComposition", "Disable DirectComposition")
        case .softwareFallback:
            return l10n.t("软件渲染兜底", "Software Fallback")
        }
    }

    @MainActor
    func description(_ l10n: L10n) -> String {
        switch self {
        case .off:
            return l10n.t("不注入额外的 Chromium 命令行参数。", "No extra Chromium flags injected.")
        case .disableDirectComposition:
            return l10n.t(
                "注入 --disable-direct-composition --disable-gpu-vsync，消除 Electron/Chromium 切页脏矩形黑块与残影。",
                "Injects --disable-direct-composition --disable-gpu-vsync to fix Electron/Chromium partial-present black blocks and ghosting."
            )
        case .softwareFallback:
            return l10n.t(
                "注入 --no-sandbox --disable-gpu --in-process-gpu --disable-gpu-compositing 并配合 WineD3D，彻底规避 Electron/Chromium 在 D3DMetal-x86 下的黑块与切页残影。",
                "Injects --no-sandbox --disable-gpu --in-process-gpu --disable-gpu-compositing (paired with WineD3D) to eliminate Electron/Chromium loading and page-switch artifacts."
            )
        }
    }
}

struct AppRunSession: Identifiable, Equatable {
    let id: UUID
    var title: String
    var isRunning: Bool
    var startedAt: Date
    var endedAt: Date?
    var exitCode: Int32?
    var log: String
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

struct ScannedExecutable: Codable, Identifiable, Equatable, Hashable {
    let name: String
    let path: String
    let relativePath: String
    let depth: Int
    let size: UInt64
    let score: Int
    let reasons: [String]
    let windowsPath: String?
    let windowsWorkdir: String?

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case name
        case path
        case relativePath = "relative_path"
        case depth
        case size
        case score
        case reasons
        case windowsPath = "windows_path"
        case windowsWorkdir = "windows_workdir"
    }
}

struct ScanExeResponse: Codable {
    let ok: Bool
    let folder: String
    let candidates: [ScannedExecutable]
    let recommended: ScannedExecutable?
    let autoSelect: Bool

    enum CodingKeys: String, CodingKey {
        case ok
        case folder
        case candidates
        case recommended
        case autoSelect = "auto_select"
    }
}

struct LinkFolderResponse: Codable {
    let ok: Bool
    let sourcePath: String
    let linkPath: String
    let windowsDir: String?
    let candidates: [ScannedExecutable]
    let recommended: ScannedExecutable?
    let autoSelect: Bool

    enum CodingKeys: String, CodingKey {
        case ok
        case sourcePath = "source_path"
        case linkPath = "link_path"
        case windowsDir = "windows_dir"
        case candidates
        case recommended
        case autoSelect = "auto_select"
    }
}

struct DiscoveredShortcut: Codable, Identifiable, Equatable {
    let lnkPath: String
    let title: String
    let name: String
    let targetWinPath: String
    let targetHostPath: String?
    let workingDir: String
    let arguments: String
    let iconLocation: String

    var id: String { "\(lnkPath)|\(targetWinPath)|\(arguments)" }

    enum CodingKeys: String, CodingKey {
        case lnkPath = "lnk_path"
        case title
        case name
        case targetWinPath = "target_win_path"
        case targetHostPath = "target_host_path"
        case workingDir = "working_dir"
        case arguments
        case iconLocation = "icon_location"
    }
}

struct ScanShortcutsResponse: Codable {
    let ok: Bool
    let root: String
    let shortcuts: [DiscoveredShortcut]
}

struct InstallAppResponse: Codable {
    let ok: Bool
    let installerExitCode: Int
    let root: String
    let newLnkCount: Int
    let isFallback: Bool
    let discoveredApps: [DiscoveredShortcut]

    enum CodingKeys: String, CodingKey {
        case ok
        case installerExitCode = "installer_exit_code"
        case root
        case newLnkCount = "new_lnk_count"
        case isFallback = "is_fallback"
        case discoveredApps = "discovered_apps"
    }

    init(
        ok: Bool,
        installerExitCode: Int,
        root: String,
        newLnkCount: Int,
        isFallback: Bool = false,
        discoveredApps: [DiscoveredShortcut]
    ) {
        self.ok = ok
        self.installerExitCode = installerExitCode
        self.root = root
        self.newLnkCount = newLnkCount
        self.isFallback = isFallback
        self.discoveredApps = discoveredApps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        installerExitCode = try c.decodeIfPresent(Int.self, forKey: .installerExitCode) ?? 0
        root = try c.decodeIfPresent(String.self, forKey: .root) ?? ""
        newLnkCount = try c.decodeIfPresent(Int.self, forKey: .newLnkCount) ?? 0
        isFallback = try c.decodeIfPresent(Bool.self, forKey: .isFallback) ?? false
        discoveredApps = try c.decodeIfPresent([DiscoveredShortcut].self, forKey: .discoveredApps) ?? []
    }
}

struct GcenxReleaseAsset: Codable, Identifiable, Equatable {
    let name: String
    let browserDownloadUrl: String
    let size: UInt64

    var id: String { browserDownloadUrl }

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadUrl = "browser_download_url"
        case size
    }
}

struct GcenxRelease: Codable, Identifiable, Equatable {
    let tagName: String
    let name: String
    let prerelease: Bool
    let publishedAt: String?
    let assets: [GcenxReleaseAsset]

    var id: String { tagName }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case prerelease
        case publishedAt = "published_at"
        case assets
    }
}

struct GraphicsLayerStatus: Codable, Identifiable, Equatable {
    let kind: String
    let label: String
    let repo: String?
    let path: String?
    let installed: Bool
    let builtin: Bool
    let version: String?
    let installedAt: Int?
    let sourceUrl: String?
    let hasI386: Bool
    let errors: [String]

    var id: String { kind }

    enum CodingKeys: String, CodingKey {
        case kind, label, repo, path, installed, builtin, version, errors
        case installedAt = "installed_at"
        case sourceUrl = "source_url"
        case hasI386 = "has_i386"
    }

    init(
        kind: String,
        label: String,
        repo: String?,
        path: String?,
        installed: Bool,
        builtin: Bool,
        version: String?,
        installedAt: Int? = nil,
        sourceUrl: String? = nil,
        hasI386: Bool = false,
        errors: [String] = []
    ) {
        self.kind = kind
        self.label = label
        self.repo = repo
        self.path = path
        self.installed = installed
        self.builtin = builtin
        self.version = version
        self.installedAt = installedAt
        self.sourceUrl = sourceUrl
        self.hasI386 = hasI386
        self.errors = errors
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? kind
        repo = try c.decodeIfPresent(String.self, forKey: .repo)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        installed = try c.decodeIfPresent(Bool.self, forKey: .installed) ?? false
        builtin = try c.decodeIfPresent(Bool.self, forKey: .builtin) ?? false
        version = try c.decodeIfPresent(String.self, forKey: .version)
        installedAt = try c.decodeIfPresent(Int.self, forKey: .installedAt)
        sourceUrl = try c.decodeIfPresent(String.self, forKey: .sourceUrl)
        hasI386 = try c.decodeIfPresent(Bool.self, forKey: .hasI386) ?? false
        errors = try c.decodeIfPresent([String].self, forKey: .errors) ?? []
    }
}

struct GraphicsLayersListResponse: Codable {
    let layersDir: String
    let layers: [GraphicsLayerStatus]

    enum CodingKeys: String, CodingKey {
        case layersDir = "layers_dir"
        case layers
    }
}

func formatByteCount(_ bytes: UInt64) -> String {
    let fmt = ByteCountFormatter()
    fmt.countStyle = .binary
    return fmt.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))))
}

extension HUDDisplayMode {
    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .off: return l10n.t("关闭", "Off")
        case .minimalFPS: return l10n.t("极简 FPS", "Minimal FPS")
        case .topBar: return l10n.t("顶部单行条", "Top Strip")
        case .fullCard: return l10n.t("完整卡片", "Full Card")
        }
    }
}

extension HUDCorner {
    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .topLeft: return l10n.t("左上角", "Top Left")
        case .topRight: return l10n.t("右上角", "Top Right")
        case .bottomRight: return l10n.t("右下角", "Bottom Right")
        case .bottomLeft: return l10n.t("左下角", "Bottom Left")
        }
    }
}

extension HUDOverride {
    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .inherit: return l10n.t("跟随全局", "Follow Global")
        case .off: return l10n.t("关闭", "Off")
        case .minimalFPS: return l10n.t("极简 FPS", "Minimal FPS")
        case .topBar: return l10n.t("顶部单行条", "Top Strip")
        case .fullCard: return l10n.t("完整卡片", "Full Card")
        }
    }
}

extension SteamUIScaleMode {
    @MainActor
    func title(_ l10n: L10n) -> String {
        l10n.t(localizedLabelZH, localizedLabelEN)
    }
}
