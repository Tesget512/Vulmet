import Foundation

public enum ExternalPrefixError: LocalizedError, Equatable {
    case notFound(String)
    case notADirectory(String)
    case notAValidWinePrefix(String)
    case protectedPath(String)
    case alreadyManaged(String)
    case invalidRenameName(String)
    case destinationAlreadyExists(String)
    case renameFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let path):
            return "Directory does not exist: \(path)"
        case .notADirectory(let path):
            return "Path is not a directory: \(path)"
        case .notAValidWinePrefix(let path):
            return "Selected folder is not a valid Wine Prefix (missing drive_c or system.reg): \(path)"
        case .protectedPath(let path):
            return "Refusing to mount or modify protected path: \(path)"
        case .alreadyManaged(let path):
            return "This container is already inside Vulmet's managed Prefixes directory: \(path)"
        case .invalidRenameName(let name):
            return "Invalid container name: '\(name)'"
        case .destinationAlreadyExists(let path):
            return "A container already exists at: \(path)"
        case .renameFailed(let detail):
            return "Failed to rename container: \(detail)"
        }
    }
}

public enum ExternalPrefixRegistry {
    public static func defaultRegistryURL(supportDir: URL = VulmetPaths.supportDirectory()) -> URL {
        supportDir.appendingPathComponent("external-prefixes.json")
    }

    public static func normalizePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var path = URL(fileURLWithPath: trimmed)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    public static func isExternalPrefix(_ prefixPath: String, managedPrefixesRoot: String) -> Bool {
        let normPrefix = normalizePath(prefixPath)
        let normManaged = normalizePath(managedPrefixesRoot)
        guard !normPrefix.isEmpty, !normManaged.isEmpty else { return false }
        return !normPrefix.hasPrefix(normManaged + "/") && normPrefix != normManaged
    }

    public static func validateExternalPrefix(
        at rawPath: String,
        managedPrefixesRoot: String? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ExternalPrefixError.notFound(rawPath)
        }
        let validated = try WineRegistryEditor.validatePrefixRoot(trimmed)
        let resolved = validated.resolvingSymlinksInPath()

        if resolved.path.contains("/Applications/CrossOver.app")
            || resolved.path.contains("/Library/Application Support/CrossOver/Bottles") {
            throw ExternalPrefixError.protectedPath(resolved.path)
        }

        if let managedPrefixesRoot,
           !isExternalPrefix(resolved.path, managedPrefixesRoot: managedPrefixesRoot) {
            throw ExternalPrefixError.alreadyManaged(resolved.path)
        }

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: resolved.path, isDirectory: &isDir) else {
            throw ExternalPrefixError.notFound(resolved.path)
        }
        guard isDir.boolValue else {
            throw ExternalPrefixError.notADirectory(resolved.path)
        }

        let driveC = resolved.appendingPathComponent("drive_c", isDirectory: true)
        let sysReg = resolved.appendingPathComponent("system.reg")
        let userReg = resolved.appendingPathComponent("user.reg")
        let meta = resolved.appendingPathComponent(".vulmet-prefix.json")
        // Legacy compatibility: recognize prefixes initialized with `.port86-prefix.json`.
        let legacyMeta = resolved.appendingPathComponent(".port86-prefix.json")

        var driveCIsDir: ObjCBool = false
        let hasDriveC = fileManager.fileExists(atPath: driveC.path, isDirectory: &driveCIsDir) && driveCIsDir.boolValue
        let hasRegistry = fileManager.fileExists(atPath: sysReg.path)
            || fileManager.fileExists(atPath: userReg.path)
            || fileManager.fileExists(atPath: meta.path)
            || fileManager.fileExists(atPath: legacyMeta.path)
        guard hasDriveC || hasRegistry else {
            throw ExternalPrefixError.notAValidWinePrefix(resolved.path)
        }

        return resolved
    }

    public static func load(from registryURL: URL, fileManager: FileManager = .default) -> [String] {
        guard fileManager.fileExists(atPath: registryURL.path),
              let data = try? Data(contentsOf: registryURL),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        var seen = Set<String>()
        var out: [String] = []
        for raw in decoded {
            let norm = normalizePath(raw)
            if norm.contains("/Applications/CrossOver.app")
                || norm.contains("/Library/Application Support/CrossOver/Bottles") {
                continue
            }
            guard !norm.isEmpty, seen.insert(norm).inserted else { continue }
            out.append(norm)
        }
        return out
    }

    public static func save(_ paths: [String], to registryURL: URL, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(
            at: registryURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(paths)
        try data.write(to: registryURL, options: .atomic)
    }

    @discardableResult
    public static func mount(
        path: String,
        registryURL: URL,
        managedPrefixesRoot: String? = nil,
        fileManager: FileManager = .default
    ) throws -> [String] {
        let validated = try validateExternalPrefix(
            at: path,
            managedPrefixesRoot: managedPrefixesRoot,
            fileManager: fileManager
        )
        var current = load(from: registryURL, fileManager: fileManager)
        let norm = normalizePath(validated.path)
        if !current.contains(where: { normalizePath($0) == norm }) {
            current.append(norm)
            try save(current, to: registryURL, fileManager: fileManager)
        }
        return current
    }

    /// Unmounts an external prefix by removing it from Vulmet's persisted registry ONLY.
    /// Never deletes, modifies, or trashes the directory on disk.
    @discardableResult
    public static func unmount(
        path: String,
        registryURL: URL,
        fileManager: FileManager = .default
    ) throws -> [String] {
        let target = normalizePath(path)
        var current = load(from: registryURL, fileManager: fileManager)
        let before = current.count
        current.removeAll { normalizePath($0) == target }
        if current.count != before {
            try save(current, to: registryURL, fileManager: fileManager)
        }
        return current
    }

    /// Safely renames a Wine prefix folder within its parent directory and updates metadata
    /// (and the external prefix registry if mounted externally).
    public static func renamePrefix(
        at sourcePath: String,
        toNewName rawNewName: String,
        registryURL: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> String {
        let src = try WineRegistryEditor.validatePrefixRoot(sourcePath).resolvingSymlinksInPath()
        if src.path.contains("/Applications/CrossOver.app")
            || src.path.contains("/Library/Application Support/CrossOver/Bottles") {
            throw ExternalPrefixError.protectedPath(src.path)
        }
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: src.path, isDirectory: &isDir), isDir.boolValue else {
            throw ExternalPrefixError.notFound(src.path)
        }

        let cleanName = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty,
              cleanName != ".",
              cleanName != "..",
              !cleanName.contains("/"),
              !cleanName.contains("\\"),
              !cleanName.contains("\0") else {
            throw ExternalPrefixError.invalidRenameName(rawNewName)
        }

        let dest = src.deletingLastPathComponent()
            .appendingPathComponent(cleanName, isDirectory: true)
            .standardizedFileURL
        guard normalizePath(dest.path) != normalizePath(src.path) else {
            return src.path
        }
        guard !fileManager.fileExists(atPath: dest.path) else {
            throw ExternalPrefixError.destinationAlreadyExists(dest.path)
        }

        do {
            try fileManager.moveItem(at: src, to: dest)
        } catch {
            throw ExternalPrefixError.renameFailed(error.localizedDescription)
        }

        PrefixCloneAndDrives.normalizeClonedSymlinks(source: src, destination: dest)
        WineFontManager.updatePrefixMetadata(root: dest, fields: ["name": cleanName])

        if let registryURL {
            var mounted = load(from: registryURL, fileManager: fileManager)
            let oldNorm = normalizePath(src.path)
            if let idx = mounted.firstIndex(where: { normalizePath($0) == oldNorm }) {
                mounted[idx] = normalizePath(dest.path)
                try? save(mounted, to: registryURL, fileManager: fileManager)
            }
        }

        return dest.path
    }
}
