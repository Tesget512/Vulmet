import Foundation

public struct PrefixDriveEntry: Equatable, Sendable {
    public let letter: String
    public let linkName: String
    public let target: String
    public let resolved: String
    public let isSymlink: Bool
    public let exists: Bool
    public let protected: Bool

    public init(
        letter: String,
        linkName: String,
        target: String,
        resolved: String,
        isSymlink: Bool,
        exists: Bool,
        protected: Bool
    ) {
        self.letter = letter
        self.linkName = linkName
        self.target = target
        self.resolved = resolved
        self.isSymlink = isSymlink
        self.exists = exists
        self.protected = protected
    }
}

public struct PrefixCloneResult: Equatable, Sendable {
    public let source: String
    public let destination: String
    public let cowUsed: Bool
    public let elapsedMs: Int

    public init(source: String, destination: String, cowUsed: Bool, elapsedMs: Int) {
        self.source = source
        self.destination = destination
        self.cowUsed = cowUsed
        self.elapsedMs = elapsedMs
    }
}

public enum PrefixManagementError: LocalizedError, Equatable {
    case sourceNotFound(String)
    case invalidCloneName(String)
    case destinationExists(String)
    case cloneFailed(String)
    case invalidDriveLetter(String)
    case protectedDrive(String)
    case targetDirectoryNotFound(String)
    case nonSymlinkDriveEntry(String)

    public var errorDescription: String? {
        switch self {
        case .sourceNotFound(let path):
            return "Source Wine prefix does not exist: \(path)"
        case .invalidCloneName(let name):
            return "Invalid cloned prefix name: '\(name)'"
        case .destinationExists(let path):
            return "Destination prefix already exists: \(path)"
        case .cloneFailed(let detail):
            return "Failed to clone prefix: \(detail)"
        case .invalidDriveLetter(let letter):
            return "Invalid drive letter '\(letter)'. Expected a single letter A-Z."
        case .protectedDrive(let letter):
            return "Drive \(letter): is protected and cannot be reassigned or removed directly."
        case .targetDirectoryNotFound(let path):
            return "Drive target directory does not exist: \(path)"
        case .nonSymlinkDriveEntry(let path):
            return "Refusing to modify non-symlink drive entry: \(path)"
        }
    }
}

/// Pure-Swift APFS CoW prefix cloning and `dosdevices` drive symlink management.
public enum PrefixCloneAndDrives {
    public static func clonePrefix(
        sourcePath: String,
        newName: String,
        destinationParent: URL? = nil
    ) throws -> PrefixCloneResult {
        let src = try WineRegistryEditor.validatePrefixRoot(sourcePath)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: src.path, isDirectory: &isDir), isDir.boolValue else {
            throw PrefixManagementError.sourceNotFound(src.path)
        }

        let cleanName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty,
              cleanName != ".",
              cleanName != "..",
              !cleanName.contains("/"),
              !cleanName.contains("\\") else {
            throw PrefixManagementError.invalidCloneName(newName)
        }

        let parent = (destinationParent ?? src.deletingLastPathComponent()).standardizedFileURL
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let dest = parent.appendingPathComponent(cleanName, isDirectory: true).standardizedFileURL
        _ = try WineRegistryEditor.validatePrefixRoot(dest.path)
        guard !fm.fileExists(atPath: dest.path) && (try? fm.destinationOfSymbolicLink(atPath: dest.path)) == nil else {
            throw PrefixManagementError.destinationExists(dest.path)
        }

        let started = Date()
        var cowUsed = true
        let cowRes = runCopy(arguments: ["-cRP", src.path, dest.path])
        if cowRes.exitCode != 0 {
            try? fm.removeItem(at: dest)
            cowUsed = false
            let fallbackRes = runCopy(arguments: ["-RP", src.path, dest.path])
            if fallbackRes.exitCode != 0 {
                try? fm.removeItem(at: dest)
                let detail = fallbackRes.stderr.isEmpty ? cowRes.stderr : fallbackRes.stderr
                throw PrefixManagementError.cloneFailed(detail.isEmpty ? "cp exited \(fallbackRes.exitCode)" : detail)
            }
        }
        let elapsedMs = max(0, Int((Date().timeIntervalSince(started) * 1000.0).rounded()))

        // Normalize dosdevices/c:, dosdevices/z:, and VulmetApps (plus legacy Port86Apps) symlinks in the cloned prefix.
        normalizeClonedSymlinks(source: src, destination: dest)

        let iso = ISO8601DateFormatter().string(from: Date())
        WineFontManager.updatePrefixMetadata(root: dest, fields: [
            "name": cleanName,
            "cloned_from": src.path,
            "created_at": iso,
        ])

        return PrefixCloneResult(
            source: src.path,
            destination: dest.path,
            cowUsed: cowUsed,
            elapsedMs: elapsedMs
        )
    }

    public static func normalizeClonedSymlinks(source: URL, destination: URL) {
        let fm = FileManager.default
        let dosDir = destination.appendingPathComponent("dosdevices", isDirectory: true)
        if fm.fileExists(atPath: dosDir.path) {
            // Ensure c: always points to ../drive_c (never an absolute path into the source prefix).
            let cLink = dosDir.appendingPathComponent("c:")
            if let rawC = try? fm.destinationOfSymbolicLink(atPath: cLink.path) {
                if rawC != "../drive_c" {
                    try? fm.removeItem(at: cLink)
                    try? fm.createSymbolicLink(atPath: cLink.path, withDestinationPath: "../drive_c")
                }
            } else if !fm.fileExists(atPath: cLink.path) && fm.fileExists(atPath: destination.appendingPathComponent("drive_c").path) {
                try? fm.createSymbolicLink(atPath: cLink.path, withDestinationPath: "../drive_c")
            }

            // Ensure z: points cleanly to "/" if present as a symlink.
            let zLink = dosDir.appendingPathComponent("z:")
            if let rawZ = try? fm.destinationOfSymbolicLink(atPath: zLink.path), rawZ != "/" {
                try? fm.removeItem(at: zLink)
                try? fm.createSymbolicLink(atPath: zLink.path, withDestinationPath: "/")
            }
        }

        // Rewrite any VulmetApps (and legacy Port86Apps) symlink whose destination accidentally points inside the old source prefix.
        let srcPath = source.standardizedFileURL.path
        let dstPath = destination.standardizedFileURL.path
        for appsSubdir in ["drive_c/VulmetApps", "drive_c/Port86Apps"] {
            let appsDir = destination.appendingPathComponent(appsSubdir, isDirectory: true)
            if let entries = try? fm.contentsOfDirectory(at: appsDir, includingPropertiesForKeys: nil) {
                for entry in entries {
                    guard let rawTarget = try? fm.destinationOfSymbolicLink(atPath: entry.path) else {
                        continue
                    }
                    if rawTarget == srcPath || rawTarget.hasPrefix(srcPath + "/") {
                        let suffix = String(rawTarget.dropFirst(srcPath.count))
                        let updated = dstPath + suffix
                        try? fm.removeItem(at: entry)
                        try? fm.createSymbolicLink(atPath: entry.path, withDestinationPath: updated)
                    }
                }
            }
        }
    }

    public static func normalizeDriveLetter(_ raw: String) throws -> String {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ":", with: "")
            .uppercased()
        guard trimmed.count == 1,
              let scalar = trimmed.unicodeScalars.first,
              scalar.value >= 65 && scalar.value <= 90 else {
            throw PrefixManagementError.invalidDriveLetter(raw)
        }
        return trimmed
    }

    public static func listDrives(prefixPath: String) -> [PrefixDriveEntry] {
        let fm = FileManager.default
        let dosDir = URL(fileURLWithPath: prefixPath, isDirectory: true)
            .appendingPathComponent("dosdevices", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(atPath: dosDir.path) else {
            return []
        }
        var drives: [PrefixDriveEntry] = []
        for name in entries.sorted() where name.count == 2 && name.hasSuffix(":") {
            let letter = String(name.prefix(1)).uppercased()
            guard let scalar = letter.unicodeScalars.first, scalar.value >= 65 && scalar.value <= 90 else {
                continue
            }
            let full = dosDir.appendingPathComponent(name)
            let symDest = try? fm.destinationOfSymbolicLink(atPath: full.path)
            let resolvedTargetPath: String
            let targetExists: Bool
            if let symDest {
                let candidateURL: URL
                if symDest.hasPrefix("/") {
                    candidateURL = URL(fileURLWithPath: symDest).standardizedFileURL
                } else {
                    candidateURL = dosDir.appendingPathComponent(symDest).standardizedFileURL
                }
                targetExists = fm.fileExists(atPath: candidateURL.path)
                resolvedTargetPath = targetExists
                    ? candidateURL.resolvingSymlinksInPath().path
                    : candidateURL.path
            } else {
                resolvedTargetPath = full.resolvingSymlinksInPath().path
                targetExists = fm.fileExists(atPath: resolvedTargetPath)
            }
            drives.append(PrefixDriveEntry(
                letter: letter,
                linkName: name,
                target: symDest ?? full.path,
                resolved: resolvedTargetPath,
                isSymlink: symDest != nil,
                exists: targetExists,
                protected: letter == "C" || letter == "Z"
            ))
        }
        return drives.sorted { $0.letter < $1.letter }
    }

    /// Removes dangling orphan Wine raw-device symlinks (`<letter>:: -> /dev/rdisk*`) when
    /// neither the companion drive symlink (`<letter>:`) nor the target device node exists.
    @discardableResult
    public static func pruneOrphanDeviceSymlinks(prefixPath: String) -> [String] {
        let fm = FileManager.default
        let dosDir = URL(fileURLWithPath: prefixPath, isDirectory: true)
            .appendingPathComponent("dosdevices", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(atPath: dosDir.path) else {
            return []
        }
        let entrySet = Set(entries.map { $0.lowercased() })
        var removed: [String] = []
        for name in entries.sorted() where name.count == 3 && name.hasSuffix("::") {
            let letter = String(name.prefix(1)).lowercased()
            guard let scalar = letter.unicodeScalars.first, scalar.value >= 97 && scalar.value <= 122 else {
                continue
            }
            guard letter != "c" && letter != "z" else { continue }
            let companionDrive = "\(letter):"
            if entrySet.contains(companionDrive) {
                continue
            }
            let full = dosDir.appendingPathComponent(name)
            guard let symDest = try? fm.destinationOfSymbolicLink(atPath: full.path) else {
                continue
            }
            let targetPath = symDest.hasPrefix("/")
                ? symDest
                : dosDir.appendingPathComponent(symDest).standardizedFileURL.path
            if !fm.fileExists(atPath: targetPath) {
                if (try? fm.removeItem(at: full)) != nil {
                    removed.append(name)
                }
            }
        }
        return removed
    }

    @discardableResult
    public static func manageDrives(
        prefixPath: String,
        setMapping: (letter: String, directory: URL)? = nil,
        removeLetter: String? = nil,
        zDriveEnabled: Bool? = nil
    ) throws -> (zDriveEnabled: Bool, drives: [PrefixDriveEntry]) {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            throw PrefixManagementError.sourceNotFound(root.path)
        }
        let dosDir = root.appendingPathComponent("dosdevices", isDirectory: true)
        try fm.createDirectory(at: dosDir, withIntermediateDirectories: true)

        if let mapping = setMapping {
            let letter = try normalizeDriveLetter(mapping.letter)
            guard letter != "C" && letter != "Z" else {
                throw PrefixManagementError.protectedDrive(letter)
            }
            var targetIsDir: ObjCBool = false
            let resolvedTarget = mapping.directory.standardizedFileURL
            guard fm.fileExists(atPath: resolvedTarget.path, isDirectory: &targetIsDir), targetIsDir.boolValue else {
                throw PrefixManagementError.targetDirectoryNotFound(resolvedTarget.path)
            }
            let linkURL = dosDir.appendingPathComponent("\(letter.lowercased()):")
            if (try? fm.destinationOfSymbolicLink(atPath: linkURL.path)) != nil {
                try fm.removeItem(at: linkURL)
            } else if fm.fileExists(atPath: linkURL.path) {
                throw PrefixManagementError.nonSymlinkDriveEntry(linkURL.path)
            }
            try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: resolvedTarget.path)
        }

        if let removeRaw = removeLetter, !removeRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let letter = try normalizeDriveLetter(removeRaw)
            guard letter != "C" && letter != "Z" else {
                throw PrefixManagementError.protectedDrive(letter)
            }
            let linkURL = dosDir.appendingPathComponent("\(letter.lowercased()):")
            if (try? fm.destinationOfSymbolicLink(atPath: linkURL.path)) != nil {
                try fm.removeItem(at: linkURL)
            } else if fm.fileExists(atPath: linkURL.path) {
                throw PrefixManagementError.nonSymlinkDriveEntry(linkURL.path)
            }
            // Also remove Wine's paired raw-device symlink (`<letter>::`) if present.
            let rawDeviceLink = dosDir.appendingPathComponent("\(letter.lowercased())::")
            if (try? fm.destinationOfSymbolicLink(atPath: rawDeviceLink.path)) != nil {
                try? fm.removeItem(at: rawDeviceLink)
            }
        }

        let zLink = dosDir.appendingPathComponent("z:")
        if let zDriveEnabled {
            if zDriveEnabled {
                if (try? fm.destinationOfSymbolicLink(atPath: zLink.path)) != nil {
                    try fm.removeItem(at: zLink)
                } else if fm.fileExists(atPath: zLink.path) {
                    throw PrefixManagementError.nonSymlinkDriveEntry(zLink.path)
                }
                try fm.createSymbolicLink(atPath: zLink.path, withDestinationPath: "/")
            } else {
                if (try? fm.destinationOfSymbolicLink(atPath: zLink.path)) != nil {
                    try fm.removeItem(at: zLink)
                } else if fm.fileExists(atPath: zLink.path) {
                    throw PrefixManagementError.nonSymlinkDriveEntry(zLink.path)
                }
            }
        }

        _ = pruneOrphanDeviceSymlinks(prefixPath: root.path)
        let zPresent = (try? fm.destinationOfSymbolicLink(atPath: zLink.path)) != nil
            || fm.fileExists(atPath: zLink.path)
        WineFontManager.updatePrefixMetadata(root: root, fields: ["z_drive_enabled": zPresent])
        return (zPresent, listDrives(prefixPath: root.path))
    }

    private static func runCopy(arguments: [String]) -> (exitCode: Int32, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/cp")
        proc.arguments = arguments
        proc.standardInput = FileHandle.nullDevice
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            return (1, error.localizedDescription)
        }
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (proc.terminationStatus, errStr)
    }
}
