import AppKit
import Foundation
import VulmetKit

// MARK: - Component Automatic Update Checking & One-Click Update Dispatch

@MainActor
extension BackendService {
    private var componentUpdateCacheURL: URL {
        ComponentUpdateCacheStore.defaultURL(supportDir: vulmetSupportDir)
    }

    /// Builds an immutable snapshot of currently installed engines, graphics/translation layers,
    /// and NVIDIA NVK hardware/provider readiness for installed-only update filtering.
    func buildComponentInstallationSnapshot() -> ComponentInstallationSnapshot {
        // WineCX Rebased: pick the newest installed release tag so multiple coexisting versions
        // do not falsely notify about an older release.
        let rebasedTags: [String] = detectedWineEngines.compactMap { engine in
            let isRebased = engine.resolvedCapabilities.channel == .winecxPatched
                || (engine.engineId?.lowercased().hasPrefix("winecx-rebased-") == true)
                || engine.wineRoot.lowercased().contains("/winecx-rebased-")
            guard isRebased else { return nil }
            let tag = ComponentVersionComparator.extractWineCXRebasedTag(
                engineId: engine.engineId,
                wineRoot: engine.wineRoot,
                fallbackVersion: engine.version
            )
            return tag.isEmpty ? nil : tag
        }
        let newestRebasedTag = rebasedTags.max { lhs, rhs in
            ComponentVersionComparator.isNewer(candidate: rhs, than: lhs)
        }

        // Gcenx Wine: pick the newest installed Gcenx engine and preserve its release channel
        // (Staging / Devel / 12.0 RC) so Staging users are not nagged by unrelated channels.
        let gcenxEngines = detectedWineEngines.filter { $0.engineFlavor == .gcenx }
        let newestGcenx = gcenxEngines.max { lhs, rhs in
            let lVer = gcenxVersionToken(for: lhs)
            let rVer = gcenxVersionToken(for: rhs)
            return ComponentVersionComparator.isNewer(candidate: rVer, than: lVer)
        }
        let newestGcenxVersion = newestGcenx.map { gcenxVersionToken(for: $0) }
        let gcenxChannel: GcenxReleaseChannelFilter
        if let newestGcenx {
            switch newestGcenx.resolvedCapabilities.channel {
            case .wine12RC:
                gcenxChannel = .wine12RC
            case .gcenxStaging:
                gcenxChannel = .staging
            case .gcenxDevel:
                gcenxChannel = .devel
            default:
                gcenxChannel = .all
            }
        } else {
            gcenxChannel = .all
        }

        // Installed graphics/translation layers (excluding permanently frozen D3DMetal-x86 and
        // handling NVIDIA NVK separately via `nvkInspection`).
        var installedLayers: [ManagedLayerKind: String] = [:]
        for layer in graphicsLayers where layer.installed {
            guard let kind = ManagedLayerKind(rawValue: layer.kind),
                  kind != .d3dmetal,
                  kind != .nvidiaNVK,
                  let version = layer.version?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !version.isEmpty else {
                continue
            }
            installedLayers[kind] = version
        }

        let nvkVersion = nvkInspection.isDiskProviderValid
            ? nvkInspection.version?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil

        return ComponentInstallationSnapshot(
            wineCXRebasedVersion: newestRebasedTag,
            wineGcenxVersion: (newestGcenxVersion?.isEmpty == false) ? newestGcenxVersion : nil,
            wineGcenxChannel: gcenxChannel,
            installedLayers: installedLayers,
            hasNVIDIAGPU: nvidiaDetection.hasNVIDIAGPU,
            nvidiaNVKProviderSource: nvkInspection.source,
            nvidiaNVKVersion: (nvkVersion?.isEmpty == false) ? nvkVersion : nil
        )
    }

    private func gcenxVersionToken(for engine: WineEngineInfo) -> String {
        let ver = engine.version.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ver.isEmpty, ComponentVersionComparator.parse(ver) != nil {
            return ver
        }
        if let id = engine.engineId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !id.isEmpty,
           ComponentVersionComparator.parse(id) != nil {
            return id
        }
        return engine.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Schedules the delayed silent component update check once after initial discovery finishes.
    /// Immediately hydrates any cached updates from disk so reminders remain visible even inside
    /// the 12-hour throttle window without making unnecessary network calls.
    func scheduleAutomaticComponentUpdateCheckIfNeeded() {
        guard !didScheduleAutoComponentUpdateCheck else { return }
        didScheduleAutoComponentUpdateCheck = true

        let cacheURL = componentUpdateCacheURL
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.ensureComponentUpdateCacheLoaded(from: cacheURL)
            self.recomputeComponentUpdatesFromCache()

            try? await Task.sleep(nanoseconds: ComponentUpdatePolicy.startupDelayNanoseconds)
            guard ComponentUpdatePolicy.isAutoCheckEnabled(in: UserDefaults.standard) else { return }
            await self.checkForComponentUpdates(force: false, silent: true)
        }
    }

    private func ensureComponentUpdateCacheLoaded(from url: URL) async {
        guard !didLoadComponentUpdateCache else { return }
        let loaded = await Task.detached(priority: .utility) {
            ComponentUpdateCacheStore.load(from: url)
        }.value
        // Only replace if another check hasn't already populated in-memory cache.
        if !didLoadComponentUpdateCache {
            cachedComponentUpdateDoc = loaded
            didLoadComponentUpdateCache = true
        }
    }

    /// Runs a single-flight, concurrency-bounded component update check for all eligible installed
    /// components, reusing Vulmet's unified GitHub CDN acceleration / mirror fallback channel with
    /// `ETag / If-None-Match` (`304 Not Modified`) and 12-hour time-throttle caching.
    func checkForComponentUpdates(force: Bool = false, silent: Bool = false) async {
        // Coalesce concurrent requests: if an equivalent or stronger check is already running,
        // await it instead of issuing duplicate GitHub API requests.
        if let existingTask = activeComponentUpdateCheckTask {
            if !force || activeComponentUpdateCheckForced {
                await existingTask.value
                return
            }
            // A silent/throttled check is in flight while the user manually clicked "Check Now":
            // wait for it to finish cleanly, then perform the forced refresh.
            await existingTask.value
        }

        activeComponentUpdateCheckForced = force
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performComponentUpdateCheck(force: force, silent: silent)
        }
        activeComponentUpdateCheckTask = task
        await task.value
        activeComponentUpdateCheckTask = nil
        activeComponentUpdateCheckForced = false
    }

    private func performComponentUpdateCheck(force: Bool, silent: Bool) async {
        isCheckingComponentUpdates = true
        if !silent {
            componentUpdateCheckError = nil
        }
        defer { isCheckingComponentUpdates = false }

        let cacheURL = componentUpdateCacheURL
        await ensureComponentUpdateCacheLoaded(from: cacheURL)

        let snapshot = buildComponentInstallationSnapshot()
        let targets = ComponentUpdatePolicy.eligibleTargets(for: snapshot)
        guard !targets.isEmpty else {
            availableComponentUpdates = []
            if !silent {
                let now = Date()
                ComponentUpdatePolicy.recordLastCheckDate(now, in: UserDefaults.standard)
                lastComponentUpdateCheckAt = now
            }
            return
        }

        let now = Date()
        var doc = cachedComponentUpdateDoc
        let networkTargets = targets.filter { target in
            ComponentUpdatePolicy.shouldFetchFromNetwork(
                entry: doc.entry(for: target.componentID),
                now: now,
                force: force
            )
        }

        var succeededCount = 0
        var failedCount = 0
        var hit304Count = 0
        var usedMirrorCount = 0

        if !networkTargets.isEmpty {
            let preferredProxy = await resolvePreferredProxyAsync()
            var pendingTargets = networkTargets
            let maxConcurrency = ComponentUpdatePolicy.maxConcurrentChecks

            // Bounded task group keeps peak simultaneous GitHub API connections capped at 3.
            await withTaskGroup(of: (ManagedComponentID, ComponentFetchOutcome, String?).self) { group in
                var inFlight = 0
                while !pendingTargets.isEmpty || inFlight > 0 {
                    while inFlight < maxConcurrency, !pendingTargets.isEmpty {
                        let target = pendingTargets.removeFirst()
                        let prevEntry = doc.entry(for: target.componentID)
                        let ifNoneMatch = ComponentUpdatePolicy.conditionalETag(for: prevEntry)
                        inFlight += 1
                        group.addTask { [weak self] in
                            guard let self else { return (target.componentID, .failed, nil) }
                            return await self.fetchSingleComponentOutcome(
                                componentID: target.componentID,
                                ifNoneMatch: ifNoneMatch,
                                preferredProxy: preferredProxy
                            )
                        }
                    }

                    if let (componentID, outcome, note) = await group.next() {
                        inFlight -= 1
                        let prev = doc.entry(for: componentID)
                        if let updated = ComponentUpdatePolicy.applyFetchOutcome(
                            previous: prev,
                            componentID: componentID,
                            outcome: outcome,
                            now: now
                        ) {
                            doc.setEntry(updated)
                        }
                        switch outcome {
                        case let .notModified(_, usedMirror):
                            succeededCount += 1
                            hit304Count += 1
                            if usedMirror { usedMirrorCount += 1 }
                        case let .modified(_, _, usedMirror):
                            succeededCount += 1
                            if usedMirror { usedMirrorCount += 1 }
                        case .failed:
                            failedCount += 1
                            if let note {
                                appendConsole("[component-updater] \(componentID.rawValue) skipped: \(note)")
                            }
                        }
                    }
                }
            }

            cachedComponentUpdateDoc = doc
            didLoadComponentUpdateCache = true
            let docToPersist = doc
            await Task.detached(priority: .utility) {
                ComponentUpdateCacheStore.save(docToPersist, to: cacheURL)
            }.value
        }

        if networkTargets.isEmpty || succeededCount > 0 {
            ComponentUpdatePolicy.recordLastCheckDate(now, in: UserDefaults.standard)
            lastComponentUpdateCheckAt = now
            componentUpdateCheckError = nil
        } else if !silent && failedCount > 0 {
            // Non-intrusive inline status only; never sets global `lastError` or pops up modals.
            componentUpdateCheckError = "无法连接 GitHub / 镜像源，已保留本地缓存状态。"
        }

        if !networkTargets.isEmpty {
            appendConsole(
                "[component-updater] checked \(networkTargets.count) component(s): ok=\(succeededCount) (304=\(hit304Count), mirror=\(usedMirrorCount)), failed=\(failedCount)"
            )
        }

        recomputeComponentUpdatesFromCache()
    }

    private func fetchSingleComponentOutcome(
        componentID: ManagedComponentID,
        ifNoneMatch: String?,
        preferredProxy: (url: String, host: String, port: Int)?
    ) async -> (ManagedComponentID, ComponentFetchOutcome, String?) {
        do {
            let result = try await fetchConditionalDataWithProxyFallback(
                url: componentID.releasesAPIURL,
                preferredProxy: preferredProxy,
                ifNoneMatch: ifNoneMatch,
                allowMetadataMirrorFallback: true
            )
            switch result {
            case let .notModified(etag, _, usedMirror):
                return (componentID, .notModified(etag: etag, usedMirror: usedMirror), nil)
            case let .modified(data, etag, _, usedMirror):
                let parsed = try ComponentReleaseParser.parseReleasesJSON(data, for: componentID)
                return (
                    componentID,
                    .modified(releases: parsed, etag: etag, usedMirror: usedMirror),
                    nil
                )
            }
        } catch {
            return (componentID, .failed, error.localizedDescription)
        }
    }

    /// Re-evaluates visible component updates purely from the in-memory cache + current installed
    /// snapshot + skipped versions so badges and banners update immediately after any install,
    /// removal, or skip action without hitting the network.
    func recomputeComponentUpdatesFromCache() {
        let snapshot = buildComponentInstallationSnapshot()
        let targets = ComponentUpdatePolicy.eligibleTargets(for: snapshot)
        let skipped = skippedComponentVersions
        var updates: [ComponentUpdateItem] = []

        for target in targets {
            guard let entry = cachedComponentUpdateDoc.entry(for: target.componentID) else {
                continue
            }
            if target.componentID == .nvidiaNVK, let latestTag = entry.releases.first?.tagName {
                if nvkInspection.latestUpstreamTag != latestTag {
                    nvkInspection = nvkInspection.withLatestUpstreamTag(latestTag)
                }
            }
            if let item = ComponentUpdatePolicy.evaluateUpdate(
                for: target,
                releases: entry.releases,
                skippedVersions: skipped
            ) {
                updates.append(item)
            }
        }

        availableComponentUpdates = updates
        if updates.isEmpty {
            dismissedComponentBannerSignature = nil
        }
    }

    // MARK: - Dismiss & Skip Version Controls

    func dismissComponentUpdateBanner() {
        guard !availableComponentUpdates.isEmpty else { return }
        dismissedComponentBannerSignature = ComponentUpdatePolicy.bannerSignature(for: availableComponentUpdates)
    }

    func skipComponentUpdate(_ update: ComponentUpdateItem) {
        ComponentUpdatePolicy.skipVersion(
            update.latestVersion,
            for: update.componentID,
            in: UserDefaults.standard
        )
        skippedComponentVersions = ComponentUpdatePolicy.skippedVersions(in: UserDefaults.standard)
        recomputeComponentUpdatesFromCache()
    }

    func clearSkippedComponentVersion(for componentID: ManagedComponentID) {
        ComponentUpdatePolicy.clearSkippedVersion(for: componentID, in: UserDefaults.standard)
        skippedComponentVersions = ComponentUpdatePolicy.skippedVersions(in: UserDefaults.standard)
        recomputeComponentUpdatesFromCache()
    }

    func clearAllSkippedComponentVersions() {
        ComponentUpdatePolicy.clearAllSkippedVersions(in: UserDefaults.standard)
        skippedComponentVersions = [:]
        dismissedComponentBannerSignature = nil
        recomputeComponentUpdatesFromCache()
    }

    // MARK: - One-Click Component Update Dispatch

    /// Executes an in-app one-click update for `update` by delegating to Vulmet's existing
    /// SHA-256-verified CDN/mirror download pipelines, or opens the upstream release page when
    /// system-level installation is required (e.g., system-installed NVIDIA NVK kext driver).
    @discardableResult
    func updateComponent(_ update: ComponentUpdateItem) async -> Bool {
        guard activeUpdatingComponentID == nil else { return false }

        guard update.canOneClickInstall else {
            NSWorkspace.shared.open(update.releaseURL)
            return false
        }

        activeUpdatingComponentID = update.componentID
        defer { activeUpdatingComponentID = nil }

        let success: Bool
        switch update.componentID {
        case .accelvk, .vkd3dProton, .dxvkUpstream, .dxvk, .dxmt:
            guard let layerKind = update.componentID.managedLayerKind else { return false }
            let release = makeGcenxRelease(from: update.release)
            success = await installManagedLayer(kind: layerKind, release: release)
            if success {
                await refreshLayers()
            }

        case .nvidiaNVK:
            let release = makeGcenxRelease(from: update.release)
            success = await installManagedLayer(kind: .nvidiaNVK, release: release)
            if success {
                await refreshNVIDIANVKStatus()
                await refreshLayers()
            }

        case .wineCXRebased:
            guard let (rebasedRelease, primaryAsset) = makeWineCXRebasedRelease(from: update.release) else {
                NSWorkspace.shared.open(update.releaseURL)
                return false
            }
            let shouldSetDefault = preferredWineEngine?.resolvedCapabilities.channel == .winecxPatched
            success = await wineCXRebasedStore.downloadAndInstall(
                rebasedRelease,
                asset: primaryAsset,
                backend: self,
                setAsDefault: shouldSetDefault
            )

        case .wineGcenx:
            let snapshot = buildComponentInstallationSnapshot()
            guard let asset = selectBestGcenxAsset(
                from: update.release,
                preferredChannel: snapshot.wineGcenxChannel
            ) else {
                NSWorkspace.shared.open(update.releaseURL)
                return false
            }
            let expectedSha = await fetchOptionalSha256Sidecar(
                forAssetName: asset.name,
                in: update.release.assets
            )
            let shouldSetDefault = preferredWineEngine?.engineFlavor == .gcenx
            success = await downloadAndInstallGcenxAsset(
                asset,
                tagName: update.latestVersion,
                setAsDefault: shouldSetDefault,
                expectedSha256: expectedSha
            )
        }

        recomputeComponentUpdatesFromCache()
        return success
    }

    /// Navigates directly to the settings page section owning `update` (Engines or Graphics Layers).
    func navigateToComponentUpdate(_ update: ComponentUpdateItem) {
        requestedSettingsSection = update.settingsSection
        requestedTab = .settings
    }

    /// Navigates to the first settings section with pending updates (Layers -> Engines -> General).
    func navigateToPendingComponentUpdates() {
        if !layerComponentUpdates.isEmpty {
            requestedSettingsSection = .layers
        } else if !engineComponentUpdates.isEmpty {
            requestedSettingsSection = .engines
        } else {
            requestedSettingsSection = .general
        }
        requestedTab = .settings
    }

    // MARK: - Helpers

    private func makeGcenxRelease(from record: ComponentReleaseRecord) -> GcenxRelease {
        GcenxRelease(
            tagName: record.tagName,
            name: record.name,
            prerelease: record.prerelease,
            publishedAt: record.publishedAt,
            assets: record.assets.map {
                GcenxReleaseAsset(
                    name: $0.name,
                    browserDownloadUrl: $0.browserDownloadURL,
                    size: $0.size
                )
            }
        )
    }

    private func makeWineCXRebasedRelease(
        from record: ComponentReleaseRecord
    ) -> (WineCXRebasedRelease, WineCXRebasedReleaseAsset)? {
        let shaByTarget: [String: String] = Dictionary(
            uniqueKeysWithValues: record.assets.compactMap { asset in
                let low = asset.name.lowercased()
                guard low.hasSuffix(".sha256") else { return nil }
                let base = String(low.dropLast(".sha256".count))
                return (base, asset.browserDownloadURL)
            }
        )
        let assets = record.assets
            .filter { WineCXRebasedCatalog.isSupportedArchiveAsset($0.name) }
            .sorted { lhs, rhs in
                let lPrimary = lhs.name.lowercased() == "libraries.tar.gz"
                let rPrimary = rhs.name.lowercased() == "libraries.tar.gz"
                if lPrimary != rPrimary { return lPrimary }
                return lhs.name < rhs.name
            }
            .map { asset in
                WineCXRebasedReleaseAsset(
                    name: asset.name,
                    size: asset.size,
                    browserDownloadUrl: asset.browserDownloadURL,
                    sha256AssetUrl: shaByTarget[asset.name.lowercased()]
                )
            }
        guard let primary = assets.first else { return nil }
        let release = WineCXRebasedRelease(
            tagName: record.tagName,
            name: record.name,
            prerelease: record.prerelease,
            publishedAt: record.publishedAt,
            body: record.body,
            upstreamWineVersionHint: WineCXRebasedCatalog.parseUpstreamWineVersionHint(
                tagName: record.tagName,
                name: record.name,
                body: record.body
            ),
            expectedSha256: WineCXRebasedCatalog.parseExpectedSha256(fromBody: record.body),
            assets: assets
        )
        return (release, primary)
    }

    private func selectBestGcenxAsset(
        from record: ComponentReleaseRecord,
        preferredChannel: GcenxReleaseChannelFilter
    ) -> GcenxReleaseAsset? {
        let candidates = record.assets.filter { WineEngineCapabilities.matchesGcenxAssetName($0.name) }
        guard !candidates.isEmpty else { return nil }
        let chosen: ComponentReleaseAssetRecord
        switch preferredChannel {
        case .staging:
            chosen = candidates.first(where: { $0.name.lowercased().contains("staging") }) ?? candidates[0]
        case .devel:
            chosen = candidates.first(where: { $0.name.lowercased().contains("devel") }) ?? candidates[0]
        case .wine12RC, .all:
            chosen = candidates[0]
        }
        return GcenxReleaseAsset(
            name: chosen.name,
            browserDownloadUrl: chosen.browserDownloadURL,
            size: chosen.size
        )
    }

    private func fetchOptionalSha256Sidecar(
        forAssetName assetName: String,
        in assets: [ComponentReleaseAssetRecord]
    ) async -> String? {
        let layerCandidates = assets.map {
            LayerReleaseAssetCandidate(name: $0.name, downloadURL: $0.browserDownloadURL, size: $0.size)
        }
        guard let shaAsset = LayerCatalog.findSha256Asset(for: assetName, in: layerCandidates),
              let shaURL = URL(string: shaAsset.downloadURL) else {
            return nil
        }
        let proxy = await resolvePreferredProxyAsync()
        // Checksum sidecars are always fetched strictly from the official upstream origin.
        guard let data = try? await fetchDataWithProxyFallback(
            url: shaURL,
            preferredProxy: proxy,
            allowThirdPartyMirrors: false
        ), let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return LayerCatalog.parseSha256(from: text, expectedFilename: assetName)
    }
}
