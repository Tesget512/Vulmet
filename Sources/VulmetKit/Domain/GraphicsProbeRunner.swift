import Foundation

// MARK: - Win64 Graphics & Audio Capability Probe Models

public struct Win64ProbeOSInfo: Codable, Equatable, Sendable {
    public let ok: Bool
    public let major: UInt32
    public let minor: UInt32
    public let build: UInt32
    public let platformId: UInt32
    public let csdVersion: String?
    public let wineVersion: String?
    public let wineBuildId: String?
}

public struct Win64ProbeModuleInfo: Codable, Equatable, Identifiable, Sendable {
    public let name: String
    public let loaded: Bool
    public let path: String?
    public let fileSize: UInt64
    public let fileVersion: String?
    public let productVersion: String?
    public let fileDescription: String?
    public let companyName: String?
    public let isVkd3dProton: Bool
    public let hasAllowFlWithoutSparse: Bool
    public let isDxvk: Bool
    public let isWineBuiltin: Bool

    public var id: String { name }
}

public struct Win64ProbeDXGIAdapter: Codable, Equatable, Identifiable, Sendable {
    public let index: UInt32
    public let description: String?
    public let vendorId: String?
    public let deviceId: String?
    public let subSysId: String?
    public let revision: UInt32
    public let dedicatedVideoMemory: UInt64
    public let dedicatedSystemMemory: UInt64
    public let sharedSystemMemory: UInt64
    public let flags: UInt32
    public let driverVersion: String?

    public var id: UInt32 { index }
}

public struct Win64ProbeD3D12Info: Codable, Equatable, Sendable {
    public let available: Bool
    public let error: String?
    public let createHResult: String?
    public let adapterIndex: UInt32?
    public let adapterName: String?
    public let maxSupportedFeatureLevel: String?
    public let maxSupportedFeatureLevelRaw: UInt32?
    public let highestShaderModel: String?
    public let highestShaderModelRaw: UInt32?
    public let resourceBindingTier: UInt32?
    public let tiledResourcesTier: UInt32?
    public let rovsSupported: Bool?
    public let conservativeRasterizationTier: UInt32?
    public let variableShadingRateTier: UInt32?
    public let shadingRateImageTileSize: UInt32?
    public let additionalShadingRatesSupported: Bool?
    public let meshShaderTier: UInt32?
    public let samplerFeedbackTier: UInt32?
    public let raytracingTier: UInt32?
    public let renderPassesTier: UInt32?
    public let shaderCacheFlags: UInt32?
    public let shaderCacheFlagsText: String?
    public let typedUAVLoadAdditionalFormats: Bool?
    public let doublePrecisionFloatShaderOps: Bool?
}

public struct Win64ProbeVulkanInfo: Codable, Equatable, Sendable {
    public let available: Bool
    public let error: String?
    public let apiVersion: String?
    public let apiVersionRaw: UInt32?
    public let vendorId: String?
    public let deviceId: String?
    public let deviceName: String?
    public let driverId: UInt32?
    public let driverIdName: String?
    public let driverName: String?
    public let driverInfo: String?
    public let deviceExtensionCount: UInt32?
    public let sparseBinding: Bool?
    public let sparseResidencyBuffer: Bool?
    public let sparseResidencyImage2D: Bool?
    public let meshShader: Bool?
    public let taskShader: Bool?
    public let fragmentShadingRate: Bool?
    public let conservativeRasterization: Bool?
    public let fragmentShaderInterlock: Bool?
    public let rayQuery: Bool?
    public let rayTracingPipeline: Bool?
    public let extMeshShader: Bool?
    public let extFragmentShadingRate: Bool?
    public let extConservativeRasterization: Bool?
    public let extFragmentShaderInterlock: Bool?
    public let extRayQuery: Bool?
    public let extRayTracingPipeline: Bool?
}

public struct Win64ProbeD3D11Info: Codable, Equatable, Sendable {
    public let available: Bool
    public let createHResult: String?
    public let maxFeatureLevel: String?
    public let error: String?
}

public struct Win64ProbeOpenGLInfo: Codable, Equatable, Sendable {
    public let available: Bool
    public let vendor: String?
    public let renderer: String?
    public let version: String?
    public let glslVersion: String?
    public let error: String?
}

public struct Win64ProbeAudioInfo: Codable, Equatable, Sendable {
    public let waveOutNumDevs: UInt32
    public let mmdevapiOk: Bool
    public let mmdevapiHResult: String?
    public let activeRenderEndpoints: UInt32
    public let defaultRenderEndpoint: String?
    public let xaudio29Loaded: Bool?
    public let xaudio29HasCreateExport: Bool?
    public let xaudio29Ok: Bool?
    public let xaudio29HResult: String?
    public let xaudio29Path: String?
    public let xaudio27Ok: Bool?
    public let xaudio27HResult: String?
    public let error: String?
}

public struct Win64GraphicsProbeReport: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let os: Win64ProbeOSInfo
    public let environment: [String: String?]
    public let modules: [Win64ProbeModuleInfo]
    public let dxgiAdapters: [Win64ProbeDXGIAdapter]
    public let d3d12: Win64ProbeD3D12Info
    public let vulkan: Win64ProbeVulkanInfo
    public let d3d11: Win64ProbeD3D11Info
    public let opengl: Win64ProbeOpenGLInfo
    public let audio: Win64ProbeAudioInfo
}

public struct Win64GraphicsProbeParsedOutput: Equatable, Sendable {
    public let report: Win64GraphicsProbeReport
    public let rawJSON: String
    public let summaryText: String
}

public enum Win64GraphicsProbeError: LocalizedError, Equatable {
    case missingProbeBinary([String])
    case missingJSONPayload
    case invalidJSON(String)

    public var errorDescription: String? {
        switch self {
        case .missingProbeBinary(let searched):
            return "未找到 vulmet-probe.exe（已查找：\(searched.joined(separator: ", "))）"
        case .missingJSONPayload:
            return "探针输出中未包含有效的 JSON 能力报告"
        case .invalidJSON(let detail):
            return "解析探针 JSON 报告失败：\(detail)"
        }
    }
}

// MARK: - Probe Binary Locator & Output Parser

public enum GraphicsProbeLocator {
    public static let binaryFileName = "vulmet-probe.exe"
    // Legacy compatibility: supports older bundled/external probe binaries prior to the Vulmet rename.
    // Safe to remove once all environments ship `vulmet-probe.exe`.
    public static let legacyBinaryFileName = "port86-gfx-probe.exe"
    public static let jsonBeginMarker = "---VULMET-PROBE-JSON-BEGIN---"
    public static let jsonEndMarker = "---VULMET-PROBE-JSON-END---"
    // Legacy compatibility: parses output from legacy `port86-gfx-probe.exe` binaries if encountered.
    public static let legacyJSONBeginMarker = "---PORT86-GFX-PROBE-JSON-BEGIN---"
    public static let legacyJSONEndMarker = "---PORT86-GFX-PROBE-JSON-END---"

    public static func bundledProbeURL(bundleResourceURL: URL? = Bundle.main.resourceURL) -> URL? {
        bundleResourceURL?
            .appendingPathComponent("tools", isDirectory: true)
            .appendingPathComponent(binaryFileName)
    }

    public static func searchCandidates(
        supportDir: URL,
        bundleResourceURL: URL? = Bundle.main.resourceURL,
        extraDirectories: [String] = []
    ) -> [String] {
        var candidates: [String] = []
        var seen = Set<String>()
        func add(_ path: String) {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return }
            candidates.append(trimmed)
        }

        for name in [binaryFileName, legacyBinaryFileName] {
            if let bundled = bundleResourceURL?
                .appendingPathComponent("tools", isDirectory: true)
                .appendingPathComponent(name) {
                add(bundled.path)
            }
            add(supportDir.appendingPathComponent("Tools/\(name)").path)
            for dir in extraDirectories {
                add(URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name).path)
            }
            let cwd = FileManager.default.currentDirectoryPath
            add(URL(fileURLWithPath: cwd, isDirectory: true)
                .appendingPathComponent("Resources/tools/\(name)").path)
        }
        return candidates
    }

    public static func locate(
        supportDir: URL,
        bundleResourceURL: URL? = Bundle.main.resourceURL,
        extraDirectories: [String] = []
    ) throws -> String {
        let fm = FileManager.default
        let candidates = searchCandidates(
            supportDir: supportDir,
            bundleResourceURL: bundleResourceURL,
            extraDirectories: extraDirectories
        )
        for path in candidates where fm.fileExists(atPath: path) {
            return path
        }
        throw Win64GraphicsProbeError.missingProbeBinary(candidates)
    }

    public static func parseOutput(_ rawOutput: String) throws -> Win64GraphicsProbeParsedOutput {
        let normalized = rawOutput.replacingOccurrences(of: "\r\n", with: "\n")
        let jsonText: String
        let summaryText: String

        if let beginRange = normalized.range(of: jsonBeginMarker),
           let endRange = normalized.range(of: jsonEndMarker, range: beginRange.upperBound..<normalized.endIndex) {
            summaryText = String(normalized[..<beginRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            jsonText = String(normalized[beginRange.upperBound..<endRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let beginRange = normalized.range(of: legacyJSONBeginMarker),
                  let endRange = normalized.range(of: legacyJSONEndMarker, range: beginRange.upperBound..<normalized.endIndex) {
            summaryText = String(normalized[..<beginRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            jsonText = String(normalized[beginRange.upperBound..<endRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let firstBrace = normalized.firstIndex(of: "{"),
                  let lastBrace = normalized.lastIndex(of: "}"),
                  firstBrace < lastBrace {
            summaryText = String(normalized[..<firstBrace]).trimmingCharacters(in: .whitespacesAndNewlines)
            jsonText = String(normalized[firstBrace...lastBrace]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            throw Win64GraphicsProbeError.missingJSONPayload
        }

        guard let data = jsonText.data(using: .utf8) else {
            throw Win64GraphicsProbeError.missingJSONPayload
        }
        do {
            let report = try JSONDecoder().decode(Win64GraphicsProbeReport.self, from: data)
            return Win64GraphicsProbeParsedOutput(
                report: report,
                rawJSON: jsonText,
                summaryText: summaryText
            )
        } catch {
            throw Win64GraphicsProbeError.invalidJSON(error.localizedDescription)
        }
    }
}

// MARK: - AccelVK Prefix Deployment Sync Policy

public struct BundledPatchedVKD3DArchive: Equatable, Sendable {
    public let url: URL
    public let version: String

    public init(url: URL, version: String) {
        self.url = url
        self.version = version
    }
}

public enum VKD3DProtonPatchInspector {
    public static let allowFLMarker = "allow_fl_without_sparse"
    public static let emulateTiledMarker = "emulate_tiled_resources"
    public static let bundledVersion = "v3.2-vulmet.2"
    public static let bundledArchiveFileName = "vkd3d-proton-\(bundledVersion).tar.zst"
    private static let markerBytes = Data(allowFLMarker.utf8)
    private static let emulateTiledMarkerBytes = Data(emulateTiledMarker.utf8)

    /// Scans a `d3d12core.dll` binary for the Vulmet `allow_fl_without_sparse` config flag string.
    public static func d3d12CoreSupportsAllowFLWithoutSparse(at dllPath: String) -> Bool {
        let trimmed = dllPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              FileManager.default.fileExists(atPath: trimmed),
              let data = try? Data(contentsOf: URL(fileURLWithPath: trimmed), options: .mappedIfSafe) else {
            return false
        }
        return data.range(of: markerBytes) != nil
    }

    /// Scans a `d3d12core.dll` binary for the Vulmet `emulate_tiled_resources` config flag string.
    public static func d3d12CoreSupportsEmulateTiledResources(at dllPath: String) -> Bool {
        let trimmed = dllPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              FileManager.default.fileExists(atPath: trimmed),
              let data = try? Data(contentsOf: URL(fileURLWithPath: trimmed), options: .mappedIfSafe) else {
            return false
        }
        return data.range(of: emulateTiledMarkerBytes) != nil
    }

    /// Checks whether an installed `vkd3d-proton` layer directory ships a patched `x64/d3d12core.dll`.
    public static func layerSupportsAllowFLWithoutSparse(layerDir: String) -> Bool {
        let corePath = URL(fileURLWithPath: layerDir, isDirectory: true)
            .appendingPathComponent("x64/d3d12core.dll").path
        return d3d12CoreSupportsAllowFLWithoutSparse(at: corePath)
    }

    /// Checks whether an installed `vkd3d-proton` layer directory ships `emulate_tiled_resources`.
    public static func layerSupportsEmulateTiledResources(layerDir: String) -> Bool {
        let corePath = URL(fileURLWithPath: layerDir, isDirectory: true)
            .appendingPathComponent("x64/d3d12core.dll").path
        return d3d12CoreSupportsEmulateTiledResources(at: corePath)
    }

    /// Checks whether an installed `vkd3d-proton` layer directory ships the full Vulmet AccelVK patch set.
    public static func layerSupportsAllVulmetPatches(layerDir: String) -> Bool {
        layerSupportsAllowFLWithoutSparse(layerDir: layerDir)
            && layerSupportsEmulateTiledResources(layerDir: layerDir)
    }

    /// Canonicalizes historical `-port86.` version labels to `-vulmet.` so existing containers
    /// deployed with binary-identical `v3.2-port86.2` DLLs are recognized as up-to-date without
    /// triggering redundant redeploys or dialogs. Safe to remove once `v3.2-port86.*` layers retire.
    public static func canonicalVersionLabel(_ version: String?) -> String? {
        guard let raw = version?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw.replacingOccurrences(of: "-port86.", with: "-vulmet.", options: [.caseInsensitive])
    }

    public static func areEquivalentVersions(_ lhs: String?, _ rhs: String?) -> Bool {
        canonicalVersionLabel(lhs) == canonicalVersionLabel(rhs)
    }

    /// Extracts a version label like `v3.2-vulmet.2` from `vkd3d-proton-v3.2-vulmet.2.tar.zst`.
    public static func extractVersion(fromArchiveName name: String) -> String? {
        let lower = name.lowercased()
        guard lower.hasPrefix("vkd3d-proton-"), lower.hasSuffix(".tar.zst") else {
            return nil
        }
        let start = name.index(name.startIndex, offsetBy: "vkd3d-proton-".count)
        let end = name.index(name.endIndex, offsetBy: -".tar.zst".count)
        guard start < end else { return nil }
        let raw = String(name[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    /// Locates the bundled patched `vkd3d-proton` archive inside `Vulmet.app/Contents/Resources/layers/`
    /// (or repo `Resources/layers/` during local development).
    public static func locateBundledPatchedArchive(
        bundleResourceURL: URL? = Bundle.main.resourceURL,
        extraDirectories: [String] = []
    ) -> BundledPatchedVKD3DArchive? {
        let fm = FileManager.default
        var dirs: [URL] = []
        var seen = Set<String>()
        func addDir(_ url: URL) {
            let std = url.standardizedFileURL.path
            guard !std.isEmpty, seen.insert(std).inserted else { return }
            dirs.append(URL(fileURLWithPath: std, isDirectory: true))
        }
        if let bundleResourceURL {
            addDir(bundleResourceURL.appendingPathComponent("layers", isDirectory: true))
        }
        for dir in extraDirectories where !dir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addDir(URL(fileURLWithPath: dir, isDirectory: true))
        }
        let cwd = fm.currentDirectoryPath
        addDir(URL(fileURLWithPath: cwd, isDirectory: true).appendingPathComponent("Resources/layers", isDirectory: true))

        for dir in dirs {
            let exact = dir.appendingPathComponent(bundledArchiveFileName)
            if fm.fileExists(atPath: exact.path) {
                return BundledPatchedVKD3DArchive(url: exact, version: bundledVersion)
            }
            guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                continue
            }
            // Prefer `vkd3d-proton-*vulmet*.tar.zst`; fall back to legacy `*port86*.tar.zst` archives
            // for compatibility with older local resource trees.
            let vulmetMatches = entries
                .filter { url in
                    let name = url.lastPathComponent.lowercased()
                    return name.hasPrefix("vkd3d-proton-")
                        && name.contains("vulmet")
                        && name.hasSuffix(".tar.zst")
                }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
            if let chosen = vulmetMatches.first,
               let version = extractVersion(fromArchiveName: chosen.lastPathComponent) {
                return BundledPatchedVKD3DArchive(url: chosen, version: version)
            }
            let legacyMatches = entries
                .filter { url in
                    let name = url.lastPathComponent.lowercased()
                    return name.hasPrefix("vkd3d-proton-")
                        && name.contains("port86")
                        && name.hasSuffix(".tar.zst")
                }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
            if let chosen = legacyMatches.first,
               let version = extractVersion(fromArchiveName: chosen.lastPathComponent) {
                return BundledPatchedVKD3DArchive(url: chosen, version: version)
            }
        }
        return nil
    }
}

public struct AccelVKDeploymentSyncCheck: Equatable, Sendable {
    public let needsRedeploy: Bool
    public let reason: String?

    public init(needsRedeploy: Bool, reason: String?) {
        self.needsRedeploy = needsRedeploy
        self.reason = reason
    }
}

public enum AccelVKDeploymentSyncPolicy {
    private struct MarkerRecord: Codable {
        let accelvkVersion: String?
        let vkd3dVersion: String?
        let dxvkVersion: String?
        let deployedAt: Int?

        enum CodingKeys: String, CodingKey {
            case accelvkVersion = "accelvk_version"
            case vkd3dVersion = "vkd3d_version"
            case dxvkVersion = "dxvk_version"
            case deployedAt = "deployed_at"
        }
    }

    /// Evaluates whether an existing prefix's deployed vkd3d-proton / DXVK DLLs are missing or out-of-sync
    /// with the currently active managed graphics layers across both 64-bit (`system32`) and 32-bit (`syswow64`).
    public static func evaluate(
        prefixPath: String,
        installedAccelVKVersion: String?,
        installedVKD3DVersion: String?,
        installedDXVKVersion: String?,
        vkd3dDir: String?,
        dxvkDir: String?,
        requireManifest: Bool = false,
        verifyRegistryOverrides: Bool = false
    ) -> AccelVKDeploymentSyncCheck {
        let hasPayloads = (vkd3dDir?.isEmpty == false) || (dxvkDir?.isEmpty == false)
        guard hasPayloads else {
            return AccelVKDeploymentSyncCheck(needsRedeploy: false, reason: nil)
        }

        let fm = FileManager.default
        let prefixURL = URL(fileURLWithPath: prefixPath, isDirectory: true)
        let manifest = AccelVKPrefixDeployment.readManifest(at: prefixPath)

        let recordedAccelVKVersion: String?
        let recordedVKD3DVersion: String?
        let recordedDXVKVersion: String?

        if let manifest {
            guard manifest.schemaVersion == AccelVKDeploymentManifest.currentSchemaVersion else {
                return AccelVKDeploymentSyncCheck(
                    needsRedeploy: true,
                    reason: "manifest_schema_mismatch(\(manifest.schemaVersion))"
                )
            }
            recordedAccelVKVersion = manifest.accelvkVersion
            recordedVKD3DVersion = manifest.vkd3dVersion
            recordedDXVKVersion = manifest.dxvkVersion
        } else if requireManifest {
            return AccelVKDeploymentSyncCheck(needsRedeploy: true, reason: "missing_manifest")
        } else {
            let newMarkerURL = prefixURL.appendingPathComponent(AccelVKPrefixDeployment.legacyMarkerFileName)
            // Legacy compatibility: read `.port86-accelvk.json` for prefixes deployed prior to the rename.
            // Safe to remove once existing prefixes have been redeployed with `.vulmet-accelvk-manifest.json`.
            let legacyMarkerURL = prefixURL.appendingPathComponent(AccelVKPrefixDeployment.port86LegacyMarkerFileName)
            let markerURL = fm.fileExists(atPath: newMarkerURL.path) ? newMarkerURL : legacyMarkerURL

            guard fm.fileExists(atPath: markerURL.path),
                  let data = try? Data(contentsOf: markerURL),
                  let marker = try? JSONDecoder().decode(MarkerRecord.self, from: data) else {
                return AccelVKDeploymentSyncCheck(needsRedeploy: true, reason: "missing_marker")
            }
            recordedAccelVKVersion = marker.accelvkVersion
            recordedVKD3DVersion = marker.vkd3dVersion
            recordedDXVKVersion = marker.dxvkVersion
        }

        if let installedVKD3DVersion, !installedVKD3DVersion.isEmpty,
           !VKD3DProtonPatchInspector.areEquivalentVersions(recordedVKD3DVersion, installedVKD3DVersion) {
            return AccelVKDeploymentSyncCheck(
                needsRedeploy: true,
                reason: "vkd3d_version_changed(\(recordedVKD3DVersion ?? "none")->\(installedVKD3DVersion))"
            )
        }
        if let installedDXVKVersion, !installedDXVKVersion.isEmpty,
           recordedDXVKVersion != installedDXVKVersion {
            return AccelVKDeploymentSyncCheck(
                needsRedeploy: true,
                reason: "dxvk_version_changed(\(recordedDXVKVersion ?? "none")->\(installedDXVKVersion))"
            )
        }
        if let installedAccelVKVersion, !installedAccelVKVersion.isEmpty,
           recordedAccelVKVersion != installedAccelVKVersion {
            return AccelVKDeploymentSyncCheck(
                needsRedeploy: true,
                reason: "accelvk_version_changed(\(recordedAccelVKVersion ?? "none")->\(installedAccelVKVersion))"
            )
        }

        func fileSize(_ url: URL) -> UInt64? {
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? NSNumber else {
                return nil
            }
            return size.uint64Value
        }

        let syswow64 = prefixURL.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
        var isWowDir: ObjCBool = false
        let hasSyswow64 = fm.fileExists(atPath: syswow64.path, isDirectory: &isWowDir) && isWowDir.boolValue
        let manifestByPath: [String: AccelVKDeployedFileRecord] = Dictionary(
            uniqueKeysWithValues: (manifest?.files ?? []).map { ($0.relativePath, $0) }
        )
        var expectedStems = Set<String>()

        for spec in AccelVKPrefixDeployment.managedDLLSpecs {
            if spec.arch == .x32 && !hasSyswow64 {
                continue
            }
            guard let srcURL = spec.sourceURL(vkd3dDir: vkd3dDir, dxvkDir: dxvkDir),
                  let srcSz = fileSize(srcURL) else {
                continue
            }
            expectedStems.insert(spec.stem)

            let dstURL = prefixURL.appendingPathComponent(spec.relativePath, isDirectory: false)
            let isLegacyNamedX64 = spec.arch == .x64 && (spec.stem == "d3d12core" || spec.stem == "d3d11")

            guard let dstSz = fileSize(dstURL) else {
                let reason = isLegacyNamedX64
                    ? "\(spec.stem)_size_mismatch"
                    : "missing_\(spec.arch.rawValue)_\(spec.stem)"
                return AccelVKDeploymentSyncCheck(needsRedeploy: true, reason: reason)
            }
            guard dstSz == srcSz else {
                let reason = isLegacyNamedX64
                    ? "\(spec.stem)_size_mismatch"
                    : "\(spec.arch.rawValue)_\(spec.stem)_size_mismatch"
                return AccelVKDeploymentSyncCheck(needsRedeploy: true, reason: reason)
            }

            if spec.stem == "d3d12core" {
                let prefixTag = spec.arch == .x64 ? "d3d12core" : "x32_d3d12core"
                if VKD3DProtonPatchInspector.d3d12CoreSupportsAllowFLWithoutSparse(at: srcURL.path),
                   !VKD3DProtonPatchInspector.d3d12CoreSupportsAllowFLWithoutSparse(at: dstURL.path) {
                    return AccelVKDeploymentSyncCheck(
                        needsRedeploy: true,
                        reason: "\(prefixTag)_missing_allow_fl_without_sparse"
                    )
                }
                if VKD3DProtonPatchInspector.d3d12CoreSupportsEmulateTiledResources(at: srcURL.path),
                   !VKD3DProtonPatchInspector.d3d12CoreSupportsEmulateTiledResources(at: dstURL.path) {
                    return AccelVKDeploymentSyncCheck(
                        needsRedeploy: true,
                        reason: "\(prefixTag)_missing_emulate_tiled_resources"
                    )
                }
            }

            guard let srcDigest = try? AccelVKPrefixDeployment.computeSHA256AndSize(at: srcURL),
                  let dstDigest = try? AccelVKPrefixDeployment.computeSHA256AndSize(at: dstURL),
                  srcDigest.sha256 == dstDigest.sha256 else {
                return AccelVKDeploymentSyncCheck(
                    needsRedeploy: true,
                    reason: "\(spec.arch.rawValue)_\(spec.stem)_hash_mismatch"
                )
            }

            if let record = manifestByPath[spec.relativePath] {
                if record.size != dstDigest.size || record.sha256 != dstDigest.sha256 {
                    return AccelVKDeploymentSyncCheck(
                        needsRedeploy: true,
                        reason: "manifest_hash_mismatch_\(spec.arch.rawValue)_\(spec.stem)"
                    )
                }
            } else if manifest != nil {
                return AccelVKDeploymentSyncCheck(
                    needsRedeploy: true,
                    reason: "manifest_missing_entry_\(spec.arch.rawValue)_\(spec.stem)"
                )
            }
        }

        if let manifest {
            for record in manifest.files {
                let dstURL = prefixURL.appendingPathComponent(record.relativePath, isDirectory: false)
                guard let dstDigest = try? AccelVKPrefixDeployment.computeSHA256AndSize(at: dstURL),
                      dstDigest.size == record.size,
                      dstDigest.sha256 == record.sha256 else {
                    return AccelVKDeploymentSyncCheck(
                        needsRedeploy: true,
                        reason: "manifest_file_drifted(\(record.relativePath))"
                    )
                }
            }
        }

        if verifyRegistryOverrides {
            let userRegURL = prefixURL.appendingPathComponent("user.reg", isDirectory: false)
            if fm.fileExists(atPath: userRegURL.path) {
                let overrides = WineLaunchEnvironment.readPrefixRegistryDLLOverrides(prefixPath: prefixPath)
                for stem in expectedStems.sorted() {
                    let mode = (overrides[stem] ?? "").replacingOccurrences(of: " ", with: "")
                    let hasNative = mode == "native" || mode == "n" || mode == "native,builtin" || mode == "n,b"
                    if !hasNative {
                        return AccelVKDeploymentSyncCheck(
                            needsRedeploy: true,
                            reason: "missing_registry_override(\(stem))"
                        )
                    }
                }
            }
        }

        return AccelVKDeploymentSyncCheck(needsRedeploy: false, reason: nil)
    }
}

// MARK: - Prefix Audio Health Inspector & Repair

public struct PrefixAudioHealth: Equatable, Sendable {
    public let prefixPath: String
    public let driverSetting: String?
    public let hasDisabledOrInvalidDriver: Bool
    public let brokenNativeAudioOverrides: [String]

    public var isHealthy: Bool {
        !hasDisabledOrInvalidDriver && brokenNativeAudioOverrides.isEmpty
    }

    public init(
        prefixPath: String,
        driverSetting: String?,
        hasDisabledOrInvalidDriver: Bool,
        brokenNativeAudioOverrides: [String]
    ) {
        self.prefixPath = prefixPath
        self.driverSetting = driverSetting
        self.hasDisabledOrInvalidDriver = hasDisabledOrInvalidDriver
        self.brokenNativeAudioOverrides = brokenNativeAudioOverrides
    }
}

/// Equality-guarded updater for `PrefixAudioHealth?` so redundant inspections never emit
/// unnecessary `ObservableObject.objectWillChange` invalidations when state is unchanged.
public enum PrefixAudioHealthUpdatePolicy {
    @discardableResult
    public static func applyIfChanged(current: inout PrefixAudioHealth?, next: PrefixAudioHealth?) -> Bool {
        guard current != next else { return false }
        current = next
        return true
    }
}

public struct PrefixAudioRepairResult: Equatable, Sendable {
    public let removedOverrides: [String]
    public let resetAudioDriverKey: Bool

    public var didChange: Bool {
        !removedOverrides.isEmpty || resetAudioDriverKey
    }
}

public enum PrefixAudioHealthInspector {
    /// DLL stems written as strict `"native"` by `winetricks faudio` which break modern Wine 10/11
    /// built-in FAudio (`xaudio2_9.dll` loses `XAudio2Create` export and 32-bit `syswow64` XAudio2 fails).
    public static let winetricksFAudioOverrideStems: [String] = [
        "faudio",
        "sdl2",
        "xaudio2_0", "xaudio2_1", "xaudio2_2", "xaudio2_3", "xaudio2_4",
        "xaudio2_5", "xaudio2_6", "xaudio2_7", "xaudio2_8", "xaudio2_9",
        "x3daudio1_3", "x3daudio1_4", "x3daudio1_5", "x3daudio1_6", "x3daudio1_7",
        "xapofx1_1", "xapofx1_2", "xapofx1_3", "xapofx1_4", "xapofx1_5",
        "xactengine3_0", "xactengine3_1", "xactengine3_2", "xactengine3_3",
        "xactengine3_4", "xactengine3_5", "xactengine3_6", "xactengine3_7",
    ]

    private static let faudioStemSet = Set(winetricksFAudioOverrideStems)

    public static func inspect(prefixPath: String) -> PrefixAudioHealth {
        let trimmed = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return PrefixAudioHealth(
                prefixPath: prefixPath,
                driverSetting: nil,
                hasDisabledOrInvalidDriver: false,
                brokenNativeAudioOverrides: []
            )
        }
        let userRegURL = URL(fileURLWithPath: trimmed, isDirectory: true)
            .standardizedFileURL
            .appendingPathComponent("user.reg")
        let userReg = WineRegistryEditor.readRegistryFileIfExists(at: userRegURL)
        guard !userReg.isEmpty else {
            return PrefixAudioHealth(
                prefixPath: trimmed,
                driverSetting: nil,
                hasDisabledOrInvalidDriver: false,
                brokenNativeAudioOverrides: []
            )
        }

        let driverVals = WineRegistryEditor.readSectionValues(in: userReg, section: "[Software\\\\Wine\\\\Drivers]")
        let audioVal = driverVals.first(where: { $0.key.caseInsensitiveCompare("Audio") == .orderedSame })?.value
        let hasInvalidDriver: Bool
        if let audioVal {
            let norm = audioVal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            hasInvalidDriver = norm.isEmpty || !norm.contains("coreaudio")
        } else {
            hasInvalidDriver = false
        }

        let dllOverrides = WineRegistryEditor.readSectionValues(in: userReg, section: "[Software\\\\Wine\\\\DllOverrides]")
        var broken: [String] = []
        for (rawKey, rawMode) in dllOverrides {
            let stem = WineLaunchEnvironment.normalizeDLLOverrideKey(rawKey)
            let mode = rawMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if faudioStemSet.contains(stem), (mode == "native" || mode == "n") {
                broken.append(rawKey)
            }
        }
        broken.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

        return PrefixAudioHealth(
            prefixPath: trimmed,
            driverSetting: audioVal,
            hasDisabledOrInvalidDriver: hasInvalidDriver,
            brokenNativeAudioOverrides: broken
        )
    }

    /// Removes broken `winetricks faudio` strict-`"native"` overrides and resets any disabled/non-CoreAudio
    /// `[Software\\Wine\\Drivers]` `"Audio"` key so Wine 10/11's built-in FAudio & CoreAudio driver work cleanly.
    @discardableResult
    public static func repair(prefixPath: String) throws -> PrefixAudioRepairResult {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let health = inspect(prefixPath: root.path)
        guard !health.isHealthy else {
            return PrefixAudioRepairResult(removedOverrides: [], resetAudioDriverKey: false)
        }

        try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            let userRegURL = root.appendingPathComponent("user.reg")
            try WineRegistryEditor.updateRegistryFile(at: userRegURL, createIfMissing: false) { existingUser in
                var userText = existingUser
                if !health.brokenNativeAudioOverrides.isEmpty {
                    let removalKeys = Set(health.brokenNativeAudioOverrides.map {
                        "\"\(WineRegistryEditor.escapeRegString($0))\""
                    })
                    userText = WineRegistryEditor.applySectionMutations(
                        in: userText,
                        section: "[Software\\\\Wine\\\\DllOverrides]",
                        updates: [],
                        removals: removalKeys
                    )
                }

                if health.hasDisabledOrInvalidDriver {
                    userText = WineRegistryEditor.applySectionMutations(
                        in: userText,
                        section: "[Software\\\\Wine\\\\Drivers]",
                        updates: [],
                        removals: ["\"Audio\""]
                    )
                }
                return userText
            }
        }
        return PrefixAudioRepairResult(
            removedOverrides: health.brokenNativeAudioOverrides,
            resetAudioDriverKey: health.hasDisabledOrInvalidDriver
        )
    }
}
