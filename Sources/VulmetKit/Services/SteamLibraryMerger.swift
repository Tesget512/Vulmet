import Foundation

public struct LibraryMergeRecord: Equatable, Sendable {
    public let appID: String
    public let name: String
    public let executablePath: String

    public init(appID: String, name: String, executablePath: String) {
        self.appID = appID
        self.name = name
        self.executablePath = executablePath
    }
}

public enum SteamLibraryMerger {
    /// Known Steam redistributables, runtimes, compatibility tools, and VR utilities that
    /// should never be synced into the user's game library.
    public static let nonGameToolAppIDs: Set<String> = [
        "228980",   // Steamworks Common Redistributables
        "250820",   // SteamVR
        "1070560",  // Steam Linux Runtime 1.0 (scout)
        "1391110",  // Steam Linux Runtime 2.0 (soldier)
        "1628350",  // Steam Linux Runtime 3.0 (sniper)
        "2348590",  // Steam Linux Runtime 4.0 (medic)
        "858280",   // Proton 3.7
        "930400",   // Proton 3.7 Beta
        "961940",   // Proton 3.16
        "996510",   // Proton 3.16 Beta
        "1054830",  // Proton 4.2
        "1113280",  // Proton 4.11
        "1245040",  // Proton 5.0
        "1420170",  // Proton 5.13
        "1493710",  // Proton Experimental
        "1580130",  // Proton 6.3
        "1887720",  // Proton 7.0
        "2180100",  // Proton Hotfix
        "2348590",  // Proton / SLR
        "2805730",  // Proton 9.0
        "1826330",  // Proton EasyAntiCheat Runtime
        "1161040",  // Proton BattlEye Runtime
    ]

    /// Returns `true` when an appmanifest entry represents a Steam runtime/redistributable/tool
    /// rather than a playable game (e.g., Steamworks Common Redistributables, Proton, Steam Linux Runtime, SteamVR).
    public static func isNonGameTool(
        appID: String,
        name: String = "",
        installDir: String = ""
    ) -> Bool {
        let cleanID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanID.isEmpty && nonGameToolAppIDs.contains(cleanID) {
            return true
        }
        let lowerName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerDir = installDir.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let candidates = [lowerName, lowerDir].filter { !$0.isEmpty }
        for text in candidates {
            if text == "steamworks common redistributables"
                || text == "steamworks shared"
                || text.contains("steamworks common redist")
                || text.contains("steam linux runtime")
                || text == "steamvr"
                || text.hasPrefix("steamvr ")
                || text == "proton"
                || text.hasPrefix("proton ")
                || text.hasPrefix("proton-") {
                return true
            }
        }
        return false
    }

    public static func isNonGameTool(_ game: SteamGame) -> Bool {
        isNonGameTool(appID: game.appid, name: game.name, installDir: game.installdir)
    }

    public static func merge(
        existing: [LibraryMergeRecord],
        incoming: [SteamGame]
    ) -> [LibraryMergeRecord] {
        let existingIDs = Set(existing.map(\.appID))
        var seen = existingIDs
        return incoming.compactMap { game in
            guard game.installed, !isNonGameTool(game), !seen.contains(game.appid) else { return nil }
            seen.insert(game.appid)
            return LibraryMergeRecord(
                appID: game.appid,
                name: game.name,
                executablePath: game.installPath
            )
        }
    }
}
