import Foundation

public struct SteamHostsStatus: Equatable, Sendable {
    public let detected: Bool
    public let matchedCount: Int
    public let sampleDomains: [String]
    public let markerHint: String?

    public init(
        detected: Bool,
        matchedCount: Int,
        sampleDomains: [String],
        markerHint: String?
    ) {
        self.detected = detected
        self.matchedCount = matchedCount
        self.sampleDomains = sampleDomains
        self.markerHint = markerHint
    }
}

public enum SteamCompat {
    public static let antiFlickerArguments: [String] = [
        "-cef-disable-gpu",
        "-cef-disable-gpu-compositing",
    ]

    private static let loopbackNoProxyEntries: [String] = [
        "127.0.0.1",
        "localhost",
        "::1",
    ]

    private static let steamHostSuffixes: [String] = [
        "steampowered.com",
        "steamcommunity.com",
        "steamstatic.com",
        "steamcontent.com",
        "steamusercontent.com",
    ]

    public static func isSteamExecutable(_ exePath: String) -> Bool {
        let normalized = exePath.replacingOccurrences(of: "\\", with: "/")
        let base = URL(fileURLWithPath: normalized).lastPathComponent.lowercased()
        return base == "steam.exe"
    }

    /// Returns whether Steam CEF `-cef-disable-gpu` / `-cef-disable-gpu-compositing` flags should be applied.
    /// Under `.accelvk` (RADV) or `.dxvk` (or when Steam CEF is isolated with DXVK), GPU compositing works
    /// natively and disabling GPU compositing causes Steam CEF 126 to render a solid black window.
    public static func shouldApplyAntiFlicker(
        forBackend backend: GraphicsBackendKind,
        antiFlickerEnabled: Bool,
        dxvkIsolated: Bool
    ) -> Bool {
        if backend == .accelvk || backend == .dxvk || dxvkIsolated {
            return false
        }
        return antiFlickerEnabled
    }

    public static func desktopScalingFactor(forDPI dpi: Int) -> String {
        let effectiveDPI = max(96, dpi)
        let raw = max(1.0, min(4.0, Double(effectiveDPI) / 96.0))
        let rounded = (raw * 100.0).rounded() / 100.0
        var str = String(format: "%.2f", rounded)
        while str.contains(".") && str.hasSuffix("0") {
            str.removeLast()
        }
        if str.hasSuffix(".") {
            str.append("0")
        }
        if !str.contains(".") {
            str.append(".0")
        }
        return str
    }

    public static func mergeSteamLaunchArguments(
        exePath: String,
        existingArgs: [String],
        antiFlickerEnabled: Bool,
        retinaEnabled: Bool,
        prefixDPI: Int
    ) -> [String] {
        guard isSteamExecutable(exePath) else { return existingArgs }
        var out = existingArgs
        let lowerSet = Set(existingArgs.map { $0.lowercased() })

        if antiFlickerEnabled {
            for flag in antiFlickerArguments where !lowerSet.contains(flag.lowercased()) {
                out.append(flag)
            }
        }

        if retinaEnabled {
            let hasScaling = existingArgs.contains(where: {
                let low = $0.lowercased()
                return low == "-forcedesktopscaling" || low.hasPrefix("-forcedesktopscaling=")
            })
            if !hasScaling {
                out.append("-forcedesktopscaling")
                out.append(desktopScalingFactor(forDPI: prefixDPI))
            }
        }
        return out
    }

    public static func ensureLoopbackNoProxy(in env: inout [String: String]) {
        let proxyKeys = ["http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "all_proxy", "ALL_PROXY"]
        let hasProxy = proxyKeys.contains { key in
            guard let val = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            return !val.isEmpty
        }
        guard hasProxy else { return }

        let merged = mergeNoProxyList(existing: env["NO_PROXY"] ?? env["no_proxy"] ?? "")
        env["NO_PROXY"] = merged
        env["no_proxy"] = merged
    }

    public static func mergeNoProxyList(existing: String) -> String {
        var entries = existing
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var seen = Set(entries.map { $0.lowercased() })
        for host in loopbackNoProxyEntries where !seen.contains(host.lowercased()) {
            entries.append(host)
            seen.insert(host.lowercased())
        }
        return entries.joined(separator: ",")
    }

    public static func inspectHostsFile(atPath path: String = "/etc/hosts") -> SteamHostsStatus {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            return SteamHostsStatus(detected: false, matchedCount: 0, sampleDomains: [], markerHint: nil)
        }
        return inspectHostsText(text)
    }

    public static func inspectHostsText(_ text: String) -> SteamHostsStatus {
        var matchedDomains: [String] = []
        var seen = Set<String>()
        var markerHint: String? = nil

        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("#") {
                if markerHint == nil {
                    if trimmed.localizedCaseInsensitiveContains("S302") {
                        markerHint = "Steam302 (#S302)"
                    } else if trimmed.localizedCaseInsensitiveContains("WattToolkit") || trimmed.localizedCaseInsensitiveContains("Steam++") {
                        markerHint = "Watt Toolkit / Steam++"
                    }
                }
                continue
            }

            let commentSplit = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let body = String(commentSplit[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            if markerHint == nil, commentSplit.count > 1 {
                let comment = String(commentSplit[1])
                if comment.localizedCaseInsensitiveContains("S302") {
                    markerHint = "Steam302 (#S302)"
                } else if comment.localizedCaseInsensitiveContains("Watt") || comment.localizedCaseInsensitiveContains("Steam++") {
                    markerHint = "Watt Toolkit / Steam++"
                }
            }

            let tokens = body.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard tokens.count >= 2 else { continue }
            let ip = tokens[0]
            guard ip == "127.0.0.1" || ip == "::1" else { continue }
            for host in tokens.dropFirst() {
                let low = host.lowercased()
                if steamHostSuffixes.contains(where: { low == $0 || low.hasSuffix(".\($0)") }) {
                    if seen.insert(low).inserted {
                        matchedDomains.append(low)
                    }
                }
            }
        }

        return SteamHostsStatus(
            detected: !matchedDomains.isEmpty,
            matchedCount: matchedDomains.count,
            sampleDomains: Array(matchedDomains.prefix(4)),
            markerHint: markerHint
        )
    }
}
