import Foundation
import Port86Kit

/// Independent lightweight service for backfilling Steam game covers and icons
/// without adding any `@Published` state to `BackendService`.
@MainActor
enum SteamArtworkService {
    /// Resolves the Steam root directory for a synced Steam game item.
    nonisolated static func resolveSteamRoot(
        for item: LibraryItem,
        fallbackPrefixPath: String? = nil
    ) -> URL? {
        let fm = FileManager.default
        let candidates: [String] = [
            item.workingDir,
            URL(fileURLWithPath: item.exePath).deletingLastPathComponent().path,
        ]
        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let url = URL(fileURLWithPath: trimmed, isDirectory: true)
            if fm.fileExists(atPath: url.appendingPathComponent("steamapps").path)
                || fm.fileExists(atPath: url.appendingPathComponent("appcache").path) {
                return url
            }
        }
        let prefixCandidates = [item.winePrefix, fallbackPrefixPath ?? ""]
        for prefix in prefixCandidates {
            let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let found = SteamLibraryScanner.resolveSteamRoot(
                prefixPath: trimmed,
                itemExePath: item.exePath,
                itemWorkingDir: item.workingDir
            ) {
                return found
            }
        }
        return nil
    }

    /// Backfills missing covers and icons for all synced Steam games in `store` off the main thread.
    static func backfillMissingArtwork(
        in store: LibraryStore,
        managedSteamPrefixPath: String,
        preferredProxyURL: URL?
    ) async {
        let candidates = store.items.filter { $0.isSteamGame }
        guard !candidates.isEmpty else { return }
        let coversDir = store.coversDir
        let iconsDir = store.iconsDir

        for item in candidates {
            if Task.isCancelled { break }
            let appID = item.resolvedSteamAppID
            guard SteamArtworkResolver.isValidAppID(appID) else { continue }
            let steamRoot = resolveSteamRoot(for: item, fallbackPrefixPath: managedSteamPrefixPath)

            // 1. Backfill cover art (local librarycache -> Steam CDN with proxy)
            if item.customCoverPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let dest = SteamArtworkResolver.cachedCoverURL(appID: appID, coversDirectory: coversDir)
                if !FileManager.default.fileExists(atPath: dest.path) {
                    if let resolved = await SteamArtworkResolver.fetchAndCacheCover(
                        appID: appID,
                        coversDirectory: coversDir,
                        steamRoot: steamRoot,
                        proxyURL: preferredProxyURL
                    ) {
                        AppIconCache.shared.invalidate(path: resolved)
                        store.coverRevision &+= 1
                    }
                }
            }

            // 2. Backfill icon (PE icon from game .exe / local librarycache icon)
            let currentIcon = item.iconPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let needsIcon = currentIcon.isEmpty || !FileManager.default.fileExists(atPath: currentIcon)
            if needsIcon, let steamRoot {
                let destIconURL = iconsDir.appendingPathComponent("steam-icon-\(appID).png")
                let extractedPath = await Task.detached(priority: .utility) {
                    SteamArtworkResolver.resolveAndCacheGameIcon(
                        appID: appID,
                        steamRoot: steamRoot,
                        destinationURL: destIconURL,
                        prefixPath: item.winePrefix.isEmpty ? managedSteamPrefixPath : item.winePrefix
                    )
                }.value
                if let extractedPath, !Task.isCancelled {
                    store.updateIconPath(id: item.id, iconPath: extractedPath)
                }
            }
        }
    }
}
