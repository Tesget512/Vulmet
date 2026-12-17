import Foundation

public struct AppVersion: Comparable, Equatable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?
    public let raw: String

    public init?(parsing rawString: String) {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let stripped = (trimmed.hasPrefix("v") || trimmed.hasPrefix("V"))
            ? String(trimmed.dropFirst())
            : trimmed

        let mainAndPre = stripped.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = String(mainAndPre[0])
        let pre: String? = mainAndPre.count > 1
            ? String(mainAndPre[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            : nil

        let parts = core.split(separator: ".").map(String.init)
        guard !parts.isEmpty, let maj = Int(parts[0]) else { return nil }
        let minVal = parts.count > 1 ? Int(parts[1]) : 0
        let patVal = parts.count > 2 ? Int(parts[2]) : 0
        guard let minor = minVal, let patch = patVal, maj >= 0, minor >= 0, patch >= 0 else {
            return nil
        }

        self.major = maj
        self.minor = minor
        self.patch = patch
        self.prerelease = (pre?.isEmpty == false) ? pre : nil
        self.raw = trimmed
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (_?, nil):
            // A prerelease is always older than the corresponding stable release.
            return true
        case (nil, _?):
            return false
        case let (l?, r?):
            return l.localizedStandardCompare(r) == .orderedAscending
        }
    }
}

/// Downloadable release asset attached to a GitHub Release entry.
public struct VulmetReleaseAsset: Codable, Equatable, Sendable {
    public let name: String
    public let browserDownloadURL: String
    public let size: Int64?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
    }

    public init(name: String, browserDownloadURL: String, size: Int64? = nil) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
        self.size = size
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        browserDownloadURL = try c.decode(String.self, forKey: .browserDownloadURL)
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
    }
}

/// Decoded GitHub Releases metadata used by `AppUpdateChecker`.
public struct VulmetReleaseInfo: Codable, Equatable, Sendable {
    public let tagName: String
    public let name: String?
    public let htmlURL: String
    public let publishedAt: String?
    public let prerelease: Bool
    public let draft: Bool
    public let assets: [VulmetReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case prerelease
        case draft
        case assets
    }

    public init(
        tagName: String,
        name: String? = nil,
        htmlURL: String,
        publishedAt: String? = nil,
        prerelease: Bool = false,
        draft: Bool = false,
        assets: [VulmetReleaseAsset] = []
    ) {
        self.tagName = tagName
        self.name = name
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.prerelease = prerelease
        self.draft = draft
        self.assets = assets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tagName = try c.decode(String.self, forKey: .tagName)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        htmlURL = try c.decodeIfPresent(String.self, forKey: .htmlURL) ?? AppUpdateChecker.releasesPageURL.absoluteString
        publishedAt = try c.decodeIfPresent(String.self, forKey: .publishedAt)
        prerelease = try c.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        draft = try c.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        assets = try c.decodeIfPresent([VulmetReleaseAsset].self, forKey: .assets) ?? []
    }
}

public enum AppUpdateStatus: Equatable, Sendable {
    case idle
    case checking
    case upToDate(currentVersion: String, latestVersion: String, releaseURL: URL?)
    case updateAvailable(
        currentVersion: String,
        latestVersion: String,
        releaseURL: URL,
        downloadURL: URL?,
        publishedAt: String?,
        sha256URL: URL? = nil,
        assetName: String? = nil,
        assetSize: Int64? = nil
    )
    case noReleasesYet(currentVersion: String, releasesPageURL: URL)
    case failed(currentVersion: String, message: String, releasesPageURL: URL)
}

public enum AppUpdateChecker {
    public static let repository = "Tesget512/Vulmet"
    public static let apiURL = URL(string: "https://api.github.com/repos/Tesget512/Vulmet/releases?per_page=10")!
    public static let releasesPageURL = URL(string: "https://github.com/Tesget512/Vulmet/releases")!
    public static let autoCheckInterval: TimeInterval = 24 * 60 * 60

    public static func currentAppVersion(bundle: Bundle = .main) -> String {
        currentAppVersion(infoDictionary: bundle.infoDictionary)
    }

    /// Resolves the user-facing semantic version, prioritizing `CFBundleShortVersionString`
    /// so 4-segment `CFBundleVersion` build counters (e.g. `0.2.0.97`) never distort display or comparison.
    public static func currentAppVersion(infoDictionary: [String: Any]?) -> String {
        let shortVer = (infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let shortVer, !shortVer.isEmpty, AppVersion(parsing: shortVer) != nil {
            return shortVer
        }
        let buildVer = (infoDictionary?["VulmetBuildVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let buildVer, !buildVer.isEmpty, AppVersion(parsing: buildVer) != nil {
            return buildVer
        }
        let bundleVer = (infoDictionary?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let bundleVer, !bundleVer.isEmpty, AppVersion(parsing: bundleVer) != nil {
            return bundleVer
        }
        if let shortVer, !shortVer.isEmpty {
            return shortVer
        }
        return "0.5.0"
    }

    public static func isAutoCheckEnabled(in defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: VulmetDefaults.Keys.autoCheckUpdates) != nil else {
            return true
        }
        return defaults.bool(forKey: VulmetDefaults.Keys.autoCheckUpdates)
    }

    public static func lastCheckDate(in defaults: UserDefaults = .standard) -> Date? {
        let ts = defaults.double(forKey: VulmetDefaults.Keys.lastUpdateCheckAt)
        guard ts > 0 else { return nil }
        return Date(timeIntervalSince1970: ts)
    }

    public static func recordLastCheckDate(_ date: Date = Date(), in defaults: UserDefaults = .standard) {
        defaults.set(date.timeIntervalSince1970, forKey: VulmetDefaults.Keys.lastUpdateCheckAt)
    }

    public static func shouldPerformAutomaticCheck(
        autoCheckEnabled: Bool,
        lastCheckedAt: Date?,
        now: Date = Date(),
        interval: TimeInterval = autoCheckInterval
    ) -> Bool {
        guard autoCheckEnabled else { return false }
        guard let lastCheckedAt else { return true }
        return now.timeIntervalSince(lastCheckedAt) >= interval
    }

    /// Matches the preferred macOS `.zip` update archive and its corresponding `.sha256` sidecar.
    public static func selectZipAndSha256Assets(
        in assets: [VulmetReleaseAsset]
    ) -> (primary: VulmetReleaseAsset?, sha256: VulmetReleaseAsset?) {
        let zipAsset = assets.first(where: {
            let lower = $0.name.lowercased()
            return lower.hasSuffix(".zip") && lower.contains("macos")
        }) ?? assets.first(where: {
            $0.name.lowercased().hasSuffix(".zip")
        }) ?? assets.first(where: {
            $0.name.lowercased().hasSuffix(".dmg")
        })

        guard let primary = zipAsset else {
            return (nil, nil)
        }

        let primaryLower = primary.name.lowercased()
        let shaAsset = assets.first(where: {
            let lower = $0.name.lowercased()
            return lower == "\(primaryLower).sha256" || lower == "\(primaryLower).sha256sum"
        }) ?? assets.first(where: {
            let lower = $0.name.lowercased()
            return lower.hasSuffix(".sha256") || lower.hasSuffix(".sha256sum") || lower == "sha256sums"
        })
        return (primary, shaAsset)
    }

    public static func parseReleasesJSON(_ data: Data) throws -> [VulmetReleaseInfo] {
        try JSONDecoder().decode([VulmetReleaseInfo].self, from: data)
    }

    public static func evaluate(
        currentVersion: String,
        releases: [VulmetReleaseInfo]
    ) -> AppUpdateStatus {
        let published = releases.filter { !$0.draft }
        guard !published.isEmpty else {
            return .noReleasesYet(currentVersion: currentVersion, releasesPageURL: releasesPageURL)
        }

        let stableReleases = published.filter { !$0.prerelease }
        let candidates = stableReleases.isEmpty ? published : stableReleases

        let sorted = candidates.sorted { lhs, rhs in
            switch (AppVersion(parsing: lhs.tagName), AppVersion(parsing: rhs.tagName)) {
            case let (lv?, rv?):
                return lv > rv
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.tagName > rhs.tagName
            }
        }

        guard let latest = sorted.first else {
            return .noReleasesYet(currentVersion: currentVersion, releasesPageURL: releasesPageURL)
        }

        let releaseURL = URL(string: latest.htmlURL) ?? releasesPageURL
        let selected = selectZipAndSha256Assets(in: latest.assets)
        let downloadURL = selected.primary.flatMap { URL(string: $0.browserDownloadURL) }
        let sha256URL = selected.sha256.flatMap { URL(string: $0.browserDownloadURL) }

        if let currentParsed = AppVersion(parsing: currentVersion),
           let latestParsed = AppVersion(parsing: latest.tagName) {
            if latestParsed > currentParsed {
                return .updateAvailable(
                    currentVersion: currentVersion,
                    latestVersion: latest.tagName,
                    releaseURL: releaseURL,
                    downloadURL: downloadURL,
                    publishedAt: latest.publishedAt,
                    sha256URL: sha256URL,
                    assetName: selected.primary?.name,
                    assetSize: selected.primary?.size
                )
            }
            return .upToDate(
                currentVersion: currentVersion,
                latestVersion: latest.tagName,
                releaseURL: releaseURL
            )
        }

        if latest.tagName.trimmingCharacters(in: .whitespacesAndNewlines) != currentVersion.trimmingCharacters(in: .whitespacesAndNewlines) {
            return .updateAvailable(
                currentVersion: currentVersion,
                latestVersion: latest.tagName,
                releaseURL: releaseURL,
                downloadURL: downloadURL,
                publishedAt: latest.publishedAt,
                sha256URL: sha256URL,
                assetName: selected.primary?.name,
                assetSize: selected.primary?.size
            )
        }
        return .upToDate(
            currentVersion: currentVersion,
            latestVersion: latest.tagName,
            releaseURL: releaseURL
        )
    }
}

// MARK: - Menu Bar Quick Control State

public struct MenuBarItemEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let displayTitle: String
    public let fullTitle: String
    public let isRunning: Bool
    public let isFavorite: Bool
    public let lastLaunchedAt: Date?

    public init(
        id: UUID,
        displayTitle: String,
        fullTitle: String,
        isRunning: Bool,
        isFavorite: Bool,
        lastLaunchedAt: Date?
    ) {
        self.id = id
        self.displayTitle = displayTitle
        self.fullTitle = fullTitle
        self.isRunning = isRunning
        self.isFavorite = isFavorite
        self.lastLaunchedAt = lastLaunchedAt
    }
}

public struct MenuBarSnapshot: Equatable, Sendable {
    public let runningItems: [MenuBarItemEntry]
    public let recentItems: [MenuBarItemEntry]
    public let hudMode: HUDDisplayMode

    public init(
        runningItems: [MenuBarItemEntry],
        recentItems: [MenuBarItemEntry],
        hudMode: HUDDisplayMode
    ) {
        self.runningItems = runningItems
        self.recentItems = recentItems
        self.hudMode = hudMode
    }
}

public struct MenuBarItemInput: Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let isFavorite: Bool
    public let lastLaunchedAt: Date?
    public let isRunning: Bool

    public init(
        id: UUID,
        title: String,
        isFavorite: Bool = false,
        lastLaunchedAt: Date? = nil,
        isRunning: Bool = false
    ) {
        self.id = id
        self.title = title
        self.isFavorite = isFavorite
        self.lastLaunchedAt = lastLaunchedAt
        self.isRunning = isRunning
    }
}

public enum MenuBarStateBuilder {
    public static func truncateMenuTitle(_ raw: String, maxLength: Int = 26) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxLength, maxLength > 3 else {
            return trimmed
        }
        let end = trimmed.index(trimmed.startIndex, offsetBy: maxLength - 1)
        return String(trimmed[..<end]) + "…"
    }

    public static func buildSnapshot(
        items: [MenuBarItemInput],
        hudMode: HUDDisplayMode,
        recentLimit: Int = 5
    ) -> MenuBarSnapshot {
        let running = items
            .filter(\.isRunning)
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            .map { item in
                MenuBarItemEntry(
                    id: item.id,
                    displayTitle: truncateMenuTitle(item.title),
                    fullTitle: item.title,
                    isRunning: true,
                    isFavorite: item.isFavorite,
                    lastLaunchedAt: item.lastLaunchedAt
                )
            }

        let recentCandidates = items
            .filter { !$0.isRunning }
            .sorted { lhs, rhs in
                switch (lhs.lastLaunchedAt, rhs.lastLaunchedAt) {
                case let (l?, r?):
                    if l != r { return l > r }
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    break
                }
                if lhs.isFavorite != rhs.isFavorite {
                    return lhs.isFavorite
                }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            .prefix(max(0, recentLimit))
            .map { item in
                MenuBarItemEntry(
                    id: item.id,
                    displayTitle: truncateMenuTitle(item.title),
                    fullTitle: item.title,
                    isRunning: false,
                    isFavorite: item.isFavorite,
                    lastLaunchedAt: item.lastLaunchedAt
                )
            }

        return MenuBarSnapshot(
            runningItems: running,
            recentItems: Array(recentCandidates),
            hudMode: hudMode
        )
    }
}
