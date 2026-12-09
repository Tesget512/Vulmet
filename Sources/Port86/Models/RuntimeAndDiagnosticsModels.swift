import Foundation
import Port86Kit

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
    let categories: [ShaderCacheCategorySummary]
    let totalBytes: UInt64
    let totalEntryCount: Int
    let totalFileCount: Int

    var isEmpty: Bool {
        totalEntryCount == 0
    }

    func summary(for category: ShaderCacheCategory) -> ShaderCacheCategorySummary? {
        categories.first(where: { $0.category == category })
    }

    enum CodingKeys: String, CodingKey {
        case cacheRoot = "cache_root"
        case exists
        case categories
        case totalBytes = "total_bytes"
        case totalEntryCount = "total_entry_count"
        case totalFileCount = "total_file_count"
    }

    init(
        cacheRoot: String,
        exists: Bool,
        categories: [ShaderCacheCategorySummary],
        totalBytes: UInt64,
        totalEntryCount: Int,
        totalFileCount: Int
    ) {
        self.cacheRoot = cacheRoot
        self.exists = exists
        self.categories = categories
        self.totalBytes = totalBytes
        self.totalEntryCount = totalEntryCount
        self.totalFileCount = totalFileCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cacheRoot = try c.decodeIfPresent(String.self, forKey: .cacheRoot)
            ?? ShaderCacheManager.defaultMesaCacheRoot().path
        exists = try c.decodeIfPresent(Bool.self, forKey: .exists) ?? false
        categories = try c.decodeIfPresent([ShaderCacheCategorySummary].self, forKey: .categories) ?? []
        totalBytes = try c.decodeIfPresent(UInt64.self, forKey: .totalBytes) ?? 0
        totalEntryCount = try c.decodeIfPresent(Int.self, forKey: .totalEntryCount)
            ?? categories.reduce(0) { $0 + $1.entries.count }
        totalFileCount = try c.decodeIfPresent(Int.self, forKey: .totalFileCount)
            ?? categories.reduce(0) { $0 + $1.totalFileCount }
    }
}

