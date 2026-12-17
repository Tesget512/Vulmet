import AppKit
import CryptoKit
import Foundation
import VulmetKit

// MARK: - Pure Swift Graphics Layer Management (AccelVK / vkd3d-proton / DXVK-Upstream / D3DMetal-x86)

struct LayerCurrentMetadata: Codable {
    let kind: String
    let version: String
    let path: String
    let sha256: String?
    let sourceUrl: String?
    let installedAt: Int

    enum CodingKeys: String, CodingKey {
        case kind, version, path, sha256
        case sourceUrl = "source_url"
        case installedAt = "installed_at"
    }
}

/// Result of a conditional HTTP GET supporting `ETag` / `If-None-Match` (`304 Not Modified`)
/// across both official GitHub API endpoints and CDN passthrough mirrors.
enum ConditionalHTTPFetchResult: Sendable {
    case notModified(etag: String?, sourceLabel: String, usedMirror: Bool)
    case modified(data: Data, etag: String?, sourceLabel: String, usedMirror: Bool)
}

@MainActor
extension BackendService {
    nonisolated static func scanGraphicsLayersNative(
        supportDir: URL,
        resolvedRuntimePath: String
    ) -> [GraphicsLayerStatus] {
        let fm = FileManager.default
        let layersRoot = supportDir.appendingPathComponent("Layers", isDirectory: true)

        func readCurrent(folder: String) -> LayerCurrentMetadata? {
            let file = layersRoot
                .appendingPathComponent(folder, isDirectory: true)
                .appendingPathComponent("current.json")
            guard let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode(LayerCurrentMetadata.self, from: data)
        }

        func findLatestSubdir(folder: String, validator: (URL) -> Bool) -> (URL, String)? {
            let base = layersRoot.appendingPathComponent(folder, isDirectory: true)
            if validator(base) {
                return (base, base.lastPathComponent)
            }
            guard let entries = try? fm.contentsOfDirectory(
                at: base,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                return nil
            }
            let sorted = entries.sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }
            for entry in sorted where validator(entry) {
                return (entry, entry.lastPathComponent)
            }
            return nil
        }

        func buildLayer(_ kind: ManagedLayerKind, validator: (URL) -> Bool, i386Check: (URL) -> Bool = { _ in false }) -> GraphicsLayerStatus {
            if let meta = readCurrent(folder: kind.storageFolderName) {
                let dir = URL(fileURLWithPath: meta.path, isDirectory: true)
                if validator(dir) {
                    return GraphicsLayerStatus(
                        kind: kind.rawValue,
                        label: kind.displayLabel,
                        repo: kind.githubRepo,
                        path: dir.path,
                        installed: true,
                        builtin: false,
                        version: meta.version,
                        installedAt: meta.installedAt,
                        sourceUrl: meta.sourceUrl,
                        hasI386: i386Check(dir),
                        errors: []
                    )
                }
            }
            if let (dir, ver) = findLatestSubdir(folder: kind.storageFolderName, validator: validator) {
                return GraphicsLayerStatus(
                    kind: kind.rawValue,
                    label: kind.displayLabel,
                    repo: kind.githubRepo,
                    path: dir.path,
                    installed: true,
                    builtin: false,
                    version: ver,
                    installedAt: nil,
                    sourceUrl: nil,
                    hasI386: i386Check(dir),
                    errors: []
                )
            }
            return GraphicsLayerStatus(
                kind: kind.rawValue,
                label: kind.displayLabel,
                repo: kind.githubRepo,
                path: nil,
                installed: false,
                builtin: false,
                version: nil,
                installedAt: nil,
                sourceUrl: nil,
                hasI386: false,
                errors: []
            )
        }

        let accelvk = buildLayer(.accelvk, validator: { dir in
            fm.fileExists(atPath: dir.appendingPathComponent("libvulkan.1.dylib").path)
                && fm.fileExists(atPath: dir.appendingPathComponent("libvulkan_radeon.dylib").path)
                && fm.fileExists(atPath: dir.appendingPathComponent("accelvk_icd.json").path)
        })

        let vkd3d = buildLayer(.vkd3dProton, validator: { dir in
            fm.fileExists(atPath: dir.appendingPathComponent("x64/d3d12.dll").path)
                && fm.fileExists(atPath: dir.appendingPathComponent("x64/d3d12core.dll").path)
        }, i386Check: { dir in
            fm.fileExists(atPath: dir.appendingPathComponent("x86/d3d12.dll").path)
        })

        let dxvkUpstream = buildLayer(.dxvkUpstream, validator: { dir in
            fm.fileExists(atPath: dir.appendingPathComponent("x64/d3d11.dll").path)
                && fm.fileExists(atPath: dir.appendingPathComponent("x64/dxgi.dll").path)
        }, i386Check: { dir in
            fm.fileExists(atPath: dir.appendingPathComponent("x32/d3d11.dll").path)
        })

        let d3dMeta = readCurrent(folder: ManagedLayerKind.d3dmetal.storageFolderName)
        let d3dInstalled = !resolvedRuntimePath.isEmpty
            && fm.fileExists(atPath: URL(fileURLWithPath: resolvedRuntimePath).appendingPathComponent("x86_64-windows/d3d12.dll").path)
            && fm.fileExists(atPath: URL(fileURLWithPath: resolvedRuntimePath).appendingPathComponent("x86_64-unix/winemetal.so").path)
        let d3dMetal = GraphicsLayerStatus(
            kind: ManagedLayerKind.d3dmetal.rawValue,
            label: ManagedLayerKind.d3dmetal.displayLabel,
            repo: ManagedLayerKind.d3dmetal.githubRepo,
            path: d3dInstalled ? resolvedRuntimePath : nil,
            installed: d3dInstalled,
            builtin: false,
            version: d3dMeta?.version,
            installedAt: d3dMeta?.installedAt,
            sourceUrl: d3dMeta?.sourceUrl,
            hasI386: false,
            errors: []
        )

        let legacyDXVK = buildLayer(.dxvk, validator: { dir in
            fm.fileExists(atPath: dir.appendingPathComponent("x64/d3d11.dll").path)
                || fm.fileExists(atPath: dir.appendingPathComponent("x86_64-windows/d3d11.dll").path)
        }, i386Check: { dir in
            fm.fileExists(atPath: dir.appendingPathComponent("x32/d3d11.dll").path)
                || fm.fileExists(atPath: dir.appendingPathComponent("i386-windows/d3d11.dll").path)
        })

        let legacyDXMT = buildLayer(.dxmt, validator: { dir in
            fm.fileExists(atPath: dir.appendingPathComponent("x86_64-windows/d3d11.dll").path)
                || fm.fileExists(atPath: dir.appendingPathComponent("x64/d3d11.dll").path)
        }, i386Check: { dir in
            fm.fileExists(atPath: dir.appendingPathComponent("i386-windows/d3d11.dll").path)
        })

        let managedNVKRoot = layersRoot.appendingPathComponent(NVIDIANVKPaths.managedLayerFolderName, isDirectory: true)
        let hwReport = HardwareProbe.probeSystem()
        let nvkInspect = NVIDIANVKProviderInspector.inspect(
            managedLayerRoot: managedNVKRoot,
            driverDetection: hwReport.nvidia
        )
        var nvkErrors: [String] = []
        switch nvkInspect.readiness {
        case .ready, .providerMissing:
            break
        case .driverNotLoaded:
            nvkErrors.append("NVIDIA driver kext (NVAccel/NVRM) is not loaded in IORegistry.")
        case .providerIncomplete(let missing):
            nvkErrors.append("Missing NVK provider files: \(missing.joined(separator: ", "))")
        }
        let nvidiaNVKLayer = GraphicsLayerStatus(
            kind: ManagedLayerKind.nvidiaNVK.rawValue,
            label: ManagedLayerKind.nvidiaNVK.displayLabel,
            repo: ManagedLayerKind.nvidiaNVK.githubRepo,
            path: nvkInspect.rootPath,
            installed: nvkInspect.isUsableForLaunch,
            builtin: false,
            version: nvkInspect.version,
            installedAt: nil,
            sourceUrl: NVIDIANVKPaths.upstreamReleasesURL,
            hasI386: nvkInspect.has32BitDXVK,
            errors: nvkErrors
        )

        return [accelvk, nvidiaNVKLayer, vkd3d, dxvkUpstream, d3dMetal, legacyDXVK, legacyDXMT]
    }

    func refreshNVIDIANVKStatus() async {
        let supportDir = vulmetSupportDir
        let prevTag = nvkInspection.latestUpstreamTag
        let probed = await Task.detached(priority: .userInitiated) {
            let report = HardwareProbe.probeSystem()
            let preferredVendor = HardwareProbe.preferredDiscreteGPUVendor(
                gpus: report.gpus,
                rdna: report.rdna,
                nvidia: report.nvidia
            )
            let managedNVKRoot = supportDir
                .appendingPathComponent("Layers", isDirectory: true)
                .appendingPathComponent(NVIDIANVKPaths.managedLayerFolderName, isDirectory: true)
            let inspection = NVIDIANVKProviderInspector.inspect(
                managedLayerRoot: managedNVKRoot,
                driverDetection: report.nvidia,
                latestUpstreamTag: prevTag
            )
            return (report.rdna, report.nvidia, inspection, preferredVendor)
        }.value
        rdnaDetection = probed.0
        nvidiaDetection = probed.1
        nvkInspection = probed.2
        preferredDiscreteGPUVendor = probed.3
    }

    func installedLayerPath(for kind: ManagedLayerKind) -> String? {
        graphicsLayers.first(where: { $0.kind == kind.rawValue && $0.installed })?.path
    }

    // MARK: - GitHub Releases Fetching (Pure Swift URLSession with Proxy Fallback)

    func fetchGitHubReleasesNative(repo: String, perPage: Int = 8) async throws -> [GcenxRelease] {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=\(perPage)") else {
            throw NSError(domain: "VulmetGitHub", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid GitHub repo URL"])
        }
        let proxy = await resolvePreferredProxyAsync()
        let data = try await fetchDataWithProxyFallback(
            url: url,
            preferredProxy: proxy,
            allowMetadataMirrorFallback: true
        )
        return try JSONDecoder().decode([GcenxRelease].self, from: data)
    }

    func fetchDataWithProxyFallback(
        url: URL,
        preferredProxy: (url: String, host: String, port: Int)?,
        allowThirdPartyMirrors: Bool = true,
        allowMetadataMirrorFallback: Bool = false
    ) async throws -> Data {
        let result = try await fetchConditionalDataWithProxyFallback(
            url: url,
            preferredProxy: preferredProxy,
            ifNoneMatch: nil,
            allowThirdPartyMirrors: allowThirdPartyMirrors,
            allowMetadataMirrorFallback: allowMetadataMirrorFallback
        )
        switch result {
        case .modified(let data, _, _, _):
            return data
        case .notModified:
            throw NSError(
                domain: "VulmetHTTP",
                code: 304,
                userInfo: [NSLocalizedDescriptionKey: "HTTP 304 without cached payload"]
            )
        }
    }

    /// Fetches `url` through Vulmet's unified proxy + GitHub CDN mirror fallback chain with
    /// optional `If-None-Match` conditional validation.
    ///
    /// - When `ifNoneMatch` is provided and upstream/mirror responds with `304 Not Modified`,
    ///   returns `.notModified` (zero GitHub API quota consumed).
    /// - When a CDN mirror omits or ignores `ETag`, returns `.modified` with `etag == nil` so
    ///   callers smoothly fall back to time-throttled local caching.
    func fetchConditionalDataWithProxyFallback(
        url: URL,
        preferredProxy: (url: String, host: String, port: Int)?,
        ifNoneMatch: String? = nil,
        allowThirdPartyMirrors: Bool = true,
        allowMetadataMirrorFallback: Bool = false
    ) async throws -> ConditionalHTTPFetchResult {
        let systemProxy = await resolveSystemProxyAsync()
        let hasSystemProxy = systemProxy.isEnabled || preferredProxy != nil
        let trimmedETag = ifNoneMatch?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveIfNoneMatch = (trimmedETag?.isEmpty == false) ? trimmedETag : nil

        func makeSession(mode: URLSessionProxyMode, timeout: TimeInterval) -> URLSession {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = timeout
            cfg.timeoutIntervalForResource = 60
            DownloadSourceResolver.applyNoCachePolicy(to: cfg)
            cfg.httpAdditionalHeaders = [
                "Accept": "application/vnd.github+json",
                "User-Agent": "Vulmet/0.5.4",
            ]
            switch mode {
            case .system:
                break
            case .direct:
                cfg.connectionProxyDictionary = [:]
            case .explicit(let config):
                cfg.connectionProxyDictionary = config.urlSessionProxyDictionary() ?? [:]
            }
            return URLSession(configuration: cfg)
        }

        func fetchOnce(
            candidate: DownloadSourceCandidate,
            mode: URLSessionProxyMode,
            timeout: TimeInterval
        ) async throws -> ConditionalHTTPFetchResult {
            let session = makeSession(mode: mode, timeout: timeout)
            defer { session.invalidateAndCancel() }
            var headers: [String: String] = [
                "Accept": "application/vnd.github+json",
                "User-Agent": "Vulmet/0.5.4",
            ]
            if let effectiveIfNoneMatch {
                headers["If-None-Match"] = effectiveIfNoneMatch
            }
            let request = DownloadSourceResolver.makeNoCacheURLRequest(
                url: candidate.url,
                timeout: timeout,
                additionalHeaders: headers
            )
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .modified(
                    data: data,
                    etag: nil,
                    sourceLabel: candidate.label,
                    usedMirror: candidate.isMirror
                )
            }
            let responseETag = http.value(forHTTPHeaderField: "ETag")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedETag = (responseETag?.isEmpty == false) ? responseETag : nil

            if http.statusCode == 304 && effectiveIfNoneMatch != nil {
                return .notModified(
                    etag: normalizedETag,
                    sourceLabel: candidate.label,
                    usedMirror: candidate.isMirror
                )
            }
            if !(200...299).contains(http.statusCode) {
                throw NSError(
                    domain: "VulmetHTTP",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]
                )
            }
            if allowMetadataMirrorFallback && DownloadSourceResolver.isMirrorableGitHubAPIURL(url) {
                let trimmed = data.drop(while: { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D })
                guard trimmed.first == UInt8(ascii: "[") || trimmed.first == UInt8(ascii: "{") else {
                    throw NSError(
                        domain: "VulmetHTTP",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "返回内容非有效 GitHub JSON 响应"]
                    )
                }
            }
            return .modified(
                data: data,
                etag: normalizedETag,
                sourceLabel: candidate.label,
                usedMirror: candidate.isMirror
            )
        }

        let candidates: [DownloadSourceCandidate]
        if allowMetadataMirrorFallback && DownloadSourceResolver.isMirrorableGitHubAPIURL(url) {
            candidates = DownloadSourceResolver.metadataCandidateURLs(
                for: url,
                preferOfficialFirst: true
            )
        } else {
            candidates = DownloadSourceResolver.candidateURLs(
                for: url,
                preferMirrorsFirst: !hasSystemProxy,
                allowThirdPartyMirrors: allowThirdPartyMirrors
            )
        }
        var lastError: Error?
        for (idx, candidate) in candidates.enumerated() {
            let isLast = idx == candidates.count - 1
            let timeout: TimeInterval = (candidates.count > 1 && !isLast) ? 10 : 15
            let modes: [URLSessionProxyMode]
            if candidate.isMirror {
                modes = hasSystemProxy ? [.direct, .system] : [.direct]
            } else {
                modes = hasSystemProxy ? [.system, .direct] : [.direct]
            }
            for mode in modes {
                do {
                    return try await fetchOnce(candidate: candidate, mode: mode, timeout: timeout)
                } catch {
                    lastError = error
                }
            }
        }
        throw lastError ?? NSError(
            domain: "VulmetHTTP",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "请求失败：\(url.absoluteString)"]
        )
    }

    func scheduleAutomaticUpdateCheckIfNeeded() {
        guard !didScheduleAutoUpdateCheck else { return }
        didScheduleAutoUpdateCheck = true
        let defaults = UserDefaults.standard
        let enabled = AppUpdateChecker.isAutoCheckEnabled(in: defaults)
        let lastChecked = AppUpdateChecker.lastCheckDate(in: defaults)
        guard AppUpdateChecker.shouldPerformAutomaticCheck(
            autoCheckEnabled: enabled,
            lastCheckedAt: lastChecked
        ) else {
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self else { return }
            // Re-check preference right before executing in case user toggled it off.
            guard AppUpdateChecker.isAutoCheckEnabled(in: UserDefaults.standard) else { return }
            await self.checkForAppUpdates(silent: true)
        }
    }

    func checkForAppUpdates(silent: Bool = false) async {
        if case .checking = appUpdateStatus { return }
        let current = AppUpdateChecker.currentAppVersion()
        let previousStatus = appUpdateStatus
        if !silent {
            appUpdateStatus = .checking
        }
        do {
            let proxy = await resolvePreferredProxyAsync()
            let data = try await fetchDataWithProxyFallback(
                url: AppUpdateChecker.apiURL,
                preferredProxy: proxy,
                allowMetadataMirrorFallback: true
            )
            let releases = try AppUpdateChecker.parseReleasesJSON(data)
            let evaluated = AppUpdateChecker.evaluate(currentVersion: current, releases: releases)
            AppUpdateChecker.recordLastCheckDate(Date(), in: UserDefaults.standard)
            if silent {
                switch evaluated {
                case .updateAvailable:
                    appUpdateStatus = evaluated
                case .upToDate, .noReleasesYet:
                    if case .idle = previousStatus {
                        appUpdateStatus = evaluated
                    }
                default:
                    break
                }
            } else {
                appUpdateStatus = evaluated
            }
        } catch {
            if silent {
                appendConsole("[updater] silent update check skipped due to error: \(error.localizedDescription)")
            } else {
                appUpdateStatus = .failed(
                    currentVersion: current,
                    message: error.localizedDescription,
                    releasesPageURL: AppUpdateChecker.releasesPageURL
                )
            }
        }
    }

    /// Downloads the announced `.zip` release through the non-caching GitHub acceleration pipeline,
    /// strictly verifies its official `.sha256` sidecar, extracts into an isolated temporary folder,
    /// and validates `CFBundleIdentifier == org.vulmet.app` plus `codesign --verify --deep --strict`.
    @discardableResult
    func downloadAndPrepareAppUpdate() async -> Bool {
        guard !appUpdateInstallState.isBusy else { return false }
        guard case let .updateAvailable(_, latestVersion, _, downloadURL, _, sha256URL, assetName, assetSize) = appUpdateStatus,
              let archiveURL = downloadURL,
              let sidecarURL = sha256URL else {
            return false
        }

        let resolvedAssetName = assetName ?? archiveURL.lastPathComponent
        guard resolvedAssetName.lowercased().hasSuffix(".zip") else {
            appUpdateInstallState = .failed(
                version: latestVersion,
                message: "当前发布包不是 .zip 格式，请通过「查看发布页」手动下载。"
            )
            return false
        }

        appUpdateInstallState = .downloading(version: latestVersion)
        downloadProgressStore.updateAppUpdateProgress(
            progress: 0.0,
            downloadedBytes: 0,
            expectedBytes: assetSize ?? 0,
            phase: "downloading",
            statusText: "正在准备下载更新…",
            sourceLabel: "github.com",
            force: true
        )
        let operationID = operations.start(
            kind: .engineInstall,
            title: "更新 Vulmet \(latestVersion)",
            phase: "准备下载更新…",
            detail: resolvedAssetName,
            cancellable: true
        )

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-self-update-\(UUID().uuidString)", isDirectory: true)
        let zipFileURL = stagingRoot.appendingPathComponent(resolvedAssetName)
        let extractDir = stagingRoot.appendingPathComponent("extracted", isDirectory: true)

        func failUpdate(_ message: String) -> Bool {
            Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: stagingRoot)
            }
            appUpdateInstallState = .failed(version: latestVersion, message: message)
            downloadProgressStore.resetAppUpdateProgress()
            operations.fail(id: operationID, error: message)
            return false
        }

        do {
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            }.value
        } catch {
            return failUpdate("无法创建更新临时目录：\(error.localizedDescription)")
        }

        let preferredProxy = await resolvePreferredProxyAsync()
        let expectedSha256: String
        do {
            // Trust anchor: always fetch `.sha256` sidecar from official GitHub origin only.
            let sidecarData = try await fetchDataWithProxyFallback(
                url: sidecarURL,
                preferredProxy: preferredProxy,
                allowThirdPartyMirrors: false,
                allowMetadataMirrorFallback: false
            )
            guard let sidecarText = String(data: sidecarData, encoding: .utf8),
                  let parsed = LayerCatalog.parseSha256(from: sidecarText, expectedFilename: resolvedAssetName) else {
                throw DownloadChecksumError.sidecarParseFailed(url: sidecarURL.absoluteString, filename: resolvedAssetName)
            }
            expectedSha256 = parsed
        } catch {
            return failUpdate("获取官方 SHA-256 校验文件失败：\(error.localizedDescription)")
        }

        let speedTracker = DownloadSpeedTracker()
        let throttle = ProgressThrottle(interval: 0.1)
        let progressHandler: @Sendable (Int64, Int64) -> Void = { [weak self] written, total in
            let isComplete = total > 0 && written >= total
            guard throttle.shouldEmit(force: isComplete) else { return }
            let speed = speedTracker.record(totalBytesWritten: written)
            let formatted = NativeRuntimeInstaller.formatDownloadProgress(
                label: "Vulmet \(latestVersion)",
                writtenBytes: written,
                totalBytes: total,
                bytesPerSecond: speed
            )
            DispatchQueue.main.async {
                guard let self else { return }
                let frac = total > 0 ? min(1.0, max(0.0, Double(written) / Double(total))) : 0.0
                let overall = frac * 0.85
                self.downloadProgressStore.updateAppUpdateProgress(
                    progress: overall,
                    downloadedBytes: written,
                    expectedBytes: total,
                    phase: "downloading",
                    statusText: formatted,
                    force: isComplete
                )
                self.operations.update(
                    id: operationID,
                    phase: "下载更新 \(Int(frac * 100))%",
                    detail: formatted,
                    progress: overall
                )
            }
        }
        let onSourceChanged: @Sendable (DownloadSourceCandidate) -> Void = { [weak self] candidate in
            DispatchQueue.main.async {
                guard let self else { return }
                let sourceText = candidate.label
                self.downloadProgressStore.updateAppUpdateProgress(
                    phase: "downloading",
                    sourceLabel: sourceText,
                    force: true
                )
            }
        }

        let verifiedSha: String
        do {
            verifiedSha = try await downloadArchiveWithFallback(
                url: archiveURL,
                to: zipFileURL,
                expectedHint: assetSize ?? 0,
                preferredProxy: preferredProxy,
                progressBase: 0.0,
                progressSpan: 0.85,
                label: "Vulmet \(latestVersion)",
                operationID: operationID,
                expectedSha256: expectedSha256,
                requireSha256: true,
                customProgress: progressHandler,
                onSourceChanged: onSourceChanged
            )
        } catch {
            if cancelledOperationIDs.contains(operationID) {
                Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: stagingRoot)
                }
                appUpdateInstallState = .idle
                downloadProgressStore.resetAppUpdateProgress()
                return false
            }
            return failUpdate("下载更新包失败：\(error.localizedDescription)")
        }

        appUpdateInstallState = .verifying(version: latestVersion)
        downloadProgressStore.updateAppUpdateProgress(
            progress: 0.90,
            phase: "verifying",
            statusText: "正在解压并校验更新…",
            force: true
        )
        operations.update(id: operationID, phase: "解压与校验", detail: resolvedAssetName, progress: 0.90)

        let extractRes = await runExecutableDirect(
            path: "/usr/bin/ditto",
            arguments: ["-x", "-k", zipFileURL.path, extractDir.path]
        )
        guard extractRes.exitCode == 0 else {
            return failUpdate("解压更新包失败：\(extractRes.stderr)")
        }

        let validatedResult: Result<ValidatedAppBundleInfo, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let appURL = try AppUpdateInstaller.findSingleAppBundle(in: extractDir)
                let info = try AppUpdateInstaller.validateExtractedAppBundle(
                    at: appURL,
                    expectedBundleID: AppUpdateInstaller.expectedBundleIdentifier
                )
                return .success(info)
            } catch {
                return .failure(error)
            }
        }.value

        switch validatedResult {
        case .success(let info):
            await stripQuarantineAttribute(at: info.appURL)
            downloadProgressStore.updateAppUpdateProgress(
                progress: 1.0,
                phase: "ready",
                statusText: "更新已就绪，点击「立即安装并重启」应用",
                force: true
            )
            appUpdateInstallState = .readyToInstall(
                version: latestVersion,
                stagedAppPath: info.appURL.path,
                stagingRootPath: stagingRoot.path,
                sha256: verifiedSha
            )
            finishOperation(
                id: operationID,
                phase: "更新包已就绪",
                detail: "Vulmet \(latestVersion) (\(info.bundleIdentifier))",
                autoDismissDelay: 2.0
            )
            appendConsole("[updater] staged verified Vulmet \(latestVersion) at \(info.appURL.path) (sha256: \(verifiedSha.prefix(16))…)")
            return true
        case .failure(let error):
            return failUpdate(error.localizedDescription)
        }
    }

    /// Spawns a detached atomic-replacement & relaunch script for `/Applications/Vulmet.app`
    /// and terminates the running instance cleanly so zero duplicate `.app` bundles remain.
    func installPreparedAppUpdateAndRelaunch() {
        guard case let .readyToInstall(version, stagedAppPath, stagingRootPath, _) = appUpdateInstallState else {
            return
        }
        let stagedAppURL = URL(fileURLWithPath: stagedAppPath, isDirectory: true)
        let stagingRootURL = URL(fileURLWithPath: stagingRootPath, isDirectory: true)
        let targetAppURL = AppUpdateInstaller.canonicalAppURL
        let targetParent = targetAppURL.deletingLastPathComponent().path

        guard FileManager.default.fileExists(atPath: stagedAppURL.path) else {
            appUpdateInstallState = .failed(version: version, message: "暂存更新包已失效，请重新下载。")
            return
        }
        guard FileManager.default.isWritableFile(atPath: targetParent) else {
            appUpdateInstallState = .failed(
                version: version,
                message: AppUpdateInstallError.targetNotWritable(targetParent).localizedDescription
            )
            return
        }

        appUpdateInstallState = .installing(version: version)
        let scriptBody = AppUpdateInstaller.buildPostExitInstallScript(
            stagedAppURL: stagedAppURL,
            targetAppURL: targetAppURL,
            stagingRootURL: stagingRootURL,
            waitForPID: ProcessInfo.processInfo.processIdentifier
        )
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-apply-update-\(UUID().uuidString).sh")
        do {
            try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = ["-c", "\"$1\"; rm -f \"$1\"", "--", scriptURL.path]
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try proc.run()
            appendConsole("[updater] launched atomic update helper for Vulmet \(version); terminating current app for relaunch")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                NSApplication.shared.terminate(nil)
            }
        } catch {
            try? FileManager.default.removeItem(at: scriptURL)
            appUpdateInstallState = .failed(
                version: version,
                message: "无法启动安装助手：\(error.localizedDescription)"
            )
        }
    }

    func fetchManagedLayerReleases(kind: ManagedLayerKind) async {
        isFetchingLayerReleases = true
        defer { isFetchingLayerReleases = false }
        lastError = nil
        do {
            let releases = try await fetchGitHubReleasesNative(repo: kind.githubRepo, perPage: 8)
            let filtered = releases.compactMap { rel -> GcenxRelease? in
                let matched = rel.assets.filter { asset in
                    let low = asset.name.lowercased()
                    return LayerCatalog.matchesArchiveAsset(kind: kind, assetName: asset.name)
                        || low.hasSuffix(".sha256")
                        || low.hasSuffix(".sha256sum")
                        || low == "sha256sums"
                        || low == "sha256sums.txt"
                }
                let hasPrimary = matched.contains { LayerCatalog.matchesArchiveAsset(kind: kind, assetName: $0.name) }
                guard hasPrimary else { return nil }
                return GcenxRelease(
                    tagName: rel.tagName,
                    name: rel.name,
                    prerelease: rel.prerelease,
                    publishedAt: rel.publishedAt,
                    assets: matched
                )
            }
            switch kind {
            case .accelvk: accelvkReleases = filtered
            case .nvidiaNVK:
                nvkReleases = filtered
                nvkInspection = nvkInspection.withLatestUpstreamTag(filtered.first?.tagName)
            case .vkd3dProton: vkd3dReleases = filtered
            case .dxvkUpstream: dxvkUpstreamReleases = filtered
            case .d3dmetal: d3dMetalReleases = filtered
            case .dxvk: dxvkReleases = filtered
            case .dxmt: dxmtReleases = filtered
            }
        } catch {
            lastError = "获取 \(kind.displayLabel) Releases 失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Background Download, SHA-256 Verification & Extraction

    func installManagedLayer(
        kind: ManagedLayerKind,
        release: GcenxRelease,
        stepPrefix: String = "",
        progressBase: Double = 0.0,
        progressSpan: Double = 1.0,
        existingOperationID: UUID? = nil
    ) async -> Bool {
        let candidates = release.assets.map {
            LayerReleaseAssetCandidate(name: $0.name, downloadURL: $0.browserDownloadUrl, size: $0.size)
        }
        guard let primary = LayerCatalog.findPrimaryAsset(kind: kind, in: candidates),
              let archiveURL = URL(string: primary.downloadURL) else {
            lastError = "\(kind.displayLabel) \(release.tagName) 中未找到匹配的安装包。"
            return false
        }
        let shaAsset = LayerCatalog.findSha256Asset(for: primary.name, in: candidates)

        let ownsOp = existingOperationID == nil
        let opID: UUID
        if let existingOperationID {
            opID = existingOperationID
        } else {
            isInstallingLayer = true
            activeLayerKind = kind.rawValue
            lastError = nil
            opID = operations.start(
                kind: .graphicsLayer,
                title: "安装 \(kind.displayLabel) \(release.tagName)",
                phase: "\(stepPrefix)准备下载…",
                detail: primary.name,
                cancellable: true
            )
            activeDownloadOperationID = opID
        }
        defer {
            if ownsOp {
                isInstallingLayer = false
                activeLayerKind = ""
                downloadProgressStore.resetLayerProgress()
                activeDownloadOperationID = nil
            }
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vulmet-layer-\(UUID().uuidString)", isDirectory: true)
        await Task.detached(priority: .userInitiated) {
            try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        }.value
        defer {
            Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: tmpDir)
            }
        }

        let tmpArchive = tmpDir.appendingPathComponent(primary.name)
        let preferredProxy = await resolvePreferredProxyAsync()
        let prefixLabel = stepPrefix.isEmpty ? "" : "\(stepPrefix) "

        // Pre-fetch sidecar SHA-256 strictly from the official upstream origin (never third-party mirrors).
        // Fail closed when a release publishes a checksum asset and fetching/parsing it fails.
        var expectedSha256: String? = nil
        if let shaAsset {
            guard let shaURL = URL(string: shaAsset.downloadURL) else {
                let msg = "无效的 \(kind.displayLabel) SHA-256 校验文件地址：\(shaAsset.downloadURL)"
                lastError = msg
                if ownsOp { operations.fail(id: opID, error: msg) }
                return false
            }
            let shaData: Data
            do {
                shaData = try await fetchDataWithProxyFallback(
                    url: shaURL,
                    preferredProxy: preferredProxy,
                    allowThirdPartyMirrors: false
                )
            } catch {
                if cancelledOperationIDs.contains(opID) { return false }
                let msg = "获取 \(kind.displayLabel) 官方 SHA-256 校验文件失败，已中止安装：\(error.localizedDescription)"
                lastError = msg
                if ownsOp { operations.fail(id: opID, error: msg) }
                return false
            }
            guard let shaText = String(data: shaData, encoding: .utf8),
                  let parsedHash = LayerCatalog.parseSha256(from: shaText, expectedFilename: primary.name) else {
                let msg = "无法从 \(shaAsset.name) 解析 \(primary.name) 的有效 SHA-256 校验值，已中止安装。"
                lastError = msg
                if ownsOp { operations.fail(id: opID, error: msg) }
                return false
            }
            expectedSha256 = parsedHash
        }

        // Stage 1: Download archive (0% -> 75% of span)
        let dlSpan = progressSpan * 0.75
        downloadProgressStore.updateLayerProgress(
            phase: "downloading",
            progress: progressBase,
            statusText: "\(prefixLabel)下载中 0% · \(primary.name)",
            force: true
        )
        operations.update(id: opID, phase: "\(prefixLabel)下载中…", detail: primary.name, progress: progressBase)

        let throttle = ProgressThrottle(interval: 0.1)
        let progressHandler: @Sendable (Int64, Int64) -> Void = { [weak self] written, total in
            let isComplete = total > 0 && written >= total
            guard throttle.shouldEmit(force: isComplete) else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                let frac = total > 0 ? min(1.0, max(0.0, Double(written) / Double(total))) : 0.0
                let pct = Int(frac * 100.0)
                let overall = min(1.0, progressBase + frac * dlSpan)
                let wStr = formatByteCount(UInt64(max(0, written)))
                let tStr = total > 0 ? formatByteCount(UInt64(total)) : "?"
                let statusText = "\(prefixLabel)下载中 \(pct)% · \(wStr) / \(tStr)"
                self.downloadProgressStore.updateLayerProgress(
                    progress: overall,
                    statusText: statusText,
                    force: isComplete
                )
                self.operations.update(
                    id: opID,
                    phase: "\(prefixLabel)下载中 \(pct)%",
                    detail: "\(primary.name) (\(wStr) / \(tStr))",
                    progress: overall
                )
            }
        }

        let actualSha: String
        do {
            actualSha = try await downloadArchiveWithFallback(
                url: archiveURL,
                to: tmpArchive,
                expectedHint: Int64(primary.size),
                preferredProxy: preferredProxy,
                progressBase: progressBase,
                progressSpan: dlSpan,
                label: "\(kind.displayLabel) \(release.tagName)",
                operationID: opID,
                expectedSha256: expectedSha256,
                requireSha256: shaAsset != nil,
                customProgress: progressHandler
            )
        } catch {
            if cancelledOperationIDs.contains(opID) { return false }
            let msg = "下载 \(kind.displayLabel) 失败：\(error.localizedDescription)"
            lastError = msg
            if ownsOp { operations.fail(id: opID, error: msg) }
            return false
        }

        // Stage 2: Confirm verified SHA-256 returned by the single-pass download verifier (75% -> 85% of span)
        downloadProgressStore.updateLayerProgress(
            phase: "verifying",
            progress: progressBase + progressSpan * 0.78,
            statusText: "\(prefixLabel)校验 SHA-256…",
            force: true
        )
        operations.update(
            id: opID,
            phase: "\(prefixLabel)校验 SHA-256…",
            detail: primary.name,
            progress: progressBase + progressSpan * 0.78
        )

        if let expectedSha256, actualSha.lowercased() != expectedSha256.lowercased() {
            await Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: tmpArchive)
            }.value
            let msg = "\(kind.displayLabel) SHA-256 校验不匹配！期望 \(expectedSha256.prefix(12))…，实际 \(actualSha.prefix(12))…"
            lastError = msg
            if ownsOp { operations.fail(id: opID, error: msg) }
            return false
        }

        // Stage 3: Extract & Install off @MainActor (85% -> 100% of span)
        downloadProgressStore.updateLayerProgress(
            phase: "extracting",
            progress: progressBase + progressSpan * 0.86,
            statusText: "\(prefixLabel)正在解压安装…",
            force: true
        )
        operations.update(
            id: opID,
            phase: "\(prefixLabel)正在解压安装…",
            detail: primary.name,
            progress: progressBase + progressSpan * 0.86
        )

        let supportDir = vulmetSupportDir
        let tagName = release.tagName
        let sourceURLString = primary.downloadURL
        let installResult: Result<String, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let installedPath = try Self.extractAndInstallLayerSync(
                    kind: kind,
                    archiveURL: tmpArchive,
                    version: tagName,
                    sha256: actualSha,
                    sourceURL: sourceURLString,
                    supportDir: supportDir
                )
                return .success(installedPath)
            } catch {
                return .failure(error)
            }
        }.value

        switch installResult {
        case .success:
            downloadProgressStore.updateLayerProgress(
                progress: progressBase + progressSpan,
                statusText: "\(prefixLabel)完成",
                force: true
            )
            if kind == .d3dmetal {
                await discoverPathsAsync()
            }
            if ownsOp {
                await refreshLayers()
                completeOperationWithAutoDismiss(id: opID)
            }
            return true
        case .failure(let err):
            let msg = "解压安装 \(kind.displayLabel) 失败：\(err.localizedDescription)"
            lastError = msg
            if ownsOp { operations.fail(id: opID, error: msg) }
            return false
        }
    }

    func installAccelVKBundle() async -> Bool {
        guard !isInstallingLayer else { return false }
        isInstallingLayer = true
        activeLayerKind = "accelvk-bundle"
        lastError = nil
        let opID = operations.start(
            kind: .graphicsLayer,
            title: "一键安装 AccelVK 三件套",
            phase: "[1/3] 获取最新版本信息…",
            detail: "AccelVK + vkd3d-proton + DXVK",
            cancellable: true
        )
        activeDownloadOperationID = opID
        defer {
            isInstallingLayer = false
            activeLayerKind = ""
            downloadProgressStore.resetLayerProgress()
            activeDownloadOperationID = nil
        }

        let steps: [(ManagedLayerKind, String, Double, Double)] = [
            (.accelvk, "[1/3] AccelVK", 0.0, 0.34),
            (.vkd3dProton, "[2/3] vkd3d-proton", 0.34, 0.33),
            (.dxvkUpstream, "[3/3] DXVK", 0.67, 0.33),
        ]

        for (kind, stepLabel, base, span) in steps {
            if cancelledOperationIDs.contains(opID) { return false }
            if kind == .vkd3dProton,
               let bundled = VKD3DProtonPatchInspector.locateBundledPatchedArchive(bundleResourceURL: Bundle.main.resourceURL) {
                downloadProgressStore.updateLayerProgress(
                    phase: "extracting",
                    progress: base + span * 0.4,
                    statusText: "\(stepLabel) 安装内置补丁版 \(bundled.version)…",
                    force: true
                )
                operations.update(
                    id: opID,
                    phase: "\(stepLabel) 安装内置补丁版 \(bundled.version)…",
                    detail: bundled.url.lastPathComponent,
                    progress: base + span * 0.4
                )
                let supportDir = vulmetSupportDir
                let bundledResult: Result<String, Error> = await Task.detached(priority: .userInitiated) {
                    do {
                        let sha = try Self.computeFileSHA256(at: bundled.url)
                        let path = try Self.extractAndInstallLayerSync(
                            kind: .vkd3dProton,
                            archiveURL: bundled.url,
                            version: bundled.version,
                            sha256: sha,
                            sourceURL: "bundled://vulmet/vkd3d-proton/\(bundled.version)",
                            supportDir: supportDir
                        )
                        return .success(path)
                    } catch {
                        return .failure(error)
                    }
                }.value
                switch bundledResult {
                case .success:
                    downloadProgressStore.updateLayerProgress(
                        progress: base + span,
                        statusText: "\(stepLabel) 完成",
                        force: true
                    )
                    continue
                case .failure(let err):
                    let msg = "\(stepLabel) 安装内置补丁版失败：\(err.localizedDescription)"
                    lastError = msg
                    operations.fail(id: opID, error: msg)
                    return false
                }
            }
            downloadProgressStore.updateLayerProgress(
                progress: base,
                statusText: "\(stepLabel) 获取 Release…",
                force: true
            )
            operations.update(id: opID, phase: "\(stepLabel) 获取 Release…", progress: base)
            let releases: [GcenxRelease]
            do {
                releases = try await fetchGitHubReleasesNative(repo: kind.githubRepo, perPage: 6)
            } catch {
                let msg = "\(stepLabel) 获取 Release 失败：\(error.localizedDescription)"
                lastError = msg
                operations.fail(id: opID, error: msg)
                return false
            }
            guard let latest = releases.first(where: { rel in
                rel.assets.contains { LayerCatalog.matchesArchiveAsset(kind: kind, assetName: $0.name) }
            }) else {
                let msg = "\(stepLabel) 未找到兼容的 Release 资产。"
                lastError = msg
                operations.fail(id: opID, error: msg)
                return false
            }
            let ok = await installManagedLayer(
                kind: kind,
                release: latest,
                stepPrefix: stepLabel,
                progressBase: base,
                progressSpan: span,
                existingOperationID: opID
            )
            if !ok {
                if !cancelledOperationIDs.contains(opID) {
                    operations.fail(id: opID, error: lastError ?? "\(stepLabel) 安装失败")
                }
                return false
            }
        }

        await refreshLayers()
        completeOperationWithAutoDismiss(id: opID)
        return true
    }

    func installD3DMetalFromGitHub() async -> Bool {
        guard !isInstallingLayer else { return false }
        if d3dMetalReleases.isEmpty {
            await fetchManagedLayerReleases(kind: .d3dmetal)
        }
        guard let latest = d3dMetalReleases.first else {
            lastError = "未在 Tesget512/GPTK_For_x86 Releases 中找到 D3DMetal-x86 macOS x86_64 安装包。"
            return false
        }
        let ok = await installManagedLayer(kind: .d3dmetal, release: latest, stepPrefix: "[D3DMetal-x86]")
        if ok {
            await discoverPathsAsync()
            await refreshLayers()
            await refreshDoctor()
        }
        return ok
    }

    func deployAccelVKToPrefix(prefixPath: String) async -> Bool {
        let vkd3dPath = installedLayerPath(for: .vkd3dProton)
        let dxvkPath = installedLayerPath(for: .dxvkUpstream)
        let accelvkLayer = graphicsLayers.first(where: { $0.kind == ManagedLayerKind.accelvk.rawValue && $0.installed })
        let bundledVKD3D = VKD3DProtonPatchInspector.locateBundledPatchedArchive(bundleResourceURL: Bundle.main.resourceURL)
        guard vkd3dPath != nil || dxvkPath != nil || bundledVKD3D != nil else {
            lastError = "请先在「设置 → 图形转译层」安装 AccelVK 三件套（vkd3d-proton 与 DXVK）。"
            return false
        }

        let opID = operations.start(
            kind: .graphicsLayer,
            title: "部署 AccelVK 至容器",
            phase: "复制 vkd3d-proton / DXVK DLL…",
            detail: URL(fileURLWithPath: prefixPath).lastPathComponent,
            cancellable: false
        )

        let accelVer = accelvkLayer?.version
        let vkd3dVer = graphicsLayers.first(where: { $0.kind == ManagedLayerKind.vkd3dProton.rawValue })?.version
        let dxvkVer = graphicsLayers.first(where: { $0.kind == ManagedLayerKind.dxvkUpstream.rawValue })?.version
        let prefixWineRoot = prefixes.first(where: { $0.path == prefixPath })?.wineRoot
        let engine = resolveWineEngine(forRoot: prefixWineRoot ?? "")
        let supportDir = vulmetSupportDir
        let bundleResURL = Bundle.main.resourceURL

        let res: Result<(Int, Bool), Error> = await Task.detached(priority: .userInitiated) {
            do {
                var effectiveVKD3DPath = vkd3dPath
                var effectiveVKD3DVer = vkd3dVer
                var didUpgradeLayer = false
                if let resolved = Self.ensurePatchedVKD3DProtonLayerSync(
                    supportDir: supportDir,
                    bundleResourceURL: bundleResURL,
                    currentDir: vkd3dPath,
                    currentVersion: vkd3dVer
                ) {
                    effectiveVKD3DPath = resolved.path
                    effectiveVKD3DVer = resolved.version
                    didUpgradeLayer = resolved.didUpgrade
                }
                let engineConfig = Self.resolveRegistryEngineConfigSync(
                    engine: engine,
                    targetRoot: prefixPath,
                    supportDir: supportDir
                )
                let count = try Self.deployAccelVKDLLsSync(
                    prefixPath: prefixPath,
                    vkd3dDir: effectiveVKD3DPath,
                    dxvkDir: dxvkPath,
                    accelvkVersion: accelVer,
                    vkd3dVersion: effectiveVKD3DVer,
                    dxvkVersion: dxvkVer,
                    wineBinaryPath: engineConfig?.wineBinaryPath,
                    wineserverPath: engineConfig?.wineserverPath,
                    frameworksDir: engineConfig?.frameworksDir
                )
                return .success((count, didUpgradeLayer))
            } catch {
                return .failure(error)
            }
        }.value

        switch res {
        case .success(let (count, didUpgradeLayer)):
            operations.update(id: opID, phase: "部署完成", detail: "已部署 \(count) 个 DLL", progress: 1.0)
            completeOperationWithAutoDismiss(id: opID)
            if didUpgradeLayer {
                await refreshLayers()
            }
            await refreshPrefixes()
            return true
        case .failure(let err):
            lastError = "部署 AccelVK 失败：\(err.localizedDescription)"
            operations.fail(id: opID, error: lastError ?? "部署失败")
            return false
        }
    }

    func restoreAccelVKFromPrefix(prefixPath: String) async -> Bool {
        let opID = operations.start(
            kind: .graphicsLayer,
            title: "还原容器 AccelVK DLL",
            phase: "恢复原始系统 DLL 与注册表覆写…",
            detail: URL(fileURLWithPath: prefixPath).lastPathComponent,
            cancellable: false
        )
        let prefixWineRoot = prefixes.first(where: { $0.path == prefixPath })?.wineRoot
        let engine = resolveWineEngine(forRoot: prefixWineRoot ?? "")
        let supportDir = vulmetSupportDir

        let res: Result<AccelVKRestoreResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let engineConfig = Self.resolveRegistryEngineConfigSync(
                    engine: engine,
                    targetRoot: prefixPath,
                    supportDir: supportDir
                )
                let restored = try Self.restoreAccelVKPrefixSync(
                    prefixPath: prefixPath,
                    wineBinaryPath: engineConfig?.wineBinaryPath,
                    wineserverPath: engineConfig?.wineserverPath,
                    frameworksDir: engineConfig?.frameworksDir
                )
                return .success(restored)
            } catch {
                return .failure(error)
            }
        }.value

        switch res {
        case .success(let restored):
            let detail = restored.didChange
                ? "已恢复 \(restored.restoredFromBackupCount) 个备份，移除 \(restored.removedDeployedCount) 个部署文件"
                : "容器未部署 AccelVK"
            operations.update(id: opID, phase: "还原完成", detail: detail, progress: 1.0)
            completeOperationWithAutoDismiss(id: opID)
            await refreshPrefixes()
            return true
        case .failure(let err):
            lastError = "还原容器 AccelVK 失败：\(err.localizedDescription)"
            operations.fail(id: opID, error: lastError ?? "还原失败")
            return false
        }
    }

    func removeLayerNative(kind: String) async -> Bool {
        guard let managed = ManagedLayerKind(rawValue: kind) else { return false }
        let opID = operations.start(
            kind: .graphicsLayer,
            title: "移除 \(managed.displayLabel)",
            phase: "清理已安装文件…",
            cancellable: false
        )
        let supportDir = vulmetSupportDir
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            if managed == .d3dmetal {
                try? fm.removeItem(at: supportDir.appendingPathComponent("runtime", isDirectory: true))
                try? fm.removeItem(at: supportDir.appendingPathComponent("bin", isDirectory: true))
                try? fm.removeItem(at: supportDir.appendingPathComponent("Layers/\(managed.storageFolderName)", isDirectory: true))
            } else {
                try? fm.removeItem(at: supportDir.appendingPathComponent("Layers/\(managed.storageFolderName)", isDirectory: true))
            }
        }.value
        if managed == .d3dmetal {
            await discoverPathsAsync()
        }
        await refreshLayers()
        completeOperationWithAutoDismiss(id: opID)
        return true
    }

    // MARK: - Synchronous Background Helpers (Nonisolated)

    /// Ensures the managed `vkd3d-proton` layer ships the Vulmet `allow_fl_without_sparse` patch
    /// and `emulate_tiled_resources` committed-fallback patch for macOS AccelVK.
    /// If the currently active layer is an older or unpatched build, promotes any existing patched
    /// version under `Layers/vkd3d-proton/` or extracts the bundled patched archive from `Vulmet.app`.
    nonisolated static func ensurePatchedVKD3DProtonLayerSync(
        supportDir: URL,
        bundleResourceURL: URL?,
        currentDir: String?,
        currentVersion: String?
    ) -> (path: String, version: String, didUpgrade: Bool, reason: String?)? {
        let fm = FileManager.default
        let kindRoot = supportDir
            .appendingPathComponent("Layers", isDirectory: true)
            .appendingPathComponent(ManagedLayerKind.vkd3dProton.storageFolderName, isDirectory: true)
        let bundledArchive = VKD3DProtonPatchInspector.locateBundledPatchedArchive(
            bundleResourceURL: bundleResourceURL
        )
        let bundledSHA: String? = bundledArchive.flatMap { try? computeFileSHA256(at: $0.url) }
        let currentMeta: LayerCurrentMetadata? = {
            let url = kindRoot.appendingPathComponent("current.json")
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(LayerCurrentMetadata.self, from: data)
        }()

        if let currentDir, !currentDir.isEmpty,
           VKD3DProtonPatchInspector.layerSupportsAllVulmetPatches(layerDir: currentDir) {
            let ver = (currentVersion?.isEmpty == false)
                ? currentVersion!
                : URL(fileURLWithPath: currentDir).lastPathComponent
            // If the app ships an updated bundled archive for the same canonical version with a
            // different SHA-256 than the installed bundled/local-patch layer, refresh automatically.
            let isBundledOrLocalManaged = currentMeta?.sourceUrl.map {
                $0.hasPrefix("bundled://") || $0.hasPrefix("local-patch://")
            } ?? false
            let needsBundledHashRefresh: Bool = {
                guard isBundledOrLocalManaged,
                      let bundled = bundledArchive,
                      let bundledSHA,
                      VKD3DProtonPatchInspector.areEquivalentVersions(ver, bundled.version),
                      let installedSHA = currentMeta?.sha256?.lowercased(),
                      !installedSHA.isEmpty else {
                    return false
                }
                return installedSHA != bundledSHA.lowercased()
            }()
            if !needsBundledHashRefresh {
                return (currentDir, ver, false, nil)
            }
            if let bundled = bundledArchive,
               let bundledSHA,
               let installedPath = try? extractAndInstallLayerSync(
                   kind: .vkd3dProton,
                   archiveURL: bundled.url,
                   version: bundled.version,
                   sha256: bundledSHA,
                   sourceURL: "bundled://vulmet/vkd3d-proton/\(bundled.version)",
                   supportDir: supportDir
               ),
               VKD3DProtonPatchInspector.layerSupportsAllVulmetPatches(layerDir: installedPath) {
                return (installedPath, bundled.version, true, "refreshed_bundled_patched_vkd3d(\(bundled.version))")
            }
            return (currentDir, ver, false, nil)
        }

        if let entries = try? fm.contentsOfDirectory(
            at: kindRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            let patchedCandidates = entries
                .filter { dir in
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return false }
                    return VKD3DProtonPatchInspector.layerSupportsAllVulmetPatches(layerDir: dir.path)
                }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }

            if let chosen = patchedCandidates.first {
                let version = chosen.lastPathComponent
                let coreURL = chosen.appendingPathComponent("x64/d3d12core.dll")
                let sha = try? computeFileSHA256(at: coreURL)
                let meta = LayerCurrentMetadata(
                    kind: ManagedLayerKind.vkd3dProton.rawValue,
                    version: version,
                    path: chosen.path,
                    sha256: sha,
                    sourceUrl: "local-patch://vulmet/vkd3d-proton/\(version)",
                    installedAt: Int(Date().timeIntervalSince1970)
                )
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? enc.encode(meta) {
                    try? data.write(to: kindRoot.appendingPathComponent("current.json"), options: .atomic)
                }
                return (chosen.path, version, true, "promoted_existing_patched_vkd3d(\(version))")
            }
        }

        if let bundled = VKD3DProtonPatchInspector.locateBundledPatchedArchive(bundleResourceURL: bundleResourceURL),
           let sha = try? computeFileSHA256(at: bundled.url),
           let installedPath = try? extractAndInstallLayerSync(
               kind: .vkd3dProton,
               archiveURL: bundled.url,
               version: bundled.version,
               sha256: sha,
               sourceURL: "bundled://vulmet/vkd3d-proton/\(bundled.version)",
               supportDir: supportDir
           ),
           VKD3DProtonPatchInspector.layerSupportsAllVulmetPatches(layerDir: installedPath) {
            return (installedPath, bundled.version, true, "installed_bundled_patched_vkd3d(\(bundled.version))")
        }

        return nil
    }

    nonisolated static func computeFileSHA256(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func extractArchiveSync(archiveURL: URL, to extractDir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        let lower = archiveURL.lastPathComponent.lowercased()
        if lower.hasSuffix(".tar.zst") || lower.hasSuffix(".zst") {
            let zstdCandidates = ["/usr/local/bin/zstd", "/opt/homebrew/bin/zstd", "/usr/bin/zstd"]
            guard let zstdBin = zstdCandidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
                throw NSError(domain: "VulmetExtract", code: 127, userInfo: [
                    NSLocalizedDescriptionKey: "未找到 zstd 解压工具，请运行 brew install zstd 后重试。"
                ])
            }
            let pipe = Pipe()
            let zstdProc = Process()
            zstdProc.executableURL = URL(fileURLWithPath: zstdBin)
            zstdProc.arguments = ["-dc", archiveURL.path]
            zstdProc.standardInput = FileHandle.nullDevice
            zstdProc.standardOutput = pipe
            let zstdErr = Pipe()
            zstdProc.standardError = zstdErr

            let tarProc = Process()
            tarProc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tarProc.arguments = ["-xf", "-", "-C", extractDir.path]
            tarProc.standardInput = pipe
            let tarErr = Pipe()
            tarProc.standardError = tarErr

            let zstdErrRead = zstdErr.fileHandleForReading
            let tarErrRead = tarErr.fileHandleForReading
            defer {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
                try? zstdErrRead.close()
                try? zstdErr.fileHandleForWriting.close()
                try? tarErrRead.close()
                try? tarErr.fileHandleForWriting.close()
            }

            try zstdProc.run()
            do {
                try tarProc.run()
            } catch {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
                if zstdProc.isRunning {
                    zstdProc.terminate()
                }
                zstdProc.waitUntilExit()
                throw error
            }

            // Close parent copies of both inter-process pipe ends and child stderr write ends
            // immediately so `zstd` receives SIGPIPE if `tar` exits early and stderr drains reach EOF.
            try? pipe.fileHandleForWriting.close()
            try? pipe.fileHandleForReading.close()
            try? zstdErr.fileHandleForWriting.close()
            try? tarErr.fileHandleForWriting.close()

            // Drain both stderr pipes concurrently before waiting for exit to eliminate >64KB buffer deadlocks.
            let drainGroup = DispatchGroup()
            final class DataBox: @unchecked Sendable { var data = Data() }
            let zstdErrBox = DataBox()
            let tarErrBox = DataBox()

            let drainHandle: (FileHandle, DataBox) -> Void = { handle, box in
                let fd = handle.fileDescriptor
                guard fd >= 0 else { return }
                var buffer = [UInt8](repeating: 0, count: 16_384)
                while true {
                    let n = Darwin.read(fd, &buffer, buffer.count)
                    if n > 0 {
                        if box.data.count < 512 * 1024 {
                            let keep = min(n, 512 * 1024 - box.data.count)
                            box.data.append(contentsOf: buffer[0..<keep])
                        }
                    } else if n == 0 {
                        break
                    } else if errno == EINTR {
                        continue
                    } else {
                        break
                    }
                }
            }

            drainGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                drainHandle(zstdErrRead, zstdErrBox)
                drainGroup.leave()
            }
            drainGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                drainHandle(tarErrRead, tarErrBox)
                drainGroup.leave()
            }

            tarProc.waitUntilExit()
            if tarProc.terminationStatus != 0 && zstdProc.isRunning {
                zstdProc.terminate()
            }
            zstdProc.waitUntilExit()
            drainGroup.wait()

            if tarProc.terminationStatus != 0 || zstdProc.terminationStatus != 0 {
                let tarMsg = String(decoding: tarErrBox.data, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let zstdMsg = String(decoding: zstdErrBox.data, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let combined = [tarMsg, zstdMsg].filter { !$0.isEmpty }.joined(separator: "\n")
                let exitCode = tarProc.terminationStatus != 0 ? tarProc.terminationStatus : zstdProc.terminationStatus
                throw NSError(domain: "VulmetExtract", code: Int(exitCode), userInfo: [
                    NSLocalizedDescriptionKey: combined.isEmpty ? "zstd/tar 解压失败 (exit \(exitCode))" : combined
                ])
            }
            return
        }

        let res = runProcessSync(
            executable: "/usr/bin/tar",
            arguments: ["-xf", archiveURL.path, "-C", extractDir.path],
            environment: ProcessInfo.processInfo.environment,
            currentDirectory: nil
        )
        if res.exitCode != 0 {
            throw NSError(domain: "VulmetExtract", code: Int(res.exitCode), userInfo: [
                NSLocalizedDescriptionKey: res.stderr.isEmpty ? "tar 解压失败 (exit \(res.exitCode))" : res.stderr
            ])
        }
    }

    nonisolated static func unwrapSingleTopDirectory(in dir: URL) -> URL {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return dir
        }
        if entries.count == 1 {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: entries[0].path, isDirectory: &isDir), isDir.boolValue {
                return entries[0]
            }
        }
        return dir
    }

    nonisolated static func extractAndInstallLayerSync(
        kind: ManagedLayerKind,
        archiveURL: URL,
        version: String,
        sha256: String,
        sourceURL: String,
        supportDir: URL
    ) throws -> String {
        let fm = FileManager.default
        let stageDir = fm.temporaryDirectory.appendingPathComponent("vulmet-extract-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stageDir) }
        try extractArchiveSync(archiveURL: archiveURL, to: stageDir)
        let payloadRoot = unwrapSingleTopDirectory(in: stageDir)

        let safeVer = version.replacingOccurrences(of: "/", with: "_")
        let layersDir = supportDir.appendingPathComponent("Layers", isDirectory: true)
        let kindRoot = layersDir.appendingPathComponent(kind.storageFolderName, isDirectory: true)
        try fm.createDirectory(at: kindRoot, withIntermediateDirectories: true)

        if kind == .d3dmetal {
            let binDest = supportDir.appendingPathComponent("bin", isDirectory: true)
            let rtDest = supportDir.appendingPathComponent("runtime", isDirectory: true)
            try fm.createDirectory(at: binDest, withIntermediateDirectories: true)
            try fm.createDirectory(at: rtDest, withIntermediateDirectories: true)

            let srcBin = payloadRoot.appendingPathComponent("bin", isDirectory: true)
            if fm.fileExists(atPath: srcBin.path) {
                let items = try fm.contentsOfDirectory(at: srcBin, includingPropertiesForKeys: nil)
                for item in items {
                    let dst = binDest.appendingPathComponent(item.lastPathComponent)
                    try? fm.removeItem(at: dst)
                    try fm.copyItem(at: item, to: dst)
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: dst.path, isDirectory: &isDir), !isDir.boolValue {
                        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dst.path)
                    }
                }
            }

            let srcLib: URL
            if fm.fileExists(atPath: payloadRoot.appendingPathComponent("lib/x86_64-windows").path) {
                srcLib = payloadRoot.appendingPathComponent("lib", isDirectory: true)
            } else if fm.fileExists(atPath: payloadRoot.appendingPathComponent("x86_64-windows").path) {
                srcLib = payloadRoot
            } else {
                throw NSError(domain: "VulmetD3DMetal", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "压缩包中未找到 x86_64-windows / x86_64-unix 运行时目录。"
                ])
            }
            for sub in ["x86_64-windows", "x86_64-unix"] {
                let s = srcLib.appendingPathComponent(sub, isDirectory: true)
                guard fm.fileExists(atPath: s.path) else { continue }
                let d = rtDest.appendingPathComponent(sub, isDirectory: true)
                try? fm.removeItem(at: d)
                try fm.copyItem(at: s, to: d)
            }

            _ = runProcessSync(executable: "/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", binDest.path, rtDest.path], environment: [:], currentDirectory: nil)

            let meta = LayerCurrentMetadata(
                kind: kind.rawValue,
                version: version,
                path: rtDest.path,
                sha256: sha256,
                sourceUrl: sourceURL,
                installedAt: Int(Date().timeIntervalSince1970)
            )
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(meta).write(to: kindRoot.appendingPathComponent("current.json"), options: .atomic)
            return rtDest.path
        }

        let versionDir = kindRoot.appendingPathComponent(safeVer, isDirectory: true)
        if kind == .nvidiaNVK {
            let check = NVIDIANVKProviderInspector.inspectDirectory(
                at: payloadRoot,
                source: .managed,
                explicitVersion: version,
                driverDetection: NVIDIADriverDetection(hasNVIDIAGPU: true, nvAccelLoaded: true),
                fileManager: fm
            )
            guard check.isDiskProviderValid else {
                throw NSError(domain: "VulmetNVIDIANVK", code: 10, userInfo: [
                    NSLocalizedDescriptionKey: "压缩包不是有效的 Wine NVK Provider（缺少关键文件：\(check.missingFiles.joined(separator: ", "))）。"
                ])
            }
        }
        try? fm.removeItem(at: versionDir)
        try fm.copyItem(at: payloadRoot, to: versionDir)
        _ = runProcessSync(executable: "/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", versionDir.path], environment: [:], currentDirectory: nil)

        let meta = LayerCurrentMetadata(
            kind: kind.rawValue,
            version: version,
            path: versionDir.path,
            sha256: sha256,
            sourceUrl: sourceURL,
            installedAt: Int(Date().timeIntervalSince1970)
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(meta).write(to: kindRoot.appendingPathComponent("current.json"), options: .atomic)
        return versionDir.path
    }

    nonisolated static func deployAccelVKDLLsSync(
        prefixPath: String,
        vkd3dDir: String?,
        dxvkDir: String?,
        accelvkVersion: String?,
        vkd3dVersion: String?,
        dxvkVersion: String?,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> Int {
        let result = try AccelVKPrefixDeployment.deploy(
            prefixPath: prefixPath,
            vkd3dDir: vkd3dDir,
            dxvkDir: dxvkDir,
            accelvkVersion: accelvkVersion,
            vkd3dVersion: vkd3dVersion,
            dxvkVersion: dxvkVersion,
            wineBinaryPath: wineBinaryPath,
            wineserverPath: wineserverPath,
            frameworksDir: frameworksDir
        )
        return result.deployedCount
    }

    nonisolated static func restoreAccelVKPrefixSync(
        prefixPath: String,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> AccelVKRestoreResult {
        try AccelVKPrefixDeployment.restorePrefix(
            at: prefixPath,
            wineBinaryPath: wineBinaryPath,
            wineserverPath: wineserverPath,
            frameworksDir: frameworksDir
        )
    }

    nonisolated static func deployNVKDLLsSync(
        prefixPath: String,
        providerRoot: String,
        enableD3D12: Bool = true,
        enableDLSS: Bool = false,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> NVIDIANVKDeployResult {
        try NVIDIANVKPrefixDeployment.deploy(
            prefixPath: prefixPath,
            providerRoot: providerRoot,
            enableD3D12: enableD3D12,
            enableDLSS: enableDLSS,
            wineBinaryPath: wineBinaryPath,
            wineserverPath: wineserverPath,
            frameworksDir: frameworksDir
        )
    }

    nonisolated static func restoreNVKPrefixSync(
        prefixPath: String,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> NVIDIANVKRestoreResult {
        try NVIDIANVKPrefixDeployment.restorePrefix(
            at: prefixPath,
            wineBinaryPath: wineBinaryPath,
            wineserverPath: wineserverPath,
            frameworksDir: frameworksDir
        )
    }

    func applyContainerGraphicsBackend(prefixPath: String, backend: GraphicsBackendKind?) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            ContainerNVKPolicy.savePreferredBackend(backend, prefixPath: prefixPath)
        }.value
        await refreshPrefixes()
        return true
    }

    func applyContainerMetalHUD(prefixPath: String, enabled: Bool) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            ContainerMetalHUDPolicy.saveMetalHUDEnabled(enabled, prefixPath: prefixPath)
        }.value
        await refreshPrefixes()
        return true
    }

    func applyContainerNVKSettings(
        prefixPath: String,
        nativeHUD: Bool? = nil,
        dlssEnabled: Bool? = nil,
        macDrvInputShimEnabled: Bool? = nil
    ) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            ContainerNVKPolicy.saveSettings(
                nativeHUD: nativeHUD,
                dlssEnabled: dlssEnabled,
                macDrvInputShimEnabled: macDrvInputShimEnabled,
                prefixPath: prefixPath
            )
        }.value
        await refreshPrefixes()
        return true
    }

    func deployNVKToPrefix(prefixPath: String) async -> Bool {
        guard nvkInspection.isUsableForLaunch, let providerRoot = nvkInspection.rootPath else {
            lastError = "NVIDIA NVK 尚未就绪（需要有效 Provider 与已加载的 NVAccel/NVRM 驱动）。"
            return false
        }
        let engine = prefixSummary(forPath: prefixPath).flatMap { resolveEffectiveEngine(for: $0).engine }
            ?? preferredWineEngine
        let wineserver = engine.map { URL(fileURLWithPath: $0.wineRoot, isDirectory: true).appendingPathComponent("bin/wineserver").path }
        let dlssWanted = ContainerNVKPolicy.readDLSSEnabled(prefixPath: prefixPath) && nvkInspection.supportsDLSS
        let supportsD3D12 = nvkInspection.supportsD3D12
        isInstallingLayer = true
        defer { isInstallingLayer = false }
        do {
            let deployed = try await Task.detached(priority: .userInitiated) { () throws -> NVIDIANVKDeployResult in
                if AccelVKPrefixDeployment.hasActiveDeployment(at: prefixPath) {
                    _ = try AccelVKPrefixDeployment.restorePrefix(
                        at: prefixPath,
                        wineBinaryPath: engine?.runner,
                        wineserverPath: wineserver,
                        frameworksDir: engine?.frameworksDir
                    )
                }
                return try Self.deployNVKDLLsSync(
                    prefixPath: prefixPath,
                    providerRoot: providerRoot,
                    enableD3D12: supportsD3D12,
                    enableDLSS: dlssWanted,
                    wineBinaryPath: engine?.runner,
                    wineserverPath: wineserver,
                    frameworksDir: engine?.frameworksDir
                )
            }.value
            appendConsole("[Vulmet NVK] Deployed \(deployed.deployedCount) DLL(s) into \(prefixPath) (d3d12=\(deployed.manifest.d3d12Deployed), dlss=\(deployed.manifest.dlssDeployed))")
            await refreshPrefixes()
            return true
        } catch {
            lastError = error.localizedDescription
            appendConsole("[Vulmet NVK] Deploy failed: \(error.localizedDescription)")
            return false
        }
    }
}
