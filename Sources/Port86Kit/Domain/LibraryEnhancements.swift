import Foundation

public enum LibrarySortOrder: String, Codable, CaseIterable, Identifiable, Sendable {
    case favoritesFirst
    case recentlyPlayed
    case titleAscending
    case playTimeDescending

    public var id: String { rawValue }

    public var labelZH: String {
        switch self {
        case .favoritesFirst: return "收藏优先"
        case .recentlyPlayed: return "最近游玩"
        case .titleAscending: return "名称 A-Z"
        case .playTimeDescending: return "游玩时长"
        }
    }

    public var labelEN: String {
        switch self {
        case .favoritesFirst: return "Favorites First"
        case .recentlyPlayed: return "Recently Played"
        case .titleAscending: return "Name A-Z"
        case .playTimeDescending: return "Playtime"
        }
    }
}

public protocol LibrarySortableItem {
    var sortableTitle: String { get }
    var sortableIsFavorite: Bool { get }
    var sortableLastLaunchedAt: Date? { get }
    var sortableTotalPlayTimeSeconds: Double { get }
    var sortableCreatedAt: Date { get }
}

public enum LibrarySorter {
    public static func sort<Item: LibrarySortableItem>(
        _ items: [Item],
        by order: LibrarySortOrder
    ) -> [Item] {
        items.sorted { lhs, rhs in
            switch order {
            case .favoritesFirst:
                if lhs.sortableIsFavorite != rhs.sortableIsFavorite {
                    return lhs.sortableIsFavorite
                }
                if let recentCmp = compareDatesDescending(lhs.sortableLastLaunchedAt, rhs.sortableLastLaunchedAt) {
                    return recentCmp
                }
                return compareTitlesAscending(lhs, rhs)

            case .recentlyPlayed:
                if let recentCmp = compareDatesDescending(lhs.sortableLastLaunchedAt, rhs.sortableLastLaunchedAt) {
                    return recentCmp
                }
                if lhs.sortableIsFavorite != rhs.sortableIsFavorite {
                    return lhs.sortableIsFavorite
                }
                return compareTitlesAscending(lhs, rhs)

            case .titleAscending:
                let titleCmp = lhs.sortableTitle.localizedCaseInsensitiveCompare(rhs.sortableTitle)
                if titleCmp != .orderedSame {
                    return titleCmp == .orderedAscending
                }
                if lhs.sortableIsFavorite != rhs.sortableIsFavorite {
                    return lhs.sortableIsFavorite
                }
                return lhs.sortableCreatedAt > rhs.sortableCreatedAt

            case .playTimeDescending:
                if abs(lhs.sortableTotalPlayTimeSeconds - rhs.sortableTotalPlayTimeSeconds) > 0.5 {
                    return lhs.sortableTotalPlayTimeSeconds > rhs.sortableTotalPlayTimeSeconds
                }
                if lhs.sortableIsFavorite != rhs.sortableIsFavorite {
                    return lhs.sortableIsFavorite
                }
                return compareTitlesAscending(lhs, rhs)
            }
        }
    }

    private static func compareDatesDescending(_ lhs: Date?, _ rhs: Date?) -> Bool? {
        switch (lhs, rhs) {
        case let (l?, r?):
            if l != r { return l > r }
            return nil
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return nil
        }
    }

    private static func compareTitlesAscending<Item: LibrarySortableItem>(_ lhs: Item, _ rhs: Item) -> Bool {
        let cmp = lhs.sortableTitle.localizedCaseInsensitiveCompare(rhs.sortableTitle)
        if cmp != .orderedSame {
            return cmp == .orderedAscending
        }
        return lhs.sortableCreatedAt > rhs.sortableCreatedAt
    }
}

public enum PlayTimeFormatter {
    public static func accumulate(
        existingSeconds: Double,
        startedAt: Date,
        endedAt: Date
    ) -> Double {
        let base = max(0, existingSeconds)
        let delta = endedAt.timeIntervalSince(startedAt)
        guard delta.isFinite && delta >= 1.0 else {
            return base
        }
        // Guard against extreme clock jumps (> 7 days single session).
        let clampedDelta = min(delta, 7 * 24 * 3600)
        return base + clampedDelta
    }

    public static func format(seconds: Double, isChinese: Bool) -> String {
        let clamped = max(0, seconds)
        guard clamped >= 1 else {
            return isChinese ? "未游玩" : "Not played"
        }
        if clamped < 60 {
            return isChinese ? "< 1 分钟" : "< 1m"
        }
        let totalMinutes = Int((clamped / 60.0).rounded(.down))
        if totalMinutes < 60 {
            return isChinese ? "\(totalMinutes) 分钟" : "\(totalMinutes)m"
        }
        let hours = clamped / 3600.0
        if hours < 10 {
            let wholeHours = totalMinutes / 60
            let remMins = totalMinutes % 60
            if remMins == 0 {
                return isChinese ? "\(wholeHours) 小时" : "\(wholeHours)h"
            }
            return isChinese ? "\(wholeHours) 小时 \(remMins) 分钟" : "\(wholeHours)h \(remMins)m"
        }
        let rounded = String(format: "%.1f", hours)
        return isChinese ? "\(rounded) 小时" : "\(rounded)h"
    }
}

public enum ContainerSaveDirectoryKind: String, CaseIterable, Identifiable, Sendable {
    case documents
    case appDataRoaming
    case appDataLocal
    case appDataLocalLow

    public var id: String { rawValue }

    public var labelZH: String {
        switch self {
        case .documents: return "我的文档 (Documents)"
        case .appDataRoaming: return "AppData / Roaming"
        case .appDataLocal: return "AppData / Local"
        case .appDataLocalLow: return "AppData / LocalLow"
        }
    }

    public var labelEN: String {
        switch self {
        case .documents: return "Documents"
        case .appDataRoaming: return "AppData / Roaming"
        case .appDataLocal: return "AppData / Local"
        case .appDataLocalLow: return "AppData / LocalLow"
        }
    }

    public var relativePathFromUserProfile: String {
        switch self {
        case .documents: return "Documents"
        case .appDataRoaming: return "AppData/Roaming"
        case .appDataLocal: return "AppData/Local"
        case .appDataLocalLow: return "AppData/LocalLow"
        }
    }
}

public struct ContainerSaveDirectory: Identifiable, Equatable, Sendable {
    public let kind: ContainerSaveDirectoryKind
    public let path: String
    public let exists: Bool

    public var id: String { kind.rawValue }

    public init(kind: ContainerSaveDirectoryKind, path: String, exists: Bool) {
        self.kind = kind
        self.path = path
        self.exists = exists
    }
}

public enum ContainerSaveDirectoryLocator {
    public static func resolveUserProfileDirectory(
        inContainerRoot rootPath: String,
        preferredUserName: String = NSUserName(),
        fileManager: FileManager = .default
    ) -> URL? {
        let trimmed = rootPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let usersDir = URL(fileURLWithPath: trimmed, isDirectory: true)
            .appendingPathComponent("drive_c/users", isDirectory: true)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: usersDir.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }

        let entries = (try? fileManager.contentsOfDirectory(
            at: usersDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let dirEntries = entries.filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }

        let ignoredNames: Set<String> = ["public", "default", "all users"]
        if !preferredUserName.isEmpty,
           let exact = dirEntries.first(where: { $0.lastPathComponent.caseInsensitiveCompare(preferredUserName) == .orderedSame }) {
            return exact
        }
        if let primary = dirEntries
            .filter({ !ignoredNames.contains($0.lastPathComponent.lowercased()) })
            .sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending })
            .first {
            return primary
        }
        return usersDir.appendingPathComponent(preferredUserName.isEmpty ? "crossover" : preferredUserName, isDirectory: true)
    }

    public static func listSaveDirectories(
        forContainerRoot rootPath: String,
        preferredUserName: String = NSUserName(),
        fileManager: FileManager = .default
    ) -> [ContainerSaveDirectory] {
        guard let userDir = resolveUserProfileDirectory(
            inContainerRoot: rootPath,
            preferredUserName: preferredUserName,
            fileManager: fileManager
        ) else {
            return []
        }

        return ContainerSaveDirectoryKind.allCases.map { kind in
            let target = userDir.appendingPathComponent(kind.relativePathFromUserProfile, isDirectory: true)
            var isDir: ObjCBool = false
            let exists = fileManager.fileExists(atPath: target.path, isDirectory: &isDir) && isDir.boolValue
            return ContainerSaveDirectory(kind: kind, path: target.path, exists: exists)
        }
    }

    public static func bestOpenablePath(
        for directory: ContainerSaveDirectory,
        containerRoot: String,
        fileManager: FileManager = .default
    ) -> String {
        if fileManager.fileExists(atPath: directory.path) {
            return directory.path
        }
        var current = URL(fileURLWithPath: directory.path, isDirectory: true)
            .resolvingSymlinksInPath()
            .deletingLastPathComponent()
        let rootStd = URL(fileURLWithPath: containerRoot, isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL.path
        while current.standardizedFileURL.path.hasPrefix(rootStd) && current.path != "/" {
            if fileManager.fileExists(atPath: current.path) {
                return current.path
            }
            current.deleteLastPathComponent()
        }
        return containerRoot
    }
}

public enum SteamArtworkResolver {
    private static let lock = NSLock()
    private static var inFlightAppIDs: Set<String> = []
    private static var failedAppIDs: Set<String> = []

    public static func extractSteamAppID(
        explicitSteamAppID: String = "",
        productID: String = "",
        customEnv: [String: String] = [:],
        arguments: String = ""
    ) -> String? {
        let trimmedExplicit = explicitSteamAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        if isValidAppID(trimmedExplicit) {
            return trimmedExplicit
        }
        if productID.hasPrefix("steam:") {
            let suffix = String(productID.dropFirst("steam:".count))
            if isValidAppID(suffix) {
                return suffix
            }
        }
        if let envID = customEnv["PORT86_STEAM_APPID"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           isValidAppID(envID) {
            return envID
        }
        let tokens = arguments.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if let idx = tokens.firstIndex(where: { $0.lowercased() == "-applaunch" }),
           idx + 1 < tokens.count {
            let candidate = tokens[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
            if isValidAppID(candidate) {
                return candidate
            }
        }
        return nil
    }

    public static func isValidAppID(_ raw: String) -> Bool {
        !raw.isEmpty && raw.allSatisfy(\.isNumber)
    }

    public static func cachedCoverURL(appID: String, coversDirectory: URL) -> URL {
        coversDirectory.appendingPathComponent("steam-\(appID).jpg")
    }

    public static func candidateCoverURLs(for appID: String) -> [URL] {
        guard isValidAppID(appID) else { return [] }
        return [
            "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(appID)/header.jpg",
            "https://cdn.cloudflare.steamstatic.com/steam/apps/\(appID)/header.jpg",
            "https://steamcdn-a.akamaihd.net/steam/apps/\(appID)/header.jpg",
        ].compactMap(URL.init(string:))
    }

    public static func isPlausibleImageData(_ data: Data) -> Bool {
        guard data.count >= 16 else { return false }
        let bytes = [UInt8](data.prefix(12))
        // JPEG: FF D8 FF
        if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF { return true }
        // PNG: 89 50 4E 47
        if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 { return true }
        // WebP: RIFF....WEBP
        if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
            && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
            return true
        }
        return false
    }

    /// Downloads and caches the official Steam header cover art off the main thread.
    /// Returns the local cached file path if available or newly downloaded.
    public static func fetchAndCacheCover(
        appID: String,
        coversDirectory: URL,
        forceRefresh: Bool = false
    ) async -> String? {
        guard isValidAppID(appID) else { return nil }
        let destURL = cachedCoverURL(appID: appID, coversDirectory: coversDirectory)
        let fm = FileManager.default
        if !forceRefresh, fm.fileExists(atPath: destURL.path) {
            return destURL.path
        }

        let shouldStart: Bool = lock.withLock {
            if !forceRefresh && failedAppIDs.contains(appID) {
                return false
            }
            if inFlightAppIDs.contains(appID) {
                return false
            }
            inFlightAppIDs.insert(appID)
            return true
        }
        guard shouldStart else { return nil }
        defer {
            lock.withLock {
                _ = inFlightAppIDs.remove(appID)
            }
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        for url in candidateCoverURLs(for: appID) {
            do {
                let (data, response) = try await session.data(from: url)
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      isPlausibleImageData(data) else {
                    continue
                }
                try fm.createDirectory(at: coversDirectory, withIntermediateDirectories: true)
                try data.write(to: destURL, options: .atomic)
                lock.withLock { _ = failedAppIDs.remove(appID) }
                return destURL.path
            } catch {
                continue
            }
        }

        lock.withLock { _ = failedAppIDs.insert(appID) }
        return nil
    }
}
