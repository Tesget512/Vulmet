import Foundation

public struct WinetricksHostCheck: Equatable, Sendable {
    public let winetricksPath: String?
    public let cabextractPath: String?
    public let cabextractInstallHint: String

    public var hasWinetricks: Bool { winetricksPath != nil }
    public var hasCabextract: Bool { cabextractPath != nil }

    public init(
        winetricksPath: String?,
        cabextractPath: String?,
        cabextractInstallHint: String = "brew install cabextract"
    ) {
        self.winetricksPath = winetricksPath
        self.cabextractPath = cabextractPath
        self.cabextractInstallHint = cabextractInstallHint
    }
}

public struct WinetricksVerbSelection: Equatable, Sendable {
    public let requested: [String]
    public let selected: [String]
    public let skipped: [String]
    public let skipReasons: [RuntimeVerbSkip]

    public init(
        requested: [String],
        selected: [String],
        skipped: [String],
        skipReasons: [RuntimeVerbSkip] = []
    ) {
        self.requested = requested
        self.selected = selected
        self.skipped = skipped
        self.skipReasons = skipReasons
    }
}

/// Pure-Swift Winetricks locator, environment builder, and command planner.
public enum WinetricksRunner {
    public static let upstreamDownloadURL = URL(
        string: "https://raw.githubusercontent.com/Winetricks/winetricks/master/src/winetricks"
    )!

    public static func bundledWinetricksURL(bundleResourceURL: URL? = Bundle.main.resourceURL) -> URL? {
        bundleResourceURL?
            .appendingPathComponent("tools", isDirectory: true)
            .appendingPathComponent("winetricks")
    }

    public static func managedWinetricksURL(supportDir: URL) -> URL {
        supportDir
            .appendingPathComponent("Tools", isDirectory: true)
            .appendingPathComponent("winetricks")
    }

    public static func cacheDirectoryURL(supportDir: URL) -> URL {
        supportDir.appendingPathComponent("Cache/Winetricks", isDirectory: true)
    }

    public static func winetricksSearchCandidates(
        supportDir: URL,
        extraPaths: [String] = [],
        bundleResourceURL: URL? = Bundle.main.resourceURL
    ) -> [String] {
        var candidates: [String] = []
        var seen = Set<String>()
        func appendUnique(_ path: String) {
            if !path.isEmpty && seen.insert(path).inserted {
                candidates.append(path)
            }
        }

        if let bundled = bundledWinetricksURL(bundleResourceURL: bundleResourceURL) {
            appendUnique(bundled.path)
        }
        appendUnique(managedWinetricksURL(supportDir: supportDir).path)
        appendUnique("/opt/homebrew/bin/winetricks")
        appendUnique("/usr/local/bin/winetricks")
        for dir in extraPaths where !dir.isEmpty {
            appendUnique(URL(fileURLWithPath: dir).appendingPathComponent("winetricks").path)
        }
        return candidates
    }

    public static func cabextractSearchCandidates(extraPaths: [String] = []) -> [String] {
        var candidates: [String] = [
            "/opt/homebrew/bin/cabextract",
            "/usr/local/bin/cabextract",
            "/usr/bin/cabextract",
        ]
        for dir in extraPaths where !dir.isEmpty {
            candidates.append(URL(fileURLWithPath: dir).appendingPathComponent("cabextract").path)
        }
        return candidates
    }

    public static func inspectHostTools(
        supportDir: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleResourceURL: URL? = Bundle.main.resourceURL
    ) -> WinetricksHostCheck {
        let fm = FileManager.default
        let pathDirs = (environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }
        let wtPath = winetricksSearchCandidates(
            supportDir: supportDir,
            extraPaths: pathDirs,
            bundleResourceURL: bundleResourceURL
        )
            .first(where: { fm.isExecutableFile(atPath: $0) })
        let cabPath = cabextractSearchCandidates(extraPaths: pathDirs)
            .first(where: { fm.isExecutableFile(atPath: $0) })
        return WinetricksHostCheck(winetricksPath: wtPath, cabextractPath: cabPath)
    }

    public static func isValidWinetricksScript(_ data: Data) -> Bool {
        guard data.count >= 64 else { return false }
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        return head.hasPrefix("#!") && head.lowercased().contains("winetricks")
    }

    public static func readInstalledVerbs(prefixPath: String, recorded: [String] = []) -> [String] {
        var seen = Set<String>()
        var merged: [String] = []
        for raw in recorded {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && seen.insert(clean).inserted {
                merged.append(clean)
            }
        }
        let logURL = URL(fileURLWithPath: prefixPath, isDirectory: true).appendingPathComponent("winetricks.log")
        if let text = try? String(contentsOf: logURL, encoding: .utf8) {
            for raw in text.components(separatedBy: .newlines) {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty && !clean.hasPrefix("#") && seen.insert(clean).inserted {
                    merged.append(clean)
                }
            }
        }
        return merged
    }

    public static func expandRequestedVerbs(preset: String?, verbs: [String]) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        if let preset = preset?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !preset.isEmpty,
           preset != "none",
           let found = WinetricksCatalog.presets.first(where: { $0.id.lowercased() == preset }) {
            for verb in found.verbs where seen.insert(verb).inserted {
                out.append(verb)
            }
        }
        for raw in verbs {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && seen.insert(clean).inserted {
                out.append(clean)
            }
        }
        return out
    }

    public static func selectVerbs(
        preset: String?,
        verbs: [String],
        alreadyApplied: [String],
        force: Bool,
        prefixPath: String? = nil
    ) -> WinetricksVerbSelection {
        let requested = expandRequestedVerbs(preset: preset, verbs: verbs)
        let plan = NativeRuntimeInstaller.planVerbs(
            requested,
            prefixPath: prefixPath,
            alreadyApplied: alreadyApplied,
            force: force
        )
        return WinetricksVerbSelection(
            requested: requested,
            selected: plan.selected,
            skipped: plan.skipped.map(\.verb),
            skipReasons: plan.skipped
        )
    }

    /// Builds `/bin/sh` arguments for executing a single Winetricks verb cleanly.
    public static func buildShellArguments(winetricksPath: String, verb: String, force: Bool) -> [String] {
        var args = [winetricksPath, "-q"]
        if force {
            args.append("--force")
        }
        args.append(verb)
        return args
    }

    /// Builds a MoltenVK-free Winetricks execution environment with Homebrew/local tool PATH,
    /// `WINE`/`WINESERVER`, shared Winetricks cache, and macOS system proxy (with loopback NO_PROXY).
    public static func buildEnvironment(
        wineEnv: [String: String],
        wineBinary: String,
        wineRoot: String,
        supportDir: URL,
        proxyURL: String? = nil,
        systemProxy: SystemProxyConfiguration? = nil
    ) -> [String: String] {
        var env = wineEnv
        let cacheDir = cacheDirectoryURL(supportDir: supportDir)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let wineBinDir = URL(fileURLWithPath: wineRoot, isDirectory: true).appendingPathComponent("bin").path
        let wineserver = URL(fileURLWithPath: wineBinDir).appendingPathComponent("wineserver").path
        env["WINE"] = wineBinary
        if FileManager.default.isExecutableFile(atPath: wineserver) {
            env["WINESERVER"] = wineserver
        }

        var pathParts = [wineBinDir, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        if let existing = env["PATH"], !existing.isEmpty {
            for part in existing.split(separator: ":").map(String.init) where !part.isEmpty && !pathParts.contains(part) {
                pathParts.append(part)
            }
        }
        env["PATH"] = pathParts.joined(separator: ":")

        env["XDG_CACHE_HOME"] = cacheDir.path
        env["W_CACHE"] = cacheDir.path
        env["WINETRICKS_CACHE"] = cacheDir.path
        env.removeValue(forKey: "WINETRICKS_DIR")
        env["WINETRICKS_GUI"] = "none"

        if let systemProxy {
            systemProxy.applyProxyEnvironment(to: &env)
        } else if let proxyURL, !proxyURL.isEmpty {
            SteamCompat.stripInheritedProxyEnvironment(from: &env)
            env["http_proxy"] = proxyURL
            env["https_proxy"] = proxyURL
            env["all_proxy"] = proxyURL
            env["HTTP_PROXY"] = proxyURL
            env["HTTPS_PROXY"] = proxyURL
            env["ALL_PROXY"] = proxyURL
            SteamCompat.ensureLoopbackNoProxy(in: &env)
        } else {
            SteamCompat.stripInheritedProxyEnvironment(from: &env)
        }
        return env
    }
}
