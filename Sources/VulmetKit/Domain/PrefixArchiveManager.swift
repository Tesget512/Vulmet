import Foundation

public enum PrefixArchiveError: LocalizedError, Equatable {
    case sourcePrefixInvalid(String)
    case archiveNotFound(String)
    case invalidDestinationName(String)
    case destinationExists(String)
    case pathTraversalDetected(String)
    case escapingSymlinkDetected(entry: String, target: String)
    case unsupportedEntryType(String)
    case notAValidPrefixArchive
    case tarFailed(command: String, exitCode: Int32, stderr: String)

    public var errorDescription: String? {
        switch self {
        case .sourcePrefixInvalid(let path):
            return "Source Wine prefix is invalid or missing: \(path)"
        case .archiveNotFound(let path):
            return "Archive file not found: \(path)"
        case .invalidDestinationName(let name):
            return "Invalid container name: '\(name)'"
        case .destinationExists(let path):
            return "Destination container already exists: \(path)"
        case .pathTraversalDetected(let entry):
            return "Archive rejected due to unsafe path traversal entry: \(entry)"
        case .escapingSymlinkDetected(let entry, let target):
            return "Archive rejected due to escaping symlink '\(entry)' -> '\(target)'"
        case .unsupportedEntryType(let entry):
            return "Archive rejected due to unsupported device/special entry: \(entry)"
        case .notAValidPrefixArchive:
            return "Archive does not appear to contain a valid Wine Prefix (missing drive_c or registry files)."
        case .tarFailed(let command, let code, let stderr):
            return "\(command) failed (exit \(code)): \(stderr)"
        }
    }
}

public struct PrefixArchiveExportResult: Equatable, Sendable {
    public let sourcePrefixPath: String
    public let archivePath: String
    public let archiveBytes: UInt64
    public let elapsedMs: Int

    public init(sourcePrefixPath: String, archivePath: String, archiveBytes: UInt64, elapsedMs: Int) {
        self.sourcePrefixPath = sourcePrefixPath
        self.archivePath = archivePath
        self.archiveBytes = archiveBytes
        self.elapsedMs = elapsedMs
    }
}

public struct PrefixArchiveImportResult: Equatable, Sendable {
    public let archivePath: String
    public let restoredPrefixPath: String
    public let entryCount: Int
    public let elapsedMs: Int

    public init(archivePath: String, restoredPrefixPath: String, entryCount: Int, elapsedMs: Int) {
        self.archivePath = archivePath
        self.restoredPrefixPath = restoredPrefixPath
        self.entryCount = entryCount
        self.elapsedMs = elapsedMs
    }
}

public struct PrefixArchiveInspection: Equatable, Sendable {
    public let entryCount: Int
    public let singleRootFolderName: String?
    public let hasDriveC: Bool
    public let hasRegistry: Bool

    public init(entryCount: Int, singleRootFolderName: String?, hasDriveC: Bool, hasRegistry: Bool) {
        self.entryCount = entryCount
        self.singleRootFolderName = singleRootFolderName
        self.hasDriveC = hasDriveC
        self.hasRegistry = hasRegistry
    }
}

/// Safe `.tar.gz` Wine Prefix export & import manager.
/// - Export skips `dosdevices` (preventing external symlink loops) and large regenerable caches.
/// - Import validates every tar entry before extraction against `..` path traversal, absolute paths,
///   special device nodes, and escaping symlinks/hardlinks, then rebuilds `dosdevices/c:` and `dosdevices/z:`.
public enum PrefixArchiveManager {
    public static let exportExcludePatterns: [String] = [
        "dosdevices",
        "./dosdevices",
        "dosdevices/*",
        "./dosdevices/*",
        "drive_c/VulmetApps",
        "./drive_c/VulmetApps",
        "drive_c/VulmetApps/*",
        "./drive_c/VulmetApps/*",
        // Legacy compatibility: also exclude historical `Port86Apps` symlink roots during prefix export.
        "drive_c/Port86Apps",
        "./drive_c/Port86Apps",
        "drive_c/Port86Apps/*",
        "./drive_c/Port86Apps/*",
        "*.dxvk-cache",
        "*.vkd3d-proton.cache",
        "ShaderCache",
        "shadercache",
        "GLCache",
        "GPUCache",
        "Code Cache",
        "drive_c/users/*/Temp/*",
        "./drive_c/users/*/Temp/*",
    ]

    public static func exportPrefix(
        prefixPath: String,
        destinationArchiveURL: URL,
        fileManager: FileManager = .default
    ) throws -> PrefixArchiveExportResult {
        let src = try WineRegistryEditor.validatePrefixRoot(prefixPath).resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: src.path, isDirectory: &isDir), isDir.boolValue else {
            throw PrefixArchiveError.sourcePrefixInvalid(prefixPath)
        }

        let destURL = destinationArchiveURL.standardizedFileURL
        try fileManager.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let tempArchiveURL = destURL.deletingLastPathComponent()
            .appendingPathComponent(".\(destURL.lastPathComponent).\(UUID().uuidString.prefix(8)).part")
        defer {
            if fileManager.fileExists(atPath: tempArchiveURL.path) {
                try? fileManager.removeItem(at: tempArchiveURL)
            }
        }

        var args: [String] = ["-czf", tempArchiveURL.path]
        for pattern in exportExcludePatterns {
            args.append("--exclude=\(pattern)")
        }
        args += ["-C", src.path, "."]

        let started = Date()
        let result = runTar(arguments: args)
        guard result.exitCode == 0 else {
            throw PrefixArchiveError.tarFailed(command: "tar -czf", exitCode: result.exitCode, stderr: result.stderr)
        }

        if fileManager.fileExists(atPath: destURL.path) {
            try fileManager.removeItem(at: destURL)
        }
        try fileManager.moveItem(at: tempArchiveURL, to: destURL)

        let attrs = try? fileManager.attributesOfItem(atPath: destURL.path)
        let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        let elapsedMs = max(0, Int((Date().timeIntervalSince(started) * 1000.0).rounded()))

        return PrefixArchiveExportResult(
            sourcePrefixPath: src.path,
            archivePath: destURL.path,
            archiveBytes: size,
            elapsedMs: elapsedMs
        )
    }

    /// Pure-Swift security validator for `tar -tvzf` verbose listings.
    public static func validateTarListing(_ verboseOutput: String) throws -> PrefixArchiveInspection {
        let lines = verboseOutput
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var entryCount = 0
        var topLevelNames = Set<String>()
        var hasDriveC = false
        var hasRegistry = false

        for line in lines {
            guard let parsed = parseVerboseTarLine(line) else { continue }
            entryCount += 1

            switch parsed.typeChar {
            case "-", "d", "l", "h":
                break
            default:
                throw PrefixArchiveError.unsupportedEntryType(parsed.path)
            }

            let normalizedComponents = try validateEntryPath(parsed.path)
            if let first = normalizedComponents.first {
                topLevelNames.insert(first)
            }

            if parsed.typeChar == "l" || parsed.typeChar == "h" {
                guard let target = parsed.linkTarget, !target.isEmpty else {
                    throw PrefixArchiveError.escapingSymlinkDetected(entry: parsed.path, target: "")
                }
                try validateLinkTarget(
                    entryComponents: normalizedComponents,
                    entryRawPath: parsed.path,
                    linkTarget: target,
                    isHardLink: parsed.typeChar == "h"
                )
            }

            let lowerJoined = normalizedComponents.map { $0.lowercased() }
            if lowerJoined.contains("drive_c") {
                hasDriveC = true
            }
            if let last = lowerJoined.last,
               // Legacy compatibility: accept `.port86-prefix.json` in pre-rename prefix archives.
               last == "system.reg" || last == "user.reg" || last == ".vulmet-prefix.json" || last == ".port86-prefix.json" {
                hasRegistry = true
            }
        }

        guard entryCount > 0, (hasDriveC || hasRegistry) else {
            throw PrefixArchiveError.notAValidPrefixArchive
        }

        let singleRoot: String?
        if topLevelNames.count == 1,
           let only = topLevelNames.first,
           only.lowercased() != "drive_c",
           only.lowercased() != "dosdevices",
           !only.hasSuffix(".reg"),
           only != ".vulmet-prefix.json",
           // Legacy compatibility: keep `.port86-prefix.json` from being treated as a single wrapper folder.
           only != ".port86-prefix.json" {
            singleRoot = only
        } else {
            singleRoot = nil
        }

        return PrefixArchiveInspection(
            entryCount: entryCount,
            singleRootFolderName: singleRoot,
            hasDriveC: hasDriveC,
            hasRegistry: hasRegistry
        )
    }

    public static func inspectArchive(at archiveURL: URL, fileManager: FileManager = .default) throws -> PrefixArchiveInspection {
        guard fileManager.fileExists(atPath: archiveURL.path) else {
            throw PrefixArchiveError.archiveNotFound(archiveURL.path)
        }
        let res = runTar(arguments: ["-tvzf", archiveURL.path])
        guard res.exitCode == 0 else {
            throw PrefixArchiveError.tarFailed(command: "tar -tvzf", exitCode: res.exitCode, stderr: res.stderr)
        }
        return try validateTarListing(res.stdout)
    }

    public static func importPrefix(
        archiveURL: URL,
        destinationName rawName: String,
        destinationParent: URL,
        fileManager: FileManager = .default
    ) throws -> PrefixArchiveImportResult {
        let cleanName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty,
              cleanName != ".",
              cleanName != "..",
              !cleanName.contains("/"),
              !cleanName.contains("\\"),
              !cleanName.contains("\0") else {
            throw PrefixArchiveError.invalidDestinationName(rawName)
        }

        let inspection = try inspectArchive(at: archiveURL, fileManager: fileManager)

        try fileManager.createDirectory(at: destinationParent, withIntermediateDirectories: true)
        let destURL = destinationParent
            .appendingPathComponent(cleanName, isDirectory: true)
            .standardizedFileURL
        _ = try WineRegistryEditor.validatePrefixRoot(destURL.path)
        guard !fileManager.fileExists(atPath: destURL.path) else {
            throw PrefixArchiveError.destinationExists(destURL.path)
        }

        let stagingURL = destinationParent
            .appendingPathComponent(".vulmet-restore-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fileManager.createDirectory(at: stagingURL, withIntermediateDirectories: true)
        defer {
            if fileManager.fileExists(atPath: stagingURL.path) {
                try? fileManager.removeItem(at: stagingURL)
            }
        }

        let started = Date()
        let extractRes = runTar(arguments: [
            "-xzf", archiveURL.path,
            "--no-same-owner",
            "--no-same-permissions",
            "-C", stagingURL.path,
        ])
        guard extractRes.exitCode == 0 else {
            throw PrefixArchiveError.tarFailed(command: "tar -xzf", exitCode: extractRes.exitCode, stderr: extractRes.stderr)
        }

        // Post-extraction verification: ensure no symlink inside staging points outside staging.
        try verifyExtractedTreeContained(root: stagingURL, fileManager: fileManager)

        let effectiveSourceRoot: URL
        if let wrapper = inspection.singleRootFolderName {
            let wrapped = stagingURL.appendingPathComponent(wrapper, isDirectory: true)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: wrapped.path, isDirectory: &isDir), isDir.boolValue {
                effectiveSourceRoot = wrapped
            } else {
                effectiveSourceRoot = stagingURL
            }
        } else {
            effectiveSourceRoot = stagingURL
        }

        // Rebuild clean dosdevices/c: and dosdevices/z: before finalizing.
        try rebuildDosDevices(in: effectiveSourceRoot, fileManager: fileManager)

        let iso = ISO8601DateFormatter().string(from: Date())
        WineFontManager.updatePrefixMetadata(root: effectiveSourceRoot, fields: [
            "name": cleanName,
            "restored_at": iso,
            "z_drive_enabled": true,
        ])

        try fileManager.moveItem(at: effectiveSourceRoot, to: destURL)
        let elapsedMs = max(0, Int((Date().timeIntervalSince(started) * 1000.0).rounded()))

        return PrefixArchiveImportResult(
            archivePath: archiveURL.path,
            restoredPrefixPath: destURL.path,
            entryCount: inspection.entryCount,
            elapsedMs: elapsedMs
        )
    }

    public static func rebuildDosDevices(in prefixRoot: URL, fileManager: FileManager = .default) throws {
        let dosDir = prefixRoot.appendingPathComponent("dosdevices", isDirectory: true)
        if fileManager.fileExists(atPath: dosDir.path) {
            try fileManager.removeItem(at: dosDir)
        }
        try fileManager.createDirectory(at: dosDir, withIntermediateDirectories: true)
        let driveC = prefixRoot.appendingPathComponent("drive_c", isDirectory: true)
        if !fileManager.fileExists(atPath: driveC.path) {
            try fileManager.createDirectory(at: driveC, withIntermediateDirectories: true)
        }
        try fileManager.createSymbolicLink(
            atPath: dosDir.appendingPathComponent("c:").path,
            withDestinationPath: "../drive_c"
        )
        try fileManager.createSymbolicLink(
            atPath: dosDir.appendingPathComponent("z:").path,
            withDestinationPath: "/"
        )
    }

    // MARK: - Internal Security Helpers

    private struct ParsedTarLine {
        let typeChar: Character
        let path: String
        let linkTarget: String?
    }

    private static func parseVerboseTarLine(_ line: String) -> ParsedTarLine? {
        guard let typeChar = line.first else { return nil }
        // BSD/GNU `tar -tvzf` has 8 metadata tokens before path (permissions, links, owner, group, size, month, day, time/year)
        // OR 5 tokens on GNU numeric format. We locate the timestamp/date field cleanly by skipping 8 whitespace-delimited columns
        // for BSD tar (macOS `/usr/bin/tar` is libarchive bsdtar).
        var idx = line.startIndex
        var fieldCount = 0
        while idx < line.endIndex && fieldCount < 8 {
            while idx < line.endIndex && line[idx].isWhitespace {
                idx = line.index(after: idx)
            }
            guard idx < line.endIndex else { return nil }
            while idx < line.endIndex && !line[idx].isWhitespace {
                idx = line.index(after: idx)
            }
            fieldCount += 1
        }
        while idx < line.endIndex && line[idx].isWhitespace {
            idx = line.index(after: idx)
        }
        guard idx < line.endIndex else { return nil }
        let remainder = String(line[idx...])

        if typeChar == "l", let range = remainder.range(of: " -> ") {
            let entryPath = String(remainder[..<range.lowerBound])
            let target = String(remainder[range.upperBound...])
            return ParsedTarLine(typeChar: typeChar, path: entryPath, linkTarget: target)
        }
        if typeChar == "h", let range = remainder.range(of: " link to ") {
            let entryPath = String(remainder[..<range.lowerBound])
            let target = String(remainder[range.upperBound...])
            return ParsedTarLine(typeChar: typeChar, path: entryPath, linkTarget: target)
        }
        return ParsedTarLine(typeChar: typeChar, path: remainder, linkTarget: nil)
    }

    private static func validateEntryPath(_ rawPath: String) throws -> [String] {
        let cleaned = rawPath.replacingOccurrences(of: "\\", with: "/")
        if cleaned.hasPrefix("/") || cleaned.contains("\0") {
            throw PrefixArchiveError.pathTraversalDetected(rawPath)
        }
        var components: [String] = []
        for part in cleaned.split(separator: "/").map(String.init) {
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                throw PrefixArchiveError.pathTraversalDetected(rawPath)
            }
            components.append(part)
        }
        return components
    }

    private static func validateLinkTarget(
        entryComponents: [String],
        entryRawPath: String,
        linkTarget: String,
        isHardLink: Bool
    ) throws {
        let cleaned = linkTarget.replacingOccurrences(of: "\\", with: "/")
        if cleaned.hasPrefix("/") || cleaned.contains("\0") {
            throw PrefixArchiveError.escapingSymlinkDetected(entry: entryRawPath, target: linkTarget)
        }
        var stack: [String] = isHardLink ? [] : Array(entryComponents.dropLast())
        for part in cleaned.split(separator: "/").map(String.init) {
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                if stack.isEmpty {
                    throw PrefixArchiveError.escapingSymlinkDetected(entry: entryRawPath, target: linkTarget)
                }
                stack.removeLast()
            } else {
                stack.append(part)
            }
        }
    }

    private static func verifyExtractedTreeContained(root: URL, fileManager: FileManager) throws {
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return
        }
        for case let url as URL in enumerator {
            let vals = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
            if vals?.isSymbolicLink == true {
                let target = (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) ?? ""
                if target.hasPrefix("/") {
                    throw PrefixArchiveError.escapingSymlinkDetected(entry: url.lastPathComponent, target: target)
                }
                let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
                if resolved != resolvedRoot && !resolved.hasPrefix(resolvedRoot + "/") {
                    throw PrefixArchiveError.escapingSymlinkDetected(entry: url.lastPathComponent, target: target)
                }
            }
        }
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
        DispatchQueue.global(qos: .userInitiated).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        proc.waitUntilExit()
        group.wait()
        let stdout = String(data: outData, encoding: .utf8) ?? ""
        let stderr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (proc.terminationStatus, stdout, stderr)
    }
}
