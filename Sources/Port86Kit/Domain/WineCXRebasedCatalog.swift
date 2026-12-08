import Foundation

public struct WineCXRebasedReleaseAsset: Codable, Identifiable, Equatable, Sendable {
    public let name: String
    public let size: UInt64
    public let browserDownloadUrl: String
    public let sha256AssetUrl: String?

    public var id: String { "\(name)|\(browserDownloadUrl)" }

    public init(
        name: String,
        size: UInt64,
        browserDownloadUrl: String,
        sha256AssetUrl: String? = nil
    ) {
        self.name = name
        self.size = size
        self.browserDownloadUrl = browserDownloadUrl
        self.sha256AssetUrl = sha256AssetUrl
    }
}

public struct WineCXRebasedRelease: Codable, Identifiable, Equatable, Sendable {
    public let tagName: String
    public let name: String
    public let prerelease: Bool
    public let publishedAt: String?
    public let body: String?
    public let upstreamWineVersionHint: String?
    public let expectedSha256: String?
    public let assets: [WineCXRebasedReleaseAsset]

    public var id: String { tagName }

    public var primaryAsset: WineCXRebasedReleaseAsset? {
        assets.first
    }

    public var capabilities: WineEngineCapabilities {
        WineEngineCapabilities(
            parsedVersion: upstreamWineVersionHint ?? tagName,
            channel: .winecxPatched,
            supportsMsync: true,
            supportsD3DMetalABI: true,
            supportsNewWoW64: true,
            hasGStreamer: true,
            supportsVulkanPortability: true,
            isPrereleaseRC: prerelease
        )
    }

    public init(
        tagName: String,
        name: String,
        prerelease: Bool,
        publishedAt: String?,
        body: String?,
        upstreamWineVersionHint: String?,
        expectedSha256: String?,
        assets: [WineCXRebasedReleaseAsset]
    ) {
        self.tagName = tagName
        self.name = name
        self.prerelease = prerelease
        self.publishedAt = publishedAt
        self.body = body
        self.upstreamWineVersionHint = upstreamWineVersionHint
        self.expectedSha256 = expectedSha256
        self.assets = assets
    }
}

public enum WineCXRebasedCatalog {
    public static let repository = WineEngineCatalog.wineCXRebasedRepository
    public static let releasesAPIURL = "https://api.github.com/repos/dappermint/winecx-gptk/releases?per_page=10"

    private struct RawGitHubAsset: Decodable {
        let name: String
        let size: UInt64
        let browserDownloadUrl: String

        enum CodingKeys: String, CodingKey {
            case name, size
            case browserDownloadUrl = "browser_download_url"
        }
    }

    private struct RawGitHubRelease: Decodable {
        let tagName: String
        let name: String?
        let draft: Bool?
        let prerelease: Bool?
        let publishedAt: String?
        let body: String?
        let assets: [RawGitHubAsset]?

        enum CodingKeys: String, CodingKey {
            case name, draft, prerelease, body, assets
            case tagName = "tag_name"
            case publishedAt = "published_at"
        }
    }

    private static let wineVersionHintRegex = try? NSRegularExpression(
        pattern: #"(?i)\bwine(?:cx)?[\s/_-]+v?(\d+\.\d+(?:\.\d+)?(?:-rc\d+)?)\b"#
    )
    private static let bodySha256Regex = try? NSRegularExpression(
        pattern: #"(?i)\bsha256\b[^a-f0-9]{0,16}([a-f0-9]{64})\b"#
    )
    private static let hexSha256Regex = try? NSRegularExpression(
        pattern: #"(?i)\b([a-f0-9]{64})\b"#
    )

    public static func engineDirectoryName(forTag tagName: String) -> String {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        let sanitized = trimmed.replacingOccurrences(
            of: #"[^A-Za-z0-9._-]+"#,
            with: "-",
            options: .regularExpression
        ).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        let suffix = sanitized.isEmpty ? "latest" : sanitized
        return "winecx-rebased-\(suffix)"
    }

    public static func isSupportedArchiveAsset(_ assetName: String) -> Bool {
        let low = assetName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !low.isEmpty else { return false }
        guard !low.hasSuffix(".sha256"),
              !low.hasSuffix(".sha512"),
              !low.hasSuffix(".sig"),
              !low.hasSuffix(".asc"),
              !low.hasSuffix(".plist"),
              !low.hasSuffix(".txt"),
              !low.hasSuffix(".md") else {
            return false
        }
        let validArchiveExt = low.hasSuffix(".tar.gz")
            || low.hasSuffix(".tgz")
            || low.hasSuffix(".tar.xz")
            || low.hasSuffix(".txz")
            || low.hasSuffix(".tar.zst")
            || low.hasSuffix(".tzst")
        guard validArchiveExt else { return false }

        if low == "libraries.tar.gz"
            || low == "libraries.tgz"
            || low == "libraries.tar.xz"
            || low == "libraries.tar.zst" {
            return true
        }
        if low.contains("wine") || low.contains("libraries") {
            if low.contains("arm64") && !low.contains("x64") && !low.contains("x86_64") && !low.contains("universal") {
                return false
            }
            return true
        }
        return false
    }

    public static func parseUpstreamWineVersionHint(
        tagName: String,
        name: String,
        body: String?
    ) -> String? {
        for candidate in [body ?? "", name, tagName] {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if let match = wineVersionHintRegex?.firstMatch(in: trimmed, range: range),
               match.numberOfRanges > 1,
               let swiftRange = Range(match.range(at: 1), in: trimmed) {
                return String(trimmed[swiftRange]).lowercased()
            }
        }
        return nil
    }

    public static func parseExpectedSha256(fromBody body: String?) -> String? {
        guard let body, !body.isEmpty else { return nil }
        let range = NSRange(body.startIndex..<body.endIndex, in: body)
        if let match = bodySha256Regex?.firstMatch(in: body, range: range),
           match.numberOfRanges > 1,
           let swiftRange = Range(match.range(at: 1), in: body) {
            return String(body[swiftRange]).lowercased()
        }
        return nil
    }

    public static func parseSha256SidecarText(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        if let match = hexSha256Regex?.firstMatch(in: trimmed, range: range),
           match.numberOfRanges > 1,
           let swiftRange = Range(match.range(at: 1), in: trimmed) {
            return String(trimmed[swiftRange]).lowercased()
        }
        return nil
    }

    public static func parseReleases(from data: Data) throws -> [WineCXRebasedRelease] {
        let decoded = try JSONDecoder().decode([RawGitHubRelease].self, from: data)
        return decoded.compactMap { raw in
            if raw.draft == true { return nil }
            let rawAssets = raw.assets ?? []
            let shaByTarget: [String: String] = Dictionary(
                uniqueKeysWithValues: rawAssets.compactMap { asset in
                    let low = asset.name.lowercased()
                    guard low.hasSuffix(".sha256") else { return nil }
                    let base = String(low.dropLast(".sha256".count))
                    return (base, asset.browserDownloadUrl)
                }
            )
            let matchingAssets = rawAssets
                .filter { isSupportedArchiveAsset($0.name) }
                .sorted { lhs, rhs in
                    let lhsPrimary = lhs.name.lowercased() == "libraries.tar.gz"
                    let rhsPrimary = rhs.name.lowercased() == "libraries.tar.gz"
                    if lhsPrimary != rhsPrimary { return lhsPrimary }
                    return lhs.name < rhs.name
                }
                .map { asset in
                    WineCXRebasedReleaseAsset(
                        name: asset.name,
                        size: asset.size,
                        browserDownloadUrl: asset.browserDownloadUrl,
                        sha256AssetUrl: shaByTarget[asset.name.lowercased()]
                    )
                }
            guard !matchingAssets.isEmpty else { return nil }
            let displayName = (raw.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveName = displayName.isEmpty ? raw.tagName : displayName
            return WineCXRebasedRelease(
                tagName: raw.tagName,
                name: effectiveName,
                prerelease: raw.prerelease ?? false,
                publishedAt: raw.publishedAt,
                body: raw.body,
                upstreamWineVersionHint: parseUpstreamWineVersionHint(
                    tagName: raw.tagName,
                    name: effectiveName,
                    body: raw.body
                ),
                expectedSha256: parseExpectedSha256(fromBody: raw.body),
                assets: matchingAssets
            )
        }
    }

    public static func resolveWineBinary(in wineRoot: URL) -> URL? {
        let fm = FileManager.default
        for candidate in ["bin/wine", "bin/wine64", "bin/wineloader"] {
            let full = wineRoot.appendingPathComponent(candidate)
            if fm.isExecutableFile(atPath: full.path) {
                return full
            }
        }
        return nil
    }

    /// Resolves the Wine root directory inside an extracted archive staging directory,
    /// preserving internal `@loader_path` relative hierarchy across Port86 and Whisky layouts.
    public static func resolveExtractedWineRoot(in stagingDir: URL) -> URL? {
        let fm = FileManager.default
        let base = stagingDir.standardizedFileURL

        let priorityCandidates: [URL] = [
            base.appendingPathComponent("engine", isDirectory: true),
            base.appendingPathComponent("Wine", isDirectory: true),
            base.appendingPathComponent("Libraries/Wine", isDirectory: true),
            base,
        ]
        for candidate in priorityCandidates {
            if resolveWineBinary(in: candidate) != nil {
                return candidate.standardizedFileURL
            }
        }

        // Fallback: single top-level wrapper directory containing engine/, Wine/, Libraries/Wine/, or bin/wine.
        if let topEntries = try? fm.contentsOfDirectory(
            at: base,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in topEntries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: entry.path, isDirectory: &isDir), isDir.boolValue else {
                    continue
                }
                let nestedCandidates: [URL] = [
                    entry.appendingPathComponent("engine", isDirectory: true),
                    entry.appendingPathComponent("Wine", isDirectory: true),
                    entry.appendingPathComponent("Libraries/Wine", isDirectory: true),
                    entry,
                ]
                for candidate in nestedCandidates {
                    if resolveWineBinary(in: candidate) != nil {
                        return candidate.standardizedFileURL
                    }
                }
            }
        }

        return nil
    }

    public static func relativeSubdir(of wineRoot: URL, inside baseDir: URL) -> String {
        let stdBase = baseDir.standardizedFileURL.path
        let stdRoot = wineRoot.standardizedFileURL.path
        if stdRoot == stdBase {
            return "."
        }
        let prefix = stdBase.hasSuffix("/") ? stdBase : stdBase + "/"
        if stdRoot.hasPrefix(prefix) {
            let rel = String(stdRoot.dropFirst(prefix.count))
            return rel.isEmpty ? "." : rel
        }
        return wineRoot.lastPathComponent
    }

    public static func parseVersionOutput(_ output: String) -> String? {
        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.lowercased().hasPrefix("wine-") {
                return trimmed
            }
            let parsed = WineEngineCapabilities.parseVersion(from: [trimmed])
            if !parsed.isEmpty {
                return "wine-\(parsed)"
            }
            return trimmed
        }
        return nil
    }
}
