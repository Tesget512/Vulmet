import AppKit
import Foundation
import Port86Kit

// MARK: - System, Engine, Layer & Cache Domain Service

@MainActor
extension BackendService {
    func isLayerInstalled(_ backend: GraphicsBackend) -> Bool {
        switch backend {
        case .wineNative:
            return true
        case .accelvk:
            return graphicsLayers.first(where: { $0.kind == ManagedLayerKind.accelvk.rawValue })?.installed == true
        case .d3dmetal:
            if let entry = graphicsLayers.first(where: { $0.kind == "d3dmetal" }) {
                return entry.installed
            }
            return !resolvedRuntimePath.isEmpty
        case .dxvk, .dxmt:
            return graphicsLayers.first(where: { $0.kind == backend.rawValue })?.installed ?? false
        }
    }

    func isValidRuntimeDir(_ path: String) -> Bool {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: path)
        return fm.fileExists(atPath: dir.appendingPathComponent("x86_64-windows/d3d12.dll").path)
            && fm.fileExists(atPath: dir.appendingPathComponent("x86_64-unix/winemetal.so").path)
    }

    func discoverPaths() {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let home = fm.homeDirectoryForCurrentUser

        var cliCandidates: [String] = []
        var runtimeCandidates: [String] = []

        if let envCLI = env["PORT86_CLI_PATH"] ?? env["GPTK_X86_CLI"], !envCLI.isEmpty {
            cliCandidates.append(envCLI)
        }
        if let envRT = env["PORT86_RUNTIME_DIR"] ?? env["GPTK_X86_RUNTIME_DIR"], !envRT.isEmpty {
            runtimeCandidates.append(envRT)
        }

        if let resURL = Bundle.main.resourceURL {
            cliCandidates.append(resURL.appendingPathComponent("bin/gptk-x86").path)
            runtimeCandidates.append(resURL.appendingPathComponent("runtime").path)
            runtimeCandidates.append(resURL.appendingPathComponent("lib").path)
        }

        if let appSupport {
            for folder in ["Port86", "GPTK-x86"] {
                let base = appSupport.appendingPathComponent(folder)
                cliCandidates.append(base.appendingPathComponent("bin/gptk-x86").path)
                runtimeCandidates.append(base.appendingPathComponent("runtime").path)
                runtimeCandidates.append(base.appendingPathComponent("lib").path)
            }
        }
        cliCandidates.append(contentsOf: [
            "/usr/local/bin/gptk-x86",
            "/opt/homebrew/bin/gptk-x86",
            home.appendingPathComponent(".local/bin/gptk-x86").path,
        ])

        var rootsToWalk = [URL(fileURLWithPath: fm.currentDirectoryPath)]
        let bundleParent = Bundle.main.bundleURL.deletingLastPathComponent()
        if bundleParent.path != fm.currentDirectoryPath {
            rootsToWalk.append(bundleParent)
        }
        rootsToWalk.append(bundleParent.appendingPathComponent("../GPTK_For_x86").standardizedFileURL)
        rootsToWalk.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("../GPTK_For_x86").standardizedFileURL)

        for startRoot in rootsToWalk {
            var cursor = startRoot
            for _ in 0..<8 {
                cliCandidates.append(cursor.appendingPathComponent("tools/gptk-x86/gptk-x86").path)
                runtimeCandidates.append(cursor.appendingPathComponent("build/runtime").path)
                runtimeCandidates.append(cursor.appendingPathComponent("build/dist/D3DMetal-x86-latest/lib").path)
                runtimeCandidates.append(cursor.appendingPathComponent("build/install-x86").path)
                let sibling = cursor.appendingPathComponent("GPTK_For_x86", isDirectory: true)
                cliCandidates.append(sibling.appendingPathComponent("tools/gptk-x86/gptk-x86").path)
                runtimeCandidates.append(sibling.appendingPathComponent("build/runtime").path)
                runtimeCandidates.append(sibling.appendingPathComponent("build/dist/D3DMetal-x86-latest/lib").path)
                runtimeCandidates.append(sibling.appendingPathComponent("build/install-x86").path)
                cursor.deleteLastPathComponent()
            }
        }

        cliScriptPath = cliCandidates.first(where: { fm.isExecutableFile(atPath: $0) }) ?? ""
        resolvedRuntimePath = runtimeCandidates.first(where: { isValidRuntimeDir($0) }) ?? ""
        defaultWineEngineRoot = DefaultEngineConfigStore.readDefaultWineRoot(supportDir: port86SupportDir)
    }


    func refreshDoctor() async {
        let supportDir = port86SupportDir
        let runtimePath = resolvedRuntimePath
        let report = await Task.detached(priority: .utility) {
            let engines = Self.scanWineEnginesNative(supportDir: supportDir)
            let layers = Self.scanGraphicsLayersNative(supportDir: supportDir, resolvedRuntimePath: runtimePath)
            let doc = Self.buildDoctorResponseNative(
                supportDir: supportDir,
                resolvedRuntimePath: runtimePath,
                layers: layers,
                engines: engines
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let raw = (try? encoder.encode(doc)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            return (doc, raw)
        }.value
        doctorResponse = report.0
        rawDoctorJSON = report.1
        doctorState = .ready(report.0)
    }

    func refreshCache() async {
        let native = await Task.detached(priority: .utility) {
            Self.scanShaderCacheNative()
        }.value
        cacheResponse = native
        cacheState = .ready(native)
    }


    func fetchGcenxReleases() async {
        isFetchingReleases = true
        lastError = nil
        let url = "https://api.github.com/repos/Gcenx/macOS_Wine_builds/releases?per_page=10"
        let preferredProxy = resolvePreferredProxy()
        var res: CLIResult
        if let preferredProxy {
            res = await runExecutableDirect(
                path: "/usr/bin/curl",
                arguments: ["-fsSL", "--max-time", "20", "-x", preferredProxy.url, "-H", "Accept: application/vnd.github+json", url]
            )
            if res.exitCode != 0 {
                res = await runExecutableDirect(
                    path: "/usr/bin/curl",
                    arguments: ["-fsSL", "--max-time", "15", "-H", "Accept: application/vnd.github+json", url]
                )
            }
        } else {
            res = await runExecutableDirect(
                path: "/usr/bin/curl",
                arguments: ["-fsSL", "--max-time", "15", "-H", "Accept: application/vnd.github+json", url]
            )
        }
        isFetchingReleases = false
        if res.exitCode != 0 {
            lastError = "Failed to fetch Gcenx releases: \(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
            return
        }
        guard let data = res.stdout.data(using: .utf8) else { return }
        do {
            let decoded = try JSONDecoder().decode([GcenxRelease].self, from: data)
            gcenxReleases = decoded.map { rel in
                let filtered = rel.assets.filter { a in
                    let low = a.name.lowercased()
                    return (low.hasSuffix(".tar.xz") || low.hasSuffix(".tar.gz")) && low.contains("wine")
                }
                return GcenxRelease(tagName: rel.tagName, name: rel.name, prerelease: rel.prerelease, publishedAt: rel.publishedAt, assets: filtered)
            }.filter { !$0.assets.isEmpty }
        } catch {
            lastError = "Failed to decode Gcenx releases: \(error.localizedDescription)"
        }
    }

    @discardableResult
    func downloadRecommendedWineEngine() async -> Bool {
        await downloadAndInstallWineCX(WineEngineCatalog.recommendedWineCX, setAsDefault: true)
    }

    @discardableResult
    func setDefaultWineEngine(_ engine: WineEngineInfo) async -> Bool {
        lastError = nil
        let supportDir = port86SupportDir
        let targetRoot = engine.wineRoot
        let writeResult: Result<String?, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let saved = try DefaultEngineConfigStore.writeDefaultWineRoot(targetRoot, supportDir: supportDir)
                return .success(saved)
            } catch {
                return .failure(error)
            }
        }.value
        switch writeResult {
        case .success(let saved):
            defaultWineEngineRoot = saved ?? targetRoot
            appendConsole("[engine] default Wine engine set to \(engine.name) (\(defaultWineEngineRoot ?? targetRoot))")
            await refreshBottles()
            await refreshDoctor()
            return true
        case .failure(let err):
            lastError = "Failed to set default engine: \(err.localizedDescription)"
            return false
        }
    }


    @discardableResult
    func downloadAndInstallWineCX(
        _ release: CuratedWineEngineRelease = WineEngineCatalog.recommendedWineCX,
        setAsDefault: Bool = true
    ) async -> Bool {
        guard let engineURL = URL(string: release.archiveUrl) else {
            lastError = "Invalid WineCX archive URL."
            return false
        }

        isDownloadingEngine = true
        lastError = nil
        let operationID = operations.start(
            kind: .engineInstall,
            title: "安装 \(release.name)",
            phase: "下载",
            detail: release.id,
            cancellable: true
        )
        activeDownloadOperationID = operationID
        downloadPhase = "downloading"
        downloadProgress = 0.0
        downloadedBytes = 0
        expectedBytes = Int64(release.totalDownloadSize)
        downloadStatusText = "准备下载 \(release.name)…"
        let preferredProxy = resolvePreferredProxy()
        appendConsole("[engine] installing open-source WineCX \(release.id) (proxy: \(preferredProxy?.url ?? "direct"))")

        let fm = FileManager.default
        let tmpEngine = fm.temporaryDirectory.appendingPathComponent("port86-\(UUID().uuidString)-\(release.id).tar.gz")
        let tmpFrameworks = fm.temporaryDirectory.appendingPathComponent("port86-\(UUID().uuidString)-\(release.id)-frameworks.tar.xz")
        let stagingDir = defaultEnginesRoot.appendingPathComponent(".staging-\(release.id)-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.removeItem(at: tmpEngine)
            try? fm.removeItem(at: tmpFrameworks)
            try? fm.removeItem(at: stagingDir)
        }

        func failInstall(_ message: String) -> Bool {
            lastError = message
            operations.fail(id: operationID, error: message)
            activeDownloadOperationID = nil
            isDownloadingEngine = false
            downloadPhase = ""
            downloadStatusText = ""
            return false
        }

        let hasFrameworks = release.frameworksUrl != nil && release.frameworksSha256 != nil
        do {
            try await downloadArchiveWithFallback(
                url: engineURL,
                to: tmpEngine,
                expectedHint: Int64(release.archiveSize),
                preferredProxy: preferredProxy,
                progressBase: 0.0,
                progressSpan: hasFrameworks ? 0.68 : 0.85,
                label: release.name,
                operationID: operationID
            )
        } catch {
            return failInstall("WineCX 下载失败：\(error.localizedDescription)")
        }

        downloadPhase = "verifying"
        downloadStatusText = "正在校验 WineCX SHA-256…"
        operations.update(id: operationID, phase: "校验 SHA-256", detail: release.id, progress: hasFrameworks ? 0.70 : 0.88)
        let engineSha: String
        do {
            engineSha = try await Task.detached(priority: .userInitiated) {
                try Self.computeFileSHA256(at: tmpEngine)
            }.value
        } catch {
            return failInstall("无法计算 WineCX SHA-256：\(error.localizedDescription)")
        }
        guard engineSha.lowercased() == release.archiveSha256.lowercased() else {
            return failInstall("WineCX SHA-256 校验失败（期望 \(release.archiveSha256.prefix(16))…，实际 \(engineSha.prefix(16))…）")
        }

        var verifiedFrameworksSha: String? = nil
        if hasFrameworks,
           let fwUrlString = release.frameworksUrl,
           let fwURL = URL(string: fwUrlString),
           let expectedFwSha = release.frameworksSha256 {
            downloadPhase = "downloading"
            do {
                try await downloadArchiveWithFallback(
                    url: fwURL,
                    to: tmpFrameworks,
                    expectedHint: Int64(release.frameworksSize),
                    preferredProxy: preferredProxy,
                    progressBase: 0.70,
                    progressSpan: 0.18,
                    label: "WineCX 运行库 Frameworks",
                    operationID: operationID
                )
            } catch {
                return failInstall("WineCX Frameworks 下载失败：\(error.localizedDescription)")
            }
            downloadPhase = "verifying"
            downloadStatusText = "正在校验 Frameworks SHA-256…"
            operations.update(id: operationID, phase: "校验 SHA-256", detail: "Frameworks", progress: 0.90)
            do {
                let gotFwSha = try await Task.detached(priority: .userInitiated) {
                    try Self.computeFileSHA256(at: tmpFrameworks)
                }.value
                guard gotFwSha.lowercased() == expectedFwSha.lowercased() else {
                    return failInstall("Frameworks SHA-256 校验失败（期望 \(expectedFwSha.prefix(16))…，实际 \(gotFwSha.prefix(16))…）")
                }
                verifiedFrameworksSha = gotFwSha
            } catch {
                return failInstall("无法计算 Frameworks SHA-256：\(error.localizedDescription)")
            }
        }

        downloadPhase = "extracting"
        downloadProgress = 0.92
        downloadStatusText = "正在解压安装 \(release.name)…"
        operations.update(id: operationID, phase: "解压与部署", detail: release.name, progress: 0.93)
        do {
            try fm.createDirectory(at: defaultEnginesRoot, withIntermediateDirectories: true)
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        } catch {
            return failInstall("无法创建引擎目录：\(error.localizedDescription)")
        }

        let tarRes = await runExecutableDirect(path: "/usr/bin/tar", arguments: ["-xf", tmpEngine.path, "-C", stagingDir.path])
        guard tarRes.exitCode == 0 else {
            return failInstall("WineCX 解压失败：\(tarRes.stderr)")
        }

        let engineRootStage = stagingDir.appendingPathComponent("engine", isDirectory: true)
        guard containsValidWineBinary(in: engineRootStage) else {
            return failInstall("解压后的 WineCX 缺少有效 engine/bin/wine 可执行文件。")
        }

        if verifiedFrameworksSha != nil {
            let fwDest = stagingDir.appendingPathComponent("frameworks", isDirectory: true)
            try? fm.createDirectory(at: fwDest, withIntermediateDirectories: true)
            var fwArgs = ["-xf", tmpFrameworks.path, "-C", fwDest.path]
            if release.frameworksStripComponents > 0 {
                fwArgs.append("--strip-components=\(release.frameworksStripComponents)")
            }
            if let subpath = release.frameworksSubpath, !subpath.isEmpty {
                fwArgs.append(subpath)
            }
            let fwTarRes = await runExecutableDirect(path: "/usr/bin/tar", arguments: fwArgs)
            guard fwTarRes.exitCode == 0 else {
                return failInstall("Frameworks 解压失败：\(fwTarRes.stderr)")
            }
        }

        let meta: [String: Any] = [
            "flavor": "winecx",
            "id": release.id,
            "display_name": release.name,
            "version": release.version,
            "tag": release.tagName,
            "license": release.license,
            "source_url": release.archiveUrl,
            "sha256": engineSha,
            "frameworks_url": verifiedFrameworksSha != nil ? (release.frameworksUrl ?? "") : "",
            "frameworks_sha256": verifiedFrameworksSha ?? "",
            "wine_subdir": "engine",
            "frameworks_subdir": verifiedFrameworksSha != nil ? "frameworks" : "",
            "installed_at": Int(Date().timeIntervalSince1970),
        ]
        if let metaData = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
            try? metaData.write(to: stagingDir.appendingPathComponent("port86-engine.json"), options: .atomic)
        }
        await stripQuarantineAttribute(at: stagingDir)

        let destDir = defaultEnginesRoot.appendingPathComponent(release.id, isDirectory: true)
        do {
            if fm.fileExists(atPath: destDir.path) {
                try fm.removeItem(at: destDir)
            }
            try fm.moveItem(at: stagingDir, to: destDir)
        } catch {
            return failInstall("部署 WineCX 到 Engines 目录失败：\(error.localizedDescription)")
        }

        let installedWineRoot = destDir.appendingPathComponent("engine", isDirectory: true).path
        if setAsDefault || defaultWineEngineRoot == nil {
            let supportDir = port86SupportDir
            let saved = await Task.detached(priority: .userInitiated) {
                try? DefaultEngineConfigStore.writeDefaultWineRoot(installedWineRoot, supportDir: supportDir)
            }.value
            defaultWineEngineRoot = saved ?? installedWineRoot
        }

        isDownloadingEngine = false
        activeDownloadOperationID = nil
        downloadPhase = ""
        downloadStatusText = ""
        operations.complete(id: operationID)
        completeOperationWithAutoDismiss(id: operationID)
        await refreshBottles()
        await refreshDoctor()
        return true
    }

    @discardableResult

    func downloadAndInstallGcenxAsset(_ asset: GcenxReleaseAsset, tagName: String) async -> Bool {
        guard let url = URL(string: asset.browserDownloadUrl) else {
            lastError = "Invalid download URL."
            return false
        }

        isDownloadingEngine = true
        lastError = nil
        let operationID = operations.start(
            kind: .engineInstall,
            title: "安装 Wine 引擎",
            phase: "下载",
            detail: asset.name,
            cancellable: true
        )
        activeDownloadOperationID = operationID
        downloadPhase = "downloading"
        downloadProgress = 0.0
        downloadedBytes = 0
        expectedBytes = Int64(asset.size)
        downloadStatusText = "0% · 0 B / \(formatByteCount(asset.size))"
        let preferredProxy = resolvePreferredProxy()
        appendConsole("[engine] downloading \(asset.browserDownloadUrl) (proxy: \(preferredProxy?.url ?? "direct"))")

        let fm = FileManager.default
        let tmpArchive = fm.temporaryDirectory.appendingPathComponent("port86-\(UUID().uuidString)-\(asset.name)")
        defer { try? fm.removeItem(at: tmpArchive) }

        do {
            try await downloadFileWithProgress(
                url: url,
                to: tmpArchive,
                expectedHint: Int64(asset.size),
                proxy: preferredProxy.map { ($0.host, $0.port) }
            )
        } catch {
            if preferredProxy != nil {
                downloadStatusText = "Proxy failed, retrying direct..."
                downloadedBytes = 0
                downloadProgress = 0.0
                do {
                    try await downloadFileWithProgress(url: url, to: tmpArchive, expectedHint: Int64(asset.size), proxy: nil)
                } catch {
                    lastError = "Download failed: \(error.localizedDescription)"
                    operations.fail(id: operationID, error: lastError ?? "Download failed.")
                    activeDownloadOperationID = nil
                    isDownloadingEngine = false
                    downloadPhase = ""
                    downloadStatusText = ""
                    return false
                }
            } else {
                lastError = "Download failed: \(error.localizedDescription)"
                operations.fail(id: operationID, error: lastError ?? "Download failed.")
                activeDownloadOperationID = nil
                isDownloadingEngine = false
                downloadPhase = ""
                downloadStatusText = ""
                return false
            }
        }

        downloadPhase = "extracting"
        operations.update(
            id: operationID,
            phase: "解压与校验",
            detail: asset.name,
            progress: 0.9
        )
        downloadProgress = 1.0
        downloadStatusText = "Extracting & verifying \(asset.name)..."
        let safeTag = tagName.replacingOccurrences(of: "/", with: "_")
        let destDir = defaultEnginesRoot.appendingPathComponent(safeTag, isDirectory: true)
        try? fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        let tarRes = await runExecutableDirect(path: "/usr/bin/tar", arguments: ["-xf", tmpArchive.path, "-C", destDir.path])
        if tarRes.exitCode == 0 {
            await stripQuarantineAttribute(at: destDir)
        }
        isDownloadingEngine = false
        activeDownloadOperationID = nil
        downloadPhase = ""
        downloadStatusText = ""
        if tarRes.exitCode != 0 {
            lastError = "Extraction failed: \(tarRes.stderr)"
            operations.fail(id: operationID, error: lastError ?? "Extraction failed.")
            return false
        }
        operations.complete(id: operationID)
        await refreshBottles()
        await refreshDoctor()
        return true
    }


    func containsValidWineBinary(in root: URL) -> Bool {
        let fm = FileManager.default
        let names = ["wine", "wine64", "wineloader"]
        let directBins = [
            root.appendingPathComponent("bin"),
            root.appendingPathComponent("engine/bin"),
            root.appendingPathComponent("wswine.bundle/bin"),
            root.appendingPathComponent("Contents/Resources/wine/bin"),
            root.appendingPathComponent("Contents/SharedSupport/wine/bin"),
        ]
        for binDir in directBins {
            for name in names {
                let p = binDir.appendingPathComponent(name).path
                if fm.isExecutableFile(atPath: p) {
                    return true
                }
            }
        }
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        for case let fileURL as URL in enumerator {
            let relComponents = fileURL.pathComponents.dropFirst(root.pathComponents.count)
            if relComponents.count > 6 {
                enumerator.skipDescendants()
                continue
            }
            let last = fileURL.lastPathComponent
            if names.contains(last) && fileURL.deletingLastPathComponent().lastPathComponent == "bin" && fm.isExecutableFile(atPath: fileURL.path) {
                return true
            }
        }
        return false
    }

    func importLocalWineEngine(url: URL) async -> Bool {
        let fm = FileManager.default
        isDownloadingEngine = true
        let operationID = operations.start(
            kind: .engineInstall,
            title: "导入 Wine 引擎",
            phase: "校验",
            detail: url.lastPathComponent,
            cancellable: false
        )
        activeDownloadOperationID = operationID
        downloadPhase = "extracting"
        lastError = nil
        try? fm.createDirectory(at: defaultEnginesRoot, withIntermediateDirectories: true)

        let low = url.lastPathComponent.lowercased()
        if url.pathExtension.lowercased() == "app" {
            guard containsValidWineBinary(in: url) else {
                lastError = "所选 .app 中未包含有效的 Wine 可执行文件 (bin/wine, wine64 或 wineloader)。"
                operations.fail(id: operationID, error: lastError ?? "Invalid Wine engine.")
                activeDownloadOperationID = nil
                isDownloadingEngine = false
                downloadPhase = ""
                return false
            }
            let dest = defaultEnginesRoot.appendingPathComponent(url.lastPathComponent, isDirectory: true)
            try? fm.removeItem(at: dest)
            do {
                try fm.copyItem(at: url, to: dest)
                await stripQuarantineAttribute(at: dest)
            } catch {
                lastError = error.localizedDescription
                operations.fail(id: operationID, error: lastError ?? "Wine import failed.")
                activeDownloadOperationID = nil
                isDownloadingEngine = false
                downloadPhase = ""
                return false
            }
        } else if low.hasSuffix(".tar.xz") || low.hasSuffix(".tar.gz") || low.hasSuffix(".tgz") || low.hasSuffix(".txz") {
            let stem = url.deletingPathExtension().deletingPathExtension().lastPathComponent
            let dest = defaultEnginesRoot.appendingPathComponent(stem.isEmpty ? "ImportedWine" : stem, isDirectory: true)
            let existedBefore = fm.fileExists(atPath: dest.path)
            try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
            downloadStatusText = "Extracting \(url.lastPathComponent)..."
            let res = await runExecutableDirect(path: "/usr/bin/tar", arguments: ["-xf", url.path, "-C", dest.path])
            if res.exitCode != 0 {
                if !existedBefore { try? fm.removeItem(at: dest) }
                lastError = "Extraction failed: \(res.stderr)"
                operations.fail(id: operationID, error: lastError ?? "Extraction failed.")
                activeDownloadOperationID = nil
                isDownloadingEngine = false
                downloadPhase = ""
                downloadStatusText = ""
                return false
            }
            guard containsValidWineBinary(in: dest) else {
                if !existedBefore { try? fm.removeItem(at: dest) }
                lastError = "压缩包中未检测到有效的 Wine 可执行文件 (bin/wine, wine64 或 wineloader)。"
                operations.fail(id: operationID, error: lastError ?? "Invalid Wine engine.")
                activeDownloadOperationID = nil
                isDownloadingEngine = false
                downloadPhase = ""
                downloadStatusText = ""
                return false
            }
            await stripQuarantineAttribute(at: dest)
        } else {
            lastError = "Select a Wine *.app bundle or .tar.xz/.tar.gz archive."
            operations.fail(id: operationID, error: lastError ?? "Unsupported Wine bundle.")
            activeDownloadOperationID = nil
            isDownloadingEngine = false
            downloadPhase = ""
            return false
        }

        isDownloadingEngine = false
        activeDownloadOperationID = nil
        downloadPhase = ""
        downloadStatusText = ""
        await refreshBottles()
        await refreshDoctor()
        operations.complete(id: operationID)
        return true
    }

    // MARK: - Graphics Translation Layers (D3DMetal-x86 / DXVK-macOS / DXMT)

    func refreshLayers() async {
        let supportDir = port86SupportDir
        let runtimePath = resolvedRuntimePath
        let scanned = await Task.detached(priority: .utility) {
            Self.scanGraphicsLayersNative(supportDir: supportDir, resolvedRuntimePath: runtimePath)
        }.value
        graphicsLayers = scanned
        layersDir = defaultLayersRoot.path
        layersState = .ready(scanned)
    }

    func fetchLayerReleases(kind: String) async {
        guard let managed = ManagedLayerKind(rawValue: kind) else { return }
        await fetchManagedLayerReleases(kind: managed)
    }

    func downloadAndInstallLayer(kind: String, asset: GcenxReleaseAsset, tagName: String) async -> Bool {
        guard let managed = ManagedLayerKind(rawValue: kind) else { return false }
        let release = GcenxRelease(tagName: tagName, name: tagName, prerelease: false, publishedAt: nil, assets: [asset])
        return await installManagedLayer(kind: managed, release: release)
    }

    func importLocalLayer(kind: String, url: URL) async -> Bool {
        guard let managed = ManagedLayerKind(rawValue: kind) else { return false }
        isInstallingLayer = true
        activeLayerKind = kind
        lastError = nil
        let operationID = operations.start(
            kind: .graphicsLayer,
            title: "导入 \(managed.displayLabel)",
            phase: "校验本地层",
            detail: url.lastPathComponent,
            cancellable: false
        )
        activeDownloadOperationID = operationID
        layerDownloadPhase = "extracting"
        layerDownloadProgress = 0.5
        layerDownloadStatusText = url.lastPathComponent

        let supportDir = port86SupportDir
        let result: Result<String, Error> = await Task.detached(priority: .userInitiated) {
            do {
                var isDir: ObjCBool = false
                let fm = FileManager.default
                if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    let kindRoot = supportDir.appendingPathComponent("Layers/\(managed.storageFolderName)", isDirectory: true)
                    try fm.createDirectory(at: kindRoot, withIntermediateDirectories: true)
                    let dest = kindRoot.appendingPathComponent(url.lastPathComponent, isDirectory: true)
                    try? fm.removeItem(at: dest)
                    try fm.copyItem(at: url, to: dest)
                    let meta = LayerCurrentMetadata(
                        kind: managed.rawValue,
                        version: url.lastPathComponent,
                        path: dest.path,
                        sha256: nil,
                        sourceUrl: url.path,
                        installedAt: Int(Date().timeIntervalSince1970)
                    )
                    let enc = JSONEncoder()
                    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try enc.encode(meta).write(to: kindRoot.appendingPathComponent("current.json"), options: .atomic)
                    return .success(dest.path)
                } else {
                    let sha = (try? Self.computeFileSHA256(at: url)) ?? ""
                    let installed = try Self.extractAndInstallLayerSync(
                        kind: managed,
                        archiveURL: url,
                        version: url.deletingPathExtension().lastPathComponent,
                        sha256: sha,
                        sourceURL: url.path,
                        supportDir: supportDir
                    )
                    return .success(installed)
                }
            } catch {
                return .failure(error)
            }
        }.value

        isInstallingLayer = false
        activeLayerKind = ""
        activeDownloadOperationID = nil
        layerDownloadPhase = ""
        layerDownloadStatusText = ""

        switch result {
        case .success:
            if managed == .d3dmetal { discoverPaths() }
            await refreshLayers()
            completeOperationWithAutoDismiss(id: operationID)
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }

    func removeLayer(kind: String) async -> Bool {
        await removeLayerNative(kind: kind)
    }


    func cleanCache(exe: String?, staleOnly: Bool, all: Bool) async {
        lastError = nil
        let operationID = operations.start(
            kind: .cacheMaintenance,
            title: "清理着色器缓存",
            phase: staleOnly ? "清理旧版本缓存…" : (all ? "清理全部着色器缓存…" : "清理 \(exe ?? "") 缓存…"),
            detail: exe ?? (staleOnly ? "stale-only" : "all"),
            cancellable: false
        )
        let result: Result<ShaderCacheCleanResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let res = try ShaderCacheManager.clean(exe: exe, staleOnly: staleOnly, all: all)
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let res):
            let msg = "[cache] Cleaned \(res.removedCount) item(s), freed \(formatByteCount(res.freedBytes))"
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            operations.update(id: operationID, phase: "清理完成", detail: "释放 \(formatByteCount(res.freedBytes))", progress: 1.0)
            completeOperationWithAutoDismiss(id: operationID)
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
        }
        await refreshCache()
    }

    func exportCache(exe: String, destinationURL: URL) async {
        lastError = nil
        let operationID = operations.start(
            kind: .cacheMaintenance,
            title: "导出着色器缓存",
            phase: "正在归档 \(exe) 着色器缓存…",
            detail: destinationURL.lastPathComponent,
            cancellable: false
        )
        let result: Result<ShaderCacheExportResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let res = try ShaderCacheManager.exportCache(exe: exe, destinationURL: destinationURL)
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let res):
            let msg = "[cache] Exported \(res.exportedFiles.count) file(s) -> \(res.destinationPath) (\(formatByteCount(res.archiveBytes)))"
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            operations.update(id: operationID, phase: "导出完成", detail: "\(res.exportedFiles.count) 个文件", progress: 1.0)
            completeOperationWithAutoDismiss(id: operationID)
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
        }
    }

    func importCache(archiveURL: URL, exe: String) async {
        lastError = nil
        let operationID = operations.start(
            kind: .cacheMaintenance,
            title: "导入着色器缓存",
            phase: "正在校验并解包 \(archiveURL.lastPathComponent)…",
            detail: exe,
            cancellable: false
        )
        let result: Result<ShaderCacheImportResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let res = try ShaderCacheManager.importCache(archiveURL: archiveURL, exe: exe)
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let res):
            let msg = "[cache] Imported \(res.importedFiles.count) file(s) into \(res.targetDirectory)"
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            operations.update(id: operationID, phase: "导入完成", detail: "\(res.importedFiles.count) 个文件", progress: 1.0)
            completeOperationWithAutoDismiss(id: operationID)
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
        }
        await refreshCache()
    }

}
