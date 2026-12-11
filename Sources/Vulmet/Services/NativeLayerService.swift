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

        return [accelvk, vkd3d, dxvkUpstream, d3dMetal, legacyDXVK, legacyDXMT]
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
        let data = try await fetchDataWithProxyFallback(url: url, preferredProxy: proxy)
        return try JSONDecoder().decode([GcenxRelease].self, from: data)
    }

    func fetchDataWithProxyFallback(
        url: URL,
        preferredProxy: (url: String, host: String, port: Int)?
    ) async throws -> Data {
        let systemProxy = await resolveSystemProxyAsync()
        let hasSystemProxy = systemProxy.isEnabled || preferredProxy != nil

        func makeSession(mode: URLSessionProxyMode, timeout: TimeInterval) -> URLSession {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = timeout
            cfg.timeoutIntervalForResource = 60
            cfg.httpAdditionalHeaders = [
                "Accept": "application/vnd.github+json",
                "User-Agent": "Vulmet/1.0",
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

        func fetchOnce(targetURL: URL, mode: URLSessionProxyMode, timeout: TimeInterval) async throws -> Data {
            let session = makeSession(mode: mode, timeout: timeout)
            defer { session.invalidateAndCancel() }
            let (data, response) = try await session.data(from: targetURL)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw NSError(
                    domain: "VulmetHTTP",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]
                )
            }
            return data
        }

        let candidates = DownloadSourceResolver.candidateURLs(
            for: url,
            preferMirrorsFirst: !hasSystemProxy
        )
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
                    return try await fetchOnce(targetURL: candidate.url, mode: mode, timeout: timeout)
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

    func checkForAppUpdates() async {
        let current = AppUpdateChecker.currentAppVersion()
        appUpdateStatus = .checking
        do {
            let proxy = await resolvePreferredProxyAsync()
            let data = try await fetchDataWithProxyFallback(
                url: AppUpdateChecker.apiURL,
                preferredProxy: proxy
            )
            let releases = try AppUpdateChecker.parseReleasesJSON(data)
            appUpdateStatus = AppUpdateChecker.evaluate(currentVersion: current, releases: releases)
        } catch {
            appUpdateStatus = .failed(
                currentVersion: current,
                message: error.localizedDescription,
                releasesPageURL: AppUpdateChecker.releasesPageURL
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
                    LayerCatalog.matchesArchiveAsset(kind: kind, assetName: asset.name)
                        || asset.name.lowercased().hasSuffix(".sha256")
                        || asset.name.lowercased().hasSuffix(".sha256sum")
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
                layerDownloadPhase = ""
                layerDownloadStatusText = ""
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

        // Pre-fetch sidecar SHA-256 so any corrupted mirror is discarded and switched automatically during download.
        var expectedSha256: String? = nil
        if let shaAsset, let shaURL = URL(string: shaAsset.downloadURL) {
            if let shaData = try? await fetchDataWithProxyFallback(url: shaURL, preferredProxy: preferredProxy),
               let shaText = String(data: shaData, encoding: .utf8) {
                expectedSha256 = LayerCatalog.parseSha256(from: shaText, expectedFilename: primary.name)
            }
        }

        // Stage 1: Download archive (0% -> 75% of span)
        let dlSpan = progressSpan * 0.75
        layerDownloadPhase = "downloading"
        layerDownloadStatusText = "\(prefixLabel)下载中 0% · \(primary.name)"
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
                self.layerDownloadProgress = overall
                let wStr = formatByteCount(UInt64(max(0, written)))
                let tStr = total > 0 ? formatByteCount(UInt64(total)) : "?"
                self.layerDownloadStatusText = "\(prefixLabel)下载中 \(pct)% · \(wStr) / \(tStr)"
                self.operations.update(
                    id: opID,
                    phase: "\(prefixLabel)下载中 \(pct)%",
                    detail: "\(primary.name) (\(wStr) / \(tStr))",
                    progress: overall
                )
            }
        }

        do {
            try await downloadArchiveWithFallback(
                url: archiveURL,
                to: tmpArchive,
                expectedHint: Int64(primary.size),
                preferredProxy: preferredProxy,
                progressBase: progressBase,
                progressSpan: dlSpan,
                label: "\(kind.displayLabel) \(release.tagName)",
                operationID: opID,
                expectedSha256: expectedSha256,
                customProgress: progressHandler
            )
        } catch {
            if cancelledOperationIDs.contains(opID) { return false }
            let msg = "下载 \(kind.displayLabel) 失败：\(error.localizedDescription)"
            lastError = msg
            if ownsOp { operations.fail(id: opID, error: msg) }
            return false
        }

        // Stage 2: Compute & Verify SHA-256 off @MainActor (75% -> 85% of span)
        layerDownloadPhase = "verifying"
        layerDownloadProgress = progressBase + progressSpan * 0.78
        layerDownloadStatusText = "\(prefixLabel)校验 SHA-256…"
        operations.update(
            id: opID,
            phase: "\(prefixLabel)校验 SHA-256…",
            detail: primary.name,
            progress: progressBase + progressSpan * 0.78
        )

        let actualShaResult: Result<String, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let hex = try Self.computeFileSHA256(at: tmpArchive)
                return .success(hex)
            } catch {
                return .failure(error)
            }
        }.value

        let actualSha: String
        switch actualShaResult {
        case .success(let hex):
            actualSha = hex
        case .failure(let err):
            let msg = "计算 SHA-256 失败：\(err.localizedDescription)"
            lastError = msg
            if ownsOp { operations.fail(id: opID, error: msg) }
            return false
        }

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
        layerDownloadPhase = "extracting"
        layerDownloadProgress = progressBase + progressSpan * 0.86
        layerDownloadStatusText = "\(prefixLabel)正在解压安装…"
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
            layerDownloadProgress = progressBase + progressSpan
            layerDownloadStatusText = "\(prefixLabel)完成"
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
            layerDownloadPhase = ""
            layerDownloadStatusText = ""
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
                layerDownloadPhase = "extracting"
                layerDownloadProgress = base + span * 0.4
                layerDownloadStatusText = "\(stepLabel) 安装内置补丁版 \(bundled.version)…"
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
                    layerDownloadProgress = base + span
                    layerDownloadStatusText = "\(stepLabel) 完成"
                    continue
                case .failure(let err):
                    let msg = "\(stepLabel) 安装内置补丁版失败：\(err.localizedDescription)"
                    lastError = msg
                    operations.fail(id: opID, error: msg)
                    return false
                }
            }
            layerDownloadStatusText = "\(stepLabel) 获取 Release…"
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
        let isCrossOver = Self.isCrossOverBottlePath(prefixPath)
        let engine = isCrossOver ? nil : resolveWineEngine(forRoot: prefixWineRoot ?? "")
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
                    isCrossOver: isCrossOver,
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
        if let currentDir, !currentDir.isEmpty,
           VKD3DProtonPatchInspector.layerSupportsAllVulmetPatches(layerDir: currentDir) {
            // Existing patched layers (including historical `v3.2-port86.2`) are accepted as-is
            // without forcing re-extraction or prompting the user.
            let ver = (currentVersion?.isEmpty == false)
                ? currentVersion!
                : URL(fileURLWithPath: currentDir).lastPathComponent
            return (currentDir, ver, false, nil)
        }

        let kindRoot = supportDir
            .appendingPathComponent("Layers", isDirectory: true)
            .appendingPathComponent(ManagedLayerKind.vkd3dProton.storageFolderName, isDirectory: true)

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

            try zstdProc.run()
            try tarProc.run()
            pipe.fileHandleForWriting.closeFile()

            tarProc.waitUntilExit()
            zstdProc.waitUntilExit()
            if tarProc.terminationStatus != 0 || zstdProc.terminationStatus != 0 {
                let errText = String(data: tarErr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                throw NSError(domain: "VulmetExtract", code: Int(tarProc.terminationStatus), userInfo: [
                    NSLocalizedDescriptionKey: errText.isEmpty ? "zstd/tar 解压失败" : errText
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
        let fm = FileManager.default
        let prefixURL = URL(fileURLWithPath: prefixPath, isDirectory: true)
        let sys32 = prefixURL.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let syswow64 = prefixURL.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
        try fm.createDirectory(at: sys32, withIntermediateDirectories: true)
        let hasSyswow64 = fm.fileExists(atPath: syswow64.path)

        var copiedCount = 0
        var deployedStems: [String] = []
        var seenStems = Set<String>()
        func recordStem(_ filename: String) {
            let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent.lowercased()
            if !stem.isEmpty, seenStems.insert(stem).inserted {
                deployedStems.append(stem)
            }
        }
        func copyDLL(from src: URL, to destDir: URL) throws -> Bool {
            guard fm.fileExists(atPath: src.path) else { return false }
            let dst = destDir.appendingPathComponent(src.lastPathComponent)
            try? fm.removeItem(at: dst)
            try fm.copyItem(at: src, to: dst)
            copiedCount += 1
            return true
        }

        if let vkd3dDir, !vkd3dDir.isEmpty {
            let root = URL(fileURLWithPath: vkd3dDir, isDirectory: true)
            for dll in ["d3d12.dll", "d3d12core.dll"] {
                let copied64 = try copyDLL(from: root.appendingPathComponent("x64/\(dll)"), to: sys32)
                var copied32 = false
                if hasSyswow64 {
                    copied32 = try copyDLL(from: root.appendingPathComponent("x86/\(dll)"), to: syswow64)
                }
                if copied64 || copied32 {
                    recordStem(dll)
                }
            }
        }

        if let dxvkDir, !dxvkDir.isEmpty {
            let root = URL(fileURLWithPath: dxvkDir, isDirectory: true)
            for dll in ["dxgi.dll", "d3d11.dll", "d3d10core.dll", "d3d9.dll", "d3d8.dll"] {
                let copied64 = try copyDLL(from: root.appendingPathComponent("x64/\(dll)"), to: sys32)
                var copied32 = false
                if hasSyswow64 {
                    copied32 = try copyDLL(from: root.appendingPathComponent("x32/\(dll)"), to: syswow64)
                }
                if copied64 || copied32 {
                    recordStem(dll)
                }
            }
        }

        // Persist base graphics DLL overrides to HKCU\Software\Wine\DllOverrides so per-executable
        // AppDefaults\<exe>\DllOverrides (e.g. steamwebhelper.exe) win naturally under .accelvk.
        if !deployedStems.isEmpty {
            _ = try WineRegistryEditor.applyDLLOverrides(
                prefixPath: prefixPath,
                overrides: deployedStems.map { (dll: $0, mode: "native,builtin") },
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            )
        }

        let marker = PrefixAccelVKMarker(
            accelvkVersion: accelvkVersion,
            vkd3dVersion: vkd3dVersion,
            dxvkVersion: dxvkVersion,
            deployedAt: Int(Date().timeIntervalSince1970)
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(marker).write(to: prefixURL.appendingPathComponent(".vulmet-accelvk.json"), options: .atomic)
        return copiedCount
    }
}
