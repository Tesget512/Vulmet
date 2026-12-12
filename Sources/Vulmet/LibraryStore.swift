import Foundation
import VulmetKit

/// Persistent Home library store backed by `library.json`, plus per-item icons and cover artwork.
///
/// Runs on `@MainActor` so SwiftUI views observe mutations directly while sanitizing legacy or
/// corrupted records on load without silently losing user data.
@MainActor
final class LibraryStore: ObservableObject {
    @Published var items: [LibraryItem] = []
    @Published var loadRecoveryWarning: String? = nil
    @Published var coverRevision: Int = 0

    let supportDir: URL
    let libraryURL: URL
    let iconsDir: URL
    let coversDir: URL

    init() {
        self.supportDir = VulmetPaths.supportDirectory()
        self.libraryURL = supportDir.appendingPathComponent("library.json")
        self.iconsDir = supportDir.appendingPathComponent("Icons", isDirectory: true)
        self.coversDir = supportDir.appendingPathComponent("Covers", isDirectory: true)
        load()
    }

    // MARK: - Persistence & Recovery

    func load() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: libraryURL.path) else {
            items = []
            return
        }
        do {
            let data = try Data(contentsOf: libraryURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var decoded = try decoder.decode([LibraryItem].self, from: data)
            var dirty = false
            if let rawText = String(data: data, encoding: .utf8),
               rawText.contains("\"runnerMode\"")
                || rawText.contains("\"selectedBottle\"")
                || rawText.contains("CrossOver.app") {
                dirty = true
            }
            // Backfill identity fields for older entries and strip stray NUL bytes from imported shortcuts
            // so process launch argv and container filtering stay deterministic.
            for idx in decoded.indices {
                if decoded[idx].productID.isEmpty {
                    decoded[idx].productID = decoded[idx].resolvedProductID
                    dirty = true
                }
                if decoded[idx].containerID.isEmpty && !decoded[idx].isLegacyCrossOverItem {
                    decoded[idx].containerID = decoded[idx].resolvedContainerID.rawValue
                    dirty = true
                }
                if LegacyCrossOverMigration.isProtectedCrossOverPath(decoded[idx].wineRoot) {
                    decoded[idx].wineRoot = ""
                    dirty = true
                }
                if LegacyCrossOverMigration.isProtectedCrossOverPath(decoded[idx].winePrefix) {
                    decoded[idx].winePrefix = ""
                    dirty = true
                }
                if decoded[idx].arguments.contains("\0") {
                    decoded[idx].arguments = decoded[idx].arguments.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    dirty = true
                }
                if decoded[idx].workingDir.contains("\0") {
                    decoded[idx].workingDir = decoded[idx].workingDir.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    dirty = true
                }
                if decoded[idx].exePath.contains("\0") {
                    decoded[idx].exePath = decoded[idx].exePath.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    dirty = true
                }
            }
            let beforeCount = decoded.count
            var removedToolAppIDs: [String] = []
            decoded.removeAll { item in
                guard item.isSteamGame else { return false }
                let isTool = SteamLibraryMerger.isNonGameTool(
                    appID: item.resolvedSteamAppID,
                    name: item.title,
                    installDir: ""
                )
                if isTool {
                    removedToolAppIDs.append(item.resolvedSteamAppID)
                }
                return isTool
            }
            if decoded.count != beforeCount {
                dirty = true
                for appID in removedToolAppIDs where !appID.isEmpty {
                    let staleCover = SteamArtworkResolver.cachedCoverURL(appID: appID, coversDirectory: coversDir)
                    try? fm.removeItem(at: staleCover)
                }
            }
            items = decoded
            if dirty {
                save()
            }
        } catch {
            // Preserve corrupt `library.json` under a timestamped backup before resetting to empty
            // so a decode error never permanently destroys user entries.
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = formatter.string(from: Date())
            let backupURL = supportDir.appendingPathComponent("library.corrupt.\(stamp).json")
            var backedUp = false
            do {
                if fm.fileExists(atPath: backupURL.path) {
                    try fm.removeItem(at: backupURL)
                }
                try fm.copyItem(at: libraryURL, to: backupURL)
                backedUp = true
            } catch {
                backedUp = false
            }
            loadRecoveryWarning = backedUp
                ? "library.json 损坏，原文件已备份至 \(backupURL.lastPathComponent)（\(error.localizedDescription)）"
                : "library.json 损坏且无法读取（\(error.localizedDescription)）"
            items = []
        }
    }

    func save() {
        let fm = FileManager.default
        try? fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(items) {
            try? data.write(to: libraryURL, options: .atomic)
        }
    }

    // MARK: - CRUD & Container Synchronization

    func iconDestinationPath(for id: UUID) -> String {
        try? FileManager.default.createDirectory(at: iconsDir, withIntermediateDirectories: true)
        return iconsDir.appendingPathComponent("\(id.uuidString).png").path
    }

    func add(_ item: LibraryItem) {
        var normalized = item
        normalizeIdentity(&normalized)
        items.insert(normalized, at: 0)
        save()
    }

    func update(_ item: LibraryItem) {
        var normalized = item
        normalizeIdentity(&normalized)
        if let idx = items.firstIndex(where: { $0.id == normalized.id }) {
            items[idx] = normalized
        } else {
            items.insert(normalized, at: 0)
        }
        save()
    }

    func delete(id: UUID) {
        if let item = items.first(where: { $0.id == id }) {
            if !item.iconPath.isEmpty, item.iconPath.hasPrefix(iconsDir.path) {
                try? FileManager.default.removeItem(atPath: item.iconPath)
            }
            if !item.customCoverPath.isEmpty, item.customCoverPath.hasPrefix(coversDir.path) {
                try? FileManager.default.removeItem(atPath: item.customCoverPath)
                AppIconCache.shared.invalidate(path: item.customCoverPath)
            }
        }
        items.removeAll { $0.id == id }
        save()
    }

    private func normalizedPath(_ raw: String) -> String {
        URL(fileURLWithPath: raw).standardizedFileURL.resolvingSymlinksInPath().path
    }

    func items(forPrefixPath prefixPath: String) -> [LibraryItem] {
        let target = normalizedPath(prefixPath)
        return items.filter {
            !$0.isLegacyCrossOverItem && !$0.winePrefix.isEmpty && normalizedPath($0.winePrefix) == target
        }
    }

    @discardableResult
    func deleteItems(forPrefixPath prefixPath: String) -> Int {
        let matched = Set(items(forPrefixPath: prefixPath).map(\.id))
        guard !matched.isEmpty else { return 0 }
        deleteItems(ids: matched)
        return matched.count
    }

    func deleteItems(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for item in items where ids.contains(item.id) {
            if !item.iconPath.isEmpty && item.iconPath.hasPrefix(iconsDir.path) {
                try? FileManager.default.removeItem(atPath: item.iconPath)
            }
        }
        items.removeAll { ids.contains($0.id) }
        save()
    }

    func markLaunched(id: UUID) {
        if let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].lastLaunchedAt = Date()
            save()
        }
    }

    func toggleFavorite(id: UUID) {
        if let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].isFavorite.toggle()
            save()
        }
    }

    func updateIconPath(id: UUID, iconPath: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        guard items[idx].iconPath != iconPath else { return }
        items[idx].iconPath = iconPath
        AppIconCache.shared.invalidate(path: iconPath)
        coverRevision &+= 1
        save()
    }

    @discardableResult
    func pruneAutoSyncedSteamNonGameTools() -> Int {
        let fm = FileManager.default
        var removedIDs: [UUID] = []
        var removedAppIDs: [String] = []
        for item in items where item.isSteamGame {
            if SteamLibraryMerger.isNonGameTool(
                appID: item.resolvedSteamAppID,
                name: item.title,
                installDir: ""
            ) {
                removedIDs.append(item.id)
                removedAppIDs.append(item.resolvedSteamAppID)
            }
        }
        guard !removedIDs.isEmpty else { return 0 }
        deleteItems(ids: Set(removedIDs))
        for appID in removedAppIDs where !appID.isEmpty {
            let staleCover = SteamArtworkResolver.cachedCoverURL(appID: appID, coversDirectory: coversDir)
            try? fm.removeItem(at: staleCover)
        }
        return removedIDs.count
    }

    func addPlayTime(id: UUID, startedAt: Date, endedAt: Date = Date()) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let updated = PlayTimeFormatter.accumulate(
            existingSeconds: items[idx].totalPlayTimeSeconds,
            startedAt: startedAt,
            endedAt: endedAt
        )
        guard updated > items[idx].totalPlayTimeSeconds else { return }
        items[idx].totalPlayTimeSeconds = updated
        save()
    }

    func resolvedCoverPath(for item: LibraryItem) -> String? {
        let custom = item.customCoverPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            return custom
        }
        let appID = item.resolvedSteamAppID
        if !appID.isEmpty {
            let cached = SteamArtworkResolver.cachedCoverURL(appID: appID, coversDirectory: coversDir).path
            if FileManager.default.fileExists(atPath: cached) {
                return cached
            }
        }
        return nil
    }

    @discardableResult
    func setCustomCover(id: UUID, sourceImageURL: URL) -> String? {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return nil }
        let fm = FileManager.default
        try? fm.createDirectory(at: coversDir, withIntermediateDirectories: true)
        let ext = sourceImageURL.pathExtension.isEmpty ? "png" : sourceImageURL.pathExtension.lowercased()
        let destURL = coversDir.appendingPathComponent("custom-\(id.uuidString).\(ext)")
        let oldPath = items[idx].customCoverPath
        if !oldPath.isEmpty && oldPath.hasPrefix(coversDir.path) && oldPath != destURL.path {
            try? fm.removeItem(atPath: oldPath)
            AppIconCache.shared.invalidate(path: oldPath)
        }
        if fm.fileExists(atPath: destURL.path) {
            try? fm.removeItem(at: destURL)
        }
        do {
            try fm.copyItem(at: sourceImageURL, to: destURL)
            AppIconCache.shared.invalidate(path: destURL.path)
            items[idx].customCoverPath = destURL.path
            save()
            return destURL.path
        } catch {
            return nil
        }
    }

    func clearCustomCover(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let oldPath = items[idx].customCoverPath
        if !oldPath.isEmpty {
            if oldPath.hasPrefix(coversDir.path) {
                try? FileManager.default.removeItem(atPath: oldPath)
            }
            AppIconCache.shared.invalidate(path: oldPath)
            items[idx].customCoverPath = ""
            save()
        }
    }

    /// Rewrites container-bound paths after a Wine prefix is renamed so Home items stay linked
    /// without requiring re-import.
    @discardableResult
    func renamePrefixPath(from oldPath: String, to newPath: String) -> Int {
        let oldStd = normalizedPath(oldPath)
        let newStd = normalizedPath(newPath)
        guard oldStd != newStd else { return 0 }
        var updatedCount = 0
        for idx in items.indices {
            guard !items[idx].isLegacyCrossOverItem,
                  !items[idx].winePrefix.isEmpty,
                  normalizedPath(items[idx].winePrefix) == oldStd else {
                continue
            }
            items[idx].winePrefix = newPath
            items[idx].containerID = ContainerID.wine(newPath).rawValue
            if items[idx].exePath.hasPrefix(oldPath + "/") {
                items[idx].exePath = newPath + String(items[idx].exePath.dropFirst(oldPath.count))
            }
            if items[idx].workingDir.hasPrefix(oldPath + "/") {
                items[idx].workingDir = newPath + String(items[idx].workingDir.dropFirst(oldPath.count))
            } else if items[idx].workingDir == oldPath {
                items[idx].workingDir = newPath
            }
            updatedCount += 1
        }
        if updatedCount > 0 {
            save()
        }
        return updatedCount
    }
    @discardableResult
    func duplicate(id: UUID) -> LibraryItem? {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return nil }
        let orig = items[idx]
        let newID = UUID()
        var copy = orig
        copy.id = newID
        copy.title = "\(orig.title) (Copy)"
        copy.productID = "\(orig.resolvedProductID):copy:\(newID.uuidString)"
        copy.containerID = orig.resolvedContainerID.rawValue
        copy.createdAt = Date()
        copy.lastLaunchedAt = nil

        if !orig.iconPath.isEmpty, FileManager.default.fileExists(atPath: orig.iconPath) {
            let newIconPath = iconDestinationPath(for: newID)
            if (try? FileManager.default.copyItem(atPath: orig.iconPath, toPath: newIconPath)) != nil {
                copy.iconPath = newIconPath
            }
        }
        items.insert(copy, at: idx + 1)
        save()
        return copy
    }

    private func normalizeIdentity(_ item: inout LibraryItem) {
        if item.productID.isEmpty {
            item.productID = item.resolvedProductID
        }
        if LegacyCrossOverMigration.isProtectedCrossOverPath(item.wineRoot) {
            item.wineRoot = ""
        }
        if !item.winePrefix.isEmpty && !LegacyCrossOverMigration.isProtectedCrossOverPath(item.winePrefix) {
            item.legacyCrossOverBottleName = nil
            if item.containerID.isEmpty || item.containerID.lowercased().hasPrefix("crossover:") {
                item.containerID = ContainerID.wine(item.winePrefix).rawValue
            }
        } else if item.containerID.isEmpty && !item.isLegacyCrossOverItem {
            item.containerID = item.resolvedContainerID.rawValue
        }
    }
}
