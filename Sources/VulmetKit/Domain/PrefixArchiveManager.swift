import Foundation

public enum PrefixArchiveError: LocalizedError, Equatable {
    case sourcePrefixInvalid(String)
    case archiveNotFound(String)
    case invalidDestinationName(String)
    case destinationExists(String)
    case pathTraversalDetected(String)
    case escapingSymlinkDetected(entry: String, target: String)
    case unsupportedEntryType(String)
    case unparseableArchiveListing(String)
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
        case .unparseableArchiveListing(let line):
            return "Archive rejected due to unparseable tar listing entry: \(line)"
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

    /// Scans `drive_c/users/` for symlinks pointing to absolute or external host paths
    /// (such as Wine's default `Desktop`/`Documents`/`Downloads` links into `/Users/...`)
    /// so self-exported archives exclude host links while preserving real directories and internal symlinks.
    public static func hostPointingUserSymlinkRelativePaths(
        in prefixRoot: URL,
        fileManager: FileManager = .default
    ) -> [String] {
        let resolvedRoot = prefixRoot.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = resolvedRoot.path
        let rootPrefix = rootPath + "/"
        let usersDir = resolvedRoot.appendingPathComponent("drive_c/users", isDirectory: true)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: usersDir.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }
        guard let enumerator = fileManager.enumerator(
            at: usersDir,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return []
        }

        var excluded: [String] = []
        for case let url as URL in enumerator {
            let vals = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard vals?.isSymbolicLink == true else { continue }
            guard let target = try? fileManager.destinationOfSymbolicLink(atPath: url.path) else { continue }

            let escapesRoot: Bool
            if target.hasPrefix("/") || target.contains("\0") {
                escapesRoot = true
            } else {
                let resolvedParent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
                let lexicalTarget = resolvedParent.appendingPathComponent(target).standardizedFileURL.path
                let resolvedTarget = url.resolvingSymlinksInPath().standardizedFileURL.path
                escapesRoot = (lexicalTarget != rootPath && !lexicalTarget.hasPrefix(rootPrefix))
                    || (resolvedTarget != rootPath && !resolvedTarget.hasPrefix(rootPrefix))
            }

            if escapesRoot {
                let parentResolved = url.deletingLastPathComponent().resolvingSymlinksInPath()
                let canonicalItemPath = parentResolved.appendingPathComponent(url.lastPathComponent).standardizedFileURL.path
                if canonicalItemPath.hasPrefix(rootPrefix) {
                    excluded.append(String(canonicalItemPath.dropFirst(rootPrefix.count)))
                }
            }
        }
        return excluded.sorted()
    }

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
        for relPath in hostPointingUserSymlinkRelativePaths(in: src, fileManager: fileManager) {
            let escaped = escapeTarExcludePattern(relPath)
            args.append("--exclude=\(escaped)")
            args.append("--exclude=./\(escaped)")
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

    /// Decodes raw `tar -tvzf` output line-by-line, using UTF-8 with an ISO-Latin-1 fallback
    /// per line so non-UTF-8 entry names never collapse the listing to empty.
    public static func decodeTarListingData(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        let rawLines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        return rawLines.map { lineBytes in
            let lineData = Data(lineBytes)
            if let utf8 = String(data: lineData, encoding: .utf8) {
                return utf8
            }
            return String(data: lineData, encoding: .isoLatin1) ?? ""
        }.joined(separator: "\n")
    }

    /// Pure-Swift security validator for raw `tar -tvzf` output bytes (safe with non-UTF-8 entry names).
    public static func validateTarListing(_ rawListingData: Data) throws -> PrefixArchiveInspection {
        try validateTarListing(decodeTarListingData(rawListingData))
    }

    /// Pure-Swift security validator for `tar -tvzf` verbose listings.
    public static func validateTarListing(_ verboseOutput: String) throws -> PrefixArchiveInspection {
        let lines = verboseOutput
            .components(separatedBy: "\n")
            .map { line in
                line.hasSuffix("\r") ? String(line.dropLast()) : line
            }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }

        struct ValidatedEntry {
            let typeChar: Character
            let rawPath: String
            let normalizedComponents: [String]
            let linkTarget: String?
        }

        var entryCount = 0
        var topLevelNames = Set<String>()
        var hasDriveC = false
        var hasRegistry = false
        var validatedEntries: [ValidatedEntry] = []

        for line in lines {
            guard let parsed = parseVerboseTarLine(line) else {
                throw PrefixArchiveError.unparseableArchiveListing(line)
            }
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

            validatedEntries.append(ValidatedEntry(
                typeChar: parsed.typeChar,
                rawPath: parsed.path,
                normalizedComponents: normalizedComponents,
                linkTarget: parsed.linkTarget
            ))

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

        // Validate symlinks and hardlinks against BOTH the archive root AND the post-single-root-stripping root.
        for entry in validatedEntries where entry.typeChar == "l" || entry.typeChar == "h" {
            guard let target = entry.linkTarget, !target.isEmpty else {
                throw PrefixArchiveError.escapingSymlinkDetected(entry: entry.rawPath, target: "")
            }
            try validateLinkTarget(
                entryComponents: entry.normalizedComponents,
                entryRawPath: entry.rawPath,
                linkTarget: target,
                isHardLink: entry.typeChar == "h"
            )
            if let rootName = singleRoot, entry.normalizedComponents.first == rootName {
                if entry.typeChar == "h" {
                    let targetComponents = try validateEntryPath(target)
                    guard targetComponents.first == rootName, targetComponents.count > 1 else {
                        throw PrefixArchiveError.escapingSymlinkDetected(entry: entry.rawPath, target: target)
                    }
                } else {
                    let strippedComponents = Array(entry.normalizedComponents.dropFirst())
                    try validateLinkTarget(
                        entryComponents: strippedComponents,
                        entryRawPath: entry.rawPath,
                        linkTarget: target,
                        isHardLink: false
                    )
                }
            }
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
        let cleanName: String
        do {
            cleanName = try PrefixPathValidation.validateContainerName(rawName)
        } catch {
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

        let effectiveSourceRoot: URL
        if let wrapper = inspection.singleRootFolderName {
            let wrapped = stagingURL.appendingPathComponent(wrapper, isDirectory: true)
            let wrappedValues = try? wrapped.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            if wrappedValues?.isSymbolicLink == true {
                let target = (try? fileManager.destinationOfSymbolicLink(atPath: wrapped.path)) ?? ""
                throw PrefixArchiveError.escapingSymlinkDetected(entry: wrapper, target: target)
            }
            if wrappedValues?.isDirectory == true {
                effectiveSourceRoot = wrapped
            } else {
                effectiveSourceRoot = stagingURL
            }
        } else {
            effectiveSourceRoot = stagingURL
        }

        // Post-extraction verification AFTER determining effectiveSourceRoot (post single-root stripping).
        try verifyExtractedTreeContained(root: effectiveSourceRoot, fileManager: fileManager)
        if effectiveSourceRoot.standardizedFileURL != stagingURL.standardizedFileURL {
            try verifyExtractedTreeContained(root: stagingURL, fileManager: fileManager)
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
        let trimmedLead = line.drop(while: { $0 == " " || $0 == "\t" })
        let normalizedLine = String(trimmedLead)
        guard let (modeToken, afterMode) = nextToken(in: normalizedLine, from: normalizedLine.startIndex),
              isValidTarModeToken(modeToken),
              let typeChar = modeToken.first else {
            return nil
        }

        if let remainder = parseBSDTarRemainder(in: normalizedLine, afterMode: afterMode, typeChar: typeChar) {
            return buildParsedTarLine(typeChar: typeChar, remainder: remainder)
        }
        if let remainder = parseGNUTarRemainder(in: normalizedLine, afterMode: afterMode) {
            return buildParsedTarLine(typeChar: typeChar, remainder: remainder)
        }
        return nil
    }

    private static func buildParsedTarLine(typeChar: Character, remainder: String) -> ParsedTarLine? {
        guard !remainder.isEmpty else { return nil }
        if typeChar == "l" {
            let parts = remainder.components(separatedBy: " -> ")
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
                return nil
            }
            return ParsedTarLine(typeChar: typeChar, path: parts[0], linkTarget: parts[1])
        }
        if typeChar == "h" {
            let parts = remainder.components(separatedBy: " link to ")
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
                return nil
            }
            return ParsedTarLine(typeChar: typeChar, path: parts[0], linkTarget: parts[1])
        }
        return ParsedTarLine(typeChar: typeChar, path: remainder, linkTarget: nil)
    }

    private static func parseBSDTarRemainder(
        in line: String,
        afterMode idx0: String.Index,
        typeChar: Character
    ) -> String? {
        // BSD `tar -tvzf`: mode links owner group (size | major, minor) month day (HH:MM | YYYY) path
        guard let (linksTok, idx1) = nextToken(in: line, from: idx0),
              isASCIIDigits(linksTok),
              let (_, idx2) = nextToken(in: line, from: idx1),
              let (_, idx3) = nextToken(in: line, from: idx2),
              let (sizeOrMajorTok, idx4) = nextToken(in: line, from: idx3) else {
            return nil
        }

        var afterSizeIdx = idx4
        if (typeChar == "c" || typeChar == "b") && sizeOrMajorTok.hasSuffix(",") {
            let majorPart = String(sizeOrMajorTok.dropLast())
            guard isASCIIDigits(majorPart),
                  let (minorTok, idxMinor) = nextToken(in: line, from: idx4),
                  isASCIIDigits(minorTok) else {
                return nil
            }
            afterSizeIdx = idxMinor
        } else if (typeChar == "c" || typeChar == "b") && sizeOrMajorTok.contains(",") {
            let parts = sizeOrMajorTok.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  isASCIIDigits(String(parts[0])),
                  isASCIIDigits(String(parts[1])) else {
                return nil
            }
        } else {
            guard isASCIIDigits(sizeOrMajorTok) else { return nil }
        }

        guard let (dateTok1, idxDate1) = nextToken(in: line, from: afterSizeIdx),
              let (dateTok2, idxDate2) = nextToken(in: line, from: idxDate1),
              let (timeOrYearTok, idxTime) = nextToken(in: line, from: idxDate2) else {
            return nil
        }

        let validMonthDay = (isEnglishMonthAbbreviation(dateTok1) && isDayOfMonth(dateTok2))
            || (isDayOfMonth(dateTok1) && isEnglishMonthAbbreviation(dateTok2))
        guard validMonthDay, isTimeOrYear(timeOrYearTok) else {
            return nil
        }

        return trailingPath(in: line, from: idxTime)
    }

    private static func parseGNUTarRemainder(in line: String, afterMode idx0: String.Index) -> String? {
        // GNU `tar -tvzf`: mode owner/group (size | major,minor) YYYY-MM-DD HH:MM[:SS] path
        guard let (ownerGroupTok, idx1) = nextToken(in: line, from: idx0),
              ownerGroupTok.contains("/"),
              let (sizeTok, idx2) = nextToken(in: line, from: idx1),
              let (isoDateTok, idx3) = nextToken(in: line, from: idx2),
              let (timeTok, idx4) = nextToken(in: line, from: idx3) else {
            return nil
        }
        let validSize = isASCIIDigits(sizeTok) || {
            let parts = sizeTok.split(separator: ",", omittingEmptySubsequences: false)
            return parts.count == 2 && isASCIIDigits(String(parts[0])) && isASCIIDigits(String(parts[1]))
        }()
        guard validSize, isISODate(isoDateTok), isGNUTime(timeTok) else {
            return nil
        }
        return trailingPath(in: line, from: idx4)
    }

    private static func nextToken(in line: String, from start: String.Index) -> (String, String.Index)? {
        var idx = start
        while idx < line.endIndex && (line[idx] == " " || line[idx] == "\t") {
            idx = line.index(after: idx)
        }
        guard idx < line.endIndex else { return nil }
        let tokenStart = idx
        while idx < line.endIndex && line[idx] != " " && line[idx] != "\t" {
            idx = line.index(after: idx)
        }
        return (String(line[tokenStart..<idx]), idx)
    }

    private static func trailingPath(in line: String, from start: String.Index) -> String? {
        var idx = start
        guard idx < line.endIndex && (line[idx] == " " || line[idx] == "\t") else { return nil }
        while idx < line.endIndex && (line[idx] == " " || line[idx] == "\t") {
            idx = line.index(after: idx)
        }
        guard idx < line.endIndex else { return nil }
        return String(line[idx...])
    }

    private static func isValidTarModeToken(_ token: String) -> Bool {
        let chars = Array(token)
        guard chars.count == 10 || chars.count == 11 else { return false }
        let validTypes: Set<Character> = ["-", "d", "l", "h", "c", "b", "p", "s"]
        guard validTypes.contains(chars[0]) else { return false }
        guard (chars[1] == "r" || chars[1] == "-"),
              (chars[2] == "w" || chars[2] == "-"),
              (chars[3] == "x" || chars[3] == "s" || chars[3] == "S" || chars[3] == "-"),
              (chars[4] == "r" || chars[4] == "-"),
              (chars[5] == "w" || chars[5] == "-"),
              (chars[6] == "x" || chars[6] == "s" || chars[6] == "S" || chars[6] == "-"),
              (chars[7] == "r" || chars[7] == "-"),
              (chars[8] == "w" || chars[8] == "-"),
              (chars[9] == "x" || chars[9] == "t" || chars[9] == "T" || chars[9] == "-") else {
            return false
        }
        if chars.count == 11 {
            return chars[10] == "@" || chars[10] == "+" || chars[10] == "."
        }
        return true
    }

    private static func isASCIIDigits(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        return value.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    private static let englishMonths: Set<String> = [
        "jan", "feb", "mar", "apr", "may", "jun",
        "jul", "aug", "sep", "oct", "nov", "dec",
    ]

    private static func isEnglishMonthAbbreviation(_ token: String) -> Bool {
        englishMonths.contains(token.lowercased())
    }

    private static func isDayOfMonth(_ token: String) -> Bool {
        guard token.count == 1 || token.count == 2,
              isASCIIDigits(token),
              let day = Int(token) else {
            return false
        }
        return day >= 1 && day <= 31
    }

    private static func isTimeOrYear(_ token: String) -> Bool {
        if token.count == 4 && isASCIIDigits(token) {
            return true
        }
        let parts = token.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              (parts[0].count == 1 || parts[0].count == 2),
              parts[1].count == 2,
              isASCIIDigits(String(parts[0])),
              isASCIIDigits(String(parts[1])) else {
            return false
        }
        return true
    }

    private static func isISODate(_ token: String) -> Bool {
        let parts = token.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              isASCIIDigits(String(parts[0])),
              isASCIIDigits(String(parts[1])),
              isASCIIDigits(String(parts[2])) else {
            return false
        }
        return true
    }

    private static func isGNUTime(_ token: String) -> Bool {
        let parts = token.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return false }
        return parts.allSatisfy { $0.count == 2 && isASCIIDigits(String($0)) }
    }

    private static func escapeTarExcludePattern(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for ch in raw {
            if ch == "\\" || ch == "*" || ch == "?" || ch == "[" || ch == "]" {
                out.append("\\")
            }
            out.append(ch)
        }
        return out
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
        let resolvedRootURL = root.resolvingSymlinksInPath().standardizedFileURL
        let resolvedRoot = resolvedRootURL.path
        let rootPrefix = resolvedRoot + "/"
        guard let enumerator = fileManager.enumerator(
            at: resolvedRootURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return
        }
        for case let url as URL in enumerator {
            let vals = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard vals?.isSymbolicLink == true else { continue }
            let parentResolved = url.deletingLastPathComponent().resolvingSymlinksInPath()
            let canonicalItemPath = parentResolved.appendingPathComponent(url.lastPathComponent).standardizedFileURL.path
            let relEntry = canonicalItemPath.hasPrefix(rootPrefix)
                ? String(canonicalItemPath.dropFirst(rootPrefix.count))
                : url.lastPathComponent
            guard let target = try? fileManager.destinationOfSymbolicLink(atPath: url.path),
                  !target.isEmpty else {
                throw PrefixArchiveError.escapingSymlinkDetected(entry: relEntry, target: "")
            }
            if target.hasPrefix("/") || target.contains("\0") {
                throw PrefixArchiveError.escapingSymlinkDetected(entry: relEntry, target: target)
            }
            let relComponents = relEntry.split(separator: "/").map(String.init)
            try validateLinkTarget(
                entryComponents: relComponents,
                entryRawPath: relEntry,
                linkTarget: target,
                isHardLink: false
            )
            let lexicalTarget = parentResolved.appendingPathComponent(target).standardizedFileURL.path
            if lexicalTarget != resolvedRoot && !lexicalTarget.hasPrefix(rootPrefix) {
                throw PrefixArchiveError.escapingSymlinkDetected(entry: relEntry, target: target)
            }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
            if resolved != resolvedRoot && !resolved.hasPrefix(rootPrefix) {
                throw PrefixArchiveError.escapingSymlinkDetected(entry: relEntry, target: target)
            }
        }
    }

    private static func runTar(arguments: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        proc.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "LC_ALL")
        env["LC_TIME"] = "C"
        env["LC_MESSAGES"] = "C"
        if (env["LC_CTYPE"] ?? "").isEmpty {
            env["LC_CTYPE"] = "en_US.UTF-8"
        }
        proc.environment = env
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
        let stdout = decodeTarListingData(outData)
        let stderr = decodeTarListingData(errData).trimmingCharacters(in: .whitespacesAndNewlines)
        return (proc.terminationStatus, stdout, stderr)
    }
}
