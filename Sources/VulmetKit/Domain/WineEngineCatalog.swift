import Foundation

public enum WineEngineFlavor: String, Codable, CaseIterable, Equatable, Sendable {
    case winecx
    case gcenx
    case crossoverReadOnly = "crossover-readonly"
    case custom
}

public enum WineEngineChannel: String, Codable, CaseIterable, Equatable, Sendable {
    case winecx
    case winecxPatched = "winecx-patched"
    case gcenxDevel = "gcenx-devel"
    case gcenxStaging = "gcenx-staging"
    case wine12RC = "wine12-rc"
    case crossoverReadOnly = "crossover-readonly"
    case custom
}

public enum GcenxReleaseChannelFilter: String, CaseIterable, Identifiable, Equatable, Sendable {
    case all
    case staging
    case devel
    case wine12RC

    public var id: String { rawValue }

    public var labelZH: String {
        switch self {
        case .all: return "全部"
        case .staging: return "Staging"
        case .devel: return "Devel"
        case .wine12RC: return "12.0 RC / 预览"
        }
    }

    public var labelEN: String {
        switch self {
        case .all: return "All"
        case .staging: return "Staging"
        case .devel: return "Devel"
        case .wine12RC: return "12.0 RC / Preview"
        }
    }
}

public struct EngineLaunchAdaptation: Equatable, Sendable {
    public let effectiveSyncMode: WineSyncMode
    public let msyncDowngradedToEsync: Bool
    public let msyncDowngradeLogMessage: String?
    public let d3dMetalAdvisoryZH: String?
    public let d3dMetalAdvisoryEN: String?

    public init(
        effectiveSyncMode: WineSyncMode,
        msyncDowngradedToEsync: Bool = false,
        msyncDowngradeLogMessage: String? = nil,
        d3dMetalAdvisoryZH: String? = nil,
        d3dMetalAdvisoryEN: String? = nil
    ) {
        self.effectiveSyncMode = effectiveSyncMode
        self.msyncDowngradedToEsync = msyncDowngradedToEsync
        self.msyncDowngradeLogMessage = msyncDowngradeLogMessage
        self.d3dMetalAdvisoryZH = d3dMetalAdvisoryZH
        self.d3dMetalAdvisoryEN = d3dMetalAdvisoryEN
    }
}

public struct WineEngineCapabilities: Codable, Equatable, Sendable {
    public let parsedVersion: String
    public let channel: WineEngineChannel
    public let supportsMsync: Bool
    public let supportsD3DMetalABI: Bool
    public let supportsNewWoW64: Bool
    public let hasGStreamer: Bool
    public let supportsVulkanPortability: Bool
    public let isPrereleaseRC: Bool

    public init(
        parsedVersion: String,
        channel: WineEngineChannel,
        supportsMsync: Bool,
        supportsD3DMetalABI: Bool,
        supportsNewWoW64: Bool,
        hasGStreamer: Bool,
        supportsVulkanPortability: Bool = false,
        isPrereleaseRC: Bool
    ) {
        self.parsedVersion = parsedVersion
        self.channel = channel
        self.supportsMsync = supportsMsync
        self.supportsD3DMetalABI = supportsD3DMetalABI
        self.supportsNewWoW64 = supportsNewWoW64
        self.hasGStreamer = hasGStreamer
        self.supportsVulkanPortability = supportsVulkanPortability
        self.isPrereleaseRC = isPrereleaseRC
    }

    public var badgeLabels: [String] {
        var badges: [String] = []
        if channel == .winecxPatched { badges.append("WineCX Rebased") }
        if supportsMsync { badges.append("msync") }
        if supportsD3DMetalABI { badges.append("D3DMetal") }
        if supportsVulkanPortability { badges.append("Vulkan Portability") }
        if hasGStreamer { badges.append("GStreamer") }
        if isPrereleaseRC { badges.append("RC") }
        return badges
    }

    private struct EngineMetadataProbe: Decodable {
        let channel: String?
        let supportsMsync: Bool?
        let supportsD3DMetalABI: Bool?
        let supportsD3DMetal: Bool?
        let hasGStreamer: Bool?

        enum CodingKeys: String, CodingKey {
            case channel
            case supportsMsync = "supports_msync"
            case supportsD3DMetalABI = "supports_d3dmetal_abi"
            case supportsD3DMetal = "supports_d3dmetal"
            case hasGStreamer = "has_gstreamer"
        }
    }

    private static let versionWithSuffixRegex = try? NSRegularExpression(
        pattern: #"(?i)\b(\d+\.\d+(?:\.\d+)?-(?:cx\d+(?:\.\d+)?(?:-r\d+)?|rc\d+))\b"#
    )
    private static let plainVersionRegex = try? NSRegularExpression(
        pattern: #"(?i)(?:^|[^0-9.])(\d+\.\d+(?:\.\d+)?)(?:$|[^0-9.])"#
    )
    private static let rcTokenRegex = try? NSRegularExpression(
        pattern: #"(?i)(?:^|[-_.\s])rc\d+\b"#
    )

    public static func parseVersion(from inputs: [String]) -> String {
        for raw in inputs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if let match = versionWithSuffixRegex?.firstMatch(in: trimmed, range: range),
               match.numberOfRanges > 1,
               let swiftRange = Range(match.range(at: 1), in: trimmed) {
                return String(trimmed[swiftRange]).lowercased()
            }
        }
        for raw in inputs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if let match = plainVersionRegex?.firstMatch(in: trimmed, range: range),
               match.numberOfRanges > 1,
               let swiftRange = Range(match.range(at: 1), in: trimmed) {
                return String(trimmed[swiftRange])
            }
        }
        return ""
    }

    public static func parseMajorMinor(from version: String) -> (major: Int, minor: Int)? {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let base = trimmed.split(separator: "-", maxSplits: 1).first.map(String.init) ?? trimmed
        let parts = base.split(separator: ".")
        guard parts.count >= 2, let major = Int(parts[0]), let minor = Int(parts[1]) else {
            return nil
        }
        return (major, minor)
    }

    public static func isRCString(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return rcTokenRegex?.firstMatch(in: text, range: range) != nil
    }

    public static func classifyChannel(
        name: String,
        version: String,
        tagName: String? = nil,
        wineRoot: String? = nil,
        appPath: String? = nil,
        explicitFlavor: String? = nil,
        explicitChannel: String? = nil,
        prerelease: Bool = false
    ) -> WineEngineChannel {
        if let rawChannel = explicitChannel?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let parsed = WineEngineChannel(rawValue: rawChannel) {
            return parsed
        }

        if WineEngineCatalog.isCrossOverBundlePath(wineRoot)
            || WineEngineCatalog.isCrossOverBundlePath(appPath)
            || explicitFlavor?.lowercased() == WineEngineFlavor.crossoverReadOnly.rawValue
            || explicitFlavor?.lowercased() == "crossover" {
            return .crossoverReadOnly
        }

        let haystack = [name, version, tagName ?? "", wineRoot ?? "", appPath ?? "", explicitFlavor ?? ""]
            .joined(separator: " ")
            .lowercased()

        let isPatchedWineCX = haystack.contains("winecx-patched")
            || haystack.contains("winecx_patched")
            || haystack.contains("winecx-gptk")
            || haystack.contains("winecx-rebased")
            || haystack.contains("winecx rebased")
            || haystack.contains("patched-winecx")
            || haystack.contains("patched winecx")
            || ((haystack.contains("winecx") || haystack.contains("-cx26")) && haystack.contains("patched"))
        if isPatchedWineCX {
            return .winecxPatched
        }

        if explicitFlavor?.lowercased() == WineEngineFlavor.winecx.rawValue
            || haystack.contains("winecx")
            || haystack.contains("crossover-foss")
            || haystack.contains("crossover26")
            || haystack.contains("ws12winecx")
            || haystack.contains("ws11winecx")
            || haystack.contains("-cx26") {
            return .winecx
        }

        let parsedVer = parseVersion(from: [version, tagName ?? "", name, wineRoot ?? ""])
        let majorMinor = parseMajorMinor(from: parsedVer)
        let hasRC = isRCString(haystack)
        if let mm = majorMinor, mm.major >= 12, (hasRC || prerelease || haystack.contains("12.0-rc") || haystack.contains("12-rc")) {
            return .wine12RC
        }
        if haystack.contains("12.0-rc") || haystack.contains("wine-12.0-rc") || haystack.contains("wine12-rc") {
            return .wine12RC
        }

        if haystack.contains("staging") {
            return .gcenxStaging
        }
        if haystack.contains("devel")
            || haystack.contains("gcenx")
            || explicitFlavor?.lowercased() == WineEngineFlavor.gcenx.rawValue
            || (appPath?.lowercased().hasSuffix(".app") == true) {
            return .gcenxDevel
        }

        return .custom
    }

    private static func binaryContainsASCII(_ path: String, needles: [String], maxBytes: Int = 16 * 1024 * 1024) -> Bool {
        guard FileManager.default.isReadableFile(atPath: path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.intValue,
              size > 0, size <= maxBytes,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe]) else {
            return false
        }
        for needle in needles {
            if data.range(of: Data(needle.utf8)) != nil {
                return true
            }
        }
        return false
    }

    private static func readMetadataProbe(near wineRootURL: URL) -> EngineMetadataProbe? {
        let parentURL = wineRootURL.deletingLastPathComponent()
        let candidates = [
            wineRootURL.appendingPathComponent("vulmet-engine.json"),
            parentURL.appendingPathComponent("vulmet-engine.json"),
            parentURL.deletingLastPathComponent().appendingPathComponent("vulmet-engine.json"),
            // Legacy compatibility: detect metadata files packaged before the Vulmet rename.
            wineRootURL.appendingPathComponent("port86-engine.json"),
            parentURL.appendingPathComponent("port86-engine.json"),
            parentURL.deletingLastPathComponent().appendingPathComponent("port86-engine.json"),
        ]
        let fm = FileManager.default
        for url in candidates where fm.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url),
               let probe = try? JSONDecoder().decode(EngineMetadataProbe.self, from: data) {
                return probe
            }
        }
        return nil
    }

    public static func detect(
        name: String,
        version: String,
        tagName: String? = nil,
        wineRoot: String,
        frameworksDir: String? = nil,
        appPath: String? = nil,
        explicitFlavor: String? = nil,
        prerelease: Bool = false
    ) -> WineEngineCapabilities {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: wineRoot, isDirectory: true).standardizedFileURL
        let metaProbe = readMetadataProbe(near: rootURL)

        let parsedVer = parseVersion(from: [version, tagName ?? "", name, rootURL.path])
        let channel = classifyChannel(
            name: name,
            version: version,
            tagName: tagName,
            wineRoot: rootURL.path,
            appPath: appPath,
            explicitFlavor: explicitFlavor,
            explicitChannel: metaProbe?.channel,
            prerelease: prerelease
        )

        let unixDirs = [
            rootURL.appendingPathComponent("lib/wine/x86_64-unix", isDirectory: true),
            rootURL.appendingPathComponent("lib64/wine/x86_64-unix", isDirectory: true),
        ]
        let winDirs = [
            rootURL.appendingPathComponent("lib/wine/x86_64-windows", isDirectory: true),
            rootURL.appendingPathComponent("lib64/wine/x86_64-windows", isDirectory: true),
        ]
        let hasUnixDir = unixDirs.contains { fm.fileExists(atPath: $0.path) }
        let hasI386Windows = fm.fileExists(atPath: rootURL.appendingPathComponent("lib/wine/i386-windows").path)
            || fm.fileExists(atPath: rootURL.appendingPathComponent("lib64/wine/i386-windows").path)
        let hasI386Unix = fm.fileExists(atPath: rootURL.appendingPathComponent("lib/wine/i386-unix").path)
            || fm.fileExists(atPath: rootURL.appendingPathComponent("lib64/wine/i386-unix").path)

        let isCXFamily = channel == .winecx || channel == .winecxPatched || channel == .crossoverReadOnly

        let ntdllHasMsync = unixDirs.contains { dir in
            binaryContainsASCII(dir.appendingPathComponent("ntdll.so").path, needles: ["WINEMSYNC", "msync_init"])
        }
        let supportsMsync = metaProbe?.supportsMsync ?? (isCXFamily || ntdllHasMsync)

        let hasD3DMetalBinaryMarker = unixDirs.contains { dir in
            fm.fileExists(atPath: dir.appendingPathComponent("winemetal.so").path)
                || binaryContainsASCII(
                    dir.appendingPathComponent("winemac.so").path,
                    needles: ["macdrv_create_metal_device", "D3DMetal", "winemetal"]
                )
        }
        let supportsD3DMetalABI = metaProbe?.supportsD3DMetalABI
            ?? metaProbe?.supportsD3DMetal
            ?? (isCXFamily || hasD3DMetalBinaryMarker)

        let majorMinor = parseMajorMinor(from: parsedVer)
        let supportsNewWoW64: Bool
        if hasUnixDir && hasI386Windows && !hasI386Unix {
            supportsNewWoW64 = true
        } else if let mm = majorMinor, mm.major >= 9 {
            supportsNewWoW64 = true
        } else {
            supportsNewWoW64 = isCXFamily
        }

        let hasGStreamerOnDisk = unixDirs.contains { fm.fileExists(atPath: $0.appendingPathComponent("winegstreamer.so").path) }
            || winDirs.contains { fm.fileExists(atPath: $0.appendingPathComponent("winegstreamer.dll").path) }
            || (frameworksDir.flatMap { fwPath -> Bool in
                guard let entries = try? fm.contentsOfDirectory(atPath: fwPath) else { return false }
                return entries.contains { $0.lowercased().contains("gstreamer") }
            } ?? false)
        let hasGStreamer = metaProbe?.hasGStreamer ?? hasGStreamerOnDisk

        let hasWineVulkan = unixDirs.contains { fm.fileExists(atPath: $0.appendingPathComponent("winevulkan.so").path) }
        let supportsVulkanPortability = hasWineVulkan
            || isCXFamily
            || channel == .wine12RC
            || ((majorMinor?.major ?? 0) >= 10 && (channel == .gcenxDevel || channel == .gcenxStaging))

        let isPrereleaseRC = prerelease
            || channel == .wine12RC
            || isRCString(parsedVer)
            || isRCString(tagName ?? "")
            || isRCString(name)

        return WineEngineCapabilities(
            parsedVersion: parsedVer,
            channel: channel,
            supportsMsync: supportsMsync,
            supportsD3DMetalABI: supportsD3DMetalABI,
            supportsNewWoW64: supportsNewWoW64,
            hasGStreamer: hasGStreamer,
            supportsVulkanPortability: supportsVulkanPortability,
            isPrereleaseRC: isPrereleaseRC
        )
    }

    public static func forOnlineRelease(
        tagName: String,
        name: String,
        assetNames: [String] = [],
        prerelease: Bool,
        explicitFlavor: String? = nil
    ) -> WineEngineCapabilities {
        let combined = ([tagName, name] + assetNames).joined(separator: " ")
        let parsedVer = parseVersion(from: [tagName, name] + assetNames)
        let channel = classifyChannel(
            name: name,
            version: parsedVer,
            tagName: tagName,
            wineRoot: nil,
            appPath: nil,
            explicitFlavor: explicitFlavor,
            prerelease: prerelease
        )
        let isCXFamily = channel == .winecx || channel == .winecxPatched || channel == .crossoverReadOnly
        let majorMinor = parseMajorMinor(from: parsedVer)
        let isRC = prerelease || channel == .wine12RC || isRCString(combined)
        let supportsWoW64 = isCXFamily || (majorMinor?.major ?? 0) >= 9
        let supportsVulkan = isCXFamily || channel == .wine12RC || (majorMinor?.major ?? 0) >= 10
        let hasGStreamer = isCXFamily || channel == .gcenxStaging || channel == .gcenxDevel || channel == .wine12RC

        return WineEngineCapabilities(
            parsedVersion: parsedVer,
            channel: channel,
            supportsMsync: isCXFamily,
            supportsD3DMetalABI: isCXFamily,
            supportsNewWoW64: supportsWoW64,
            hasGStreamer: hasGStreamer,
            supportsVulkanPortability: supportsVulkan,
            isPrereleaseRC: isRC
        )
    }

    public static func matchesGcenxAssetName(_ assetName: String) -> Bool {
        let low = assetName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard low.contains("wine") else { return false }
        guard !low.hasSuffix(".sha256"), !low.hasSuffix(".sig"), !low.hasSuffix(".asc") else {
            return false
        }
        let validExt = low.hasSuffix(".tar.xz")
            || low.hasSuffix(".tar.gz")
            || low.hasSuffix(".tar.zst")
            || low.hasSuffix(".txz")
            || low.hasSuffix(".tgz")
            || low.hasSuffix(".tzst")
        guard validExt else { return false }
        if low.contains("arm64") && !low.contains("x64") && !low.contains("x86_64") && !low.contains("universal") {
            return false
        }
        return true
    }

    public static func matchesGcenxFilter(
        _ filter: GcenxReleaseChannelFilter,
        tagName: String,
        name: String,
        assetNames: [String] = [],
        prerelease: Bool
    ) -> Bool {
        if filter == .all { return true }
        let caps = forOnlineRelease(
            tagName: tagName,
            name: name,
            assetNames: assetNames,
            prerelease: prerelease,
            explicitFlavor: WineEngineFlavor.gcenx.rawValue
        )
        let haystack = ([tagName, name] + assetNames).joined(separator: " ").lowercased()
        switch filter {
        case .all:
            return true
        case .staging:
            return caps.channel == .gcenxStaging || haystack.contains("staging")
        case .devel:
            return caps.channel == .gcenxDevel || haystack.contains("devel")
        case .wine12RC:
            return caps.channel == .wine12RC || caps.isPrereleaseRC || prerelease
        }
    }

    public static func adaptLaunchConfiguration(
        capabilities: WineEngineCapabilities,
        requestedBackend: GraphicsBackendKind,
        requestedSyncMode: WineSyncMode,
        legacyMSync: Bool,
        legacyESync: Bool,
        isElectronOrChromium: Bool
    ) -> EngineLaunchAdaptation {
        let wantsMsync: Bool
        switch requestedSyncMode {
        case .msync:
            wantsMsync = true
        case .auto:
            wantsMsync = legacyMSync && !isElectronOrChromium
        case .esync, .none:
            wantsMsync = false
        }

        let engineLabel = capabilities.parsedVersion.isEmpty
            ? capabilities.channel.rawValue
            : "\(capabilities.channel.rawValue) (\(capabilities.parsedVersion))"

        let effectiveSyncMode: WineSyncMode
        let downgraded: Bool
        let downgradeLog: String?
        if wantsMsync && !capabilities.supportsMsync {
            effectiveSyncMode = .esync
            downgraded = true
            downgradeLog = "[Vulmet Engine] Engine \(engineLabel) does not support msync; gracefully downgraded sync mode from msync to esync."
        } else {
            effectiveSyncMode = requestedSyncMode
            downgraded = false
            downgradeLog = nil
        }

        let d3dMetalZH: String?
        let d3dMetalEN: String?
        if requestedBackend == .d3dmetal && !capabilities.supportsD3DMetalABI {
            d3dMetalZH = "当前所选 Wine 引擎（\(engineLabel)）未包含 D3DMetal ABI，使用 D3DMetal-x86 可能无法正常初始化；可切换至 WineCX 引擎，或改用 AccelVK / Wine 原生后端。"
            d3dMetalEN = "The selected Wine engine (\(engineLabel)) does not include the D3DMetal ABI, so D3DMetal-x86 may not initialize; switch to WineCX or use AccelVK / WineD3D."
        } else {
            d3dMetalZH = nil
            d3dMetalEN = nil
        }

        return EngineLaunchAdaptation(
            effectiveSyncMode: effectiveSyncMode,
            msyncDowngradedToEsync: downgraded,
            msyncDowngradeLogMessage: downgradeLog,
            d3dMetalAdvisoryZH: d3dMetalZH,
            d3dMetalAdvisoryEN: d3dMetalEN
        )
    }
}

public struct DetectedCrossOverEngine: Equatable, Sendable {
    public let name: String
    public let appPath: String
    public let wineRoot: String
    public let runner: String
    public let version: String
    public let hasWineserver: Bool
    public let hasUnixLibs: Bool
    public let isReadOnly: Bool
    public let source: String
    public let flavor: WineEngineFlavor

    public init(
        name: String,
        appPath: String,
        wineRoot: String,
        runner: String,
        version: String,
        hasWineserver: Bool,
        hasUnixLibs: Bool,
        isReadOnly: Bool = true,
        source: String = WineEngineCatalog.crossOverReadOnlySource,
        flavor: WineEngineFlavor = .crossoverReadOnly
    ) {
        self.name = name
        self.appPath = appPath
        self.wineRoot = wineRoot
        self.runner = runner
        self.version = version
        self.hasWineserver = hasWineserver
        self.hasUnixLibs = hasUnixLibs
        self.isReadOnly = isReadOnly
        self.source = source
        self.flavor = flavor
    }
}

public struct CuratedWineEngineRelease: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let flavor: WineEngineFlavor
    public let name: String
    public let version: String
    public let tagName: String
    public let license: String
    public let archiveUrl: String
    public let archiveSha256: String
    public let archiveSize: UInt64
    public let frameworksUrl: String?
    public let frameworksSha256: String?
    public let frameworksSize: UInt64
    public let frameworksSubpath: String?
    public let frameworksStripComponents: Int
    public let recommended: Bool

    public init(
        id: String,
        flavor: WineEngineFlavor,
        name: String,
        version: String,
        tagName: String,
        license: String,
        archiveUrl: String,
        archiveSha256: String,
        archiveSize: UInt64,
        frameworksUrl: String?,
        frameworksSha256: String?,
        frameworksSize: UInt64,
        frameworksSubpath: String?,
        frameworksStripComponents: Int,
        recommended: Bool
    ) {
        self.id = id
        self.flavor = flavor
        self.name = name
        self.version = version
        self.tagName = tagName
        self.license = license
        self.archiveUrl = archiveUrl
        self.archiveSha256 = archiveSha256
        self.archiveSize = archiveSize
        self.frameworksUrl = frameworksUrl
        self.frameworksSha256 = frameworksSha256
        self.frameworksSize = frameworksSize
        self.frameworksSubpath = frameworksSubpath
        self.frameworksStripComponents = frameworksStripComponents
        self.recommended = recommended
    }

    public var totalDownloadSize: UInt64 {
        archiveSize + frameworksSize
    }
}

public enum WineEngineCatalog {
    public static let defaultCrossOverAppPath = "/Applications/CrossOver.app"
    public static let crossOverReadOnlySource = "crossover-readonly"
    public static let gcenxRepository = "Gcenx/macOS_Wine_builds"
    public static let wineCXRebasedRepository = "dappermint/winecx-gptk"

    public static let curatedWineCX: [CuratedWineEngineRelease] = [
        CuratedWineEngineRelease(
            id: "winecx-26.3-r35",
            flavor: .winecx,
            name: "WineCX 26.3 (CrossOver-FOSS)",
            version: "11.0-cx26.3-r35",
            tagName: "engine-wine-11.0-20261114T185735Z-fiber-mirror-switch",
            license: "LGPL-2.1+",
            archiveUrl: "https://github.com/gauthierpiarrette/highball-engine/releases/download/engine-wine-11.0-20261114T185735Z-fiber-mirror-switch/engine-wine-11.0-20261114T185735Z-fiber-mirror-switch.tar.gz",
            archiveSha256: "ee1609f037b77d9a1896f3444c7d939ce91f39c81ffa729fdf4d6bdddb34af89",
            archiveSize: 335_457_194,
            frameworksUrl: "https://github.com/Sikarugir-App/Template/releases/download/v1.0/Template-1.0.11.tar.xz",
            frameworksSha256: "9fa15479e7ff6abd99c1d07be285fb95f41fc6991586502427152b1f7d6ccb8a",
            frameworksSize: 84_533_420,
            frameworksSubpath: "Template-1.0.11.app/Contents/Frameworks",
            frameworksStripComponents: 3,
            recommended: true
        ),
    ]

    public static var recommendedWineCX: CuratedWineEngineRelease {
        curatedWineCX[0]
    }

    /// Returns true if `path` points to or inside a local CrossOver.app bundle.
    public static func isCrossOverBundlePath(_ path: String?) -> Bool {
        guard let raw = path?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let stdURL = URL(fileURLWithPath: raw).standardizedFileURL
        let components = stdURL.pathComponents.map { $0.lowercased() }
        if components.contains(where: { comp in
            comp == "crossover.app"
                || (comp.hasSuffix(".app") && comp.contains("crossover") && !comp.contains("foss") && !comp.contains("winecx"))
        }) {
            return true
        }
        let lowered = stdURL.path.lowercased()
        return lowered.contains("crossover.app/contents/sharedsupport/crossover")
    }

    /// Detects a local read-only CrossOver.app Wine engine without modifying the app bundle.
    public static func detectReadOnlyCrossOverEngine(
        atAppPath appPath: String = defaultCrossOverAppPath
    ) -> DetectedCrossOverEngine? {
        let trimmed = appPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let fm = FileManager.default
        let appURL = URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: appURL.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }

        let wineRootURL = appURL.appendingPathComponent("Contents/SharedSupport/CrossOver", isDirectory: true).standardizedFileURL
        var runnerPath: String?
        for candidate in ["bin/wine", "bin/wine64", "bin/wineloader"] {
            let full = wineRootURL.appendingPathComponent(candidate).path
            if fm.isExecutableFile(atPath: full) {
                runnerPath = full
                break
            }
        }
        guard let runner = runnerPath else { return nil }

        let hasWineserver = fm.isExecutableFile(atPath: wineRootURL.appendingPathComponent("bin/wineserver").path)
        let hasUnixLibs = fm.fileExists(atPath: wineRootURL.appendingPathComponent("lib/wine/x86_64-unix").path)
            || fm.fileExists(atPath: wineRootURL.appendingPathComponent("lib64/wine/x86_64-unix").path)

        var version: String?
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        if let data = try? Data(contentsOf: plistURL),
           let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            let shortVer = (dict["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let bundleVer = (dict["CFBundleVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let shortVer, !shortVer.isEmpty {
                version = shortVer
            } else if let bundleVer, !bundleVer.isEmpty {
                version = bundleVer
            }
        }

        let resolvedVersion = version ?? "Local"
        let displayName = version.map { "CrossOver \($0)" } ?? "CrossOver"
        return DetectedCrossOverEngine(
            name: displayName,
            appPath: appURL.path,
            wineRoot: wineRootURL.path,
            runner: runner,
            version: resolvedVersion,
            hasWineserver: hasWineserver,
            hasUnixLibs: hasUnixLibs,
            isReadOnly: true,
            source: crossOverReadOnlySource,
            flavor: .crossoverReadOnly
        )
    }

    /// Read-only engines (including local CrossOver.app) must always run AccelVK through an isolated CoW copy.
    public static func requiresIsolatedAccelVKRuntime(wineRoot: String, isReadOnly: Bool = false) -> Bool {
        isReadOnly || isCrossOverBundlePath(wineRoot)
    }

    /// Guard controlling whether Vulmet is allowed to delete an engine directory from disk.
    public static func canDeleteEngine(source: String, wineRoot: String, isReadOnly: Bool) -> Bool {
        if isReadOnly || isCrossOverBundlePath(wineRoot) {
            return false
        }
        let normalizedSource = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedSource == crossOverReadOnlySource || normalizedSource == "crossover" || normalizedSource == "applications" {
            return false
        }
        let stdRoot = URL(fileURLWithPath: wineRoot).standardizedFileURL.path
        if stdRoot.hasPrefix("/Applications/") || stdRoot == "/Applications" {
            return false
        }
        // Legacy compatibility: retain `"port86"` alongside `"vulmet"` so engines registered under
        // pre-rename metadata stay removable.
        return normalizedSource == "vulmet" || normalizedSource == "port86" || normalizedSource == "imported"
    }

    public static func classifyFlavor(
        explicit: String?,
        name: String,
        wineRoot: String,
        appPath: String?
    ) -> WineEngineFlavor {
        if let raw = explicit?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if let parsed = WineEngineFlavor(rawValue: raw) {
                return parsed
            }
            if raw == "crossover" || raw == "crossover_readonly" || raw == "crossoverreadonly" {
                return .crossoverReadOnly
            }
        }
        if isCrossOverBundlePath(wineRoot) || isCrossOverBundlePath(appPath) {
            return .crossoverReadOnly
        }
        let haystack = [name, wineRoot, appPath ?? ""].joined(separator: " ").lowercased()
        if haystack.contains("winecx")
            || haystack.contains("crossover-foss")
            || haystack.contains("crossover26")
            || haystack.contains("ws12winecx")
            || haystack.contains("ws11winecx") {
            return .winecx
        }
        if haystack.contains("wine staging")
            || haystack.contains("wine devel")
            || haystack.contains("wine stable")
            || haystack.contains("gcenx")
            || haystack.contains("wine-staging")
            || haystack.contains("wine-devel") {
            return .gcenx
        }
        if let appPath, appPath.lowercased().hasSuffix(".app") {
            return .gcenx
        }
        return .custom
    }

    public static func selectPreferredWineRoot(
        engines: [(wineRoot: String, flavor: WineEngineFlavor, isDefault: Bool)],
        savedDefault: String?
    ) -> String? {
        if let saved = savedDefault?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            let stdSaved = URL(fileURLWithPath: saved, isDirectory: true).standardizedFileURL.path
            if let matched = engines.first(where: {
                $0.wineRoot == saved
                    || URL(fileURLWithPath: $0.wineRoot, isDirectory: true).standardizedFileURL.path == stdSaved
            }) {
                return matched.wineRoot
            }
        }
        if let explicitDefault = engines.first(where: { $0.isDefault }) {
            return explicitDefault.wineRoot
        }
        if let recommended = engines.first(where: { $0.flavor == .winecx }) {
            return recommended.wineRoot
        }
        if let gcenx = engines.first(where: { $0.flavor == .gcenx }) {
            return gcenx.wineRoot
        }
        if let crossover = engines.first(where: { $0.flavor == .crossoverReadOnly }) {
            return crossover.wineRoot
        }
        return engines.first?.wineRoot
    }
}
