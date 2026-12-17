import Foundation

public struct NativeCacheFileItem: Equatable, Sendable {
    public let name: String
    public let size: UInt64

    public init(name: String, size: UInt64) {
        self.name = name
        self.size = size
    }
}

public struct NativeCacheEntry: Equatable, Sendable {
    public let name: String
    public let path: String
    public let dbFiles: [NativeCacheFileItem]
    public let metallibs: [NativeCacheFileItem]
    public let staleFiles: [NativeCacheFileItem]
    public let gpuarchiverDirs: [String]
    public let comAppleMetalBytes: UInt64
    public let totalBytes: UInt64

    public init(
        name: String,
        path: String,
        dbFiles: [NativeCacheFileItem],
        metallibs: [NativeCacheFileItem],
        staleFiles: [NativeCacheFileItem],
        gpuarchiverDirs: [String],
        comAppleMetalBytes: UInt64,
        totalBytes: UInt64
    ) {
        self.name = name
        self.path = path
        self.dbFiles = dbFiles
        self.metallibs = metallibs
        self.staleFiles = staleFiles
        self.gpuarchiverDirs = gpuarchiverDirs
        self.comAppleMetalBytes = comAppleMetalBytes
        self.totalBytes = totalBytes
    }
}

public struct NativeCacheSnapshot: Equatable, Sendable {
    public let cacheRoot: String
    public let exists: Bool
    public let airconvVersion: Int
    public let entries: [NativeCacheEntry]
    public let totalBytes: UInt64

    public init(
        cacheRoot: String,
        exists: Bool,
        airconvVersion: Int,
        entries: [NativeCacheEntry],
        totalBytes: UInt64
    ) {
        self.cacheRoot = cacheRoot
        self.exists = exists
        self.airconvVersion = airconvVersion
        self.entries = entries
        self.totalBytes = totalBytes
    }
}

public struct ShaderCacheCleanResult: Equatable, Sendable {
    public let removedCount: Int
    public let freedBytes: UInt64
}

public struct ShaderCacheExportResult: Equatable, Sendable {
    public let destinationPath: String
    public let exportedFiles: [String]
    public let archiveBytes: UInt64
}

public struct ShaderCacheImportResult: Equatable, Sendable {
    public let targetDirectory: String
    public let importedFiles: [String]
}

public enum ShaderCacheError: LocalizedError, Equatable {
    case invalidExecutableName(String)
    case missingCleanScope
    case sourceDirectoryMissing(String)
    case noCacheFilesToExport(String)
    case archiveNotFound(String)
    case unsafeArchiveMember(String)
    case unsafeCleanTarget(String)
    case tarFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidExecutableName(let name):
            return "Invalid shader cache executable name: \(name)"
        case .missingCleanScope:
            return "Cache clean requires one of exe, staleOnly, or all."
        case .sourceDirectoryMissing(let path):
            return "Shader cache directory does not exist: \(path)"
        case .noCacheFilesToExport(let path):
            return "No shader cache files found to export in: \(path)"
        case .archiveNotFound(let path):
            return "Shader cache archive not found: \(path)"
        case .unsafeArchiveMember(let member):
            return "Refusing unsafe or unexpected archive member: \(member)"
        case .unsafeCleanTarget(let path):
            return "Refusing to clean unsafe shader cache path: \(path)"
        case .tarFailed(let msg):
            return "tar operation failed: \(msg)"
        }
    }
}

/// Supported graphics shader / pipeline cache categories managed by Vulmet.
public enum ShaderCacheCategory: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case mesaRADV = "mesa_radv"
    case mesaNVK = "mesa_nvk"
    case vkd3dProton = "vkd3d_proton"
    case dxvk = "dxvk"
    case d3dMetal = "d3dmetal"

    public var id: String { rawValue }

    public var titleZH: String {
        switch self {
        case .mesaRADV: return "Mesa RADV (AccelVK)"
        case .mesaNVK: return "Mesa NVK (NVIDIA NVK)"
        case .vkd3dProton: return "vkd3d-proton (DX12)"
        case .dxvk: return "DXVK (DX9–11)"
        case .d3dMetal: return "D3DMetal / AIRCONV"
        }
    }

    public var titleEN: String {
        switch self {
        case .mesaRADV: return "Mesa RADV (AccelVK)"
        case .mesaNVK: return "Mesa NVK (NVIDIA NVK)"
        case .vkd3dProton: return "vkd3d-proton (DX12)"
        case .dxvk: return "DXVK (DX9–11)"
        case .d3dMetal: return "D3DMetal / AIRCONV"
        }
    }

    public var engineBadge: String {
        switch self {
        case .mesaRADV: return "Vulkan / RADV"
        case .mesaNVK: return "Vulkan / NVK"
        case .vkd3dProton: return "Direct3D 12"
        case .dxvk: return "Direct3D 9–11"
        case .d3dMetal: return "Metal / AIRCONV"
        }
    }

    public var symbolName: String {
        switch self {
        case .mesaRADV: return "cpu"
        case .mesaNVK: return "cpu.fill"
        case .vkd3dProton: return "square.stack.3d.up"
        case .dxvk: return "cube.transparent"
        case .d3dMetal: return "sparkles.rectangle.stack"
        }
    }

    public var descriptionZH: String {
        switch self {
        case .mesaRADV:
            return "AccelVK 使用 Mesa 上游默认多文件磁盘缓存（上限 12G），同时兼容扫描旧默认路径 ~/.cache/mesa_shader_cache 与 ~/.cache/radv_builtin_shaders。"
        case .mesaNVK:
            return "NVIDIA NVK 独立 Mesa 着色器磁盘缓存（与 AccelVK 及宿主 NVMTLDriver 缓存隔离，仅目录存在且包含缓存时展示）。"
        case .vkd3dProton:
            return "vkd3d-proton Direct3D 12 着色器与管线状态缓存（VKD3D_SHADER_CACHE_PATH）。"
        case .dxvk:
            return "各 Wine 容器内生成的 DXVK state cache（*.dxvk-cache），用于加速 DX9–11 着色器加载。"
        case .d3dMetal:
            return "D3DMetal / AIRCONV SQLite 着色器与 Metal Binary Archive 缓存（仅目录存在且包含缓存时展示）。"
        }
    }

    public var descriptionEN: String {
        switch self {
        case .mesaRADV:
            return "AccelVK uses Mesa upstream default multi-file disk cache (12G cap) and also scans legacy ~/.cache/mesa_shader_cache and ~/.cache/radv_builtin_shaders."
        case .mesaNVK:
            return "Isolated NVIDIA NVK Mesa shader disk cache (separate from AccelVK and host NVMTLDriver; shown only when present)."
        case .vkd3dProton:
            return "vkd3d-proton Direct3D 12 shader & pipeline caches stored under VKD3D_SHADER_CACHE_PATH."
        case .dxvk:
            return "DXVK state caches (*.dxvk-cache) stored inside Wine containers for Direct3D 9–11 games."
        case .d3dMetal:
            return "D3DMetal / AIRCONV SQLite shader caches and Metal binary archives (shown only when present)."
        }
    }
}

public struct ShaderCacheItem: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let category: ShaderCacheCategory
    public let name: String
    public let path: String
    public let associatedPaths: [String]
    public let isDirectory: Bool
    public let isLegacy: Bool
    public let containerName: String?
    public let detailNote: String?
    public let fileCount: Int
    public let sizeBytes: UInt64
    public let canExportArchive: Bool

    public init(
        id: String? = nil,
        category: ShaderCacheCategory,
        name: String,
        path: String,
        associatedPaths: [String]? = nil,
        isDirectory: Bool,
        isLegacy: Bool = false,
        containerName: String? = nil,
        detailNote: String? = nil,
        fileCount: Int,
        sizeBytes: UInt64,
        canExportArchive: Bool = false
    ) {
        self.id = id ?? "\(category.rawValue):\(path)"
        self.category = category
        self.name = name
        self.path = path
        self.associatedPaths = associatedPaths ?? [path]
        self.isDirectory = isDirectory
        self.isLegacy = isLegacy
        self.containerName = containerName
        self.detailNote = detailNote
        self.fileCount = fileCount
        self.sizeBytes = sizeBytes
        self.canExportArchive = canExportArchive
    }
}

public struct ShaderCacheCategorySummary: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let category: ShaderCacheCategory
    public let primaryPath: String
    public let scannedPaths: [String]
    public let exists: Bool
    public let entries: [ShaderCacheItem]
    public let totalBytes: UInt64
    public let totalFileCount: Int

    public var id: ShaderCacheCategory { category }

    public init(
        category: ShaderCacheCategory,
        primaryPath: String,
        scannedPaths: [String],
        exists: Bool,
        entries: [ShaderCacheItem],
        totalBytes: UInt64,
        totalFileCount: Int
    ) {
        self.category = category
        self.primaryPath = primaryPath
        self.scannedPaths = scannedPaths
        self.exists = exists
        self.entries = entries
        self.totalBytes = totalBytes
        self.totalFileCount = totalFileCount
    }
}

public struct ShaderCacheInventory: Codable, Equatable, Sendable {
    public let categories: [ShaderCacheCategorySummary]
    public let totalBytes: UInt64
    public let totalEntryCount: Int
    public let totalFileCount: Int

    public init(
        categories: [ShaderCacheCategorySummary],
        totalBytes: UInt64,
        totalEntryCount: Int,
        totalFileCount: Int
    ) {
        self.categories = categories
        self.totalBytes = totalBytes
        self.totalEntryCount = totalEntryCount
        self.totalFileCount = totalFileCount
    }

    public func summary(for category: ShaderCacheCategory) -> ShaderCacheCategorySummary? {
        categories.first(where: { $0.category == category })
    }
}

public struct ShaderCacheScanConfig: Equatable, Sendable {
    public let mesaCacheRoot: URL
    public let mesaNVKCacheRoot: URL
    public let legacyMesaCacheRoots: [URL]
    public let vkd3dCacheRoot: URL
    public let vkd3dNVKCacheRoot: URL
    public let prefixRoots: [URL]
    public let extraDXVKCacheDirs: [URL]
    public let d3dMetalCacheRoot: URL

    public init(
        mesaCacheRoot: URL = ShaderCacheManager.defaultMesaCacheRoot(),
        mesaNVKCacheRoot: URL = ShaderCacheManager.defaultNVKMesaCacheRoot(),
        legacyMesaCacheRoots: [URL] = ShaderCacheManager.legacyMesaCacheRoots(),
        vkd3dCacheRoot: URL = ShaderCacheManager.defaultVKD3DCacheRoot(),
        vkd3dNVKCacheRoot: URL = ShaderCacheManager.defaultNVKVKD3DCacheRoot(),
        prefixRoots: [URL] = [],
        extraDXVKCacheDirs: [URL] = [],
        d3dMetalCacheRoot: URL = ShaderCacheManager.defaultD3DMetalCacheRoot()
    ) {
        self.mesaCacheRoot = mesaCacheRoot.standardizedFileURL
        self.mesaNVKCacheRoot = mesaNVKCacheRoot.standardizedFileURL
        self.legacyMesaCacheRoots = legacyMesaCacheRoots.map(\.standardizedFileURL)
        self.vkd3dCacheRoot = vkd3dCacheRoot.standardizedFileURL
        self.vkd3dNVKCacheRoot = vkd3dNVKCacheRoot.standardizedFileURL
        self.prefixRoots = prefixRoots.map(\.standardizedFileURL)
        self.extraDXVKCacheDirs = extraDXVKCacheDirs.map(\.standardizedFileURL)
        self.d3dMetalCacheRoot = d3dMetalCacheRoot.standardizedFileURL
    }
}

public enum ShaderCacheManager {
    public static let currentAirconvVersion = 138

    public static func defaultMesaCacheRoot(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory
            .appendingPathComponent("Library/Caches/Vulmet/mesa-shader-cache", isDirectory: true)
            .standardizedFileURL
    }

    /// Dedicated Mesa shader cache directory for NVIDIA NVK, isolated from AccelVK RADV
    /// and host NVMTLDriver caches.
    public static func defaultNVKMesaCacheRoot(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory
            .appendingPathComponent("Library/Caches/Vulmet/mesa-shader-cache-nvk", isDirectory: true)
            .standardizedFileURL
    }

    public static func legacyMesaCacheRoots(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        [
            homeDirectory
                .appendingPathComponent(".cache/mesa_shader_cache", isDirectory: true)
                .standardizedFileURL,
            homeDirectory
                .appendingPathComponent(".cache/radv_builtin_shaders", isDirectory: true)
                .standardizedFileURL,
        ]
    }

    public static func defaultVKD3DCacheRoot(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory
            .appendingPathComponent("Library/Caches/Vulmet/vkd3d-proton", isDirectory: true)
            .standardizedFileURL
    }

    /// Dedicated vkd3d-proton shader cache directory for NVIDIA NVK.
    public static func defaultNVKVKD3DCacheRoot(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory
            .appendingPathComponent("Library/Caches/Vulmet/vkd3d-proton-nvk", isDirectory: true)
            .standardizedFileURL
    }

    public static func defaultD3DMetalCacheRoot(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory
            .appendingPathComponent("Library/Caches/Vulmet/shaders", isDirectory: true)
            .standardizedFileURL
    }

    public static func defaultCacheRoot() -> URL {
        defaultD3DMetalCacheRoot()
    }

    public static func validateExeName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0") else {
            throw ShaderCacheError.invalidExecutableName(raw)
        }
        return trimmed
    }

    public static func scan(
        cacheRoot: URL = defaultCacheRoot(),
        exeFilter: String? = nil,
        airconvVersion: Int = currentAirconvVersion
    ) -> NativeCacheSnapshot {
        let fm = FileManager.default
        let stdRoot = cacheRoot.standardizedFileURL
        var isRootDir: ObjCBool = false
        let exists = fm.fileExists(atPath: stdRoot.path, isDirectory: &isRootDir) && isRootDir.boolValue
        var entries: [NativeCacheEntry] = []

        if exists {
            if let exeFilter, !exeFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let safeExe = try? validateExeName(exeFilter) {
                    let target = stdRoot.appendingPathComponent(safeExe, isDirectory: true)
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: target.path, isDirectory: &isDir), isDir.boolValue {
                        entries.append(inspectEntry(name: safeExe, dir: target, airconvVersion: airconvVersion))
                    }
                }
            } else if let children = try? fm.contentsOfDirectory(
                at: stdRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue else { continue }
                    entries.append(inspectEntry(name: child.lastPathComponent, dir: child, airconvVersion: airconvVersion))
                }
            }
        }

        let totalBytes = entries.reduce(UInt64(0)) { $0 + $1.totalBytes }
        return NativeCacheSnapshot(
            cacheRoot: stdRoot.path,
            exists: exists,
            airconvVersion: airconvVersion,
            entries: entries,
            totalBytes: totalBytes
        )
    }

    public static func clean(
        cacheRoot: URL = defaultCacheRoot(),
        exe: String?,
        staleOnly: Bool,
        all: Bool,
        airconvVersion: Int = currentAirconvVersion
    ) throws -> ShaderCacheCleanResult {
        guard all || staleOnly || (exe != nil && !exe!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) else {
            throw ShaderCacheError.missingCleanScope
        }
        let validatedExe = try exe.flatMap { s -> String? in
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : try validateExeName(t)
        }

        let fm = FileManager.default
        let snapshot = scan(cacheRoot: cacheRoot, exeFilter: validatedExe, airconvVersion: airconvVersion)
        var removedCount = 0
        var freedBytes: UInt64 = 0

        for entry in snapshot.entries {
            let dirURL = URL(fileURLWithPath: entry.path, isDirectory: true)
            guard fm.fileExists(atPath: dirURL.path) else { continue }

            if staleOnly {
                for stale in entry.staleFiles {
                    let fileURL = dirURL.appendingPathComponent(stale.name)
                    if fm.fileExists(atPath: fileURL.path) {
                        try? fm.removeItem(at: fileURL)
                        removedCount += 1
                        freedBytes += stale.size
                    }
                }
                for gdir in entry.gpuarchiverDirs {
                    let gURL = URL(fileURLWithPath: gdir, isDirectory: true)
                    if fm.fileExists(atPath: gURL.path) {
                        freedBytes += directorySize(at: gURL)
                        try? fm.removeItem(at: gURL)
                        removedCount += 1
                    }
                }
            } else {
                if let children = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: []) {
                    for child in children {
                        if child.lastPathComponent == "mullion.lock" {
                            continue
                        }
                        freedBytes += itemSize(at: child)
                        try fm.removeItem(at: child)
                        removedCount += 1
                    }
                }
                if let remaining = try? fm.contentsOfDirectory(atPath: dirURL.path), remaining.isEmpty {
                    try? fm.removeItem(at: dirURL)
                }
            }
        }

        return ShaderCacheCleanResult(removedCount: removedCount, freedBytes: freedBytes)
    }

    public static func exportCache(
        cacheRoot: URL = defaultCacheRoot(),
        exe: String,
        destinationURL: URL
    ) throws -> ShaderCacheExportResult {
        let safeExe = try validateExeName(exe)
        let fm = FileManager.default
        let srcDir = cacheRoot.standardizedFileURL.appendingPathComponent(safeExe, isDirectory: true)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: srcDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw ShaderCacheError.sourceDirectoryMissing(srcDir.path)
        }

        let items = (try? fm.contentsOfDirectory(
            at: srcDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        let filesToExport = items
            .filter { url in
                let vals = try? url.resourceValues(forKeys: [.isRegularFileKey])
                guard vals?.isRegularFile == true else { return false }
                return isAllowedCacheFileName(url.lastPathComponent)
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        guard !filesToExport.isEmpty else {
            throw ShaderCacheError.noCacheFilesToExport(srcDir.path)
        }

        let stageDir = fm.temporaryDirectory.appendingPathComponent("vulmet-cache-export-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stageDir) }

        var names: [String] = []
        for file in filesToExport {
            let name = file.lastPathComponent
            try fm.copyItem(at: file, to: stageDir.appendingPathComponent(name))
            names.append(name)
        }

        let dstURL = destinationURL.standardizedFileURL
        try fm.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: dstURL.path) {
            try fm.removeItem(at: dstURL)
        }

        var tarArgs = ["-czf", dstURL.path, "-C", stageDir.path]
        tarArgs.append(contentsOf: names)
        let res = runTar(arguments: tarArgs)
        guard res.exitCode == 0 else {
            throw ShaderCacheError.tarFailed(res.stderr.isEmpty ? "exit \(res.exitCode)" : res.stderr)
        }

        let archiveSize = UInt64(((try? fm.attributesOfItem(atPath: dstURL.path)[.size] as? NSNumber)?.uint64Value) ?? 0)
        return ShaderCacheExportResult(
            destinationPath: dstURL.path,
            exportedFiles: names,
            archiveBytes: archiveSize
        )
    }

    public static func importCache(
        cacheRoot: URL = defaultCacheRoot(),
        archiveURL: URL,
        exe: String
    ) throws -> ShaderCacheImportResult {
        let safeExe = try validateExeName(exe)
        let fm = FileManager.default
        let srcArchive = archiveURL.standardizedFileURL
        guard fm.fileExists(atPath: srcArchive.path) else {
            throw ShaderCacheError.archiveNotFound(srcArchive.path)
        }

        // 1. Inspect archive table of contents verbosely to reject symlinks, devices, and traversal paths.
        let listRes = runTar(arguments: ["-tzf", srcArchive.path])
        guard listRes.exitCode == 0 else {
            throw ShaderCacheError.tarFailed(listRes.stderr.isEmpty ? "tar -tzf exit \(listRes.exitCode)" : listRes.stderr)
        }
        let rawMembers = listRes.stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !rawMembers.isEmpty else {
            throw ShaderCacheError.unsafeArchiveMember("(empty archive)")
        }

        let verboseRes = runTar(arguments: ["-tvzf", srcArchive.path])
        guard verboseRes.exitCode == 0 else {
            throw ShaderCacheError.tarFailed(verboseRes.stderr.isEmpty ? "tar -tvzf exit \(verboseRes.exitCode)" : verboseRes.stderr)
        }
        for line in verboseRes.stdout.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            // Regular file lines in `tar -tv` start with '-' (reject 'l' symlink, 'd' dir, 'h' hardlink, 'b'/'c' dev).
            guard trimmed.hasPrefix("-") else {
                throw ShaderCacheError.unsafeArchiveMember(trimmed)
            }
        }

        var validatedNames: [String] = []
        for raw in rawMembers {
            let normalized = try sanitizeArchiveMemberPath(raw)
            guard isAllowedCacheFileName(normalized) else {
                throw ShaderCacheError.unsafeArchiveMember(raw)
            }
            validatedNames.append(normalized)
        }

        // 2. Extract into isolated staging directory and verify regular files before installing.
        let stageDir = fm.temporaryDirectory.appendingPathComponent("vulmet-cache-import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stageDir) }

        let extractRes = runTar(arguments: ["-xzf", srcArchive.path, "-C", stageDir.path, "--no-same-owner"])
        guard extractRes.exitCode == 0 else {
            throw ShaderCacheError.tarFailed(extractRes.stderr.isEmpty ? "tar -xzf exit \(extractRes.exitCode)" : extractRes.stderr)
        }

        let targetDir = cacheRoot.standardizedFileURL.appendingPathComponent(safeExe, isDirectory: true)
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

        var imported: [String] = []
        for name in validatedNames {
            let extracted = stageDir.appendingPathComponent(name)
            let vals = try? extracted.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard vals?.isRegularFile == true, vals?.isSymbolicLink != true else {
                throw ShaderCacheError.unsafeArchiveMember(name)
            }
            let dest = targetDir.appendingPathComponent(name)
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.moveItem(at: extracted, to: dest)
            imported.append(name)
        }

        return ShaderCacheImportResult(
            targetDirectory: targetDir.path,
            importedFiles: imported
        )
    }

    public static func sanitizeArchiveMemberPath(_ raw: String) throws -> String {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.hasPrefix("./") {
            candidate = String(candidate.dropFirst(2))
        }
        guard !candidate.isEmpty,
              !candidate.hasPrefix("/"),
              !candidate.hasSuffix("/"),
              !candidate.contains(".."),
              !candidate.contains("/"),
              !candidate.contains("\\"),
              !candidate.contains("\0") else {
            throw ShaderCacheError.unsafeArchiveMember(raw)
        }
        return candidate
    }

    public static func isAllowedCacheFileName(_ name: String) -> Bool {
        let low = name.lowercased()
        if low == "mullion.lock" { return false }
        if low.hasPrefix("shaders_") && (low.contains(".db") || low.hasSuffix(".cache")) {
            return true
        }
        if low.hasPrefix("pipelines_") && low.hasSuffix(".metallib") {
            return true
        }
        let ext = URL(fileURLWithPath: low).pathExtension
        return ext == "db" || ext == "metallib" || ext == "cache" || ext == "dxvk-cache"
    }

    private static func inspectEntry(name: String, dir: URL, airconvVersion: Int) -> NativeCacheEntry {
        let fm = FileManager.default
        let currentDBPrefix = "shaders_310.v\(airconvVersion).db"
        let currentPipePrefix = "pipelines_310_v\(airconvVersion)_"

        var dbs: [NativeCacheFileItem] = []
        var libs: [NativeCacheFileItem] = []
        var stale: [NativeCacheFileItem] = []
        var gpuarchiverDirs: [String] = []
        var metalBytes: UInt64 = 0
        var totalBytes: UInt64 = 0

        if let children = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let cname = child.lastPathComponent
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
                if cname == "com.apple.metal" && vals?.isDirectory == true {
                    if let subEnum = fm.enumerator(
                        at: child,
                        includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
                    ) {
                        for case let sub as URL in subEnum {
                            let svals = try? sub.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
                            if svals?.isDirectory == true && sub.lastPathComponent.hasPrefix("gpuarchiver-") {
                                gpuarchiverDirs.append(sub.path)
                            } else if svals?.isRegularFile == true && svals?.isSymbolicLink != true {
                                metalBytes += UInt64(max(0, svals?.fileSize ?? 0))
                            }
                        }
                    }
                    totalBytes += metalBytes
                } else if vals?.isRegularFile == true {
                    let sz = UInt64(max(0, vals?.fileSize ?? 0))
                    totalBytes += sz
                    if cname.hasPrefix(currentDBPrefix) {
                        dbs.append(NativeCacheFileItem(name: cname, size: sz))
                    } else if cname.hasPrefix(currentPipePrefix) && cname.hasSuffix(".metallib") {
                        libs.append(NativeCacheFileItem(name: cname, size: sz))
                    } else if (cname.hasPrefix("shaders_") && cname.contains(".db"))
                        || (cname.hasPrefix("pipelines_") && cname.hasSuffix(".metallib")) {
                        stale.append(NativeCacheFileItem(name: cname, size: sz))
                    } else {
                        let ext = child.pathExtension.lowercased()
                        if ext == "metallib" {
                            libs.append(NativeCacheFileItem(name: cname, size: sz))
                        } else if ext == "db" || ext == "cache" || ext == "dxvk-cache" {
                            dbs.append(NativeCacheFileItem(name: cname, size: sz))
                        }
                    }
                } else if vals?.isDirectory == true {
                    let subBytes = directorySize(at: child)
                    totalBytes += subBytes
                }
            }
        }

        return NativeCacheEntry(
            name: name,
            path: dir.path,
            dbFiles: dbs,
            metallibs: libs,
            staleFiles: stale,
            gpuarchiverDirs: gpuarchiverDirs,
            comAppleMetalBytes: metalBytes,
            totalBytes: totalBytes
        )
    }

    private static func itemSize(at url: URL) -> UInt64 {
        let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
        if vals?.isSymbolicLink == true { return 0 }
        if vals?.isDirectory == true {
            return directorySize(at: url)
        }
        return UInt64(max(0, vals?.fileSize ?? 0))
    }

    private static func directorySize(at url: URL) -> UInt64 {
        directoryStats(at: url).totalBytes
    }

    // MARK: - Unified Multi-Engine Shader Cache Inventory & Cleanup

    private static let skippedDXVKScanDirectoryNames: Set<String> = [
        "dosdevices",
        "node_modules",
        ".git",
        "__macosx",
        "paks",
        "movies",
        "videos",
        "audio",
        "sounds",
        "textures",
        "streamingassets",
        "logs",
        "crashpad",
        "temp",
        "tmp",
        "winsxs",
        "installer",
        "assembly",
        "microsoft.net",
    ]

    private static let maxDXVKScanDepth = 10

    public static func scanInventory(config: ShaderCacheScanConfig = ShaderCacheScanConfig()) -> ShaderCacheInventory {
        let mesa = scanMesaRADVCache(config: config)
        let mesaNVK = scanMesaNVKCache(config: config)
        let vkd3d = scanVKD3DCache(config: config)
        let dxvk = scanDXVKCaches(config: config)
        let d3dMetal = scanD3DMetalCache(config: config)

        var categories: [ShaderCacheCategorySummary] = [mesa, vkd3d, dxvk]
        if let mesaNVK {
            categories.insert(mesaNVK, at: 1)
        }
        if let d3dMetal {
            categories.append(d3dMetal)
        }

        let totalBytes = categories.reduce(UInt64(0)) { $0 + $1.totalBytes }
        let totalEntries = categories.reduce(0) { $0 + $1.entries.count }
        let totalFiles = categories.reduce(0) { $0 + $1.totalFileCount }
        return ShaderCacheInventory(
            categories: categories,
            totalBytes: totalBytes,
            totalEntryCount: totalEntries,
            totalFileCount: totalFiles
        )
    }

    @discardableResult
    public static func cleanEntry(
        _ item: ShaderCacheItem,
        config: ShaderCacheScanConfig = ShaderCacheScanConfig()
    ) throws -> ShaderCacheCleanResult {
        let fm = FileManager.default
        let allowedRoots = allowedCleanRoots(for: item.category, config: config)
        let targets = item.associatedPaths.isEmpty ? [item.path] : item.associatedPaths

        var removedCount = 0
        var freedBytes: UInt64 = 0

        for rawPath in targets {
            let url = URL(fileURLWithPath: rawPath).standardizedFileURL
            guard isSafeCleanTarget(url, allowedRoots: allowedRoots) else {
                throw ShaderCacheError.unsafeCleanTarget(rawPath)
            }
            guard fm.fileExists(atPath: url.path) else { continue }
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
            if vals?.isSymbolicLink == true {
                throw ShaderCacheError.unsafeCleanTarget(rawPath)
            }

            if item.isDirectory && vals?.isDirectory == true {
                let result = try cleanDirectoryContents(
                    at: url,
                    preserveLockFiles: item.category == .d3dMetal,
                    removeEmptyDirectory: item.isLegacy || item.category == .d3dMetal || url != config.mesaCacheRoot
                )
                removedCount += result.removedCount
                freedBytes += result.freedBytes
            } else if vals?.isDirectory == true {
                let stats = directoryStats(at: url)
                try fm.removeItem(at: url)
                removedCount += max(1, stats.fileCount)
                freedBytes += stats.totalBytes
            } else {
                let sz = UInt64(max(0, vals?.fileSize ?? 0))
                try fm.removeItem(at: url)
                removedCount += 1
                freedBytes += sz
            }
        }

        if item.category == .d3dMetal {
            removeDirectoryIfEmpty(config.d3dMetalCacheRoot)
        } else if item.category == .mesaNVK {
            removeDirectoryIfEmpty(config.mesaNVKCacheRoot)
        }
        return ShaderCacheCleanResult(removedCount: removedCount, freedBytes: freedBytes)
    }

    @discardableResult
    public static func cleanCategory(
        _ category: ShaderCacheCategory,
        config: ShaderCacheScanConfig = ShaderCacheScanConfig()
    ) throws -> ShaderCacheCleanResult {
        let inventory = scanInventory(config: config)
        guard let summary = inventory.summary(for: category) else {
            return ShaderCacheCleanResult(removedCount: 0, freedBytes: 0)
        }
        var removedCount = 0
        var freedBytes: UInt64 = 0
        for entry in summary.entries {
            let res = try cleanEntry(entry, config: config)
            removedCount += res.removedCount
            freedBytes += res.freedBytes
        }
        if category == .d3dMetal {
            removeDirectoryIfEmpty(config.d3dMetalCacheRoot)
        } else if category == .mesaNVK {
            removeDirectoryIfEmpty(config.mesaNVKCacheRoot)
        }
        return ShaderCacheCleanResult(removedCount: removedCount, freedBytes: freedBytes)
    }

    @discardableResult
    public static func cleanAll(
        config: ShaderCacheScanConfig = ShaderCacheScanConfig()
    ) throws -> ShaderCacheCleanResult {
        let inventory = scanInventory(config: config)
        var removedCount = 0
        var freedBytes: UInt64 = 0
        for cat in inventory.categories {
            for entry in cat.entries {
                let res = try cleanEntry(entry, config: config)
                removedCount += res.removedCount
                freedBytes += res.freedBytes
            }
        }
        removeDirectoryIfEmpty(config.d3dMetalCacheRoot)
        removeDirectoryIfEmpty(config.mesaNVKCacheRoot)
        return ShaderCacheCleanResult(removedCount: removedCount, freedBytes: freedBytes)
    }

    private static func scanMesaNVKCache(config: ShaderCacheScanConfig) -> ShaderCacheCategorySummary? {
        let fm = FileManager.default
        let root = config.mesaNVKCacheRoot
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        let stats = directoryStats(at: root)
        guard stats.fileCount > 0 || stats.totalBytes > 0 else {
            return nil
        }
        let entry = ShaderCacheItem(
            id: "mesa_nvk:\(root.path)",
            category: .mesaNVK,
            name: root.lastPathComponent,
            path: root.path,
            isDirectory: true,
            isLegacy: false,
            detailNote: "NVIDIA NVK Mesa Shader Cache",
            fileCount: stats.fileCount,
            sizeBytes: stats.totalBytes
        )
        return ShaderCacheCategorySummary(
            category: .mesaNVK,
            primaryPath: root.path,
            scannedPaths: [root.path],
            exists: true,
            entries: [entry],
            totalBytes: stats.totalBytes,
            totalFileCount: stats.fileCount
        )
    }

    private static func scanMesaRADVCache(config: ShaderCacheScanConfig) -> ShaderCacheCategorySummary {
        let fm = FileManager.default
        var candidates: [(url: URL, isLegacy: Bool)] = [(config.mesaCacheRoot, false)]
        var seen = Set<String>([config.mesaCacheRoot.path])
        for legacy in config.legacyMesaCacheRoots {
            let std = legacy.standardizedFileURL
            if seen.insert(std.path).inserted {
                candidates.append((std, true))
            }
        }

        var entries: [ShaderCacheItem] = []
        var anyExists = false
        for candidate in candidates {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: candidate.url.path, isDirectory: &isDir),
                  isDir.boolValue,
                  !isSymbolicLink(at: candidate.url) else {
                continue
            }
            anyExists = true
            let stats = directoryStats(at: candidate.url)
            guard stats.fileCount > 0 || stats.totalBytes > 0 else { continue }
            let label: String
            if !candidate.isLegacy {
                label = "Vulmet 统一缓存 (mesa-shader-cache)"
            } else if candidate.url.lastPathComponent == "radv_builtin_shaders" {
                label = "RADV 内置着色器 (radv_builtin_shaders)"
            } else {
                label = "旧默认缓存 (\(candidate.url.lastPathComponent))"
            }
            entries.append(ShaderCacheItem(
                category: .mesaRADV,
                name: label,
                path: candidate.url.path,
                associatedPaths: [candidate.url.path],
                isDirectory: true,
                isLegacy: candidate.isLegacy,
                detailNote: candidate.isLegacy ? "Legacy Mesa default path" : "MESA_SHADER_CACHE_DIR (12G)",
                fileCount: stats.fileCount,
                sizeBytes: stats.totalBytes
            ))
        }

        let totalBytes = entries.reduce(UInt64(0)) { $0 + $1.sizeBytes }
        let totalFiles = entries.reduce(0) { $0 + $1.fileCount }
        return ShaderCacheCategorySummary(
            category: .mesaRADV,
            primaryPath: config.mesaCacheRoot.path,
            scannedPaths: candidates.map(\.url.path),
            exists: anyExists,
            entries: entries,
            totalBytes: totalBytes,
            totalFileCount: totalFiles
        )
    }

    private static func scanVKD3DCache(config: ShaderCacheScanConfig) -> ShaderCacheCategorySummary {
        let fm = FileManager.default
        let root = config.vkd3dCacheRoot
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: root.path, isDirectory: &isDir)
            && isDir.boolValue
            && !isSymbolicLink(at: root)

        var entries: [ShaderCacheItem] = []
        if exists,
           let children = try? fm.contentsOfDirectory(
               at: root,
               includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
               options: [.skipsHiddenFiles]
           ) {
            struct GroupedFile {
                var displayName: String
                var primaryPath: String
                var paths: [String]
                var totalBytes: UInt64
            }
            var grouped: [String: GroupedFile] = [:]
            var dirEntries: [ShaderCacheItem] = []

            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                if vals?.isSymbolicLink == true { continue }
                let name = child.lastPathComponent
                if name == ".DS_Store" { continue }

                if vals?.isDirectory == true {
                    let stats = directoryStats(at: child)
                    if stats.fileCount > 0 || stats.totalBytes > 0 {
                        dirEntries.append(ShaderCacheItem(
                            category: .vkd3dProton,
                            name: name,
                            path: child.path,
                            associatedPaths: [child.path],
                            isDirectory: true,
                            fileCount: stats.fileCount,
                            sizeBytes: stats.totalBytes
                        ))
                    }
                    continue
                }
                guard vals?.isRegularFile == true else { continue }
                let sz = UInt64(max(0, vals?.fileSize ?? 0))
                let groupKey = vkd3dCacheGroupKey(for: name)
                if var existing = grouped[groupKey] {
                    existing.paths.append(child.path)
                    existing.totalBytes += sz
                    if name.lowercased().hasSuffix(".cache") && !existing.primaryPath.lowercased().hasSuffix(".cache") {
                        existing.primaryPath = child.path
                    }
                    grouped[groupKey] = existing
                } else {
                    grouped[groupKey] = GroupedFile(
                        displayName: groupKey,
                        primaryPath: child.path,
                        paths: [child.path],
                        totalBytes: sz
                    )
                }
            }

            let fileEntries = grouped.values
                .sorted { lhs, rhs in
                    if lhs.totalBytes != rhs.totalBytes { return lhs.totalBytes > rhs.totalBytes }
                    return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
                }
                .map { group in
                    ShaderCacheItem(
                        category: .vkd3dProton,
                        name: group.displayName,
                        path: group.primaryPath,
                        associatedPaths: group.paths.sorted(),
                        isDirectory: false,
                        fileCount: group.paths.count,
                        sizeBytes: group.totalBytes
                    )
                }
            entries = fileEntries + dirEntries
        }

        let totalBytes = entries.reduce(UInt64(0)) { $0 + $1.sizeBytes }
        let totalFiles = entries.reduce(0) { $0 + $1.fileCount }
        return ShaderCacheCategorySummary(
            category: .vkd3dProton,
            primaryPath: root.path,
            scannedPaths: [root.path],
            exists: exists,
            entries: entries,
            totalBytes: totalBytes,
            totalFileCount: totalFiles
        )
    }

    private static func vkd3dCacheGroupKey(for filename: String) -> String {
        let lower = filename.lowercased()
        var stem = filename
        if lower.hasPrefix("vkd3d-proton.") {
            stem = String(stem.dropFirst("vkd3d-proton.".count))
        }
        let lowerStem = stem.lowercased()
        if lowerStem.hasSuffix(".cache.write") {
            stem = String(stem.dropLast(".cache.write".count))
        } else if lowerStem.hasSuffix(".vkd3d-proton.cache") {
            stem = String(stem.dropLast(".vkd3d-proton.cache".count))
        } else if lowerStem.hasSuffix(".cache") {
            stem = String(stem.dropLast(".cache".count))
        }
        let trimmed = stem.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return trimmed.isEmpty ? filename : trimmed
    }

    private static func scanDXVKCaches(config: ShaderCacheScanConfig) -> ShaderCacheCategorySummary {
        let fm = FileManager.default
        var roots: [(url: URL, containerName: String?)] = []
        var seenRoots = Set<String>()

        for prefix in config.prefixRoots {
            let std = prefix.standardizedFileURL
            guard !std.path.contains("/Applications/CrossOver.app") else { continue }
            if seenRoots.insert(std.path).inserted {
                roots.append((std, std.lastPathComponent))
            }
        }
        for extra in config.extraDXVKCacheDirs {
            let std = extra.standardizedFileURL
            guard !std.path.contains("/Applications/CrossOver.app") else { continue }
            if seenRoots.insert(std.path).inserted {
                roots.append((std, nil))
            }
        }

        var entries: [ShaderCacheItem] = []
        var seenFiles = Set<String>()

        for (rootURL, containerName) in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: rootURL.path, isDirectory: &isDir),
                  isDir.boolValue,
                  !isSymbolicLink(at: rootURL) else {
                continue
            }
            let baseDepth = rootURL.pathComponents.count
            guard let en = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [.skipsPackageDescendants]
            ) else {
                continue
            }

            for case let url as URL in en {
                let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                if vals?.isSymbolicLink == true {
                    en.skipDescendants()
                    continue
                }
                let depth = url.pathComponents.count - baseDepth
                if vals?.isDirectory == true {
                    let lowName = url.lastPathComponent.lowercased()
                    if depth >= maxDXVKScanDepth || skippedDXVKScanDirectoryNames.contains(lowName) {
                        en.skipDescendants()
                    }
                    continue
                }
                guard vals?.isRegularFile == true else { continue }
                let fname = url.lastPathComponent
                guard fname.lowercased().hasSuffix(".dxvk-cache") else { continue }
                let stdFile = url.standardizedFileURL
                guard seenFiles.insert(stdFile.path).inserted else { continue }
                let sz = UInt64(max(0, vals?.fileSize ?? 0))
                entries.append(ShaderCacheItem(
                    category: .dxvk,
                    name: fname,
                    path: stdFile.path,
                    associatedPaths: [stdFile.path],
                    isDirectory: false,
                    containerName: containerName,
                    fileCount: 1,
                    sizeBytes: sz
                ))
            }
        }

        entries.sort { lhs, rhs in
            if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let totalBytes = entries.reduce(UInt64(0)) { $0 + $1.sizeBytes }
        let totalFiles = entries.reduce(0) { $0 + $1.fileCount }
        let primaryPath: String
        if let firstPrefix = roots.first?.url {
            primaryPath = firstPrefix.deletingLastPathComponent().path
        } else {
            primaryPath = VulmetPaths.supportDirectory()
                .appendingPathComponent("Prefixes", isDirectory: true)
                .path
        }

        return ShaderCacheCategorySummary(
            category: .dxvk,
            primaryPath: primaryPath,
            scannedPaths: roots.map(\.url.path),
            exists: !roots.isEmpty,
            entries: entries,
            totalBytes: totalBytes,
            totalFileCount: totalFiles
        )
    }

    /// Scans D3DMetal / AIRCONV caches without hardcoding an AIRCONV version.
    /// Returns `nil` when `d3dMetalCacheRoot` does not exist or contains no cache entries.
    private static func scanD3DMetalCache(config: ShaderCacheScanConfig) -> ShaderCacheCategorySummary? {
        let fm = FileManager.default
        let root = config.d3dMetalCacheRoot
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir),
              isDir.boolValue,
              !isSymbolicLink(at: root) else {
            return nil
        }

        var entries: [ShaderCacheItem] = []
        if let children = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                if vals?.isSymbolicLink == true { continue }
                let name = child.lastPathComponent
                if name == ".DS_Store" { continue }

                if vals?.isDirectory == true {
                    let stats = directoryStats(at: child, ignoreFileNames: ["mullion.lock"])
                    guard stats.fileCount > 0 || stats.totalBytes > 0 else { continue }
                    let hasExportable = ((try? fm.contentsOfDirectory(
                        at: child,
                        includingPropertiesForKeys: [.isRegularFileKey],
                        options: [.skipsHiddenFiles]
                    )) ?? []).contains { file in
                        let fvals = try? file.resourceValues(forKeys: [.isRegularFileKey])
                        return fvals?.isRegularFile == true && isAllowedCacheFileName(file.lastPathComponent)
                    }
                    entries.append(ShaderCacheItem(
                        category: .d3dMetal,
                        name: name,
                        path: child.path,
                        associatedPaths: [child.path],
                        isDirectory: true,
                        fileCount: stats.fileCount,
                        sizeBytes: stats.totalBytes,
                        canExportArchive: hasExportable
                    ))
                } else if vals?.isRegularFile == true && name != "mullion.lock" {
                    let sz = UInt64(max(0, vals?.fileSize ?? 0))
                    entries.append(ShaderCacheItem(
                        category: .d3dMetal,
                        name: name,
                        path: child.path,
                        associatedPaths: [child.path],
                        isDirectory: false,
                        fileCount: 1,
                        sizeBytes: sz
                    ))
                }
            }
        }

        guard !entries.isEmpty else {
            return nil
        }

        entries.sort { lhs, rhs in
            if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        let totalBytes = entries.reduce(UInt64(0)) { $0 + $1.sizeBytes }
        let totalFiles = entries.reduce(0) { $0 + $1.fileCount }
        return ShaderCacheCategorySummary(
            category: .d3dMetal,
            primaryPath: root.path,
            scannedPaths: [root.path],
            exists: true,
            entries: entries,
            totalBytes: totalBytes,
            totalFileCount: totalFiles
        )
    }

    private static func allowedCleanRoots(
        for category: ShaderCacheCategory,
        config: ShaderCacheScanConfig
    ) -> [URL] {
        switch category {
        case .mesaRADV:
            return [config.mesaCacheRoot] + config.legacyMesaCacheRoots
        case .mesaNVK:
            return [config.mesaNVKCacheRoot]
        case .vkd3dProton:
            return [config.vkd3dCacheRoot, config.vkd3dNVKCacheRoot]
        case .dxvk:
            return config.prefixRoots + config.extraDXVKCacheDirs
        case .d3dMetal:
            return [config.d3dMetalCacheRoot]
        }
    }

    private static func isSafeCleanTarget(_ target: URL, allowedRoots: [URL]) -> Bool {
        let stdTarget = target.standardizedFileURL.path
        guard !stdTarget.isEmpty,
              stdTarget != "/",
              !stdTarget.contains("/Applications/CrossOver.app") else {
            return false
        }
        for root in allowedRoots {
            let stdRoot = root.standardizedFileURL.path
            guard !stdRoot.isEmpty, stdRoot != "/" else { continue }
            if stdTarget == stdRoot || stdTarget.hasPrefix(stdRoot + "/") {
                return true
            }
        }
        return false
    }

    private static func isSymbolicLink(at url: URL) -> Bool {
        let vals = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
        return vals?.isSymbolicLink == true
    }

    private static func cleanDirectoryContents(
        at dirURL: URL,
        preserveLockFiles: Bool,
        removeEmptyDirectory: Bool
    ) throws -> ShaderCacheCleanResult {
        let fm = FileManager.default
        var removedCount = 0
        var freedBytes: UInt64 = 0

        if let children = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: []) {
            for child in children {
                if preserveLockFiles && child.lastPathComponent == "mullion.lock" {
                    continue
                }
                let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
                if vals?.isSymbolicLink == true {
                    try fm.removeItem(at: child)
                    removedCount += 1
                    continue
                }
                if vals?.isDirectory == true {
                    let stats = directoryStats(at: child)
                    try fm.removeItem(at: child)
                    removedCount += max(1, stats.fileCount)
                    freedBytes += stats.totalBytes
                } else {
                    let sz = UInt64(max(0, vals?.fileSize ?? 0))
                    try fm.removeItem(at: child)
                    removedCount += 1
                    freedBytes += sz
                }
            }
        }

        if removeEmptyDirectory {
            removeDirectoryIfEmpty(dirURL)
        }
        return ShaderCacheCleanResult(removedCount: removedCount, freedBytes: freedBytes)
    }

    private static func removeDirectoryIfEmpty(_ dirURL: URL) {
        let fm = FileManager.default
        if let remaining = try? fm.contentsOfDirectory(atPath: dirURL.path), remaining.isEmpty {
            try? fm.removeItem(at: dirURL)
        }
    }

    private static func directoryStats(
        at url: URL,
        ignoreFileNames: Set<String> = []
    ) -> (fileCount: Int, totalBytes: UInt64) {
        var fileCount = 0
        var sum: UInt64 = 0
        if let en = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        ) {
            for case let file as URL in en {
                let vals = try? file.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                if vals?.isSymbolicLink == true {
                    if vals?.isDirectory == true {
                        en.skipDescendants()
                    }
                    continue
                }
                if vals?.isRegularFile == true {
                    if ignoreFileNames.contains(file.lastPathComponent) {
                        continue
                    }
                    fileCount += 1
                    sum += UInt64(max(0, vals?.fileSize ?? 0))
                }
            }
        }
        return (fileCount, sum)
    }

    private static func runTar(arguments: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        proc.arguments = arguments
        proc.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            return (1, "", error.localizedDescription)
        }
        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        proc.waitUntilExit()
        group.wait()
        return (
            proc.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }
}
