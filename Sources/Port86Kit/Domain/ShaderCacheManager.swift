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
        case .tarFailed(let msg):
            return "tar operation failed: \(msg)"
        }
    }
}

public enum ShaderCacheManager {
    public static let currentAirconvVersion = 138

    public static func defaultCacheRoot() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Port86/shaders", isDirectory: true)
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

        let stageDir = fm.temporaryDirectory.appendingPathComponent("port86-cache-export-\(UUID().uuidString)", isDirectory: true)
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
        let stageDir = fm.temporaryDirectory.appendingPathComponent("port86-cache-import-\(UUID().uuidString)", isDirectory: true)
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
        var sum: UInt64 = 0
        if let en = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        ) {
            for case let file as URL in en {
                let vals = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                if vals?.isRegularFile == true && vals?.isSymbolicLink != true {
                    sum += UInt64(max(0, vals?.fileSize ?? 0))
                }
            }
        }
        return sum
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
