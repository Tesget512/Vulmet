import Foundation

/// Identifiers for every upstream-tracked component eligible for automatic update checks.
///
/// `D3DMetal-x86` (`GPTK_For_x86`) is intentionally excluded because that legacy backend is frozen.
public enum ManagedComponentID: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case wineCXRebased = "wine-cx-rebased"
    case wineGcenx = "wine-gcenx"
    case accelvk = "accelvk"
    case vkd3dProton = "vkd3d-proton"
    case dxvkUpstream = "dxvk-upstream"
    case dxvk = "dxvk"
    case dxmt = "dxmt"
    case nvidiaNVK = "nvidia-nvk"

    public var id: String { rawValue }

    public var githubRepo: String {
        switch self {
        case .wineCXRebased: return WineEngineCatalog.wineCXRebasedRepository
        case .wineGcenx: return WineEngineCatalog.gcenxRepository
        case .accelvk: return ManagedLayerKind.accelvk.githubRepo
        case .vkd3dProton: return ManagedLayerKind.vkd3dProton.githubRepo
        case .dxvkUpstream: return ManagedLayerKind.dxvkUpstream.githubRepo
        case .dxvk: return ManagedLayerKind.dxvk.githubRepo
        case .dxmt: return ManagedLayerKind.dxmt.githubRepo
        case .nvidiaNVK: return ManagedLayerKind.nvidiaNVK.githubRepo
        }
    }

    public var apiPerPage: Int {
        switch self {
        case .wineGcenx: return 20
        case .wineCXRebased: return 10
        default: return 8
        }
    }

    public var releasesAPIURL: URL {
        URL(string: "https://api.github.com/repos/\(githubRepo)/releases?per_page=\(apiPerPage)")!
    }

    public var releasesPageURL: URL {
        URL(string: "https://github.com/\(githubRepo)/releases")!
    }

    public var settingsSection: SettingsSection {
        switch self {
        case .wineCXRebased, .wineGcenx:
            return .engines
        case .accelvk, .vkd3dProton, .dxvkUpstream, .dxvk, .dxmt, .nvidiaNVK:
            return .layers
        }
    }

    public var managedLayerKind: ManagedLayerKind? {
        switch self {
        case .wineCXRebased, .wineGcenx: return nil
        case .accelvk: return .accelvk
        case .vkd3dProton: return .vkd3dProton
        case .dxvkUpstream: return .dxvkUpstream
        case .dxvk: return .dxvk
        case .dxmt: return .dxmt
        case .nvidiaNVK: return .nvidiaNVK
        }
    }

    public var displayNameZH: String {
        switch self {
        case .wineCXRebased: return "WineCX Rebased"
        case .wineGcenx: return "Gcenx Wine"
        case .accelvk: return "AccelVK (RADV)"
        case .vkd3dProton: return "vkd3d-proton"
        case .dxvkUpstream: return "DXVK (Upstream)"
        case .dxvk: return "DXVK-macOS"
        case .dxmt: return "DXMT"
        case .nvidiaNVK: return "NVIDIA NVK (Beta)"
        }
    }

    public var displayNameEN: String {
        displayNameZH
    }

    public static func from(layerKind: ManagedLayerKind) -> ManagedComponentID? {
        switch layerKind {
        case .accelvk: return .accelvk
        case .nvidiaNVK: return .nvidiaNVK
        case .vkd3dProton: return .vkd3dProton
        case .dxvkUpstream: return .dxvkUpstream
        case .dxvk: return .dxvk
        case .dxmt: return .dxmt
        case .d3dmetal: return nil
        }
    }
}

// MARK: - Cached Release Metadata Models

public struct ComponentReleaseAssetRecord: Codable, Equatable, Sendable {
    public let name: String
    public let browserDownloadURL: String
    public let size: UInt64

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
    }

    public init(name: String, browserDownloadURL: String, size: UInt64) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
        self.size = size
    }
}

public struct ComponentReleaseRecord: Codable, Equatable, Sendable {
    public let tagName: String
    public let name: String
    public let htmlURL: String
    public let publishedAt: String?
    public let prerelease: Bool
    public let body: String?
    public let assets: [ComponentReleaseAssetRecord]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case prerelease
        case body
        case assets
    }

    public init(
        tagName: String,
        name: String,
        htmlURL: String,
        publishedAt: String? = nil,
        prerelease: Bool = false,
        body: String? = nil,
        assets: [ComponentReleaseAssetRecord] = []
    ) {
        self.tagName = tagName
        self.name = name
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.prerelease = prerelease
        self.body = body
        self.assets = assets
    }
}

public enum ComponentReleaseParser {
    private struct RawAsset: Decodable {
        let name: String
        let browserDownloadURL: String
        let size: UInt64?

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }

    private struct RawRelease: Decodable {
        let tagName: String
        let name: String?
        let htmlURL: String?
        let publishedAt: String?
        let draft: Bool?
        let prerelease: Bool?
        let body: String?
        let assets: [RawAsset]?

        enum CodingKeys: String, CodingKey {
            case name, draft, prerelease, body, assets
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case publishedAt = "published_at"
        }
    }

    private static func isChecksumSidecar(_ name: String) -> Bool {
        let low = name.lowercased()
        return low.hasSuffix(".sha256")
            || low.hasSuffix(".sha256sum")
            || low == "sha256sums"
            || low == "sha256sums.txt"
    }

    /// Parses a GitHub Releases API JSON array into component-relevant release records,
    /// filtering out drafts and keeping only matching archive + checksum assets.
    public static func parseReleasesJSON(
        _ data: Data,
        for componentID: ManagedComponentID
    ) throws -> [ComponentReleaseRecord] {
        let decoded = try JSONDecoder().decode([RawRelease].self, from: data)
        return decoded.compactMap { raw in
            if raw.draft == true { return nil }
            let rawAssets = raw.assets ?? []
            let keptAssets: [ComponentReleaseAssetRecord]

            switch componentID {
            case .wineCXRebased:
                let filtered = rawAssets.filter {
                    WineCXRebasedCatalog.isSupportedArchiveAsset($0.name) || isChecksumSidecar($0.name)
                }
                guard filtered.contains(where: { WineCXRebasedCatalog.isSupportedArchiveAsset($0.name) }) else {
                    return nil
                }
                keptAssets = filtered.map {
                    ComponentReleaseAssetRecord(
                        name: $0.name,
                        browserDownloadURL: $0.browserDownloadURL,
                        size: $0.size ?? 0
                    )
                }

            case .wineGcenx:
                let filtered = rawAssets.filter {
                    WineEngineCapabilities.matchesGcenxAssetName($0.name) || isChecksumSidecar($0.name)
                }
                guard filtered.contains(where: { WineEngineCapabilities.matchesGcenxAssetName($0.name) }) else {
                    return nil
                }
                keptAssets = filtered.map {
                    ComponentReleaseAssetRecord(
                        name: $0.name,
                        browserDownloadURL: $0.browserDownloadURL,
                        size: $0.size ?? 0
                    )
                }

            case .nvidiaNVK:
                // System NVK driver updates may publish a driver package even without a standalone
                // user-space provider tarball, so keep any non-empty release while preserving
                // standalone provider + checksum assets for managed one-click installs.
                let matched = rawAssets.filter {
                    LayerCatalog.matchesArchiveAsset(kind: .nvidiaNVK, assetName: $0.name) || isChecksumSidecar($0.name)
                }
                guard !rawAssets.isEmpty else { return nil }
                keptAssets = matched.map {
                    ComponentReleaseAssetRecord(
                        name: $0.name,
                        browserDownloadURL: $0.browserDownloadURL,
                        size: $0.size ?? 0
                    )
                }

            case .accelvk, .vkd3dProton, .dxvkUpstream, .dxvk, .dxmt:
                guard let layerKind = componentID.managedLayerKind else { return nil }
                let filtered = rawAssets.filter {
                    LayerCatalog.matchesArchiveAsset(kind: layerKind, assetName: $0.name) || isChecksumSidecar($0.name)
                }
                guard filtered.contains(where: { LayerCatalog.matchesArchiveAsset(kind: layerKind, assetName: $0.name) }) else {
                    return nil
                }
                keptAssets = filtered.map {
                    ComponentReleaseAssetRecord(
                        name: $0.name,
                        browserDownloadURL: $0.browserDownloadURL,
                        size: $0.size ?? 0
                    )
                }
            }

            let trimmedName = (raw.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedURL = (raw.htmlURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? raw.htmlURL!
                : componentID.releasesPageURL.absoluteString

            return ComponentReleaseRecord(
                tagName: raw.tagName,
                name: trimmedName.isEmpty ? raw.tagName : trimmedName,
                htmlURL: resolvedURL,
                publishedAt: raw.publishedAt,
                prerelease: raw.prerelease ?? false,
                body: raw.body,
                assets: keptAssets
            )
        }
    }
}

// MARK: - Heterogeneous Component Version Comparator

/// Compares release tags across heterogeneous upstream repositories (`v0.2.3`, `runtime-v4.9.0`,
/// `v3.2-vulmet.2`, `wine-11.18-staging`, `v12.0-rc1`, `v3.4.1-nvk`, `v1.10.3-20230507-repack`).
public enum ComponentVersionComparator {
    public struct PrereleaseToken: Equatable, Comparable, Sendable {
        public let stageOrder: Int
        public let number: Int
        public let raw: String

        public static func < (lhs: PrereleaseToken, rhs: PrereleaseToken) -> Bool {
            if lhs.stageOrder != rhs.stageOrder { return lhs.stageOrder < rhs.stageOrder }
            if lhs.number != rhs.number { return lhs.number < rhs.number }
            return lhs.raw.localizedStandardCompare(rhs.raw) == .orderedAscending
        }
    }

    public struct ParsedVersion: Equatable, Comparable, Sendable {
        public let core: [Int]
        public let prerelease: PrereleaseToken?
        /// Post-release / local patch / repack numeric tuple (e.g. `-vulmet.2` -> `[2]`,
        /// `-20230507-repack` -> `[20230507]`). Never treated as older than the base release.
        public let postPatch: [Int]

        public static func < (lhs: ParsedVersion, rhs: ParsedVersion) -> Bool {
            let count = max(lhs.core.count, rhs.core.count)
            for i in 0..<count {
                let lv = i < lhs.core.count ? lhs.core[i] : 0
                let rv = i < rhs.core.count ? rhs.core[i] : 0
                if lv != rv { return lv < rv }
            }

            switch (lhs.prerelease, rhs.prerelease) {
            case (nil, nil):
                break
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case let (lp?, rp?):
                if lp != rp { return lp < rp }
            }

            let patchCount = max(lhs.postPatch.count, rhs.postPatch.count)
            for i in 0..<patchCount {
                let lv = i < lhs.postPatch.count ? lhs.postPatch[i] : 0
                let rv = i < rhs.postPatch.count ? rhs.postPatch[i] : 0
                if lv != rv { return lv < rv }
            }
            return false
        }
    }

    private static let coreVersionRegex = try? NSRegularExpression(
        pattern: #"(?i)(?:^|[^0-9])v?(\d+(?:\.\d+)+)"#
    )
    private static let prereleaseRegex = try? NSRegularExpression(
        pattern: #"(?i)(?:^|[-_.\s])(alpha|beta|rc|pre|preview|dev|nightly)(?:[-_.]?(\d+))?\b"#
    )
    private static let localPatchRegex = try? NSRegularExpression(
        pattern: #"(?i)(?:vulmet|port86|repack|rev|r)[-_.]?(\d+)\b"#
    )
    private static let dateSuffixRegex = try? NSRegularExpression(
        pattern: #"(?:^|[-_.])(20\d{6})(?:$|[-_.])"#
    )

    private static func stageRank(for token: String) -> Int {
        switch token.lowercased() {
        case "dev", "nightly": return 0
        case "alpha": return 1
        case "beta": return 2
        case "pre", "preview": return 3
        case "rc": return 4
        default: return 1
        }
    }

    public static func normalizeTag(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let canonical = VKD3DProtonPatchInspector.canonicalVersionLabel(s) {
            s = canonical
        }
        return s
    }

    public static func parse(_ raw: String) -> ParsedVersion? {
        let normalized = normalizeTag(raw)
        guard !normalized.isEmpty else { return nil }

        let fullRange = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        guard let coreMatch = coreVersionRegex?.firstMatch(in: normalized, range: fullRange),
              coreMatch.numberOfRanges > 1,
              let coreSwiftRange = Range(coreMatch.range(at: 1), in: normalized) else {
            let digitsOnly = normalized.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            if let single = Int(digitsOnly), single >= 0 {
                return ParsedVersion(core: [single], prerelease: nil, postPatch: [])
            }
            return nil
        }

        let coreParts = normalized[coreSwiftRange]
            .split(separator: ".")
            .compactMap { Int($0) }
        guard !coreParts.isEmpty else { return nil }

        let suffix = String(normalized[coreSwiftRange.upperBound...])
        let suffixRange = NSRange(suffix.startIndex..<suffix.endIndex, in: suffix)

        var prerelease: PrereleaseToken? = nil
        if let preMatch = prereleaseRegex?.firstMatch(in: suffix, range: suffixRange),
           preMatch.numberOfRanges > 1,
           let stageRange = Range(preMatch.range(at: 1), in: suffix) {
            let stageStr = String(suffix[stageRange]).lowercased()
            let num: Int
            if preMatch.numberOfRanges > 2,
               preMatch.range(at: 2).location != NSNotFound,
               let numRange = Range(preMatch.range(at: 2), in: suffix),
               let parsedNum = Int(suffix[numRange]) {
                num = parsedNum
            } else {
                num = 0
            }
            prerelease = PrereleaseToken(
                stageOrder: stageRank(for: stageStr),
                number: num,
                raw: "\(stageStr)\(num)"
            )
        }

        var postPatch: [Int] = []
        if let dateMatch = dateSuffixRegex?.firstMatch(in: suffix, range: suffixRange),
           dateMatch.numberOfRanges > 1,
           let dateRange = Range(dateMatch.range(at: 1), in: suffix),
           let dateVal = Int(suffix[dateRange]) {
            postPatch.append(dateVal)
        }
        if let patchMatch = localPatchRegex?.firstMatch(in: suffix, range: suffixRange),
           patchMatch.numberOfRanges > 1,
           let patchRange = Range(patchMatch.range(at: 1), in: suffix),
           let patchVal = Int(suffix[patchRange]) {
            postPatch.append(patchVal)
        }

        return ParsedVersion(core: coreParts, prerelease: prerelease, postPatch: postPatch)
    }

    public static func isPrereleaseVersion(_ raw: String) -> Bool {
        parse(raw)?.prerelease != nil
    }

    /// Returns `true` iff `candidate` represents a strictly newer version than `current`.
    public static func isNewer(candidate: String, than current: String) -> Bool {
        let lhs = normalizeTag(current)
        let rhs = normalizeTag(candidate)
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }

        let strippedLhs = (lhs.hasPrefix("v") || lhs.hasPrefix("V")) ? String(lhs.dropFirst()) : lhs
        let strippedRhs = (rhs.hasPrefix("v") || rhs.hasPrefix("V")) ? String(rhs.dropFirst()) : rhs
        if strippedLhs.caseInsensitiveCompare(strippedRhs) == .orderedSame {
            return false
        }

        guard let parsedCurrent = parse(lhs),
              let parsedCandidate = parse(rhs) else {
            return false
        }
        return parsedCurrent < parsedCandidate
    }

    /// Extracts the upstream release tag (e.g. `runtime-v4.7.4`) for a `WineCX Rebased` installation
    /// from its `engineId` (`winecx-rebased-runtime-v4.7.4`) or `wineRoot` directory name, avoiding
    /// confusion with the probed inner `wine --version` string (`wine-11.0`).
    public static func extractWineCXRebasedTag(
        engineId: String?,
        wineRoot: String,
        fallbackVersion: String
    ) -> String {
        let prefix = "winecx-rebased-"
        if let engineId = engineId?.trimmingCharacters(in: .whitespacesAndNewlines),
           engineId.lowercased().hasPrefix(prefix) {
            let tag = String(engineId.dropFirst(prefix.count))
            if !tag.isEmpty { return tag }
        }
        let components = URL(fileURLWithPath: wineRoot).standardizedFileURL.pathComponents
        for comp in components.reversed() {
            if comp.lowercased().hasPrefix(prefix) {
                let tag = String(comp.dropFirst(prefix.count))
                if !tag.isEmpty { return tag }
            }
        }
        return fallbackVersion.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Installed Component Snapshot & Eligibility

public struct ComponentInstallationSnapshot: Equatable, Sendable {
    public let wineCXRebasedVersion: String?
    public let wineGcenxVersion: String?
    public let wineGcenxChannel: GcenxReleaseChannelFilter
    public let installedLayers: [ManagedLayerKind: String]
    public let hasNVIDIAGPU: Bool
    public let nvidiaNVKProviderSource: NVIDIANVKProviderSource?
    public let nvidiaNVKVersion: String?

    public init(
        wineCXRebasedVersion: String? = nil,
        wineGcenxVersion: String? = nil,
        wineGcenxChannel: GcenxReleaseChannelFilter = .all,
        installedLayers: [ManagedLayerKind: String] = [:],
        hasNVIDIAGPU: Bool = false,
        nvidiaNVKProviderSource: NVIDIANVKProviderSource? = nil,
        nvidiaNVKVersion: String? = nil
    ) {
        self.wineCXRebasedVersion = wineCXRebasedVersion
        self.wineGcenxVersion = wineGcenxVersion
        self.wineGcenxChannel = wineGcenxChannel
        self.installedLayers = installedLayers
        self.hasNVIDIAGPU = hasNVIDIAGPU
        self.nvidiaNVKProviderSource = nvidiaNVKProviderSource
        self.nvidiaNVKVersion = nvidiaNVKVersion
    }
}

public struct EligibleComponentTarget: Equatable, Sendable {
    public let componentID: ManagedComponentID
    public let installedVersion: String?
    public let gcenxChannel: GcenxReleaseChannelFilter
    public let nvidiaProviderSource: NVIDIANVKProviderSource?

    public init(
        componentID: ManagedComponentID,
        installedVersion: String?,
        gcenxChannel: GcenxReleaseChannelFilter = .all,
        nvidiaProviderSource: NVIDIANVKProviderSource? = nil
    ) {
        self.componentID = componentID
        self.installedVersion = installedVersion
        self.gcenxChannel = gcenxChannel
        self.nvidiaProviderSource = nvidiaProviderSource
    }
}

public struct ComponentUpdateItem: Identifiable, Equatable, Sendable {
    public let componentID: ManagedComponentID
    public let currentVersion: String
    public let latestVersion: String
    public let release: ComponentReleaseRecord
    public let releaseURL: URL
    public let publishedAt: String?
    public let canOneClickInstall: Bool

    public var id: ManagedComponentID { componentID }
    public var settingsSection: SettingsSection { componentID.settingsSection }

    public init(
        componentID: ManagedComponentID,
        currentVersion: String,
        latestVersion: String,
        release: ComponentReleaseRecord,
        releaseURL: URL,
        publishedAt: String?,
        canOneClickInstall: Bool
    ) {
        self.componentID = componentID
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.release = release
        self.releaseURL = releaseURL
        self.publishedAt = publishedAt
        self.canOneClickInstall = canOneClickInstall
    }
}

// MARK: - ETag / 304 & Time-Throttle Cache

public struct ComponentUpdateCacheEntry: Codable, Equatable, Sendable {
    public let componentID: ManagedComponentID
    public let repository: String
    public let etag: String?
    public let lastCheckedAt: TimeInterval
    public let usedMirror: Bool
    public let releases: [ComponentReleaseRecord]

    public init(
        componentID: ManagedComponentID,
        repository: String,
        etag: String?,
        lastCheckedAt: TimeInterval,
        usedMirror: Bool,
        releases: [ComponentReleaseRecord]
    ) {
        self.componentID = componentID
        self.repository = repository
        self.etag = etag
        self.lastCheckedAt = lastCheckedAt
        self.usedMirror = usedMirror
        self.releases = releases
    }
}

public struct ComponentUpdateCacheDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public var entries: [String: ComponentUpdateCacheEntry]

    public init(
        schemaVersion: Int = currentSchemaVersion,
        entries: [String: ComponentUpdateCacheEntry] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.entries = entries
    }

    public func entry(for componentID: ManagedComponentID) -> ComponentUpdateCacheEntry? {
        entries[componentID.rawValue]
    }

    public mutating func setEntry(_ entry: ComponentUpdateCacheEntry) {
        entries[entry.componentID.rawValue] = entry
    }
}

public enum ComponentFetchOutcome: Equatable, Sendable {
    /// Upstream returned HTTP 304 Not Modified (zero GitHub API quota consumed).
    case notModified(etag: String?, usedMirror: Bool)
    /// Upstream or mirror returned HTTP 200 OK with fresh releases (`etag` may be `nil` on mirrors).
    case modified(releases: [ComponentReleaseRecord], etag: String?, usedMirror: Bool)
    /// Request failed (offline, timeout, rate limit, invalid JSON); keep prior cache silently.
    case failed
}

public enum ComponentUpdateCacheStore {
    public static let fileName = "component-update-cache.json"

    public static func defaultURL(supportDir: URL = VulmetPaths.supportDirectory()) -> URL {
        supportDir.appendingPathComponent(fileName)
    }

    public static func load(from url: URL) -> ComponentUpdateCacheDocument {
        guard let data = try? Data(contentsOf: url),
              let doc = try? JSONDecoder().decode(ComponentUpdateCacheDocument.self, from: data),
              doc.schemaVersion == ComponentUpdateCacheDocument.currentSchemaVersion else {
            return ComponentUpdateCacheDocument()
        }
        return doc
    }

    public static func save(_ document: ComponentUpdateCacheDocument, to url: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(document) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Policy & Evaluation Engine

public enum ComponentUpdatePolicy {
    /// Default 12-hour throttle window for background automatic component checks.
    public static let defaultThrottleInterval: TimeInterval = 12 * 60 * 60
    /// Gentle delay after launch refresh completes so startup stays fast and responsive.
    public static let startupDelayNanoseconds: UInt64 = 4_000_000_000
    /// Bounds concurrent GitHub API requests during batch component checks.
    public static let maxConcurrentChecks: Int = 3

    public static func isAutoCheckEnabled(in defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: VulmetDefaults.Keys.autoCheckComponentUpdates) != nil else {
            return true
        }
        return defaults.bool(forKey: VulmetDefaults.Keys.autoCheckComponentUpdates)
    }

    public static func lastCheckDate(in defaults: UserDefaults = .standard) -> Date? {
        let ts = defaults.double(forKey: VulmetDefaults.Keys.lastComponentUpdateCheckAt)
        guard ts > 0 else { return nil }
        return Date(timeIntervalSince1970: ts)
    }

    public static func recordLastCheckDate(_ date: Date = Date(), in defaults: UserDefaults = .standard) {
        defaults.set(date.timeIntervalSince1970, forKey: VulmetDefaults.Keys.lastComponentUpdateCheckAt)
    }

    /// Returns whether a network check should run for a specific component entry.
    ///
    /// When a CDN mirror omits `ETag`, this time-throttle window ensures background checks
    /// still reuse cached release metadata instead of refetching on every launch.
    public static func shouldFetchFromNetwork(
        entry: ComponentUpdateCacheEntry?,
        now: Date = Date(),
        force: Bool,
        throttleInterval: TimeInterval = defaultThrottleInterval
    ) -> Bool {
        if force { return true }
        guard let entry else { return true }
        let elapsed = now.timeIntervalSince1970 - entry.lastCheckedAt
        return elapsed >= throttleInterval || elapsed < 0
    }

    /// Returns the `If-None-Match` ETag header value to attach to a request, or `nil` if no valid
    /// cached release payload exists (preventing a `304 Not Modified` with nothing cached).
    public static func conditionalETag(for entry: ComponentUpdateCacheEntry?) -> String? {
        guard let entry,
              !entry.releases.isEmpty,
              let rawETag = entry.etag?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawETag.isEmpty else {
            return nil
        }
        return rawETag
    }

    /// Produces the updated cache entry after a fetch attempt while keeping previous cached
    /// metadata intact on `304 Not Modified` or transient network failure.
    public static func applyFetchOutcome(
        previous: ComponentUpdateCacheEntry?,
        componentID: ManagedComponentID,
        outcome: ComponentFetchOutcome,
        now: Date = Date()
    ) -> ComponentUpdateCacheEntry? {
        let ts = now.timeIntervalSince1970
        switch outcome {
        case let .notModified(newETag, usedMirror):
            guard let previous else { return nil }
            let trimmedNew = newETag?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedETag = (trimmedNew?.isEmpty == false) ? trimmedNew : previous.etag
            return ComponentUpdateCacheEntry(
                componentID: componentID,
                repository: componentID.githubRepo,
                etag: resolvedETag,
                lastCheckedAt: ts,
                usedMirror: usedMirror,
                releases: previous.releases
            )
        case let .modified(releases, newETag, usedMirror):
            let trimmedNew = newETag?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedETag = (trimmedNew?.isEmpty == false) ? trimmedNew : nil
            return ComponentUpdateCacheEntry(
                componentID: componentID,
                repository: componentID.githubRepo,
                etag: resolvedETag,
                lastCheckedAt: ts,
                usedMirror: usedMirror,
                releases: releases
            )
        case .failed:
            return previous
        }
    }

    // MARK: - Skip-Version Persistence

    public static func skippedVersions(in defaults: UserDefaults = .standard) -> [ManagedComponentID: String] {
        guard let data = defaults.data(forKey: VulmetDefaults.Keys.skippedComponentVersions),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        var result: [ManagedComponentID: String] = [:]
        for (key, value) in raw {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if let id = ManagedComponentID(rawValue: key), !trimmed.isEmpty {
                result[id] = trimmed
            }
        }
        return result
    }

    public static func isVersionSkipped(
        _ version: String,
        for componentID: ManagedComponentID,
        skippedVersions: [ManagedComponentID: String]
    ) -> Bool {
        guard let skipped = skippedVersions[componentID] else { return false }
        let lhs = ComponentVersionComparator.normalizeTag(skipped)
        let rhs = ComponentVersionComparator.normalizeTag(version)
        return lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }

    public static func skipVersion(
        _ version: String,
        for componentID: ManagedComponentID,
        in defaults: UserDefaults = .standard
    ) {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var map = skippedVersions(in: defaults)
        map[componentID] = trimmed
        saveSkippedVersions(map, in: defaults)
    }

    public static func clearSkippedVersion(
        for componentID: ManagedComponentID,
        in defaults: UserDefaults = .standard
    ) {
        var map = skippedVersions(in: defaults)
        map.removeValue(forKey: componentID)
        saveSkippedVersions(map, in: defaults)
    }

    public static func clearAllSkippedVersions(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: VulmetDefaults.Keys.skippedComponentVersions)
    }

    private static func saveSkippedVersions(
        _ map: [ManagedComponentID: String],
        in defaults: UserDefaults
    ) {
        let raw = Dictionary(uniqueKeysWithValues: map.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: VulmetDefaults.Keys.skippedComponentVersions)
        }
    }

    // MARK: - Eligibility & Evaluation

    /// Filters all managed components down to only those actually installed on this machine,
    /// plus `nvidiaNVK` when either an NVK provider is installed or an NVIDIA GPU is present.
    public static func eligibleTargets(for snapshot: ComponentInstallationSnapshot) -> [EligibleComponentTarget] {
        var targets: [EligibleComponentTarget] = []

        if let rebasedVer = snapshot.wineCXRebasedVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rebasedVer.isEmpty {
            targets.append(EligibleComponentTarget(
                componentID: .wineCXRebased,
                installedVersion: rebasedVer
            ))
        }

        if let gcenxVer = snapshot.wineGcenxVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !gcenxVer.isEmpty {
            targets.append(EligibleComponentTarget(
                componentID: .wineGcenx,
                installedVersion: gcenxVer,
                gcenxChannel: snapshot.wineGcenxChannel
            ))
        }

        let orderedLayers: [ManagedLayerKind] = [
            .accelvk,
            .vkd3dProton,
            .dxvkUpstream,
            .dxvk,
            .dxmt,
        ]
        for layerKind in orderedLayers {
            if let version = snapshot.installedLayers[layerKind]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !version.isEmpty,
               let compID = ManagedComponentID.from(layerKind: layerKind) {
                targets.append(EligibleComponentTarget(
                    componentID: compID,
                    installedVersion: version
                ))
            }
        }

        // NVIDIA NVK: only query upstream if an NVK provider is already installed OR this Mac
        // actually has an NVIDIA GPU. Uninstalled NVK on non-NVIDIA Macs never triggers network
        // calls or reminders.
        let nvkVer = snapshot.nvidiaNVKVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasInstalledNVK = (nvkVer?.isEmpty == false)
        if hasInstalledNVK || snapshot.hasNVIDIAGPU {
            targets.append(EligibleComponentTarget(
                componentID: .nvidiaNVK,
                installedVersion: hasInstalledNVK ? nvkVer : nil,
                nvidiaProviderSource: snapshot.nvidiaNVKProviderSource
            ))
        }

        return targets
    }

    /// Evaluates whether a single eligible component has an actionable upstream update.
    public static func evaluateUpdate(
        for target: EligibleComponentTarget,
        releases: [ComponentReleaseRecord],
        skippedVersions: [ManagedComponentID: String] = [:]
    ) -> ComponentUpdateItem? {
        guard let installedVersion = target.installedVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !installedVersion.isEmpty,
              !releases.isEmpty else {
            return nil
        }

        var filtered = releases
        if target.componentID == .wineGcenx && target.gcenxChannel != .all {
            let channelMatched = releases.filter { rel in
                WineEngineCapabilities.matchesGcenxFilter(
                    target.gcenxChannel,
                    tagName: rel.tagName,
                    name: rel.name,
                    assetNames: rel.assets.map(\.name),
                    prerelease: rel.prerelease
                )
            }
            if !channelMatched.isEmpty {
                filtered = channelMatched
            }
        }

        let installedIsPrerelease = ComponentVersionComparator.isPrereleaseVersion(installedVersion)
        let stableCandidates = filtered.filter { !$0.prerelease && !ComponentVersionComparator.isPrereleaseVersion($0.tagName) }
        let pool: [ComponentReleaseRecord]
        if installedIsPrerelease || stableCandidates.isEmpty {
            pool = filtered
        } else {
            pool = stableCandidates
        }

        let sorted = pool.sorted { lhs, rhs in
            if ComponentVersionComparator.isNewer(candidate: lhs.tagName, than: rhs.tagName) {
                return true
            }
            if ComponentVersionComparator.isNewer(candidate: rhs.tagName, than: lhs.tagName) {
                return false
            }
            return (lhs.publishedAt ?? "") > (rhs.publishedAt ?? "")
        }

        guard let latest = sorted.first else { return nil }
        guard ComponentVersionComparator.isNewer(candidate: latest.tagName, than: installedVersion) else {
            return nil
        }
        guard !isVersionSkipped(latest.tagName, for: target.componentID, skippedVersions: skippedVersions) else {
            return nil
        }

        let canOneClick: Bool
        switch target.componentID {
        case .nvidiaNVK:
            // Only Vulmet-managed standalone user-space NVK providers support in-app one-click
            // replacement; system kernel driver updates in /Library/GPUBundles/nvmtl open the
            // upstream release page so kext installation remains user-driven.
            let hasProviderArchive = latest.assets.contains {
                LayerCatalog.matchesArchiveAsset(kind: .nvidiaNVK, assetName: $0.name)
            }
            canOneClick = (target.nvidiaProviderSource == .managed) && hasProviderArchive
        case .wineCXRebased:
            canOneClick = latest.assets.contains { WineCXRebasedCatalog.isSupportedArchiveAsset($0.name) }
        case .wineGcenx:
            canOneClick = latest.assets.contains { WineEngineCapabilities.matchesGcenxAssetName($0.name) }
        case .accelvk, .vkd3dProton, .dxvkUpstream, .dxvk, .dxmt:
            if let kind = target.componentID.managedLayerKind {
                canOneClick = latest.assets.contains { LayerCatalog.matchesArchiveAsset(kind: kind, assetName: $0.name) }
            } else {
                canOneClick = false
            }
        }

        let releaseURL = URL(string: latest.htmlURL) ?? target.componentID.releasesPageURL

        return ComponentUpdateItem(
            componentID: target.componentID,
            currentVersion: installedVersion,
            latestVersion: latest.tagName,
            release: latest,
            releaseURL: releaseURL,
            publishedAt: latest.publishedAt,
            canOneClickInstall: canOneClick
        )
    }

    /// Stable signature representing the currently visible set of component updates so dismissing
    /// the top banner stays quiet for this exact set, yet reappears if a newer update arrives.
    public static func bannerSignature(for updates: [ComponentUpdateItem]) -> String {
        updates
            .sorted { $0.componentID.rawValue < $1.componentID.rawValue }
            .map { "\($0.componentID.rawValue)=\($0.latestVersion)" }
            .joined(separator: ";")
    }
}
