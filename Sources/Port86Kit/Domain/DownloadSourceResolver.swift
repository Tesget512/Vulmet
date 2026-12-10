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

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let path):
            return "无法读取下载文件以校验 SHA-256：\(path)"
        case .invalidExpectedHash(let hash):
            return "无效的期望 SHA-256 校验值：\(hash)"
        case let .mismatch(expected, actual, filename):
            return "\(filename) SHA-256 校验失败（期望 \(expected.prefix(16))…，实际 \(actual.prefix(16))…），已自动丢弃该文件。"
        }
    }
}

/// Resolves official download URLs + verified mainland-China-accessible CDN mirror fallbacks
/// and enforces strict SHA-256 verification (deleting corrupted/tampered artifacts immediately).
public enum DownloadSourceResolver {
    /// Verified public GitHub release/raw acceleration mirrors tested for direct mainland access
    /// and byte-for-byte SHA-256 fidelity.
    public static let githubMirrorPrefixes: [String] = [
        "https://cdn.gh-proxy.com/",
        "https://gh-proxy.com/",
        "https://v6.gh-proxy.com/",
    ]

    /// Official Valve CDN endpoints for `SteamSetup.exe`, all directly accessible in mainland China.
    public static let steamSetupCDNURLs: [URL] = [
        URL(string: "https://cdn.fastly.steamstatic.com/client/installer/SteamSetup.exe")!,
        URL(string: "https://steamcdn-a.akamaihd.net/client/installer/SteamSetup.exe")!,
        URL(string: "https://cdn.akamai.steamstatic.com/client/installer/SteamSetup.exe")!,
    ]

    /// Returns ordered download candidates for `url`.
    /// - Parameter preferMirrorsFirst: When `true` (default, e.g. direct mainland network without proxy),
    ///   GitHub release/raw/archive/asset links proactively prioritize verified CDN acceleration mirrors
    ///   (`cdn.gh-proxy.com`, `gh-proxy.com`, `v6.gh-proxy.com`, plus `cdn.jsdelivr.net/gh/...` for raw files)
    ///   while keeping the official GitHub origin as a guaranteed fallback.
    ///   When `false` (e.g. user has an active system proxy), the official origin is tried first with
    ///   fast fallback to CDN mirrors.
    public static func candidateURLs(
        for url: URL,
        preferMirrorsFirst: Bool = true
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

        // GitHub Release archives, assets, sidecars, and raw files -> proactive CDN acceleration + official fallback
        if isMirrorableGitHubURL(url) {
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
            if let jsDelivr = jsDelivrURL(for: url), seen.insert(jsDelivr.absoluteString).inserted {
                mirrorCandidates.append(DownloadSourceCandidate(
                    url: jsDelivr,
                    isMirror: true,
                    label: jsDelivr.host ?? "cdn.jsdelivr.net"
                ))
            }
            if preferMirrorsFirst {
                return mirrorCandidates + candidates
            }
            return candidates + mirrorCandidates
        }

        return candidates
    }

    /// Converts a GitHub raw file URL (`raw.githubusercontent.com/<owner>/<repo>/<ref>/<path>` or
    /// `github.com/<owner>/<repo>/raw/<ref>/<path>`) into a `cdn.jsdelivr.net/gh/<owner>/<repo>@<ref>/<path>` URL.
    public static func jsDelivrURL(for url: URL) -> URL? {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return nil
        }
        let components = url.pathComponents.filter { $0 != "/" }
        if host == "raw.githubusercontent.com" {
            guard components.count >= 4 else { return nil }
            let owner = components[0]
            let repo = components[1]
            let ref: String
            let fileParts: ArraySlice<String>
            if components.count >= 6 && components[2] == "refs" && (components[3] == "heads" || components[3] == "tags") {
                ref = components[4]
                fileParts = components[5...]
            } else {
                ref = components[2]
                fileParts = components[3...]
            }
            guard !fileParts.isEmpty else { return nil }
            let path = fileParts.joined(separator: "/")
            return URL(string: "https://cdn.jsdelivr.net/gh/\(owner)/\(repo)@\(ref)/\(path)")
        }
        if host == "github.com", components.count >= 5, components[2].lowercased() == "raw" {
            let owner = components[0]
            let repo = components[1]
            let ref = components[3]
            let fileParts = components[4...]
            guard !fileParts.isEmpty else { return nil }
            let path = fileParts.joined(separator: "/")
            return URL(string: "https://cdn.jsdelivr.net/gh/\(owner)/\(repo)@\(ref)/\(path)")
        }
        return nil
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
