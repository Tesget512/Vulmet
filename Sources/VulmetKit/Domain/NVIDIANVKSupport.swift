import CryptoKit
import Darwin
import Foundation

// MARK: - Upstream NVIDIA NVK Constants & Manifest Contract
// Aligned with:
// - HighDelay/nvidia-macos-driver-nvk (nvk/wine-macos/provider.py, setup.mm, INSTALL.md, README.md)
// - HighDelay/yaagl-nvk (src/wine/nvk.ts, src/wine/nvk-contract.ts)

public enum NVIDIANVKPaths {
    public static let systemProviderRoot = "/Library/GPUBundles/nvmtl/wine"
    public static let systemDriverVersionFile = "/Library/GPUBundles/nvmtl/VERSION"
    public static let upstreamRepo = "HighDelay/nvidia-macos-driver-nvk"
    public static let upstreamReleasesURL = "https://github.com/HighDelay/nvidia-macos-driver-nvk/releases"
    public static let managedLayerFolderName = ManagedLayerKind.nvidiaNVK.storageFolderName
    public static let manifestFileName = "nvk-wine-runtime.json"
    public static let prefixManifestFileName = ".vulmet-nvk-manifest.json"
}

public struct NVIDIANVKProviderManifest: Codable, Equatable, Sendable {
    public struct Platform: Codable, Equatable, Sendable {
        public let os: String?
        public let arch: String?
        public let minimumMacos: String?

        enum CodingKeys: String, CodingKey {
            case os, arch
            case minimumMacos = "minimum_macos"
        }

        public init(os: String? = "macos", arch: String? = "x86_64", minimumMacos: String? = "15.5") {
            self.os = os
            self.arch = arch
            self.minimumMacos = minimumMacos
        }
    }

    public struct BinaryEntry: Codable, Equatable, Sendable {
        public let path: String
        public let sha256: String?

        public init(path: String, sha256: String? = nil) {
            self.path = path
            self.sha256 = sha256
        }
    }

    public struct DXVKInfo: Codable, Equatable, Sendable {
        public let version: String?
        public let forkVersion: String?
        public let modified: Bool?

        enum CodingKeys: String, CodingKey {
            case version
            case forkVersion = "fork_version"
            case modified
        }

        public init(version: String? = nil, forkVersion: String? = nil, modified: Bool? = nil) {
            self.version = version
            self.forkVersion = forkVersion
            self.modified = modified
        }
    }

    public struct VKD3DInfo: Codable, Equatable, Sendable {
        public let version: String?
        public let forkVersion: String?
        public let sourceRevision: String?

        enum CodingKeys: String, CodingKey {
            case version
            case forkVersion = "fork_version"
            case sourceRevision = "source_revision"
        }

        public init(version: String? = nil, forkVersion: String? = nil, sourceRevision: String? = nil) {
            self.version = version
            self.forkVersion = forkVersion
            self.sourceRevision = sourceRevision
        }
    }

    public struct DLSSInfo: Codable, Equatable, Sendable {
        public let nvapiVersion: String?
        public let ngxVersion: String?
        public let buildRecord: String?

        enum CodingKeys: String, CodingKey {
            case nvapiVersion = "nvapi_version"
            case ngxVersion = "ngx_version"
            case buildRecord = "build_record"
        }

        public init(nvapiVersion: String? = nil, ngxVersion: String? = nil, buildRecord: String? = nil) {
            self.nvapiVersion = nvapiVersion
            self.ngxVersion = ngxVersion
            self.buildRecord = buildRecord
        }
    }

    public struct PresentationInfo: Codable, Equatable, Sendable {
        public let wineChildOptions: Int?
        public let hdr: Bool?

        enum CodingKeys: String, CodingKey {
            case wineChildOptions = "wine_child_options"
            case hdr
        }

        public init(wineChildOptions: Int? = nil, hdr: Bool? = nil) {
            self.wineChildOptions = wineChildOptions
            self.hdr = hdr
        }
    }

    public let schemaVersion: Int
    public let kind: String?
    public let runtimeId: String
    public let sourceRuntimeId: String?
    public let platform: Platform?
    public let entry: BinaryEntry?
    public let renderer: BinaryEntry?
    public let files: [String: String]?
    public let dxvk: DXVKInfo?
    public let vkd3d: VKD3DInfo?
    public let dlss: DLSSInfo?
    public let presentation: PresentationInfo?
    public let launchDefaults: [String: String]?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case kind
        case runtimeId = "runtime_id"
        case sourceRuntimeId = "source_runtime_id"
        case platform, entry, renderer, files, dxvk, vkd3d, dlss, presentation
        case launchDefaults = "launch_defaults"
    }
}

public enum NVIDIANVKProviderSource: String, Codable, Equatable, Sendable {
    case system
    case managed
    case custom
}

public enum NVIDIANVKReadinessState: Equatable, Sendable {
    /// Both disk provider (`/Library/GPUBundles/nvmtl/wine` or managed copy) and kernel driver (`NVAccel`/`NVRM`) are active.
    case ready
    /// Disk provider is valid, but neither `NVAccel` nor `NVRM` is currently loaded in IORegistry.
    case driverNotLoaded
    /// Provider directory exists on disk, but manifest or critical files are missing/corrupt.
    case providerIncomplete(missingFiles: [String])
    /// No provider directory found on disk.
    case providerMissing
}

public struct NVIDIANVKProviderInspection: Equatable, Sendable {
    public let readiness: NVIDIANVKReadinessState
    public let source: NVIDIANVKProviderSource?
    public let rootPath: String?
    public let version: String?
    public let runtimeID: String?
    public let dxvkVersion: String?
    public let vkd3dVersion: String?
    public let nvapiVersion: String?
    public let ngxVersion: String?
    public let supportsDXVK: Bool
    public let supportsD3D12: Bool
    public let supportsDLSS: Bool
    public let has32BitDXVK: Bool
    public let has32BitVKD3D: Bool
    public let missingFiles: [String]
    public let driverDetection: NVIDIADriverDetection
    public let latestUpstreamTag: String?

    public var isDiskProviderValid: Bool {
        readiness == .ready || readiness == .driverNotLoaded
    }

    /// Strict dual-layer readiness gate: true ONLY when both disk provider AND loaded NVIDIA kernel driver pass.
    public var isUsableForLaunch: Bool {
        readiness == .ready
    }

    public var hasUpstreamUpdate: Bool {
        guard let latest = latestUpstreamTag, !latest.isEmpty,
              let current = version, !current.isEmpty else {
            return false
        }
        return NVIDIANVKVersionComparator.isNewer(candidate: latest, than: current)
    }

    public init(
        readiness: NVIDIANVKReadinessState,
        source: NVIDIANVKProviderSource? = nil,
        rootPath: String? = nil,
        version: String? = nil,
        runtimeID: String? = nil,
        dxvkVersion: String? = nil,
        vkd3dVersion: String? = nil,
        nvapiVersion: String? = nil,
        ngxVersion: String? = nil,
        supportsDXVK: Bool = false,
        supportsD3D12: Bool = false,
        supportsDLSS: Bool = false,
        has32BitDXVK: Bool = false,
        has32BitVKD3D: Bool = false,
        missingFiles: [String] = [],
        driverDetection: NVIDIADriverDetection = NVIDIADriverDetection(),
        latestUpstreamTag: String? = nil
    ) {
        self.readiness = readiness
        self.source = source
        self.rootPath = rootPath
        self.version = version
        self.runtimeID = runtimeID
        self.dxvkVersion = dxvkVersion
        self.vkd3dVersion = vkd3dVersion
        self.nvapiVersion = nvapiVersion
        self.ngxVersion = ngxVersion
        self.supportsDXVK = supportsDXVK
        self.supportsD3D12 = supportsD3D12
        self.supportsDLSS = supportsDLSS
        self.has32BitDXVK = has32BitDXVK
        self.has32BitVKD3D = has32BitVKD3D
        self.missingFiles = missingFiles
        self.driverDetection = driverDetection
        self.latestUpstreamTag = latestUpstreamTag
    }

    public func withLatestUpstreamTag(_ tag: String?) -> NVIDIANVKProviderInspection {
        NVIDIANVKProviderInspection(
            readiness: readiness,
            source: source,
            rootPath: rootPath,
            version: version,
            runtimeID: runtimeID,
            dxvkVersion: dxvkVersion,
            vkd3dVersion: vkd3dVersion,
            nvapiVersion: nvapiVersion,
            ngxVersion: ngxVersion,
            supportsDXVK: supportsDXVK,
            supportsD3D12: supportsD3D12,
            supportsDLSS: supportsDLSS,
            has32BitDXVK: has32BitDXVK,
            has32BitVKD3D: has32BitVKD3D,
            missingFiles: missingFiles,
            driverDetection: driverDetection,
            latestUpstreamTag: tag
        )
    }
}

public enum NVIDIANVKVersionComparator {
    /// Extracts numeric version components from tags like `"v3.4.1-nvk"`, `"3.4-nvk"`, `"3.2.1"`.
    public static func numericComponents(from raw: String) -> [Int]? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        if let dash = s.firstIndex(of: "-") {
            s = String(s[..<dash])
        }
        let parts = s.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return nil }
        var nums: [Int] = []
        for part in parts {
            guard let n = Int(part) else { return nil }
            nums.append(n)
        }
        return nums
    }

    public static func isNewer(candidate: String, than current: String) -> Bool {
        guard let a = numericComponents(from: candidate),
              let b = numericComponents(from: current) else {
            return false
        }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv {
                return av > bv
            }
        }
        return false
    }
}

// MARK: - Provider Inspector (Dual-Layer Readiness)

public enum NVIDIANVKProviderInspector {
    public static let criticalFiles: [String] = [
        "nvk-wine-runtime.json",
        "lib/libnvk_wine.dylib",
        "lib/libnvk_renderer.dylib",
        "lib/libMoltenVK.dylib",
        "bin/nvk-runtime",
        "dxvk/x64/d3d11.dll",
        "dxvk/x64/dxgi.dll",
    ]

    private struct ManagedCurrentPointer: Decodable {
        let version: String?
        let path: String
    }

    /// Inspects NVIDIA NVK readiness across both:
    /// 1. Disk provider (`managedLayerRoot` if explicitly installed in Vulmet, otherwise `systemRoot` `/Library/GPUBundles/nvmtl/wine`);
    /// 2. Live kernel driver state (`driverDetection.driverLoaded`, checking `NVAccel` / `NVRM`).
    public static func inspect(
        systemRoot: String = NVIDIANVKPaths.systemProviderRoot,
        managedLayerRoot: URL? = nil,
        driverDetection: NVIDIADriverDetection,
        latestUpstreamTag: String? = nil,
        fileManager: FileManager = .default
    ) -> NVIDIANVKProviderInspection {
        // If user explicitly installed a standalone user-space provider via Vulmet's layer manager,
        // inspect it first; otherwise prefer the driver-installed system provider.
        if let managedRoot = managedLayerRoot,
           let managedCandidate = resolveManagedProviderDirectory(at: managedRoot, fileManager: fileManager) {
            let result = inspectDirectory(
                at: managedCandidate.directory,
                source: .managed,
                explicitVersion: managedCandidate.version,
                driverDetection: driverDetection,
                latestUpstreamTag: latestUpstreamTag,
                fileManager: fileManager
            )
            if result.isDiskProviderValid {
                return result
            }
        }

        let systemURL = URL(fileURLWithPath: systemRoot, isDirectory: true)
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: systemURL.path, isDirectory: &isDir), isDir.boolValue {
            return inspectDirectory(
                at: systemURL,
                source: .system,
                explicitVersion: readVersionFile(near: systemURL, fileManager: fileManager),
                driverDetection: driverDetection,
                latestUpstreamTag: latestUpstreamTag,
                fileManager: fileManager
            )
        }

        return NVIDIANVKProviderInspection(
            readiness: .providerMissing,
            source: nil,
            rootPath: nil,
            version: nil,
            runtimeID: nil,
            dxvkVersion: nil,
            vkd3dVersion: nil,
            nvapiVersion: nil,
            ngxVersion: nil,
            supportsDXVK: false,
            supportsD3D12: false,
            supportsDLSS: false,
            has32BitDXVK: false,
            has32BitVKD3D: false,
            missingFiles: [],
            driverDetection: driverDetection,
            latestUpstreamTag: latestUpstreamTag
        )
    }

    /// Inspects a single explicit provider directory (also used by unit tests and `--nvk-dir` CLI overrides).
    public static func inspectDirectory(
        at rootURL: URL,
        source: NVIDIANVKProviderSource = .custom,
        explicitVersion: String? = nil,
        driverDetection: NVIDIADriverDetection,
        latestUpstreamTag: String? = nil,
        fileManager: FileManager = .default
    ) -> NVIDIANVKProviderInspection {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
            return NVIDIANVKProviderInspection(
                readiness: .providerMissing,
                source: nil,
                rootPath: nil,
                driverDetection: driverDetection,
                latestUpstreamTag: latestUpstreamTag
            )
        }

        var missing: [String] = []
        for rel in criticalFiles {
            let p = rootURL.appendingPathComponent(rel).path
            if !fileManager.fileExists(atPath: p) {
                missing.append(rel)
            }
        }

        // Verify lib/libMoltenVK.dylib resolves to lib/libnvk_wine.dylib (upstream setup.mm:108)
        let moltenAliasURL = rootURL.appendingPathComponent("lib/libMoltenVK.dylib")
        let entryURL = rootURL.appendingPathComponent("lib/libnvk_wine.dylib")
        if fileManager.fileExists(atPath: moltenAliasURL.path) && fileManager.fileExists(atPath: entryURL.path) {
            let resolvedAlias = moltenAliasURL.resolvingSymlinksInPath().standardizedFileURL.path
            let resolvedEntry = entryURL.resolvingSymlinksInPath().standardizedFileURL.path
            if resolvedAlias != resolvedEntry {
                missing.append("lib/libMoltenVK.dylib (alias mismatch)")
            }
        }

        let manifestURL = rootURL.appendingPathComponent(NVIDIANVKPaths.manifestFileName)
        var parsedManifest: NVIDIANVKProviderManifest?
        if let data = try? Data(contentsOf: manifestURL),
           let decoded = try? JSONDecoder().decode(NVIDIANVKProviderManifest.self, from: data),
           decoded.schemaVersion == 1,
           (decoded.kind == nil || decoded.kind == "provider"),
           !decoded.runtimeId.isEmpty {
            parsedManifest = decoded
        } else if !missing.contains(NVIDIANVKPaths.manifestFileName) {
            missing.append("\(NVIDIANVKPaths.manifestFileName) (invalid)")
        }

        guard missing.isEmpty, let manifest = parsedManifest else {
            return NVIDIANVKProviderInspection(
                readiness: .providerIncomplete(missingFiles: missing),
                source: source,
                rootPath: rootURL.path,
                version: explicitVersion,
                runtimeID: parsedManifest?.runtimeId,
                missingFiles: missing,
                driverDetection: driverDetection,
                latestUpstreamTag: latestUpstreamTag
            )
        }

        let hasD3D12Files = fileManager.fileExists(atPath: rootURL.appendingPathComponent("vkd3d/x64/d3d12.dll").path)
            && fileManager.fileExists(atPath: rootURL.appendingPathComponent("vkd3d/x64/d3d12core.dll").path)
        let supportsD3D12 = (manifest.vkd3d != nil) && hasD3D12Files

        // Upstream setup.mm:97-101: DLSS requires vkd3d + dlss metadata + presentation.wine_child_options == 1 + DLL trio
        let hasDLSSFiles = fileManager.fileExists(atPath: rootURL.appendingPathComponent("dlss/x64/nvapi64.dll").path)
            && fileManager.fileExists(atPath: rootURL.appendingPathComponent("dlss/x64/nvngx.dll").path)
            && fileManager.fileExists(atPath: rootURL.appendingPathComponent("dlss/x64/_nvngx.dll").path)
        let supportsDLSS = supportsD3D12
            && (manifest.dlss != nil)
            && (manifest.presentation?.wineChildOptions == 1)
            && hasDLSSFiles

        let has32BitDXVK = fileManager.fileExists(atPath: rootURL.appendingPathComponent("dxvk/x32/d3d11.dll").path)
            && fileManager.fileExists(atPath: rootURL.appendingPathComponent("dxvk/x32/dxgi.dll").path)
        let has32BitVKD3D = fileManager.fileExists(atPath: rootURL.appendingPathComponent("vkd3d/x86/d3d12.dll").path)
            && fileManager.fileExists(atPath: rootURL.appendingPathComponent("vkd3d/x86/d3d12core.dll").path)

        let resolvedVersion = explicitVersion
            ?? readVersionFile(near: rootURL, fileManager: fileManager)
            ?? manifest.runtimeId

        let dxvkVer = manifest.dxvk?.forkVersion ?? manifest.dxvk?.version
        let vkd3dVer = manifest.vkd3d?.forkVersion ?? manifest.vkd3d?.version

        let readiness: NVIDIANVKReadinessState = driverDetection.driverLoaded ? .ready : .driverNotLoaded

        return NVIDIANVKProviderInspection(
            readiness: readiness,
            source: source,
            rootPath: rootURL.path,
            version: resolvedVersion,
            runtimeID: manifest.runtimeId,
            dxvkVersion: dxvkVer,
            vkd3dVersion: vkd3dVer,
            nvapiVersion: manifest.dlss?.nvapiVersion,
            ngxVersion: manifest.dlss?.ngxVersion,
            supportsDXVK: true,
            supportsD3D12: supportsD3D12,
            supportsDLSS: supportsDLSS,
            has32BitDXVK: has32BitDXVK,
            has32BitVKD3D: has32BitVKD3D,
            missingFiles: [],
            driverDetection: driverDetection,
            latestUpstreamTag: latestUpstreamTag
        )
    }

    private static func resolveManagedProviderDirectory(
        at managedRoot: URL,
        fileManager: FileManager
    ) -> (directory: URL, version: String?)? {
        let currentJSON = managedRoot.appendingPathComponent("current.json")
        if let data = try? Data(contentsOf: currentJSON),
           let pointer = try? JSONDecoder().decode(ManagedCurrentPointer.self, from: data) {
            let candidate = URL(fileURLWithPath: pointer.path, isDirectory: true)
            if fileManager.fileExists(atPath: candidate.appendingPathComponent(NVIDIANVKPaths.manifestFileName).path) {
                return (candidate, pointer.version)
            }
        }
        if fileManager.fileExists(atPath: managedRoot.appendingPathComponent(NVIDIANVKPaths.manifestFileName).path) {
            return (managedRoot, readVersionFile(near: managedRoot, fileManager: fileManager))
        }
        if let entries = try? fileManager.contentsOfDirectory(
            at: managedRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            let sorted = entries.sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }
            for entry in sorted {
                if fileManager.fileExists(atPath: entry.appendingPathComponent(NVIDIANVKPaths.manifestFileName).path) {
                    return (entry, entry.lastPathComponent)
                }
            }
        }
        return nil
    }

    private static func readVersionFile(near rootURL: URL, fileManager: FileManager) -> String? {
        let candidates = [
            rootURL.appendingPathComponent("VERSION"),
            rootURL.deletingLastPathComponent().appendingPathComponent("VERSION"),
        ]
        for file in candidates {
            guard fileManager.fileExists(atPath: file.path),
                  let text = try? String(contentsOf: file, encoding: .utf8) else {
                continue
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }
}

// MARK: - Container-Level NVK Policy (.vulmet-prefix.json)

/// Persists optional container-level graphics backend override and NVIDIA NVK toggles in `.vulmet-prefix.json`.
/// Old prefix metadata without these keys decodes identically with safe defaults.
public enum ContainerNVKPolicy {
    public static let preferredBackendMetadataKey = "graphics_backend"
    public static let nativeHUDMetadataKey = "nvk_native_hud"
    public static let dlssEnabledMetadataKey = "nvk_dlss_enabled"
    public static let macDrvInputShimMetadataKey = "nvk_macdrv_input_shim"

    public static let defaultNativeHUD = false
    public static let defaultDLSSEnabled = false
    public static let defaultMacDrvInputShimEnabled = true

    public static func resolvePreferredBackend(metadata: [String: Any]) -> GraphicsBackendKind? {
        guard let raw = metadata[preferredBackendMetadataKey] as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return GraphicsBackendKind(rawValue: trimmed)
    }

    public static func readPreferredBackend(prefixPath: String) -> GraphicsBackendKind? {
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true)
        return resolvePreferredBackend(metadata: WineFontManager.readPrefixMetadata(root: root))
    }

    public static func savePreferredBackend(_ backend: GraphicsBackendKind?, prefixPath: String) {
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true)
        WineFontManager.updatePrefixMetadata(
            root: root,
            fields: [preferredBackendMetadataKey: backend?.rawValue ?? ""]
        )
    }

    public static func resolveNativeHUD(metadata: [String: Any]) -> Bool {
        if let flag = metadata[nativeHUDMetadataKey] as? Bool { return flag }
        if let num = metadata[nativeHUDMetadataKey] as? NSNumber { return num.boolValue }
        return defaultNativeHUD
    }

    public static func resolveDLSSEnabled(metadata: [String: Any]) -> Bool {
        if let flag = metadata[dlssEnabledMetadataKey] as? Bool { return flag }
        if let num = metadata[dlssEnabledMetadataKey] as? NSNumber { return num.boolValue }
        return defaultDLSSEnabled
    }

    public static func resolveMacDrvInputShimEnabled(metadata: [String: Any]) -> Bool {
        if let flag = metadata[macDrvInputShimMetadataKey] as? Bool { return flag }
        if let num = metadata[macDrvInputShimMetadataKey] as? NSNumber { return num.boolValue }
        return defaultMacDrvInputShimEnabled
    }

    public static func readNativeHUD(prefixPath: String) -> Bool {
        resolveNativeHUD(metadata: WineFontManager.readPrefixMetadata(root: URL(fileURLWithPath: prefixPath, isDirectory: true)))
    }

    public static func readDLSSEnabled(prefixPath: String) -> Bool {
        resolveDLSSEnabled(metadata: WineFontManager.readPrefixMetadata(root: URL(fileURLWithPath: prefixPath, isDirectory: true)))
    }

    public static func readMacDrvInputShimEnabled(prefixPath: String) -> Bool {
        resolveMacDrvInputShimEnabled(metadata: WineFontManager.readPrefixMetadata(root: URL(fileURLWithPath: prefixPath, isDirectory: true)))
    }

    public static func saveSettings(
        nativeHUD: Bool? = nil,
        dlssEnabled: Bool? = nil,
        macDrvInputShimEnabled: Bool? = nil,
        prefixPath: String
    ) {
        var fields: [String: Any] = [:]
        if let nativeHUD { fields[nativeHUDMetadataKey] = nativeHUD }
        if let dlssEnabled { fields[dlssEnabledMetadataKey] = dlssEnabled }
        if let macDrvInputShimEnabled { fields[macDrvInputShimMetadataKey] = macDrvInputShimEnabled }
        guard !fields.isEmpty else { return }
        WineFontManager.updatePrefixMetadata(
            root: URL(fileURLWithPath: prefixPath, isDirectory: true),
            fields: fields
        )
    }
}

// MARK: - Reversible NVK Prefix DLL & NGX Registry Deployment

public enum NVIDIANVKComponentGroup: String, Codable, Equatable, Sendable {
    case dxvk
    case vkd3d
    case dlss
}

public struct NVIDIANVKDeployedFileRecord: Codable, Equatable, Sendable {
    public let relativePath: String
    public let arch: AccelVKDLLArch
    public let group: NVIDIANVKComponentGroup
    public let sha256: String
    public let size: UInt64
    public let hadOriginalBackup: Bool
    public let backupRelativePath: String?

    public init(
        relativePath: String,
        arch: AccelVKDLLArch,
        group: NVIDIANVKComponentGroup,
        sha256: String,
        size: UInt64,
        hadOriginalBackup: Bool,
        backupRelativePath: String?
    ) {
        self.relativePath = relativePath
        self.arch = arch
        self.group = group
        self.sha256 = sha256
        self.size = size
        self.hadOriginalBackup = hadOriginalBackup
        self.backupRelativePath = backupRelativePath
    }
}

public struct NVIDIANVKDeploymentManifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let deployedAt: Int
    public let providerRoot: String
    public let runtimeID: String
    public let version: String?
    public let d3d12Deployed: Bool
    public let dlssDeployed: Bool
    /// Exact original `"FullPath"` value under `HKLM\Software\NVIDIA Corporation\Global\NGXCore`
    /// before Vulmet wrote `"C:\\windows\\system32"` (`nil` means it was absent prior to DLSS setup).
    public let ngxOriginalFullPath: String?
    public let ngxRegistryModified: Bool
    public let deployedStems: [String]
    public let files: [NVIDIANVKDeployedFileRecord]

    public init(
        schemaVersion: Int = NVIDIANVKDeploymentManifest.currentSchemaVersion,
        deployedAt: Int,
        providerRoot: String,
        runtimeID: String,
        version: String?,
        d3d12Deployed: Bool,
        dlssDeployed: Bool,
        ngxOriginalFullPath: String?,
        ngxRegistryModified: Bool,
        deployedStems: [String],
        files: [NVIDIANVKDeployedFileRecord]
    ) {
        self.schemaVersion = schemaVersion
        self.deployedAt = deployedAt
        self.providerRoot = providerRoot
        self.runtimeID = runtimeID
        self.version = version
        self.d3d12Deployed = d3d12Deployed
        self.dlssDeployed = dlssDeployed
        self.ngxOriginalFullPath = ngxOriginalFullPath
        self.ngxRegistryModified = ngxRegistryModified
        self.deployedStems = deployedStems
        self.files = files
    }
}

public struct NVIDIANVKDeployResult: Equatable, Sendable {
    public let deployedCount: Int
    public let backedUpCount: Int
    public let reusedBackupCount: Int
    public let removedStaleCount: Int
    public let manifest: NVIDIANVKDeploymentManifest
}

public struct NVIDIANVKRestoreResult: Equatable, Sendable {
    public let didChange: Bool
    public let restoredFromBackupCount: Int
    public let removedDeployedCount: Int
    public let removedOverrides: [String]
    public let restoredNGXRegistry: Bool
    public let removedManifest: Bool
}

public struct NVIDIANVKDeploymentSyncDecision: Equatable, Sendable {
    public let needsRedeploy: Bool
    public let reason: String?
}

public enum NVIDIANVKPrefixDeploymentError: LocalizedError, Equatable {
    case providerInvalid(String)
    case noDLLFilesDeployed
    case atomicReplaceFailed(source: String, destination: String, code: Int32)
    case registryUpdateFailedWhileOnline(prefixPath: String, exitCode: Int32, stderr: String)

    public var errorDescription: String? {
        switch self {
        case let .providerInvalid(msg):
            return "NVIDIA NVK provider is invalid or incomplete: \(msg)"
        case .noDLLFilesDeployed:
            return "No NVIDIA NVK DLL files were found in the provider to deploy."
        case let .atomicReplaceFailed(source, destination, code):
            return "Atomic file replace failed (\(source) -> \(destination), errno=\(code))."
        case let .registryUpdateFailedWhileOnline(prefixPath, exitCode, stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.isEmpty {
                return "Failed to update NVIDIA NVK registry keys on active prefix \(prefixPath) (exit \(exitCode))."
            }
            return "Failed to update NVIDIA NVK registry keys on active prefix \(prefixPath) (exit \(exitCode)): \(detail)"
        }
    }
}

public enum NVIDIANVKPrefixDeployment {
    public static let backupSuffix = AccelVKPrefixDeployment.backupSuffix
    public static let manifestFileName = NVIDIANVKPaths.prefixManifestFileName
    public static let ngxSystemRegSection = "[Software\\\\NVIDIA Corporation\\\\Global\\\\NGXCore]"
    public static let ngxWinRegKey = #"HKLM\Software\NVIDIA Corporation\Global\NGXCore"#
    public static let ngxManagedFullPath = #"C:\windows\system32"#

    public static let managedOverrideStems: [String] = [
        "d3d11",
        "dxgi",
        "d3d12",
        "d3d12core",
        "nvapi64",
        "nvngx",
        "_nvngx",
    ]

    public struct ManagedDLLSpec: Equatable, Sendable {
        public let fileName: String
        public let stem: String
        public let arch: AccelVKDLLArch
        public let group: NVIDIANVKComponentGroup
        public let sourceRelativePath: String
        public let targetDirRelative: String

        public var relativePath: String { "\(targetDirRelative)/\(fileName)" }
        public var backupRelativePath: String { "\(relativePath)\(NVIDIANVKPrefixDeployment.backupSuffix)" }
    }

    public static func candidateSpecs(
        includeD3D12: Bool,
        includeDLSS: Bool
    ) -> [ManagedDLLSpec] {
        var specs: [ManagedDLLSpec] = [
            ManagedDLLSpec(fileName: "d3d11.dll", stem: "d3d11", arch: .x64, group: .dxvk, sourceRelativePath: "dxvk/x64/d3d11.dll", targetDirRelative: "drive_c/windows/system32"),
            ManagedDLLSpec(fileName: "dxgi.dll", stem: "dxgi", arch: .x64, group: .dxvk, sourceRelativePath: "dxvk/x64/dxgi.dll", targetDirRelative: "drive_c/windows/system32"),
            // Future-proof optional 32-bit DLLs: deployed ONLY if the provider actually ships dxvk/x32/.
            ManagedDLLSpec(fileName: "d3d11.dll", stem: "d3d11", arch: .x32, group: .dxvk, sourceRelativePath: "dxvk/x32/d3d11.dll", targetDirRelative: "drive_c/windows/syswow64"),
            ManagedDLLSpec(fileName: "dxgi.dll", stem: "dxgi", arch: .x32, group: .dxvk, sourceRelativePath: "dxvk/x32/dxgi.dll", targetDirRelative: "drive_c/windows/syswow64"),
        ]
        if includeD3D12 {
            specs.append(contentsOf: [
                ManagedDLLSpec(fileName: "d3d12.dll", stem: "d3d12", arch: .x64, group: .vkd3d, sourceRelativePath: "vkd3d/x64/d3d12.dll", targetDirRelative: "drive_c/windows/system32"),
                ManagedDLLSpec(fileName: "d3d12core.dll", stem: "d3d12core", arch: .x64, group: .vkd3d, sourceRelativePath: "vkd3d/x64/d3d12core.dll", targetDirRelative: "drive_c/windows/system32"),
                ManagedDLLSpec(fileName: "d3d12.dll", stem: "d3d12", arch: .x32, group: .vkd3d, sourceRelativePath: "vkd3d/x86/d3d12.dll", targetDirRelative: "drive_c/windows/syswow64"),
                ManagedDLLSpec(fileName: "d3d12core.dll", stem: "d3d12core", arch: .x32, group: .vkd3d, sourceRelativePath: "vkd3d/x86/d3d12core.dll", targetDirRelative: "drive_c/windows/syswow64"),
            ])
        }
        if includeDLSS {
            specs.append(contentsOf: [
                ManagedDLLSpec(fileName: "nvapi64.dll", stem: "nvapi64", arch: .x64, group: .dlss, sourceRelativePath: "dlss/x64/nvapi64.dll", targetDirRelative: "drive_c/windows/system32"),
                ManagedDLLSpec(fileName: "nvngx.dll", stem: "nvngx", arch: .x64, group: .dlss, sourceRelativePath: "dlss/x64/nvngx.dll", targetDirRelative: "drive_c/windows/system32"),
                ManagedDLLSpec(fileName: "_nvngx.dll", stem: "_nvngx", arch: .x64, group: .dlss, sourceRelativePath: "dlss/x64/_nvngx.dll", targetDirRelative: "drive_c/windows/system32"),
            ])
        }
        return specs
    }

    public static func readManifest(prefixPath: String) -> NVIDIANVKDeploymentManifest? {
        let url = URL(fileURLWithPath: prefixPath, isDirectory: true)
            .appendingPathComponent(manifestFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(NVIDIANVKDeploymentManifest.self, from: data)
    }

    public static func hasActiveDeployment(at prefixPath: String) -> Bool {
        let url = URL(fileURLWithPath: prefixPath, isDirectory: true)
            .appendingPathComponent(manifestFileName)
        return FileManager.default.fileExists(atPath: url.path)
    }

    public static func evaluateSync(
        prefixPath: String,
        providerRoot: String,
        runtimeID: String,
        wantD3D12: Bool,
        wantDLSS: Bool
    ) -> NVIDIANVKDeploymentSyncDecision {
        guard let manifest = readManifest(prefixPath: prefixPath) else {
            return NVIDIANVKDeploymentSyncDecision(needsRedeploy: true, reason: "no_nvk_manifest")
        }
        if manifest.runtimeID != runtimeID || manifest.providerRoot != providerRoot {
            return NVIDIANVKDeploymentSyncDecision(needsRedeploy: true, reason: "provider_changed")
        }
        if manifest.d3d12Deployed != wantD3D12 {
            return NVIDIANVKDeploymentSyncDecision(needsRedeploy: true, reason: "d3d12_toggle_changed")
        }
        if manifest.dlssDeployed != wantDLSS {
            return NVIDIANVKDeploymentSyncDecision(needsRedeploy: true, reason: "dlss_toggle_changed")
        }
        let fm = FileManager.default
        let prefixRoot = URL(fileURLWithPath: prefixPath, isDirectory: true)
        for rec in manifest.files {
            let dst = prefixRoot.appendingPathComponent(rec.relativePath)
            guard fm.fileExists(atPath: dst.path) else {
                return NVIDIANVKDeploymentSyncDecision(needsRedeploy: true, reason: "missing_dll_\(rec.relativePath)")
            }
            if let digest = try? sha256Hex(of: dst), digest != rec.sha256 {
                return NVIDIANVKDeploymentSyncDecision(needsRedeploy: true, reason: "dll_hash_drift_\(rec.relativePath)")
            }
        }
        return NVIDIANVKDeploymentSyncDecision(needsRedeploy: false, reason: nil)
    }

    /// Deploys NVIDIA NVK provider DLLs reversibly into `prefixPath`.
    /// - Preserves any existing `.vulmet-orig` backups so original Wine builtins are never overwritten.
    /// - Removes stale optional DLLs (e.g., when DLSS is switched off after previously being enabled).
    /// - Updates `HKLM\Software\NVIDIA Corporation\Global\NGXCore\FullPath` when DLSS is enabled,
    ///   and restores the exact previous value when DLSS is turned off.
    public static func deploy(
        prefixPath: String,
        providerRoot: String,
        enableD3D12: Bool = true,
        enableDLSS: Bool = false,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> NVIDIANVKDeployResult {
        let fm = FileManager.default
        let providerURL = URL(fileURLWithPath: providerRoot, isDirectory: true)
        let inspection = NVIDIANVKProviderInspector.inspectDirectory(
            at: providerURL,
            source: .custom,
            driverDetection: NVIDIADriverDetection(hasNVIDIAGPU: true, nvAccelLoaded: true),
            fileManager: fm
        )
        guard inspection.isDiskProviderValid, let runtimeID = inspection.runtimeID else {
            throw NVIDIANVKPrefixDeploymentError.providerInvalid(
                inspection.missingFiles.isEmpty ? providerRoot : inspection.missingFiles.joined(separator: ", ")
            )
        }

        let effectiveD3D12 = enableD3D12 && inspection.supportsD3D12
        let effectiveDLSS = enableDLSS && inspection.supportsDLSS
        let prefixRoot = URL(fileURLWithPath: prefixPath, isDirectory: true)
        let previousManifest = readManifest(prefixPath: prefixPath)

        let desiredSpecs = candidateSpecs(includeD3D12: effectiveD3D12, includeDLSS: effectiveDLSS)
        let desiredRelativePaths = Set(desiredSpecs.compactMap { spec -> String? in
            let src = providerURL.appendingPathComponent(spec.sourceRelativePath)
            return fm.fileExists(atPath: src.path) ? spec.relativePath : nil
        })

        // Clean up any previously deployed NVK DLLs that are no longer desired (e.g. DLSS turned off).
        var removedStaleCount = 0
        if let previousManifest {
            for oldRec in previousManifest.files where !desiredRelativePaths.contains(oldRec.relativePath) {
                let targetURL = prefixRoot.appendingPathComponent(oldRec.relativePath)
                let backupRel = oldRec.backupRelativePath ?? "\(oldRec.relativePath)\(backupSuffix)"
                let backupURL = prefixRoot.appendingPathComponent(backupRel)
                if fm.fileExists(atPath: backupURL.path) {
                    try atomicReplaceFile(from: backupURL, to: targetURL, fileManager: fm)
                    removedStaleCount += 1
                } else if fm.fileExists(atPath: targetURL.path) {
                    try fm.removeItem(at: targetURL)
                    removedStaleCount += 1
                }
            }
        }

        var deployedRecords: [NVIDIANVKDeployedFileRecord] = []
        var deployedStemSet = Set<String>()
        var backedUpCount = 0
        var reusedBackupCount = 0

        for spec in desiredSpecs {
            let srcURL = providerURL.appendingPathComponent(spec.sourceRelativePath)
            guard fm.fileExists(atPath: srcURL.path) else {
                continue
            }

            let targetDir = prefixRoot.appendingPathComponent(spec.targetDirRelative, isDirectory: true)
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

            let targetURL = targetDir.appendingPathComponent(spec.fileName, isDirectory: false)
            let backupURL = targetDir.appendingPathComponent("\(spec.fileName)\(backupSuffix)", isDirectory: false)

            let hadOriginalBackup: Bool
            if fm.fileExists(atPath: backupURL.path) {
                hadOriginalBackup = true
                reusedBackupCount += 1
            } else if fm.fileExists(atPath: targetURL.path) {
                let wasAlreadyManagedByNVK = previousManifest?.files.contains(where: { $0.relativePath == spec.relativePath }) == true
                if !wasAlreadyManagedByNVK {
                    try fm.copyItem(at: targetURL, to: backupURL)
                    hadOriginalBackup = true
                    backedUpCount += 1
                } else {
                    hadOriginalBackup = false
                }
            } else {
                hadOriginalBackup = false
            }

            let stagingURL = targetDir.appendingPathComponent(".\(spec.fileName).nvk-stage-\(UUID().uuidString.prefix(8))")
            try? fm.removeItem(at: stagingURL)
            try fm.copyItem(at: srcURL, to: stagingURL)
            do {
                try atomicReplaceFile(from: stagingURL, to: targetURL, fileManager: fm)
            } catch {
                try? fm.removeItem(at: stagingURL)
                throw error
            }

            let digest = try sha256Hex(of: targetURL)
            let size = (try? fm.attributesOfItem(atPath: targetURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
            deployedRecords.append(NVIDIANVKDeployedFileRecord(
                relativePath: spec.relativePath,
                arch: spec.arch,
                group: spec.group,
                sha256: digest,
                size: size,
                hadOriginalBackup: hadOriginalBackup,
                backupRelativePath: hadOriginalBackup ? spec.backupRelativePath : nil
            ))
            deployedStemSet.insert(spec.stem)
        }

        guard !deployedRecords.isEmpty else {
            throw NVIDIANVKPrefixDeploymentError.noDLLFilesDeployed
        }

        // Sync NGXCore\FullPath registry key for DLSS Super Resolution (upstream setup.mm:203-204).
        var ngxOriginalFullPath = previousManifest?.ngxOriginalFullPath
        var ngxRegistryModified = previousManifest?.ngxRegistryModified ?? false
        if effectiveDLSS {
            if !ngxRegistryModified {
                ngxOriginalFullPath = readNGXFullPath(prefixRoot: prefixRoot)
            }
            try writeNGXFullPath(
                ngxManagedFullPath,
                prefixRoot: prefixRoot,
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            )
            ngxRegistryModified = true
        } else if ngxRegistryModified {
            try restoreNGXFullPath(
                originalValue: ngxOriginalFullPath,
                prefixRoot: prefixRoot,
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            )
            ngxRegistryModified = false
            ngxOriginalFullPath = nil
        }

        // Clear any stale user.reg DllOverrides for NVK-managed stems so process-level WINEDLLOVERRIDES stays authoritative.
        _ = try clearManagedDllOverrides(
            in: prefixRoot,
            stems: Set(managedOverrideStems),
            wineBinaryPath: wineBinaryPath,
            wineserverPath: wineserverPath,
            frameworksDir: frameworksDir
        )

        let manifest = NVIDIANVKDeploymentManifest(
            deployedAt: Int(Date().timeIntervalSince1970),
            providerRoot: providerURL.path,
            runtimeID: runtimeID,
            version: inspection.version,
            d3d12Deployed: effectiveD3D12,
            dlssDeployed: effectiveDLSS,
            ngxOriginalFullPath: ngxOriginalFullPath,
            ngxRegistryModified: ngxRegistryModified,
            deployedStems: Array(deployedStemSet).sorted(),
            files: deployedRecords
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try enc.encode(manifest)
        try manifestData.write(to: prefixRoot.appendingPathComponent(manifestFileName), options: .atomic)

        return NVIDIANVKDeployResult(
            deployedCount: deployedRecords.count,
            backedUpCount: backedUpCount,
            reusedBackupCount: reusedBackupCount,
            removedStaleCount: removedStaleCount,
            manifest: manifest
        )
    }

    /// Cleanly restores all NVIDIA NVK DLLs, restores `NGXCore\FullPath` if modified,
    /// clears NVK `DllOverrides` from `user.reg`, and removes `.vulmet-nvk-manifest.json`.
    public static func restorePrefix(
        at prefixPath: String,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> NVIDIANVKRestoreResult {
        let fm = FileManager.default
        let prefixRoot = URL(fileURLWithPath: prefixPath, isDirectory: true)
        let manifestURL = prefixRoot.appendingPathComponent(manifestFileName)
        let manifest = readManifest(prefixPath: prefixPath)

        guard manifest != nil || fm.fileExists(atPath: manifestURL.path) else {
            return NVIDIANVKRestoreResult(
                didChange: false,
                restoredFromBackupCount: 0,
                removedDeployedCount: 0,
                removedOverrides: [],
                restoredNGXRegistry: false,
                removedManifest: false
            )
        }

        var restoredFromBackup = 0
        var removedDeployed = 0
        var stemsToClear = Set(managedOverrideStems)

        if let manifest {
            for stem in manifest.deployedStems {
                stemsToClear.insert(stem.lowercased())
            }
            for rec in manifest.files {
                let targetURL = prefixRoot.appendingPathComponent(rec.relativePath)
                let backupRel = rec.backupRelativePath ?? "\(rec.relativePath)\(backupSuffix)"
                let backupURL = prefixRoot.appendingPathComponent(backupRel)
                if fm.fileExists(atPath: backupURL.path) {
                    try atomicReplaceFile(from: backupURL, to: targetURL, fileManager: fm)
                    restoredFromBackup += 1
                } else if fm.fileExists(atPath: targetURL.path) {
                    try fm.removeItem(at: targetURL)
                    removedDeployed += 1
                }
            }
        }

        var restoredNGX = false
        if let manifest, manifest.ngxRegistryModified {
            try restoreNGXFullPath(
                originalValue: manifest.ngxOriginalFullPath,
                prefixRoot: prefixRoot,
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            )
            restoredNGX = true
        }

        let removedOverrides = try clearManagedDllOverrides(
            in: prefixRoot,
            stems: stemsToClear,
            wineBinaryPath: wineBinaryPath,
            wineserverPath: wineserverPath,
            frameworksDir: frameworksDir
        )

        var removedManifest = false
        if fm.fileExists(atPath: manifestURL.path) {
            try fm.removeItem(at: manifestURL)
            removedManifest = true
        }

        return NVIDIANVKRestoreResult(
            didChange: restoredFromBackup > 0 || removedDeployed > 0 || !removedOverrides.isEmpty || restoredNGX || removedManifest,
            restoredFromBackupCount: restoredFromBackup,
            removedDeployedCount: removedDeployed,
            removedOverrides: removedOverrides,
            restoredNGXRegistry: restoredNGX,
            removedManifest: removedManifest
        )
    }

    // MARK: - Internal Helpers

    private static func readNGXFullPath(prefixRoot: URL) -> String? {
        let sysRegURL = prefixRoot.appendingPathComponent("system.reg")
        guard let text = try? String(contentsOf: sysRegURL, encoding: .utf8) else { return nil }
        let entries = WineRegistryEditor.readSectionValues(
            in: text,
            section: ngxSystemRegSection
        )
        for (key, value) in entries where key.caseInsensitiveCompare("FullPath") == .orderedSame {
            return value
        }
        return nil
    }

    private static func writeNGXFullPath(
        _ value: String,
        prefixRoot: URL,
        wineBinaryPath: String?,
        wineserverPath: String?,
        frameworksDir: String?
    ) throws {
        if WineRegistryCommandRunner.isPrefixOnline(prefixRoot.path) {
            guard let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) else {
                throw NVIDIANVKPrefixDeploymentError.registryUpdateFailedWhileOnline(
                    prefixPath: prefixRoot.path,
                    exitCode: -1,
                    stderr: "No Wine engine available to update NGXCore\\FullPath on an active prefix."
                )
            }
            let plan = WineRegistryCommandPlan(
                wineInvocations: [
                    WineRegistryCommandPlan.regAddArguments(
                        key: ngxWinRegKey,
                        valueName: "FullPath",
                        type: .sz,
                        data: value
                    ),
                ],
                flushWithWineserver: false
            )
            let result = WineRegistryCommandRunner.execute(
                plan: plan,
                prefixPath: prefixRoot.path,
                engine: engine
            )
            guard result.succeeded else {
                throw NVIDIANVKPrefixDeploymentError.registryUpdateFailedWhileOnline(
                    prefixPath: prefixRoot.path,
                    exitCode: result.lastExitCode,
                    stderr: result.stderr
                )
            }
            return
        }

        let sysRegURL = prefixRoot.appendingPathComponent("system.reg")
        _ = try WineRegistryEditor.updateRegistryFile(at: sysRegURL, createIfMissing: true) { existing in
            WineRegistryEditor.applySectionMutations(
                in: existing,
                section: ngxSystemRegSection,
                updates: [
                    (
                        key: "\"FullPath\"",
                        value: "\"\(WineRegistryEditor.escapeRegString(value))\""
                    ),
                ],
                removals: []
            )
        }
    }

    private static func restoreNGXFullPath(
        originalValue: String?,
        prefixRoot: URL,
        wineBinaryPath: String?,
        wineserverPath: String?,
        frameworksDir: String?
    ) throws {
        if let originalValue {
            try writeNGXFullPath(
                originalValue,
                prefixRoot: prefixRoot,
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            )
            return
        }

        if WineRegistryCommandRunner.isPrefixOnline(prefixRoot.path) {
            guard let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) else {
                throw NVIDIANVKPrefixDeploymentError.registryUpdateFailedWhileOnline(
                    prefixPath: prefixRoot.path,
                    exitCode: -1,
                    stderr: "No Wine engine available to remove NGXCore\\FullPath on an active prefix."
                )
            }
            let plan = WineRegistryCommandPlan(
                wineInvocations: [
                    WineRegistryCommandPlan.regDeleteArguments(
                        key: ngxWinRegKey,
                        valueName: "FullPath"
                    ),
                ],
                flushWithWineserver: false
            )
            let result = WineRegistryCommandRunner.execute(
                plan: plan,
                prefixPath: prefixRoot.path,
                engine: engine
            )
            if !result.succeeded {
                throw NVIDIANVKPrefixDeploymentError.registryUpdateFailedWhileOnline(
                    prefixPath: prefixRoot.path,
                    exitCode: result.lastExitCode,
                    stderr: result.stderr
                )
            }
            return
        }

        let sysRegURL = prefixRoot.appendingPathComponent("system.reg")
        guard FileManager.default.fileExists(atPath: sysRegURL.path) else { return }
        _ = try WineRegistryEditor.updateRegistryFile(at: sysRegURL, createIfMissing: false) { existing in
            WineRegistryEditor.applySectionMutations(
                in: existing,
                section: ngxSystemRegSection,
                updates: [],
                removals: ["\"FullPath\""]
            )
        }
    }

    private static func clearManagedDllOverrides(
        in prefixRoot: URL,
        stems: Set<String>,
        wineBinaryPath: String?,
        wineserverPath: String?,
        frameworksDir: String?
    ) throws -> [String] {
        let userRegURL = prefixRoot.appendingPathComponent("user.reg")
        guard FileManager.default.fileExists(atPath: userRegURL.path) else { return [] }
        let userText = (try? String(contentsOf: userRegURL, encoding: .utf8)) ?? ""
        let existing = WineRegistryEditor.readSectionValues(
            in: userText,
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
                throw NVIDIANVKPrefixDeploymentError.registryUpdateFailedWhileOnline(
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
                    throw NVIDIANVKPrefixDeploymentError.registryUpdateFailedWhileOnline(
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

    private static func atomicReplaceFile(from source: URL, to destination: URL, fileManager: FileManager) throws {
        if Darwin.rename(source.path, destination.path) == 0 {
            return
        }
        let err = errno
        if err == EXDEV {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tempCopy = destination.deletingLastPathComponent()
                .appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString.prefix(8))")
            try? fileManager.removeItem(at: tempCopy)
            try fileManager.copyItem(at: source, to: tempCopy)
            if Darwin.rename(tempCopy.path, destination.path) == 0 {
                try? fileManager.removeItem(at: source)
                return
            }
            let innerErr = errno
            try? fileManager.removeItem(at: tempCopy)
            throw NVIDIANVKPrefixDeploymentError.atomicReplaceFailed(
                source: source.path,
                destination: destination.path,
                code: innerErr
            )
        }
        throw NVIDIANVKPrefixDeploymentError.atomicReplaceFailed(
            source: source.path,
            destination: destination.path,
            code: err
        )
    }

    private static func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Structured Launch Preflight Diagnostic Log

public struct NVIDIANVKWineSigningSummary: Equatable, Sendable {
    public let binaryPath: String
    public let isSigned: Bool
    public let hasHardenedRuntime: Bool
    public let hasLibraryValidation: Bool
    public let summary: String

    public init(
        binaryPath: String,
        isSigned: Bool,
        hasHardenedRuntime: Bool,
        hasLibraryValidation: Bool,
        summary: String
    ) {
        self.binaryPath = binaryPath
        self.isSigned = isSigned
        self.hasHardenedRuntime = hasHardenedRuntime
        self.hasLibraryValidation = hasLibraryValidation
        self.summary = summary
    }

    public static func inspect(wineBinaryPath: String) -> NVIDIANVKWineSigningSummary {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["-dvv", wineBinaryPath]
        let errPipe = Pipe()
        proc.standardOutput = Pipe()
        proc.standardError = errPipe
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return NVIDIANVKWineSigningSummary(
                binaryPath: wineBinaryPath,
                isSigned: false,
                hasHardenedRuntime: false,
                hasLibraryValidation: false,
                summary: "codesign_check_unavailable(\(error.localizedDescription))"
            )
        }
        let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if proc.terminationStatus != 0 || errText.localizedCaseInsensitiveContains("not signed") {
            return NVIDIANVKWineSigningSummary(
                binaryPath: wineBinaryPath,
                isSigned: false,
                hasHardenedRuntime: false,
                hasLibraryValidation: false,
                summary: "unsigned (DYLD injection & ad-hoc NVK libs unrestricted)"
            )
        }
        let low = errText.lowercased()
        let hardened = low.contains("flags=") && low.contains("(runtime)")
        let libVal = low.contains("library-validation")
        let note: String
        if hardened || libVal {
            note = "signed(hardened=\(hardened), library_validation=\(libVal)) - WARNING: may reject ad-hoc libnvk_wine.dylib; prefer unsigned WineCX or re-sign with get-task-allow"
        } else {
            note = "signed(ad-hoc/standard, no hardened runtime)"
        }
        return NVIDIANVKWineSigningSummary(
            binaryPath: wineBinaryPath,
            isSigned: true,
            hasHardenedRuntime: hardened,
            hasLibraryValidation: libVal,
            summary: note
        )
    }
}

public enum NVIDIANVKPreflightDiagnostic {
    public static let loggedEnvKeys: [String] = [
        "DYLD_LIBRARY_PATH",
        "DYLD_FALLBACK_LIBRARY_PATH",
        "DYLD_INSERT_LIBRARIES",
        "WINEDLLOVERRIDES",
        "WINEMSYNC",
        "DXVK_CONFIG",
        "DXVK_ENABLE_NVAPI",
        "DXVK_HUD",
        "VKD3D_CONFIG",
        "VKD3D_SHADER_CACHE_PATH",
        "MESA_SHADER_CACHE_DIR",
        "WINE_NVK_HUD",
        "NVK_HUD",
        "WINE_NVK_EXPERIMENTAL",
        "NVK_EXPERIMENTAL",
    ]

    public static func format(
        inspection: NVIDIANVKProviderInspection,
        prefixPath: String,
        wineSigning: NVIDIANVKWineSigningSummary?,
        dlssRequested: Bool,
        nativeHUDRequested: Bool,
        macDrvInputShimEnabled: Bool,
        environment: [String: String]
    ) -> String {
        var lines: [String] = []
        lines.append("[Vulmet NVK Preflight] === NVIDIA NVK (Beta) Launch Diagnostics ===")
        lines.append("[Vulmet NVK Preflight] readiness=\(readinessLabel(inspection.readiness)) source=\(inspection.source?.rawValue ?? "none") root=\(inspection.rootPath ?? "<none>")")
        lines.append("[Vulmet NVK Preflight] version=\(inspection.version ?? "-") runtime_id=\(inspection.runtimeID ?? "-") dxvk=\(inspection.dxvkVersion ?? "-") vkd3d=\(inspection.vkd3dVersion ?? "none") dlss=\(inspection.supportsDLSS ? "nvapi:\(inspection.nvapiVersion ?? "-")/ngx:\(inspection.ngxVersion ?? "-")" : "unsupported")")
        lines.append("[Vulmet NVK Preflight] arch_coverage: x64=yes x32_dxvk=\(inspection.has32BitDXVK) x32_vkd3d=\(inspection.has32BitVKD3D) override_mode=n,b (WOW64-safe)")
        lines.append("[Vulmet NVK Preflight] kernel_driver: has_nvidia_gpu=\(inspection.driverDetection.hasNVIDIAGPU) NVAccel=\(inspection.driverDetection.nvAccelLoaded) NVRM=\(inspection.driverDetection.nvrmLoaded) gpu=\(inspection.driverDetection.gpuName ?? "-")")
        if !inspection.missingFiles.isEmpty {
            lines.append("[Vulmet NVK Preflight] missing_files=\(inspection.missingFiles.joined(separator: ", "))")
        }
        if let wineSigning {
            lines.append("[Vulmet NVK Preflight] wine_binary=\(wineSigning.binaryPath) signing=\(wineSigning.summary)")
        }
        lines.append("[Vulmet NVK Preflight] options: prefix=\(prefixPath) native_hud=\(nativeHUDRequested) dlss_requested=\(dlssRequested) dlss_active=\(dlssRequested && inspection.supportsDLSS) macdrv_input_shim=\(macDrvInputShimEnabled)")
        for key in loggedEnvKeys {
            let val = environment[key] ?? "<unset>"
            lines.append("[Vulmet NVK Preflight] env.\(key)=\(val)")
        }
        return lines.joined(separator: "\n")
    }

    private static func readinessLabel(_ state: NVIDIANVKReadinessState) -> String {
        switch state {
        case .ready: return "READY"
        case .driverNotLoaded: return "DRIVER_NOT_LOADED"
        case .providerIncomplete: return "PROVIDER_INCOMPLETE"
        case .providerMissing: return "PROVIDER_MISSING"
        }
    }
}
