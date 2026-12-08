import Foundation

public enum SteamUIScaleMode: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case auto = "auto"
    case scale1_0 = "1.0"
    case scale1_25 = "1.25"
    case scale1_5 = "1.5"
    case scale1_75 = "1.75"
    case scale2_0 = "2.0"

    public static let userDefaultsKey = "port86.globalSteamUIScale"

    public var id: String { rawValue }

    public var localizedLabelZH: String {
        switch self {
        case .auto: return "自动（跟随 Retina/DPI）"
        case .scale1_0: return "1.0x"
        case .scale1_25: return "1.25x"
        case .scale1_5: return "1.5x"
        case .scale1_75: return "1.75x"
        case .scale2_0: return "2.0x"
        }
    }

    public var localizedLabelEN: String {
        switch self {
        case .auto: return "Auto (Follow Retina / DPI)"
        case .scale1_0: return "1.0x"
        case .scale1_25: return "1.25x"
        case .scale1_5: return "1.5x"
        case .scale1_75: return "1.75x"
        case .scale2_0: return "2.0x"
        }
    }

    public static func load(from defaults: UserDefaults = .standard) -> SteamUIScaleMode {
        guard let raw = defaults.string(forKey: userDefaultsKey),
              let parsed = SteamUIScaleMode(rawValue: raw) else {
            return .auto
        }
        return parsed
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.userDefaultsKey)
    }
}

public struct SteamPrefixDisplaySettings: Equatable, Sendable {
    public let retinaMode: Bool
    public let dpi: Int

    public init(retinaMode: Bool, dpi: Int) {
        self.retinaMode = retinaMode
        self.dpi = dpi
    }
}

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

    /// Returns whether Steam CEF `-cef-disable-gpu` / `-cef-disable-gpu-compositing` CLI flags should be applied.
    /// CrossOver 26.3's pure registry policy (`HKCU\Software\Valve\Steam\GPUAccelWebViews=0`) supersedes
    /// `-cef-disable-gpu*` CLI flags across all backends and avoids CEF 126 solid black windows, so this
    /// always returns `false`.
    public static func shouldApplyAntiFlicker(
        forBackend backend: GraphicsBackendKind,
        antiFlickerEnabled: Bool,
        dxvkIsolated: Bool
    ) -> Bool {
        return false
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

    /// Resolves the `-forcedesktopscaling` factor for `steam.exe`, or `nil` when scaling should be omitted.
    public static func resolveDesktopScalingFactor(
        scaleMode: SteamUIScaleMode,
        retinaEnabled: Bool,
        prefixDPI: Int
    ) -> String? {
        switch scaleMode {
        case .scale1_0:
            return nil
        case .scale1_25:
            return "1.25"
        case .scale1_5:
            return "1.5"
        case .scale1_75:
            return "1.75"
        case .scale2_0:
            return "2.0"
        case .auto:
            if prefixDPI > 96 {
                return desktopScalingFactor(forDPI: prefixDPI)
            }
            if retinaEnabled {
                return "2.0"
            }
            return nil
        }
    }

    /// Parses `RetinaMode` and `LogPixels` directly from a Wine prefix `user.reg` text.
    public static func parsePrefixDisplaySettings(userReg: String) -> SteamPrefixDisplaySettings {
        let rawRetina = WineRegistryEditor.readRegValue(
            in: userReg,
            section: "[Software\\\\Wine\\\\Mac Driver]",
            key: "\"RetinaMode\""
        )?
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
            .lowercased()
        let retinaEnabled = rawRetina == "y" || rawRetina == "yes" || rawRetina == "1" || rawRetina == "true"

        let parseLogPixels: (String) -> Int? = { section in
            guard let raw = WineRegistryEditor.readRegValue(in: userReg, section: section, key: "\"LogPixels\"") else {
                return nil
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().hasPrefix("dword:") else { return nil }
            let hex = String(trimmed.dropFirst("dword:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let value = Int(hex, radix: 16), value >= 48 && value <= 480 else { return nil }
            return value
        }
        let dpi = parseLogPixels("[Control Panel\\\\Desktop]")
            ?? parseLogPixels("[Software\\\\Wine\\\\Fonts]")
            ?? 96
        return SteamPrefixDisplaySettings(retinaMode: retinaEnabled, dpi: dpi)
    }

    /// Reads `RetinaMode` and `LogPixels` directly from `<prefixPath>/user.reg` on disk.
    public static func readPrefixDisplaySettings(prefixPath: String) -> SteamPrefixDisplaySettings? {
        let userRegURL = URL(fileURLWithPath: prefixPath, isDirectory: true)
            .standardizedFileURL
            .appendingPathComponent("user.reg")
        guard let text = try? String(contentsOf: userRegURL, encoding: .utf8) else {
            return nil
        }
        return parsePrefixDisplaySettings(userReg: text)
    }

    public static func mergeSteamLaunchArguments(
        exePath: String,
        existingArgs: [String],
        antiFlickerEnabled: Bool,
        retinaEnabled: Bool,
        prefixDPI: Int,
        uiScaleMode: SteamUIScaleMode = .auto
    ) -> [String] {
        guard isSteamExecutable(exePath) else { return existingArgs }
        var out = existingArgs
        let lowerSet = Set(existingArgs.map { $0.lowercased() })

        if antiFlickerEnabled {
            for flag in antiFlickerArguments where !lowerSet.contains(flag.lowercased()) {
                out.append(flag)
            }
        }

        if let scaleFactor = resolveDesktopScalingFactor(
            scaleMode: uiScaleMode,
            retinaEnabled: retinaEnabled,
            prefixDPI: prefixDPI
        ) {
            let hasScaling = existingArgs.contains(where: {
                let low = $0.lowercased()
                return low == "-forcedesktopscaling" || low.hasPrefix("-forcedesktopscaling=")
            })
            if !hasScaling {
                // Insert before `-applaunch` if present so Steam treats it as a client flag instead of forwarding it to the game.
                if let appLaunchIdx = out.firstIndex(where: { $0.lowercased() == "-applaunch" }) {
                    out.insert(contentsOf: ["-forcedesktopscaling", scaleFactor], at: appLaunchIdx)
                } else {
                    out.append("-forcedesktopscaling")
                    out.append(scaleFactor)
                }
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
