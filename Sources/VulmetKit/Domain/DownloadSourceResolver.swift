import CryptoKit
import Foundation

public struct DownloadSourceCandidate: Equatable, Sendable {
    public let url: URL
    public let isMirror: Bool
    public let label: String

    public init(url: URL, isMirror: Bool, label: String) {
        self.url = url
        self.isMirror = isMirror
        self.label = label
    }
}

public enum DownloadChecksumError: LocalizedError, Equatable {
    case unreadableFile(String)
    case invalidExpectedHash(String)
    case mismatch(expected: String, actual: String, filename: String)
    case missingRequiredHash(filename: String)
    case sidecarFetchFailed(url: String, reason: String)
    case sidecarParseFailed(url: String, filename: String)

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let path):
            return "无法读取下载文件以校验 SHA-256：\(path)"
        case .invalidExpectedHash(let hash):
            return "无效的期望 SHA-256 校验值：\(hash)"
        case let .mismatch(expected, actual, filename):
            return "\(filename) SHA-256 校验失败（期望 \(expected.prefix(16))…，实际 \(actual.prefix(16))…），已自动丢弃该文件。"
        case .missingRequiredHash(let filename):
            return "\(filename) 缺少必需的 SHA-256 校验摘要，已拒绝无校验下载。"
        case let .sidecarFetchFailed(url, reason):
            return "无法从官方源拉取 SHA-256 校验文件（\(url)）：\(reason)"
        case let .sidecarParseFailed(url, filename):
            return "无法从 SHA-256 校验文件（\(url)）中解析 \(filename) 的有效摘要。"
        }
    }
}

/// Resolves official download URLs + verified direct-access live-passthrough GitHub acceleration
/// nodes (no edge-cached `cdn.jsdelivr.net`) and enforces strict SHA-256 verification
/// (deleting corrupted/tampered artifacts immediately).
public enum DownloadSourceResolver {
    /// Empirically verified direct no-proxy GitHub live-passthrough acceleration prefixes
    /// tested for HTTPS reachability, freshness, and 100% byte-for-byte SHA-256 fidelity.
    public static let githubMirrorPrefixes: [String] = [
        "https://gh-proxy.org/",
        "https://cdn.gh-proxy.com/",
        "https://v6.gh-proxy.com/",
    ]

    /// Official Valve CDN endpoints for `SteamSetup.exe`, all directly accessible in mainland China.
    public static let steamSetupCDNURLs: [URL] = [
        URL(string: "https://cdn.fastly.steamstatic.com/client/installer/SteamSetup.exe")!,
        URL(string: "https://steamcdn-a.akamaihd.net/client/installer/SteamSetup.exe")!,
        URL(string: "https://cdn.akamai.steamstatic.com/client/installer/SteamSetup.exe")!,
    ]

    /// Builds a `URLRequest` explicitly bypassing local and remote caches so downloads and
    /// GitHub metadata queries always receive fresh origin bytes.
    public static func makeNoCacheURLRequest(
        url: URL,
        timeout: TimeInterval = 20,
        additionalHeaders: [String: String] = [:]
    ) -> URLRequest {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: timeout
        )
        request.setValue("no-cache, no-store, max-age=0", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        for (key, value) in additionalHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    /// Configures a `URLSessionConfiguration` to ignore local and remote HTTP caches.
    public static func applyNoCachePolicy(to configuration: URLSessionConfiguration) {
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
    }

    /// Returns ordered download candidates for `url`.
    /// - Parameter preferMirrorsFirst: When `true` (default, e.g. direct mainland network without proxy),
    ///   GitHub release/raw/archive/asset links proactively prioritize verified live-passthrough
    ///   acceleration nodes (`gh-proxy.org`, `cdn.gh-proxy.com`, `v6.gh-proxy.com`)
    ///   while keeping the official GitHub origin as a guaranteed fallback.
    ///   When `false` (e.g. user has an active system proxy), the official origin is tried first with
    ///   fast fallback to live-passthrough acceleration nodes.
    /// - Parameter allowThirdPartyMirrors: When `false`, untrusted third-party proxy mirrors
    ///   are excluded and only official upstream HTTPS endpoints are returned. Callers downloading
    ///   without a trusted SHA-256 MUST pass `false`.
    public static func candidateURLs(
        for url: URL,
        preferMirrorsFirst: Bool = true,
        allowThirdPartyMirrors: Bool = true
    ) -> [DownloadSourceCandidate] {
        var candidates: [DownloadSourceCandidate] = [
            DownloadSourceCandidate(url: url, isMirror: false, label: url.host ?? "official")
        ]
        var seen = Set<String>([url.absoluteString])

        let host = (url.host ?? "").lowercased()
        let pathLower = url.path.lowercased()

        // Valve SteamSetup.exe official multi-CDN fallback
        if pathLower.hasSuffix("/client/installer/steamsetup.exe")
            && (host.hasSuffix("steamstatic.com") || host == "steamcdn-a.akamaihd.net") {
            for alt in steamSetupCDNURLs where seen.insert(alt.absoluteString).inserted {
                candidates.append(DownloadSourceCandidate(
                    url: alt,
                    isMirror: false,
                    label: alt.host ?? "steam-cdn"
                ))
            }
            return candidates
        }

        // GitHub Release archives, assets, and raw files -> live-passthrough acceleration + official fallback
        if allowThirdPartyMirrors && isMirrorableGitHubURL(url) {
            var mirrorCandidates: [DownloadSourceCandidate] = []
            for prefix in githubMirrorPrefixes {
                let mirrorString = prefix + url.absoluteString
                if let mirrorURL = URL(string: mirrorString), seen.insert(mirrorURL.absoluteString).inserted {
                    mirrorCandidates.append(DownloadSourceCandidate(
                        url: mirrorURL,
                        isMirror: true,
                        label: mirrorURL.host ?? "github-mirror"
                    ))
                }
            }
            if preferMirrorsFirst {
                return mirrorCandidates + candidates
            }
            return candidates + mirrorCandidates
        }

        return candidates
    }

    /// Returns ordered candidates for GitHub Releases API metadata requests (`api.github.com/repos/...`).
    /// Always prioritizes the official GitHub API origin when `preferOfficialFirst` is `true`, and
    /// falls back to verified live-passthrough acceleration nodes if direct/unproxied API access is
    /// blocked or rate-limited.
    public static func metadataCandidateURLs(
        for url: URL,
        preferOfficialFirst: Bool = true
    ) -> [DownloadSourceCandidate] {
        let official = DownloadSourceCandidate(url: url, isMirror: false, label: url.host ?? "official")
        guard isMirrorableGitHubAPIURL(url) else {
            return [official]
        }
        var seen = Set<String>([url.absoluteString])
        var mirrors: [DownloadSourceCandidate] = []
        for prefix in githubMirrorPrefixes {
            let mirrorString = prefix + url.absoluteString
            if let mirrorURL = URL(string: mirrorString), seen.insert(mirrorURL.absoluteString).inserted {
                mirrors.append(DownloadSourceCandidate(
                    url: mirrorURL,
                    isMirror: true,
                    label: mirrorURL.host ?? "github-accel"
                ))
            }
        }
        return preferOfficialFirst ? ([official] + mirrors) : (mirrors + [official])
    }

    /// Integrity-aware candidate resolver: third-party proxy mirrors are ONLY permitted when a valid
    /// 64-hex `expectedSha256` digest is provided. Without a trusted SHA-256, only official upstream
    /// HTTPS endpoints are returned.
    public static func candidateURLs(
        for url: URL,
        expectedSha256: String?,
        preferMirrorsFirst: Bool = true
    ) -> [DownloadSourceCandidate] {
        candidateURLs(
            for: url,
            preferMirrorsFirst: preferMirrorsFirst,
            allowThirdPartyMirrors: isValidSHA256Hex(expectedSha256)
        )
    }

    /// Returns `true` iff `hex` trims to an exact 64-character hexadecimal SHA-256 digest.
    public static func isValidSHA256Hex(_ hex: String?) -> Bool {
        guard let trimmed = hex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              trimmed.count == 64 else {
            return false
        }
        return trimmed.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// Normalizes and validates an optional expected SHA-256 string before download.
    /// - Throws: `DownloadChecksumError.missingRequiredHash` when `required` is `true` and no hash is given,
    ///   or `DownloadChecksumError.invalidExpectedHash` when a non-empty hash is malformed.
    public static func validateExpectedSHA256(
        _ expectedSha256: String?,
        filename: String,
        required: Bool
    ) throws -> String? {
        let trimmed = expectedSha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if trimmed.isEmpty {
            if required {
                throw DownloadChecksumError.missingRequiredHash(filename: filename)
            }
            return nil
        }
        guard isValidSHA256Hex(trimmed) else {
            throw DownloadChecksumError.invalidExpectedHash(expectedSha256 ?? trimmed)
        }
        return trimmed
    }

    public static func isMirrorableGitHubAPIURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "api.github.com" && url.path.lowercased().hasPrefix("/repos/")
    }

    public static func isMirrorableGitHubURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        if host == "raw.githubusercontent.com"
            || host == "objects.githubusercontent.com"
            || host == "release-assets.githubusercontent.com"
            || (host.hasSuffix(".githubusercontent.com") && host.contains("release-assets")) {
            return true
        }
        if host == "github.com" {
            let path = url.path.lowercased()
            return path.contains("/releases/download/")
                || path.contains("/archive/")
                || path.contains("/raw/")
        }
        return false
    }

    /// Atomically replaces `destinationURL` with `stagedURL` on the same volume without deleting an
    /// existing valid destination file before replacement succeeds.
    public static func atomicReplaceFile(at destinationURL: URL, with stagedURL: URL) throws {
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(
                destinationURL,
                withItemAt: stagedURL,
                backupItemName: nil,
                options: [.usingNewMetadataOnly]
            )
        } else {
            do {
                try fm.moveItem(at: stagedURL, to: destinationURL)
            } catch CocoaError.fileWriteFileExists {
                _ = try fm.replaceItemAt(
                    destinationURL,
                    withItemAt: stagedURL,
                    backupItemName: nil,
                    options: [.usingNewMetadataOnly]
                )
            }
        }
    }

    public static func computeFileSHA256(at fileURL: URL) throws -> String {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            throw DownloadChecksumError.unreadableFile(fileURL.path)
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Computes and strictly verifies the SHA-256 of `fileURL` against `expectedHex`.
    /// When `removeOnMismatch` is true (default), deletes `fileURL` immediately upon mismatch.
    @discardableResult
    public static func verifyFileSHA256(
        at fileURL: URL,
        expectedHex: String,
        removeOnMismatch: Bool = true
    ) throws -> String {
        let expected = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hexChars = CharacterSet(charactersIn: "0123456789abcdef")
        guard expected.count == 64, expected.unicodeScalars.allSatisfy({ hexChars.contains($0) }) else {
            throw DownloadChecksumError.invalidExpectedHash(expectedHex)
        }
        let actual = try computeFileSHA256(at: fileURL)
        guard actual.lowercased() == expected else {
            if removeOnMismatch {
                try? FileManager.default.removeItem(at: fileURL)
            }
            throw DownloadChecksumError.mismatch(
                expected: expected,
                actual: actual,
                filename: fileURL.lastPathComponent
            )
        }
        return actual
    }
}
