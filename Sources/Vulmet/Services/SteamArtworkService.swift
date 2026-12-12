import Foundation
import VulmetKit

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

        var pendingIconUpdates: [(id: UUID, path: String)] = []
        var pendingInvalidatedCovers: [String] = []

        func flushArtworkBatch() {
            guard !pendingIconUpdates.isEmpty || !pendingInvalidatedCovers.isEmpty else { return }
            let iconBatch = pendingIconUpdates
            let coverBatch = pendingInvalidatedCovers
            pendingIconUpdates.removeAll(keepingCapacity: true)
            pendingInvalidatedCovers.removeAll(keepingCapacity: true)

            store.performBatchUpdate {
                for coverPath in coverBatch {
                    AppIconCache.shared.invalidate(path: coverPath)
                }
                for update in iconBatch {
                    store.updateIconPath(id: update.id, iconPath: update.path)
                }
                if !coverBatch.isEmpty && iconBatch.isEmpty {
                    store.coverRevision &+= 1
                }
            }
        }

        for item in candidates {
            if Task.isCancelled { break }
            let appID = item.resolvedSteamAppID
            guard SteamArtworkResolver.isValidAppID(appID) else { continue }

            let customCoverEmpty = item.customCoverPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let currentIcon = item.iconPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let coverDest = SteamArtworkResolver.cachedCoverURL(appID: appID, coversDirectory: coversDir)
            let probe = await Task.detached(priority: .utility) { () -> (steamRoot: URL?, needsCover: Bool, needsIcon: Bool) in
                let fm = FileManager.default
                let root = resolveSteamRoot(for: item, fallbackPrefixPath: managedSteamPrefixPath)
                let needsCover = customCoverEmpty && !fm.fileExists(atPath: coverDest.path)
                let needsIcon = currentIcon.isEmpty || !fm.fileExists(atPath: currentIcon)
                return (root, needsCover, needsIcon)
            }.value
            if Task.isCancelled { break }

            // 1. Backfill cover art (local librarycache -> Steam CDN with proxy)
            if probe.needsCover {
                if let resolved = await SteamArtworkResolver.fetchAndCacheCover(
                    appID: appID,
                    coversDirectory: coversDir,
                    steamRoot: probe.steamRoot,
                    proxyURL: preferredProxyURL
                ) {
                    pendingInvalidatedCovers.append(resolved)
                }
            }

            // 2. Backfill icon (PE icon from game .exe / local librarycache icon)
            if probe.needsIcon, let steamRoot = probe.steamRoot, !Task.isCancelled {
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
                    pendingIconUpdates.append((id: item.id, path: extractedPath))
                }
            }

            if pendingIconUpdates.count + pendingInvalidatedCovers.count >= 6 {
                flushArtworkBatch()
            }
        }

        flushArtworkBatch()
    }
}
