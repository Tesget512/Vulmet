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

public enum LastRunFormatter {
    private static let zhRelativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f
    }()

    private static let enRelativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "en_US")
        f.unitsStyle = .short
        return f
    }()

    public static func format(
        _ date: Date?,
        now: Date = Date(),
        isChinese: Bool
    ) -> String {
        guard let date else {
            return isChinese ? "从未运行" : "Never"
        }
        let delta = abs(now.timeIntervalSince(date))
        if delta < 60 {
            return isChinese ? "刚刚" : "Just now"
        }
        let formatter = isChinese ? zhRelativeFormatter : enRelativeFormatter
        return formatter.localizedString(for: date, relativeTo: now)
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

public struct LocalSteamArtwork: Equatable, Sendable {
    public let coverPath: String?
    public let iconPath: String?

    public init(coverPath: String?, iconPath: String?) {
        self.coverPath = coverPath
        self.iconPath = iconPath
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
        // Legacy compatibility: accept `PORT86_STEAM_APPID` as read-only fallback when `VULMET_STEAM_APPID` is unset.
        if let envID = (customEnv["VULMET_STEAM_APPID"] ?? customEnv["PORT86_STEAM_APPID"])?.trimmingCharacters(in: .whitespacesAndNewlines),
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

    public static func cachedIconURL(appID: String, iconsDirectory: URL) -> URL {
        iconsDirectory.appendingPathComponent("steam-icon-\(appID).png")
    }

    public static func candidateCoverURLs(for appID: String) -> [URL] {
        guard isValidAppID(appID) else { return [] }
        return [
            "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(appID)/header.jpg",
            "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(appID)/library_600x900.jpg",
            "https://cdn.cloudflare.steamstatic.com/steam/apps/\(appID)/header.jpg",
            "https://steamcdn-a.akamaihd.net/steam/apps/\(appID)/header.jpg",
        ].compactMap(URL.init(string:))
    }

    /// Resolves local cover art and square icon from `<steamRoot>/appcache/librarycache/`,
    /// supporting both legacy flat files (`<appid>_library_600x900.jpg`, `<appid>_header.jpg`,
    /// `<appid>_icon.jpg`) and 2024–2026 nested subdirectories (`<appid>/library_600x900*.jpg`,
    /// `<appid>/<hash>/library_header.jpg`, `<appid>/<hash>.jpg`).
    public static func resolveLocalLibraryCacheArtwork(
        appID: String,
        steamRoot: URL,
        fileManager: FileManager = .default
    ) -> LocalSteamArtwork {
        guard isValidAppID(appID) else {
            return LocalSteamArtwork(coverPath: nil, iconPath: nil)
        }
        let cacheRoot = steamRoot
            .appendingPathComponent("appcache", isDirectory: true)
            .appendingPathComponent("librarycache", isDirectory: true)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: cacheRoot.path, isDirectory: &isDir), isDir.boolValue else {
            return LocalSteamArtwork(coverPath: nil, iconPath: nil)
        }

        var candidateFiles: [URL] = []

        // 1) Legacy flat naming directly under librarycache/: `<appid>_*.jpg|png`
        let flatPrefix = "\(appID)_"
        if let topEntries = try? fileManager.contentsOfDirectory(
            at: cacheRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in topEntries where entry.lastPathComponent.hasPrefix(flatPrefix) {
                if isSupportedArtworkImage(entry) {
                    candidateFiles.append(entry)
                }
            }
        }

        // 2) 2024–2026 nested subdirectory layout: librarycache/<appid>/* and librarycache/<appid>/<hash>/*
        let appDir = cacheRoot.appendingPathComponent(appID, isDirectory: true)
        var isAppDir: ObjCBool = false
        if fileManager.fileExists(atPath: appDir.path, isDirectory: &isAppDir), isAppDir.boolValue,
           let level1 = try? fileManager.contentsOfDirectory(
               at: appDir,
               includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
               options: [.skipsHiddenFiles]
           ) {
            for entry in level1 {
                let vals = try? entry.resourceValues(forKeys: [.isDirectoryKey])
                if vals?.isDirectory == true {
                    if let level2 = try? fileManager.contentsOfDirectory(
                        at: entry,
                        includingPropertiesForKeys: [.isRegularFileKey],
                        options: [.skipsHiddenFiles]
                    ) {
                        for nested in level2 where isSupportedArtworkImage(nested) {
                            candidateFiles.append(nested)
                        }
                    }
                } else if isSupportedArtworkImage(entry) {
                    candidateFiles.append(entry)
                }
            }
        }

        let sortedFiles = candidateFiles.sorted { $0.path < $1.path }
        let bestCover = sortedFiles
            .compactMap { url -> (url: URL, rank: Int)? in
                guard let rank = coverCandidateRank(for: url, appID: appID) else { return nil }
                return (url, rank)
            }
            .min { lhs, rhs in
                if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                return lhs.url.path < rhs.url.path
            }?.url.path

        let bestIcon = sortedFiles
            .compactMap { url -> (url: URL, rank: Int)? in
                guard let rank = iconCandidateRank(for: url, appID: appID) else { return nil }
                return (url, rank)
            }
            .min { lhs, rhs in
                if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                return lhs.url.path < rhs.url.path
            }?.url.path

        return LocalSteamArtwork(coverPath: bestCover, iconPath: bestIcon)
    }

    /// Resolves the installed game directory `<steamRoot>/steamapps/common/<installdir>`
    /// by reading `appmanifest_<appID>.acf`.
    public static func resolveGameInstallDirectory(
        appID: String,
        steamRoot: URL,
        prefixPath: String? = nil,
        fileManager: FileManager = .default
    ) -> URL? {
        SteamLibraryScanner.resolveGameInstallDirectory(
            appID: appID,
            steamRoot: steamRoot,
            prefixPath: prefixPath,
            fileManager: fileManager
        )
    }

    /// Resolves and caches a Steam game's icon into `destinationURL` (`.png` or original extension):
    /// 1) Local `<steamRoot>/appcache/librarycache/` icon (`<appid>_icon.*`, `<appid>/icon.*`, `<appid>/<hash>.jpg`)
    /// 2) High-resolution PE icon extracted from the game's primary `.exe` in `steamapps/common/<installdir>`
    /// Note: When a crisp PE icon is available from the game's `.exe`, we prefer it over tiny 32px thumbnails
    /// only if local icon is absent or tiny (< 4 KB); otherwise local librarycache icon is used directly.
    public static func resolveAndCacheGameIcon(
        appID: String,
        steamRoot: URL,
        destinationURL: URL,
        prefixPath: String? = nil,
        fileManager: FileManager = .default
    ) -> String? {
        guard isValidAppID(appID) else { return nil }
        try? fileManager.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let local = resolveLocalLibraryCacheArtwork(appID: appID, steamRoot: steamRoot, fileManager: fileManager)

        // Try extracting a crisp PE icon from the game's main executable first if local icon is missing or tiny (e.g. 32x32).
        let localIconSize: Int = {
            guard let p = local.iconPath,
                  let attrs = try? fileManager.attributesOfItem(atPath: p),
                  let n = attrs[.size] as? NSNumber else { return 0 }
            return n.intValue
        }()

        if localIconSize < 4096,
           let installDir = resolveGameInstallDirectory(appID: appID, steamRoot: steamRoot, prefixPath: prefixPath, fileManager: fileManager),
           let scanned = try? WindowsAppDiscovery.scanFolderExecutables(folderURL: installDir, maxDepth: 4),
           let bestExe = scanned.recommended ?? scanned.candidates.first {
            if PEIconExtractor.extractIconPNG(from: URL(fileURLWithPath: bestExe.path), to: destinationURL),
               fileManager.fileExists(atPath: destinationURL.path) {
                return destinationURL.path
            }
        }

        if let localIconPath = local.iconPath,
           let data = try? Data(contentsOf: URL(fileURLWithPath: localIconPath)),
           isPlausibleImageData(data) {
            let ext = URL(fileURLWithPath: localIconPath).pathExtension.lowercased()
            let finalURL = ext.isEmpty ? destinationURL : destinationURL.deletingPathExtension().appendingPathExtension(ext)
            do {
                try data.write(to: finalURL, options: .atomic)
                return finalURL.path
            } catch {
                return localIconPath
            }
        }

        // Final fallback: extract PE icon even if localIconSize check was skipped.
        if let installDir = resolveGameInstallDirectory(appID: appID, steamRoot: steamRoot, prefixPath: prefixPath, fileManager: fileManager),
           let scanned = try? WindowsAppDiscovery.scanFolderExecutables(folderURL: installDir, maxDepth: 4),
           let bestExe = scanned.recommended ?? scanned.candidates.first {
            if PEIconExtractor.extractIconPNG(from: URL(fileURLWithPath: bestExe.path), to: destinationURL),
               fileManager.fileExists(atPath: destinationURL.path) {
                return destinationURL.path
            }
        }

        return nil
    }

    private static func isSupportedArtworkImage(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "jpg" || ext == "jpeg" || ext == "png" || ext == "webp"
    }

    private static func coverCandidateRank(for url: URL, appID: String) -> Int? {
        let name = url.lastPathComponent.lowercased()
        if name.contains("_blur") || name.contains("blur.") {
            return nil
        }
        let normalized = name.hasPrefix("\(appID)_")
            ? String(name.dropFirst(appID.count + 1))
            : name
        if normalized.hasPrefix("logo") || normalized.hasPrefix("icon") {
            return nil
        }
        if normalized.hasPrefix("library_header_schinese.") { return 10 }
        if normalized.hasPrefix("library_header.") { return 11 }
        if normalized.hasPrefix("library_header_") { return 12 }
        if normalized.hasPrefix("header_schinese.") { return 13 }
        if normalized.hasPrefix("header.") { return 14 }
        if normalized.hasPrefix("header_") { return 15 }
        if normalized.hasPrefix("library_600x900_schinese.") { return 20 }
        if normalized.hasPrefix("library_600x900.") { return 21 }
        if normalized.hasPrefix("library_600x900_") { return 22 }
        if normalized.hasPrefix("library_capsule") { return 25 }
        if normalized.hasPrefix("library_hero.") || normalized.hasPrefix("library_hero_") { return 30 }
        return nil
    }

    private static func iconCandidateRank(for url: URL, appID: String) -> Int? {
        let name = url.lastPathComponent.lowercased()
        let normalized = name.hasPrefix("\(appID)_")
            ? String(name.dropFirst(appID.count + 1))
            : name
        if normalized.hasPrefix("icon.") { return 10 }
        let stem = (normalized as NSString).deletingPathExtension
        if stem.count == 40 && stem.allSatisfy(\.isHexDigit) {
            return 20
        }
        return nil
    }

    private static func extractACFValue(key: String, from text: String) -> String? {
        let pattern = "\"\(NSRegularExpression.escapedPattern(for: key))\"\\s+\"([^\"]+)\""
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let valRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[valRange])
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

    /// Resolves and caches Steam cover art off the main thread:
    /// 1) Existing cached file in `coversDirectory`
    /// 2) Local `<steamRoot>/appcache/librarycache/` (legacy flat & 2024–2026 nested layouts)
    /// 3) Official Steam CDN (`header.jpg` / `library_600x900.jpg`), honoring optional HTTP proxy.
    public static func fetchAndCacheCover(
        appID: String,
        coversDirectory: URL,
        steamRoot: URL? = nil,
        proxyURL: URL? = nil,
        forceRefresh: Bool = false
    ) async -> String? {
        guard isValidAppID(appID) else { return nil }
        let destURL = cachedCoverURL(appID: appID, coversDirectory: coversDirectory)
        let fm = FileManager.default
        if !forceRefresh, fm.fileExists(atPath: destURL.path) {
            return destURL.path
        }

        if let steamRoot {
            let local = resolveLocalLibraryCacheArtwork(appID: appID, steamRoot: steamRoot, fileManager: fm)
            if let localCoverPath = local.coverPath,
               let data = try? Data(contentsOf: URL(fileURLWithPath: localCoverPath)),
               isPlausibleImageData(data) {
                do {
                    try fm.createDirectory(at: coversDirectory, withIntermediateDirectories: true)
                    try data.write(to: destURL, options: .atomic)
                    lock.withLock { _ = failedAppIDs.remove(appID) }
                    return destURL.path
                } catch {
                    return localCoverPath
                }
            }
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
        if let proxyURL, let host = proxyURL.host, let port = proxyURL.port {
            config.connectionProxyDictionary = [
                "HTTPEnable": 1,
                "HTTPProxy": host,
                "HTTPPort": port,
                "HTTPSEnable": 1,
                "HTTPSProxy": host,
                "HTTPSPort": port,
            ]
        }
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

/// Lightweight descriptor of a library item's artwork paths for pure-Swift deletion/revision planning.
public struct LibraryItemArtworkRecord: Equatable, Sendable {
    public let id: UUID
    public let iconPath: String
    public let customCoverPath: String

    public init(id: UUID, iconPath: String, customCoverPath: String) {
        self.id = id
        self.iconPath = iconPath
        self.customCoverPath = customCoverPath
    }
}

/// Computed cleanup plan for deleting one or more library items without touching unmanaged user files.
public struct LibraryArtworkCleanupPlan: Equatable, Sendable {
    public let managedFilesToRemove: [String]
    public let cachePathsToInvalidate: [String]
    public let shouldBumpRevision: Bool

    public init(
        managedFilesToRemove: [String],
        cachePathsToInvalidate: [String],
        shouldBumpRevision: Bool
    ) {
        self.managedFilesToRemove = managedFilesToRemove
        self.cachePathsToInvalidate = cachePathsToInvalidate
        self.shouldBumpRevision = shouldBumpRevision
    }
}

/// Pure-Swift policy helpers shared by `LibraryStore` for zero-I/O cover path selection,
/// bulk-deletion artwork cleanup, and deterministic `coverRevision` invalidation.
public enum LibraryArtworkPolicy {
    public static func isManagedFile(_ path: String, inside directory: URL) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let dirPath = directory.standardizedFileURL.path
        let prefix = dirPath.hasSuffix("/") ? dirPath : (dirPath + "/")
        let candidate = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        return candidate.hasPrefix(prefix)
    }

    /// Pure, zero-I/O candidate cover path for view rendering (never hits `FileManager`).
    public static func candidateCoverPath(
        customCoverPath: String,
        steamAppID: String,
        coversDirectory: URL
    ) -> String? {
        let custom = customCoverPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            return custom
        }
        let appID = steamAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !appID.isEmpty {
            return SteamArtworkResolver.cachedCoverURL(appID: appID, coversDirectory: coversDirectory).path
        }
        return nil
    }

    /// Computes all managed icon/cover files to remove and cache paths to invalidate when deleting `ids`.
    public static func deletionCleanupPlan(
        items: [LibraryItemArtworkRecord],
        deletingIDs: Set<UUID>,
        iconsDirectory: URL,
        coversDirectory: URL
    ) -> LibraryArtworkCleanupPlan {
        guard !deletingIDs.isEmpty else {
            return LibraryArtworkCleanupPlan(
                managedFilesToRemove: [],
                cachePathsToInvalidate: [],
                shouldBumpRevision: false
            )
        }
        var filesToRemove: [String] = []
        var cachePaths: [String] = []
        var seenFiles = Set<String>()
        var seenCache = Set<String>()

        for item in items where deletingIDs.contains(item.id) {
            let icon = item.iconPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !icon.isEmpty {
                if seenCache.insert(icon).inserted {
                    cachePaths.append(icon)
                }
                if isManagedFile(icon, inside: iconsDirectory), seenFiles.insert(icon).inserted {
                    filesToRemove.append(icon)
                }
            }
            let cover = item.customCoverPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cover.isEmpty {
                if seenCache.insert(cover).inserted {
                    cachePaths.append(cover)
                }
                if isManagedFile(cover, inside: coversDirectory), seenFiles.insert(cover).inserted {
                    filesToRemove.append(cover)
                }
            }
        }

        return LibraryArtworkCleanupPlan(
            managedFilesToRemove: filesToRemove,
            cachePathsToInvalidate: cachePaths,
            shouldBumpRevision: !cachePaths.isEmpty
        )
    }

    /// Computes the next `coverRevision` and paths to invalidate when replacing or clearing artwork,
    /// guaranteeing same-path overwrites still increment `coverRevision`.
    public static func nextCoverRevision(
        current: Int,
        oldPath: String,
        newPath: String,
        forceRefresh: Bool
    ) -> (nextRevision: Int, invalidatedPaths: [String], didChange: Bool) {
        let oldTrimmed = oldPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTrimmed = newPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard forceRefresh || oldTrimmed != newTrimmed else {
            return (current, [], false)
        }
        var invalidated: [String] = []
        if !oldTrimmed.isEmpty {
            invalidated.append(oldTrimmed)
        }
        if !newTrimmed.isEmpty && newTrimmed != oldTrimmed {
            invalidated.append(newTrimmed)
        }
        return (current &+ 1, invalidated, true)
    }
}
