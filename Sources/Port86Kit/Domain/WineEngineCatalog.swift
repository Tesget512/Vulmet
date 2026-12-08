import Foundation

public enum WineEngineFlavor: String, Codable, CaseIterable, Equatable, Sendable {
    case winecx
    case gcenx
    case crossoverReadOnly = "crossover-readonly"
    case custom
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

    /// Guard controlling whether Port86 is allowed to delete an engine directory from disk.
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
        return normalizedSource == "port86" || normalizedSource == "imported"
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
