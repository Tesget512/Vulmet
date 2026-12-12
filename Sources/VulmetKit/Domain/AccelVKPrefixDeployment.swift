import CryptoKit
import Darwin
import Foundation

public enum AccelVKSourceKind: String, Codable, Equatable, Sendable {
    case vkd3d
    case dxvk
}

public enum AccelVKDLLArch: String, Codable, Equatable, Sendable {
    case x64
    case x32
}

public struct AccelVKManagedDLLSpec: Equatable, Sendable {
    public let fileName: String
    public let stem: String
    public let arch: AccelVKDLLArch
    public let sourceKind: AccelVKSourceKind
    public let sourceSubdir: String
    public let targetDirRelative: String

    public init(
        fileName: String,
        stem: String,
        arch: AccelVKDLLArch,
        sourceKind: AccelVKSourceKind,
        sourceSubdir: String,
        targetDirRelative: String
    ) {
        self.fileName = fileName
        self.stem = stem
        self.arch = arch
        self.sourceKind = sourceKind
        self.sourceSubdir = sourceSubdir
        self.targetDirRelative = targetDirRelative
    }

    public var relativePath: String {
        "\(targetDirRelative)/\(fileName)"
    }

    public var backupRelativePath: String {
        "\(relativePath)\(AccelVKPrefixDeployment.backupSuffix)"
    }

    public func sourceURL(vkd3dDir: String?, dxvkDir: String?) -> URL? {
        let baseDir: String?
        switch sourceKind {
        case .vkd3d:
            baseDir = vkd3dDir
        case .dxvk:
            baseDir = dxvkDir
        }
        guard let raw = baseDir?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: raw, isDirectory: true)
            .appendingPathComponent(sourceSubdir, isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
    }
}

public struct AccelVKDeployedFileRecord: Codable, Equatable, Sendable {
    public let relativePath: String
    public let arch: AccelVKDLLArch
    public let sourceKind: AccelVKSourceKind
    public let sha256: String
    public let size: UInt64
    public let hadOriginalBackup: Bool
    public let backupRelativePath: String?

    public init(
        relativePath: String,
        arch: AccelVKDLLArch,
        sourceKind: AccelVKSourceKind,
        sha256: String,
        size: UInt64,
        hadOriginalBackup: Bool,
        backupRelativePath: String?
    ) {
        self.relativePath = relativePath
        self.arch = arch
        self.sourceKind = sourceKind
        self.sha256 = sha256
        self.size = size
        self.hadOriginalBackup = hadOriginalBackup
        self.backupRelativePath = backupRelativePath
    }
}

public struct AccelVKDeploymentManifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let deployedAt: Int
    public let accelvkVersion: String?
    public let vkd3dVersion: String?
    public let dxvkVersion: String?
    public let deployedStems: [String]
    public let files: [AccelVKDeployedFileRecord]

    public init(
        schemaVersion: Int = AccelVKDeploymentManifest.currentSchemaVersion,
        deployedAt: Int,
        accelvkVersion: String?,
        vkd3dVersion: String?,
        dxvkVersion: String?,
        deployedStems: [String],
        files: [AccelVKDeployedFileRecord]
    ) {
        self.schemaVersion = schemaVersion
        self.deployedAt = deployedAt
        self.accelvkVersion = accelvkVersion
        self.vkd3dVersion = vkd3dVersion
        self.dxvkVersion = dxvkVersion
        self.deployedStems = deployedStems
        self.files = files
    }
}

public struct AccelVKDeployResult: Equatable, Sendable {
    public let deployedCount: Int
    public let backedUpCount: Int
    public let reusedBackupCount: Int
    public let manifest: AccelVKDeploymentManifest

    public init(
        deployedCount: Int,
        backedUpCount: Int,
        reusedBackupCount: Int,
        manifest: AccelVKDeploymentManifest
    ) {
        self.deployedCount = deployedCount
        self.backedUpCount = backedUpCount
        self.reusedBackupCount = reusedBackupCount
        self.manifest = manifest
    }
}

public struct AccelVKRestoreResult: Equatable, Sendable {
    public let didChange: Bool
    public let restoredFromBackupCount: Int
    public let removedDeployedCount: Int
    public let removedOverrides: [String]
    public let removedManifest: Bool

    public init(
        didChange: Bool,
        restoredFromBackupCount: Int,
        removedDeployedCount: Int,
        removedOverrides: [String],
        removedManifest: Bool
    ) {
        self.didChange = didChange
        self.restoredFromBackupCount = restoredFromBackupCount
        self.removedDeployedCount = removedDeployedCount
        self.removedOverrides = removedOverrides
        self.removedManifest = removedManifest
    }
}

public enum AccelVKPrefixDeploymentError: LocalizedError, Equatable {
    case noLayerPayloadsProvided
    case noDLLFilesDeployed
    case atomicReplaceFailed(source: String, destination: String, code: Int32)
    case registryCleanupFailedWhileOnline(prefixPath: String, exitCode: Int32, stderr: String)

    public var errorDescription: String? {
        switch self {
        case .noLayerPayloadsProvided:
            return "Neither vkd3d-proton nor DXVK-Upstream layer directories were provided for AccelVK deployment."
        case .noDLLFilesDeployed:
            return "No vkd3d-proton or DXVK-Upstream DLL files were found to deploy."
        case let .atomicReplaceFailed(source, destination, code):
            return "Atomic file replace failed (\(source) -> \(destination), errno=\(code))."
        case let .registryCleanupFailedWhileOnline(prefixPath, exitCode, stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.isEmpty {
                return "Failed to clear AccelVK DllOverrides on active prefix \(prefixPath) (exit \(exitCode))."
            }
            return "Failed to clear AccelVK DllOverrides on active prefix \(prefixPath) (exit \(exitCode)): \(detail)"
        }
    }
}

public enum AccelVKPrefixDeployment {
    public static let backupSuffix = ".vulmet-orig"
    public static let manifestFileName = ".vulmet-accelvk-manifest.json"
    public static let legacyMarkerFileName = ".vulmet-accelvk.json"
    public static let port86LegacyMarkerFileName = ".port86-accelvk.json"

    public static let managedOverrideStems: [String] = [
        "d3d12",
        "d3d12core",
        "dxgi",
        "d3d11",
        "d3d10core",
        "d3d9",
        "d3d8",
    ]

    public static let managedDLLSpecs: [AccelVKManagedDLLSpec] = [
        // vkd3d-proton (DX12)
        AccelVKManagedDLLSpec(fileName: "d3d12.dll", stem: "d3d12", arch: .x64, sourceKind: .vkd3d, sourceSubdir: "x64", targetDirRelative: "drive_c/windows/system32"),
        AccelVKManagedDLLSpec(fileName: "d3d12.dll", stem: "d3d12", arch: .x32, sourceKind: .vkd3d, sourceSubdir: "x86", targetDirRelative: "drive_c/windows/syswow64"),
        AccelVKManagedDLLSpec(fileName: "d3d12core.dll", stem: "d3d12core", arch: .x64, sourceKind: .vkd3d, sourceSubdir: "x64", targetDirRelative: "drive_c/windows/system32"),
        AccelVKManagedDLLSpec(fileName: "d3d12core.dll", stem: "d3d12core", arch: .x32, sourceKind: .vkd3d, sourceSubdir: "x86", targetDirRelative: "drive_c/windows/syswow64"),
        // DXVK-Upstream (DXGI / DX11 / DX10 / DX9 / DX8)
        AccelVKManagedDLLSpec(fileName: "dxgi.dll", stem: "dxgi", arch: .x64, sourceKind: .dxvk, sourceSubdir: "x64", targetDirRelative: "drive_c/windows/system32"),
        AccelVKManagedDLLSpec(fileName: "dxgi.dll", stem: "dxgi", arch: .x32, sourceKind: .dxvk, sourceSubdir: "x32", targetDirRelative: "drive_c/windows/syswow64"),
        AccelVKManagedDLLSpec(fileName: "d3d11.dll", stem: "d3d11", arch: .x64, sourceKind: .dxvk, sourceSubdir: "x64", targetDirRelative: "drive_c/windows/system32"),
        AccelVKManagedDLLSpec(fileName: "d3d11.dll", stem: "d3d11", arch: .x32, sourceKind: .dxvk, sourceSubdir: "x32", targetDirRelative: "drive_c/windows/syswow64"),
        AccelVKManagedDLLSpec(fileName: "d3d10core.dll", stem: "d3d10core", arch: .x64, sourceKind: .dxvk, sourceSubdir: "x64", targetDirRelative: "drive_c/windows/system32"),
        AccelVKManagedDLLSpec(fileName: "d3d10core.dll", stem: "d3d10core", arch: .x32, sourceKind: .dxvk, sourceSubdir: "x32", targetDirRelative: "drive_c/windows/syswow64"),
        AccelVKManagedDLLSpec(fileName: "d3d9.dll", stem: "d3d9", arch: .x64, sourceKind: .dxvk, sourceSubdir: "x64", targetDirRelative: "drive_c/windows/system32"),
        AccelVKManagedDLLSpec(fileName: "d3d9.dll", stem: "d3d9", arch: .x32, sourceKind: .dxvk, sourceSubdir: "x32", targetDirRelative: "drive_c/windows/syswow64"),
        AccelVKManagedDLLSpec(fileName: "d3d8.dll", stem: "d3d8", arch: .x64, sourceKind: .dxvk, sourceSubdir: "x64", targetDirRelative: "drive_c/windows/system32"),
        AccelVKManagedDLLSpec(fileName: "d3d8.dll", stem: "d3d8", arch: .x32, sourceKind: .dxvk, sourceSubdir: "x32", targetDirRelative: "drive_c/windows/syswow64"),
    ]

    private struct LegacyMarkerPayload: Codable {
        let accelvkVersion: String?
        let vkd3dVersion: String?
        let dxvkVersion: String?
        let deployedAt: Int

        enum CodingKeys: String, CodingKey {
            case accelvkVersion = "accelvk_version"
            case vkd3dVersion = "vkd3d_version"
            case dxvkVersion = "dxvk_version"
            case deployedAt = "deployed_at"
        }
    }

    private static let wineBuiltinSignature = Data("Wine builtin DLL".utf8)
    private static let winePlaceholderSignature = Data("Wine placeholder DLL".utf8)
    private static let accelVKPayloadSignatures: [Data] = [
        Data("vkd3d-proton".utf8),
        Data("allow_fl_without_sparse".utf8),
        Data("DxvkAdapter".utf8),
        Data("dxvk-".utf8),
    ]

    public static func manifestURL(forPrefix prefixPath: String) -> URL {
        URL(fileURLWithPath: prefixPath, isDirectory: true)
            .standardizedFileURL
            .appendingPathComponent(manifestFileName, isDirectory: false)
    }

    public static func computeSHA256AndSize(at url: URL) throws -> (sha256: String, size: UInt64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var totalSize: UInt64 = 0
        while true {
            let chunk = try handle.read(upToCount: 262_144) ?? Data()
            if chunk.isEmpty { break }
            totalSize += UInt64(chunk.count)
            hasher.update(data: chunk)
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (sha256: hex, size: totalSize)
    }

    /// Inspects the PE DOS stub/header for Wine's builtin or placeholder DLL signature.
    public static func isWineBuiltinOrPlaceholderDLL(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4096), !header.isEmpty else {
            return false
        }
        return header.range(of: wineBuiltinSignature) != nil
            || header.range(of: winePlaceholderSignature) != nil
    }

    private static func looksLikeAccelVKPayload(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else {
            return false
        }
        for sig in accelVKPayloadSignatures {
            if data.range(of: sig) != nil {
                return true
            }
        }
        return false
    }

    public static func readManifest(at prefixPath: String) -> AccelVKDeploymentManifest? {
        let trimmed = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let url = manifestURL(forPrefix: trimmed)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AccelVKDeploymentManifest.self, from: data)
    }

    /// Returns `true` when the prefix has an active AccelVK deployment manifest, legacy marker,
    /// or any `.vulmet-orig` backup for a managed AccelVK DLL.
    public static func hasActiveDeployment(at prefixPath: String) -> Bool {
        let trimmed = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL
        if fm.fileExists(atPath: root.appendingPathComponent(manifestFileName).path)
            || fm.fileExists(atPath: root.appendingPathComponent(legacyMarkerFileName).path)
            || fm.fileExists(atPath: root.appendingPathComponent(port86LegacyMarkerFileName).path) {
            return true
        }
        for spec in managedDLLSpecs {
            let backupURL = root.appendingPathComponent(spec.backupRelativePath)
            if fm.fileExists(atPath: backupURL.path) {
                return true
            }
        }
        return false
    }

    private static func atomicCopy(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        let parent = dst.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appendingPathComponent(".\(dst.lastPathComponent).vulmet-tmp.\(UUID().uuidString)")
        do {
            try fm.copyItem(at: src, to: stage)
            if Darwin.rename(stage.path, dst.path) != 0 {
                let code = errno
                try? fm.removeItem(at: stage)
                throw AccelVKPrefixDeploymentError.atomicReplaceFailed(
                    source: stage.path,
                    destination: dst.path,
                    code: code
                )
            }
        } catch {
            try? fm.removeItem(at: stage)
            throw error
        }
    }

    private static func atomicRename(from src: URL, to dst: URL) throws {
        let parent = dst.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        if Darwin.rename(src.path, dst.path) != 0 {
            throw AccelVKPrefixDeploymentError.atomicReplaceFailed(
                source: src.path,
                destination: dst.path,
                code: errno
            )
        }
    }

    /// Reversibly deploys vkd3d-proton and DXVK-Upstream DLLs into a Wine prefix:
    /// - Preserves any existing `<dll>.vulmet-orig` backup untouched across repeated deploys.
    /// - Atomically backs up original Wine/pre-existing DLLs to `<dll>.vulmet-orig` before overwriting,
    ///   without ever backing up an already-deployed AccelVK DLL as an original.
    /// - Records files that had no original (e.g. `system32/d3d8.dll`) with `hadOriginalBackup = false`.
    /// - Writes `.vulmet-accelvk-manifest.json` (plus `.vulmet-accelvk.json` for discovery compatibility)
    ///   and persists `native,builtin` `DllOverrides` in `HKCU\Software\Wine\DllOverrides`.
    @discardableResult
    public static func deploy(
        prefixPath: String,
        vkd3dDir: String?,
        dxvkDir: String?,
        accelvkVersion: String?,
        vkd3dVersion: String?,
        dxvkVersion: String?,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> AccelVKDeployResult {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let hasPayloads = (vkd3dDir?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            || (dxvkDir?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        guard hasPayloads else {
            throw AccelVKPrefixDeploymentError.noLayerPayloadsProvided
        }

        return try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            let fm = FileManager.default
            let sys32 = root.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
            let syswow64 = root.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
            try fm.createDirectory(at: sys32, withIntermediateDirectories: true)
            var isWowDir: ObjCBool = false
            let hasSyswow64 = fm.fileExists(atPath: syswow64.path, isDirectory: &isWowDir) && isWowDir.boolValue

            let existingManifest = readManifest(at: root.path)
            let existingByPath: [String: AccelVKDeployedFileRecord] = Dictionary(
                uniqueKeysWithValues: (existingManifest?.files ?? []).map { ($0.relativePath, $0) }
            )
            let hasLegacyMarker = fm.fileExists(atPath: root.appendingPathComponent(legacyMarkerFileName).path)
                || fm.fileExists(atPath: root.appendingPathComponent(port86LegacyMarkerFileName).path)

            var records: [AccelVKDeployedFileRecord] = []
            var deployedStems: [String] = []
            var seenStems = Set<String>()
            var backedUpCount = 0
            var reusedBackupCount = 0

            for spec in managedDLLSpecs {
                if spec.arch == .x32 && !hasSyswow64 {
                    continue
                }
                guard let srcURL = spec.sourceURL(vkd3dDir: vkd3dDir, dxvkDir: dxvkDir),
                      fm.fileExists(atPath: srcURL.path) else {
                    continue
                }

                let (srcSHA, srcSize) = try computeSHA256AndSize(at: srcURL)
                let dstURL = root.appendingPathComponent(spec.relativePath, isDirectory: false)
                let backupURL = root.appendingPathComponent(spec.backupRelativePath, isDirectory: false)

                let hadOriginalBackup: Bool
                let backupRelPath: String?

                if fm.fileExists(atPath: backupURL.path) {
                    // Never overwrite an existing original backup on repeated deployments.
                    hadOriginalBackup = true
                    backupRelPath = spec.backupRelativePath
                    reusedBackupCount += 1
                } else if !fm.fileExists(atPath: dstURL.path) {
                    // File did not exist originally (e.g. system32/d3d8.dll on fresh prefixes).
                    hadOriginalBackup = false
                    backupRelPath = nil
                } else {
                    let existingTargetHash = try? computeSHA256AndSize(at: dstURL)
                    let matchesRecordedDeploy: Bool = {
                        guard let prev = existingByPath[spec.relativePath],
                              let current = existingTargetHash else {
                            return false
                        }
                        return prev.sha256 == current.sha256 && prev.size == current.size
                    }()

                    if matchesRecordedDeploy {
                        // Already our deployed AccelVK DLL; do not back it up as `.vulmet-orig`.
                        hadOriginalBackup = false
                        backupRelPath = nil
                    } else if isWineBuiltinOrPlaceholderDLL(at: dstURL) {
                        try atomicCopy(from: dstURL, to: backupURL)
                        hadOriginalBackup = true
                        backupRelPath = spec.backupRelativePath
                        backedUpCount += 1
                    } else if hasLegacyMarker
                        || existingTargetHash?.sha256 == srcSHA
                        || looksLikeAccelVKPayload(at: dstURL) {
                        // Pre-manifest AccelVK DLL already in place; avoid poisoning `.vulmet-orig`.
                        hadOriginalBackup = false
                        backupRelPath = nil
                    } else {
                        try atomicCopy(from: dstURL, to: backupURL)
                        hadOriginalBackup = true
                        backupRelPath = spec.backupRelativePath
                        backedUpCount += 1
                    }
                }

                try atomicCopy(from: srcURL, to: dstURL)

                records.append(AccelVKDeployedFileRecord(
                    relativePath: spec.relativePath,
                    arch: spec.arch,
                    sourceKind: spec.sourceKind,
                    sha256: srcSHA,
                    size: srcSize,
                    hadOriginalBackup: hadOriginalBackup,
                    backupRelativePath: backupRelPath
                ))

                if seenStems.insert(spec.stem).inserted {
                    deployedStems.append(spec.stem)
                }
            }

            guard !records.isEmpty else {
                throw AccelVKPrefixDeploymentError.noDLLFilesDeployed
            }

            // Persist base graphics DLL overrides to HKCU\Software\Wine\DllOverrides so per-executable
            // AppDefaults\<exe>\DllOverrides (e.g. steamwebhelper.exe) win naturally under .accelvk.
            if !deployedStems.isEmpty {
                _ = try WineRegistryEditor.applyDLLOverrides(
                    prefixPath: root.path,
                    overrides: deployedStems.map { (dll: $0, mode: "native,builtin") },
                    wineBinaryPath: wineBinaryPath,
                    wineserverPath: wineserverPath,
                    frameworksDir: frameworksDir
                )
            }

            let now = Int(Date().timeIntervalSince1970)
            let manifest = AccelVKDeploymentManifest(
                schemaVersion: AccelVKDeploymentManifest.currentSchemaVersion,
                deployedAt: now,
                accelvkVersion: accelvkVersion,
                vkd3dVersion: vkd3dVersion,
                dxvkVersion: dxvkVersion,
                deployedStems: deployedStems,
                files: records
            )

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let manifestData = try encoder.encode(manifest)
            try manifestData.write(to: root.appendingPathComponent(manifestFileName), options: .atomic)

            // Keep `.vulmet-accelvk.json` in sync for prefix discovery compatibility.
            let legacyMarker = LegacyMarkerPayload(
                accelvkVersion: accelvkVersion,
                vkd3dVersion: vkd3dVersion,
                dxvkVersion: dxvkVersion,
                deployedAt: now
            )
            let legacyData = try encoder.encode(legacyMarker)
            try legacyData.write(to: root.appendingPathComponent(legacyMarkerFileName), options: .atomic)

            return AccelVKDeployResult(
                deployedCount: records.count,
                backedUpCount: backedUpCount,
                reusedBackupCount: reusedBackupCount,
                manifest: manifest
            )
        }
    }

    /// Restores a Wine prefix from an AccelVK deployment back to its original DLLs and registry state:
    /// - Atomically restores every `<dll>.vulmet-orig` backup over `<dll>` and removes the backup file.
    /// - Removes deployed AccelVK DLLs that had no original backup (e.g. `system32/d3d8.dll`) or match
    ///   the manifest/legacy deployment without a Wine builtin signature.
    /// - Removes `.vulmet-accelvk-manifest.json` (and legacy `.vulmet-accelvk.json` / `.port86-accelvk.json`).
    /// - Clears managed AccelVK `DllOverrides` from `HKCU\Software\Wine\DllOverrides` safely.
    @discardableResult
    public static func restorePrefix(
        at prefixPath: String,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> AccelVKRestoreResult {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        return try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            let fm = FileManager.default
            let manifest = readManifest(at: root.path)
            let manifestByPath: [String: AccelVKDeployedFileRecord] = Dictionary(
                uniqueKeysWithValues: (manifest?.files ?? []).map { ($0.relativePath, $0) }
            )
            let manifestFileURL = root.appendingPathComponent(manifestFileName)
            let legacyMarkerURL = root.appendingPathComponent(legacyMarkerFileName)
            let port86MarkerURL = root.appendingPathComponent(port86LegacyMarkerFileName)
            let hadLegacyMarker = fm.fileExists(atPath: legacyMarkerURL.path)
                || fm.fileExists(atPath: port86MarkerURL.path)

            var orderedPaths: [String] = []
            var seenPaths = Set<String>()
            for record in manifest?.files ?? [] {
                if seenPaths.insert(record.relativePath).inserted {
                    orderedPaths.append(record.relativePath)
                }
            }
            for spec in managedDLLSpecs {
                if seenPaths.insert(spec.relativePath).inserted {
                    orderedPaths.append(spec.relativePath)
                }
            }

            var restoredFromBackupCount = 0
            var removedDeployedCount = 0

            for relPath in orderedPaths {
                let record = manifestByPath[relPath]
                let dstURL = root.appendingPathComponent(relPath, isDirectory: false)
                let backupRelPath = record?.backupRelativePath ?? "\(relPath)\(backupSuffix)"
                let backupURL = root.appendingPathComponent(backupRelPath, isDirectory: false)

                if fm.fileExists(atPath: backupURL.path) {
                    try atomicRename(from: backupURL, to: dstURL)
                    restoredFromBackupCount += 1
                    continue
                }

                guard fm.fileExists(atPath: dstURL.path) else {
                    continue
                }

                if let record {
                    let onDisk = try? computeSHA256AndSize(at: dstURL)
                    let matchesRecord = onDisk?.sha256 == record.sha256 && onDisk?.size == record.size
                    let shouldRemoveUnbacked = !record.hadOriginalBackup
                        && (matchesRecord || (!isWineBuiltinOrPlaceholderDLL(at: dstURL) && looksLikeAccelVKPayload(at: dstURL)))
                    if matchesRecord || shouldRemoveUnbacked {
                        try fm.removeItem(at: dstURL)
                        removedDeployedCount += 1
                    }
                } else if hadLegacyMarker,
                          !isWineBuiltinOrPlaceholderDLL(at: dstURL) {
                    try fm.removeItem(at: dstURL)
                    removedDeployedCount += 1
                }
            }

            var removedManifest = false
            for markerURL in [manifestFileURL, legacyMarkerURL, port86MarkerURL] {
                if fm.fileExists(atPath: markerURL.path) {
                    try fm.removeItem(at: markerURL)
                    removedManifest = true
                }
            }

            var stemSet = Set(managedOverrideStems)
            for stem in manifest?.deployedStems ?? [] {
                let normalized = WineLaunchEnvironment.normalizeDLLOverrideKey(stem)
                if !normalized.isEmpty {
                    stemSet.insert(normalized)
                }
            }

            let removedOverrides = try clearManagedDLLOverrides(
                prefixRoot: root,
                stems: stemSet,
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            )

            let didChange = restoredFromBackupCount > 0
                || removedDeployedCount > 0
                || removedManifest
                || !removedOverrides.isEmpty

            return AccelVKRestoreResult(
                didChange: didChange,
                restoredFromBackupCount: restoredFromBackupCount,
                removedDeployedCount: removedDeployedCount,
                removedOverrides: removedOverrides,
                removedManifest: removedManifest
            )
        }
    }

    private static func clearManagedDLLOverrides(
        prefixRoot: URL,
        stems: Set<String>,
        wineBinaryPath: String?,
        wineserverPath: String?,
        frameworksDir: String?
    ) throws -> [String] {
        guard !stems.isEmpty else { return [] }
        let userRegURL = prefixRoot.appendingPathComponent("user.reg", isDirectory: false)
        let userReg = WineRegistryEditor.readRegistryFileIfExists(at: userRegURL)
        let existing = WineRegistryEditor.readSectionValues(
            in: userReg,
            section: "[Software\\\\Wine\\\\DllOverrides]"
        )

        var matchingRawKeys: [String] = []
        for rawKey in existing.keys {
            let norm = WineLaunchEnvironment.normalizeDLLOverrideKey(rawKey)
            if stems.contains(norm) {
                matchingRawKeys.append(rawKey)
            }
        }
        matchingRawKeys.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

        if WineRegistryCommandRunner.isPrefixOnline(prefixRoot.path) {
            let deleteNames = matchingRawKeys.isEmpty ? stems.sorted() : matchingRawKeys
            guard let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) else {
                throw AccelVKPrefixDeploymentError.registryCleanupFailedWhileOnline(
                    prefixPath: prefixRoot.path,
                    exitCode: -1,
                    stderr: "No Wine engine available to delete DllOverrides on an active prefix."
                )
            }
            var cleared: [String] = []
            for keyName in deleteNames {
                let plan = WineRegistryCommandPlan(
                    wineInvocations: [
                        WineRegistryCommandPlan.regDeleteArguments(
                            key: WineRegistryCommandPlan.dllOverridesKey,
                            valueName: keyName
                        ),
                    ],
                    flushWithWineserver: false
                )
                let result = WineRegistryCommandRunner.execute(
                    plan: plan,
                    prefixPath: prefixRoot.path,
                    engine: engine
                )
                if result.succeeded {
                    cleared.append(keyName)
                } else if matchingRawKeys.contains(keyName) {
                    throw AccelVKPrefixDeploymentError.registryCleanupFailedWhileOnline(
                        prefixPath: prefixRoot.path,
                        exitCode: result.lastExitCode,
                        stderr: result.stderr
                    )
                }
            }
            return cleared
        }

        guard !matchingRawKeys.isEmpty else { return [] }

        let removalQuotedKeys = Set(matchingRawKeys.map {
            "\"\(WineRegistryEditor.escapeRegString($0))\""
        })
        let changed = try WineRegistryEditor.updateRegistryFile(at: userRegURL, createIfMissing: false) { existingUser in
            WineRegistryEditor.applySectionMutations(
                in: existingUser,
                section: "[Software\\\\Wine\\\\DllOverrides]",
                updates: [],
                removals: removalQuotedKeys
            )
        }
        return changed ? matchingRawKeys : []
    }
}
