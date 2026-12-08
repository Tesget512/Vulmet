import Foundation

public struct SaveBackupRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let itemID: String
    public let archivePath: String
    public let createdAt: Date
    public let sizeBytes: UInt64
    public let sourceDirectories: [String]
    public let sourceKinds: [String]
    public let isPreRestoreSafetySnapshot: Bool
    public let note: String?

    public init(
        id: String,
        itemID: String,
        archivePath: String,
        createdAt: Date,
        sizeBytes: UInt64,
        sourceDirectories: [String],
        sourceKinds: [String],
        isPreRestoreSafetySnapshot: Bool = false,
        note: String? = nil
    ) {
        self.id = id
        self.itemID = itemID
        self.archivePath = archivePath
        self.createdAt = createdAt
        self.sizeBytes = sizeBytes
        self.sourceDirectories = sourceDirectories
        self.sourceKinds = sourceKinds
        self.isPreRestoreSafetySnapshot = isPreRestoreSafetySnapshot
        self.note = note
    }
}

public struct SaveRestoreResult: Equatable, Sendable {
    public let restoredKinds: [String]
    public let restoredPaths: [String]
    public let safetySnapshot: SaveBackupRecord?

    public init(
        restoredKinds: [String],
        restoredPaths: [String],
        safetySnapshot: SaveBackupRecord?
    ) {
        self.restoredKinds = restoredKinds
        self.restoredPaths = restoredPaths
        self.safetySnapshot = safetySnapshot
    }
}

public enum SaveBackupError: LocalizedError, Equatable {
    case noExistingSaveDirectories
    case archiveMissing(String)
    case dittoFailed(String)
    case emptyArchive

    public var errorDescription: String? {
        switch self {
        case .noExistingSaveDirectories:
            return "未找到可备份的有效存档目录（Documents / AppData）。"
        case .archiveMissing(let path):
            return "存档备份文件不存在：\(path)"
        case .dittoFailed(let detail):
            return "归档 / 解压存档失败：\(detail)"
        case .emptyArchive:
            return "备份包内未找到匹配的存档目录结构。"
        }
    }
}

public enum SaveBackupManager {
    /// Top-level volatile cache / temp subdirectories skipped inside `AppData/Local` during save snapshots.
    private static let skippedLocalAppDataSubdirs: Set<String> = [
        "temp",
        "temporary internet files",
        "steam",
        "cef",
        "crashdumps",
        "d3dscache",
        "dxvk",
        "vkd3d",
        "nvidia",
        "amd",
        "intel",
        "packages",
        "connecteddevicesplatform",
    ]

    /// Returns `true` when `path` is a symlink pointing outside its Wine prefix (e.g. Wine's default `Documents -> ~/Documents`).
    public static func isExternalSymlinkDirectory(_ path: String) -> Bool {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let fileType = attrs[.type] as? FileAttributeType,
              fileType == .typeSymbolicLink else {
            return false
        }
        let linkURL = URL(fileURLWithPath: path)
        let resolvedPath = linkURL.resolvingSymlinksInPath().standardizedFileURL.path
        let standardizedPath = linkURL.standardizedFileURL.path
        if let driveCRange = standardizedPath.range(of: "/drive_c/", options: .caseInsensitive) {
            let prefixRoot = String(standardizedPath[..<driveCRange.lowerBound])
            return !resolvedPath.hasPrefix(prefixRoot + "/") && resolvedPath != prefixRoot
        }
        return true
    }

    public static func defaultBackupsRoot() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Port86", isDirectory: true)
            .appendingPathComponent("SaveBackups", isDirectory: true)
    }

    public static func itemBackupDirectory(itemID: String, backupsRoot: URL = defaultBackupsRoot()) -> URL {
        let safeID = sanitizePathComponent(itemID)
        return backupsRoot.appendingPathComponent(safeID, isDirectory: true)
    }

    @discardableResult
    public static func createBackup(
        itemID: String,
        directories: [ContainerSaveDirectory],
        backupsRoot: URL = defaultBackupsRoot(),
        prefix: String = "save",
        isPreRestoreSafetySnapshot: Bool = false,
        note: String? = nil,
        now: Date = Date()
    ) throws -> SaveBackupRecord {
        let fm = FileManager.default
        let existingDirs = directories.filter { dir in
            guard !isExternalSymlinkDirectory(dir.path) else { return false }
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue
        }
        guard !existingDirs.isEmpty else {
            throw SaveBackupError.noExistingSaveDirectories
        }

        let targetFolder = itemBackupDirectory(itemID: itemID, backupsRoot: backupsRoot)
        try fm.createDirectory(at: targetFolder, withIntermediateDirectories: true)

        let stamp = formatTimestamp(now)
        let suffix = UUID().uuidString.prefix(4).lowercased()
        let archiveName = "\(prefix)-\(stamp)-\(suffix).zip"
        let archiveURL = targetFolder.appendingPathComponent(archiveName)

        let stagingRoot = fm.temporaryDirectory
            .appendingPathComponent("port86-save-stage-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingRoot) }

        var archivedDirs: [ContainerSaveDirectory] = []
        for dir in existingDirs {
            let subDest = stagingRoot.appendingPathComponent(dir.kind.rawValue, isDirectory: true)
            if dir.kind == .appDataLocal {
                let copiedAny = try copyFilteredLocalAppData(from: URL(fileURLWithPath: dir.path), to: subDest)
                if copiedAny {
                    archivedDirs.append(dir)
                }
            } else {
                try runDitto(arguments: [dir.path, subDest.path])
                archivedDirs.append(dir)
            }
        }
        guard !archivedDirs.isEmpty else {
            throw SaveBackupError.noExistingSaveDirectories
        }

        try runDitto(arguments: ["-c", "-k", "--sequesterRsrc", stagingRoot.path, archiveURL.path])

        let attrs = try fm.attributesOfItem(atPath: archiveURL.path)
        let sizeBytes = (attrs[.size] as? NSNumber)?.uint64Value ?? 0

        let record = SaveBackupRecord(
            id: archiveName,
            itemID: itemID,
            archivePath: archiveURL.path,
            createdAt: now,
            sizeBytes: sizeBytes,
            sourceDirectories: archivedDirs.map(\.path),
            sourceKinds: archivedDirs.map { $0.kind.rawValue },
            isPreRestoreSafetySnapshot: isPreRestoreSafetySnapshot,
            note: note
        )
        try writeMetadata(record, alongside: archiveURL)
        return record
    }

    public static func listBackups(
        itemID: String,
        backupsRoot: URL = defaultBackupsRoot()
    ) -> [SaveBackupRecord] {
        let fm = FileManager.default
        let dir = itemBackupDirectory(itemID: itemID, backupsRoot: backupsRoot)
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var records: [SaveBackupRecord] = []
        for url in entries where url.pathExtension.lowercased() == "zip" {
            let metaURL = metadataURL(for: url)
            if let data = try? Data(contentsOf: metaURL),
               let decoded = try? decoder.decode(SaveBackupRecord.self, from: data) {
                let attrs = try? fm.attributesOfItem(atPath: url.path)
                let liveSize = (attrs?[.size] as? NSNumber)?.uint64Value ?? decoded.sizeBytes
                records.append(SaveBackupRecord(
                    id: decoded.id,
                    itemID: decoded.itemID,
                    archivePath: url.path,
                    createdAt: decoded.createdAt,
                    sizeBytes: liveSize,
                    sourceDirectories: decoded.sourceDirectories,
                    sourceKinds: decoded.sourceKinds,
                    isPreRestoreSafetySnapshot: decoded.isPreRestoreSafetySnapshot,
                    note: decoded.note
                ))
            } else {
                let attrs = try? fm.attributesOfItem(atPath: url.path)
                let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
                let mtime = (attrs?[.modificationDate] as? Date) ?? Date()
                let isSafety = url.lastPathComponent.hasPrefix("pre-restore-")
                records.append(SaveBackupRecord(
                    id: url.lastPathComponent,
                    itemID: itemID,
                    archivePath: url.path,
                    createdAt: mtime,
                    sizeBytes: size,
                    sourceDirectories: [],
                    sourceKinds: [],
                    isPreRestoreSafetySnapshot: isSafety,
                    note: nil
                ))
            }
        }

        return records.sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    public static func restoreBackup(
        _ record: SaveBackupRecord,
        itemID: String,
        targetDirectories: [ContainerSaveDirectory],
        backupsRoot: URL = defaultBackupsRoot(),
        now: Date = Date()
    ) throws -> SaveRestoreResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: record.archivePath) else {
            throw SaveBackupError.archiveMissing(record.archivePath)
        }

        // Extract into a temporary staging folder first to validate archive integrity before touching live saves.
        let extractRoot = fm.temporaryDirectory
            .appendingPathComponent("port86-save-restore-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: extractRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: extractRoot) }

        try runDitto(arguments: ["-x", "-k", record.archivePath, extractRoot.path])

        let targetByKind = Dictionary(uniqueKeysWithValues: targetDirectories.map { ($0.kind.rawValue, $0) })
        let extractedEntries = (try? fm.contentsOfDirectory(
            at: extractRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        let matchedTargets: [(kind: String, sourceURL: URL, destDir: ContainerSaveDirectory)] = extractedEntries.compactMap { entry in
            let kindKey = entry.lastPathComponent
            guard let dest = targetByKind[kindKey], !isExternalSymlinkDirectory(dest.path) else { return nil }
            return (kindKey, entry, dest)
        }
        guard !matchedTargets.isEmpty else {
            throw SaveBackupError.emptyArchive
        }

        // Mandatory safety guard: snapshot current live save directories before overwriting anything.
        let existingBeforeRestore = targetDirectories.filter { dir in
            guard !isExternalSymlinkDirectory(dir.path) else { return false }
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue
        }
        let safetySnapshot: SaveBackupRecord?
        if !existingBeforeRestore.isEmpty {
            safetySnapshot = try createBackup(
                itemID: itemID,
                directories: existingBeforeRestore,
                backupsRoot: backupsRoot,
                prefix: "pre-restore",
                isPreRestoreSafetySnapshot: true,
                note: "Auto safety snapshot before restoring \(record.id)",
                now: now
            )
        } else {
            safetySnapshot = nil
        }

        var restoredKinds: [String] = []
        var restoredPaths: [String] = []
        for item in matchedTargets {
            let destURL = URL(fileURLWithPath: item.destDir.path, isDirectory: true)
            try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if item.destDir.kind == .appDataLocal {
                try fm.createDirectory(at: destURL, withIntermediateDirectories: true)
                let childEntries = (try? fm.contentsOfDirectory(
                    at: item.sourceURL,
                    includingPropertiesForKeys: nil,
                    options: []
                )) ?? []
                for child in childEntries {
                    let childDest = destURL.appendingPathComponent(child.lastPathComponent)
                    if fm.fileExists(atPath: childDest.path) {
                        try fm.removeItem(at: childDest)
                    }
                    try runDitto(arguments: [child.path, childDest.path])
                }
            } else {
                if fm.fileExists(atPath: destURL.path) {
                    try fm.removeItem(at: destURL)
                }
                try runDitto(arguments: [item.sourceURL.path, destURL.path])
            }
            restoredKinds.append(item.kind)
            restoredPaths.append(destURL.path)
        }

        return SaveRestoreResult(
            restoredKinds: restoredKinds,
            restoredPaths: restoredPaths,
            safetySnapshot: safetySnapshot
        )
    }

    public static func deleteBackup(_ record: SaveBackupRecord) throws {
        let fm = FileManager.default
        let archiveURL = URL(fileURLWithPath: record.archivePath)
        if fm.fileExists(atPath: archiveURL.path) {
            try fm.removeItem(at: archiveURL)
        }
        let metaURL = metadataURL(for: archiveURL)
        if fm.fileExists(atPath: metaURL.path) {
            try? fm.removeItem(at: metaURL)
        }
    }

    private static func metadataURL(for archiveURL: URL) -> URL {
        archiveURL.appendingPathExtension("meta.json")
    }

    private static func writeMetadata(_ record: SaveBackupRecord, alongside archiveURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(record)
        try data.write(to: metadataURL(for: archiveURL), options: .atomic)
    }

    private static func sanitizePathComponent(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let result = String(cleaned)
        return result.isEmpty ? "default" : result
    }

    private static func formatTimestamp(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone.current
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        return fmt.string(from: date)
    }

    private static func runDitto(arguments: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = arguments
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(proc.terminationStatus)"
            throw SaveBackupError.dittoFailed(msg)
        }
    }

    private static func copyFilteredLocalAppData(from sourceDir: URL, to destDir: URL) throws -> Bool {
        let fm = FileManager.default
        let entries = (try? fm.contentsOfDirectory(
            at: sourceDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        let kept = entries.filter { entry in
            let name = entry.lastPathComponent.lowercased()
            if skippedLocalAppDataSubdirs.contains(name) {
                return false
            }
            return !isExternalSymlinkDirectory(entry.path)
        }
        guard !kept.isEmpty else { return false }
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        for entry in kept {
            let target = destDir.appendingPathComponent(entry.lastPathComponent)
            try runDitto(arguments: [entry.path, target.path])
        }
        return true
    }
}
