import Foundation

public enum SteamCEFMode: String, CaseIterable, Codable, Sendable {
    case inProcessDisableGPU = "in-process-disable-gpu"
    case inProcessGPU = "in-process-gpu"
    case disableGPUCompositing = "disable-gpu-compositing"
    case singleProcess = "single-process"
}

public enum SteamLanguage: String, CaseIterable, Codable, Sendable {
    case simplifiedChinese = "schinese"
    case traditionalChinese = "tchinese"
    case japanese = "japanese"
    case english = "english"
}

public struct SteamGame: Codable, Equatable, Sendable {
    public let appid: String
    public let name: String
    public let installdir: String
    public let libraryPath: String
    public let installPath: String
    public let stateFlags: Int
    public let installed: Bool
    public let manifestPath: String
    public let sizeOnDisk: Int64?

    public init(
        appid: String,
        name: String,
        installdir: String,
        libraryPath: String,
        installPath: String,
        stateFlags: Int,
        installed: Bool,
        manifestPath: String,
        sizeOnDisk: Int64? = nil
    ) {
        self.appid = appid
        self.name = name
        self.installdir = installdir
        self.libraryPath = libraryPath
        self.installPath = installPath
        self.stateFlags = stateFlags
        self.installed = installed
        self.manifestPath = manifestPath
        self.sizeOnDisk = sizeOnDisk
    }

    enum CodingKeys: String, CodingKey {
        case appid
        case name
        case installdir
        case libraryPath = "library_path"
        case installPath = "install_path"
        case stateFlags = "state_flags"
        case installed
        case manifestPath = "manifest_path"
        case sizeOnDisk = "size_on_disk"
    }
}

public struct SteamLibraryRecord: Codable, Equatable, Sendable {
    public let path: String
    public let apps: [String]

    public init(path: String, apps: [String]) {
        self.path = path
        self.apps = apps
    }
}

public struct SteamSkippedGame: Codable, Equatable, Sendable {
    public let appid: String
    public let reason: String
    public let manifestPath: String

    public init(appid: String, reason: String, manifestPath: String) {
        self.appid = appid
        self.reason = reason
        self.manifestPath = manifestPath
    }

    enum CodingKeys: String, CodingKey {
        case appid
        case reason
        case manifestPath = "manifest_path"
    }
}

public struct SteamScanResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let apps: [SteamGame]
    public let libraries: [SteamLibraryRecord]
    public let skipped: [SteamSkippedGame]

    public init(ok: Bool, apps: [SteamGame], libraries: [SteamLibraryRecord], skipped: [SteamSkippedGame] = []) {
        self.ok = ok
        self.apps = apps
        self.libraries = libraries
        self.skipped = skipped
    }
}

public struct SteamStatus: Codable, Equatable, Sendable {
    public let installed: Bool
    public let steamRoot: String?
    public let updatesPaused: Bool
    public let patchedHelpers: Int
    public let proxyInstalled: Bool?
    public let games: Int

    public init(
        installed: Bool,
        steamRoot: String?,
        updatesPaused: Bool,
        patchedHelpers: Int,
        proxyInstalled: Bool?,
        games: Int
    ) {
        self.installed = installed
        self.steamRoot = steamRoot
        self.updatesPaused = updatesPaused
        self.patchedHelpers = patchedHelpers
        self.proxyInstalled = proxyInstalled
        self.games = games
    }

    enum CodingKeys: String, CodingKey {
        case installed
        case steamRoot = "steam_root"
        case updatesPaused = "updates_paused"
        case patchedHelpers = "patched_helpers"
        case proxyInstalled = "proxy_installed"
        case games
    }
}

public enum SteamCommand: Equatable, Sendable {
    case install(prefix: String, installer: String? = nil)
    case patchWebHelper(prefix: String, mode: SteamCEFMode, resumeUpdates: Bool)
    case launch(
        prefix: String,
        appid: String?,
        mode: SteamCEFMode,
        language: SteamLanguage,
        dryRun: Bool
    )
    case scanGames(prefix: String)
    case status(prefix: String)

    public var arguments: [String] {
        switch self {
        case let .install(prefix, installer):
            var args = ["steam", "install", "--prefix", prefix, "--json"]
            if let installer {
                args.insert(contentsOf: ["--installer", installer], at: 3)
            }
            return args
        case let .patchWebHelper(prefix, mode, resumeUpdates):
            var args = [
                "steam", "patch-webhelper",
                "--prefix", prefix,
                "--mode", mode.rawValue,
                "--json",
            ]
            if resumeUpdates {
                args.insert("--resume-updates", at: args.count - 1)
            }
            return args
        case let .launch(prefix, appid, mode, language, dryRun):
            var args = [
                "steam", "launch",
                "--prefix", prefix,
                "--mode", mode.rawValue,
                "--language", language.rawValue,
                "--json",
            ]
            if let appid {
                args.insert(contentsOf: ["--appid", appid], at: 3)
            }
            if dryRun {
                args.insert("--dry-run", at: args.count - 1)
            }
            return args
        case let .scanGames(prefix):
            return ["steam", "scan-games", "--prefix", prefix, "--json"]
        case let .status(prefix):
            return ["steam", "status", "--prefix", prefix, "--json"]
        }
    }
}
