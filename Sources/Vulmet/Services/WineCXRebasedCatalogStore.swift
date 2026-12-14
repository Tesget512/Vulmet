import Darwin
import Foundation
import VulmetKit

@MainActor
final class WineCXRebasedCatalogStore: ObservableObject {
    @Published private(set) var releases: [WineCXRebasedRelease] = []
    @Published private(set) var isFetching: Bool = false
    @Published private(set) var lastError: String?
    @Published private(set) var installingTag: String?

    func isInstalled(_ release: WineCXRebasedRelease, in engines: [WineEngineInfo]) -> Bool {
        let dirName = WineCXRebasedCatalog.engineDirectoryName(forTag: release.tagName)
        return engines.contains { engine in
            engine.engineId == dirName || engine.wineRoot.contains("/\(dirName)/") || engine.wineRoot.hasSuffix("/\(dirName)")
        }
    }

    func hasInstalledRebasedEngine(in engines: [WineEngineInfo]) -> Bool {
        engines.contains { engine in
            engine.resolvedCapabilities.channel == .winecxPatched
                || (engine.engineId?.hasPrefix("winecx-rebased-") == true)
                || engine.wineRoot.contains("/winecx-rebased-")
        }
    }

    func fetchReleases(using backend: BackendService) async {
        guard !isFetching else { return }
        isFetching = true
        defer { isFetching = false }
        lastError = nil

        guard let url = URL(string: WineCXRebasedCatalog.releasesAPIURL) else {
            lastError = "无效的发行版 API 地址。"
            return
        }
        do {
            let preferredProxy = await backend.resolvePreferredProxyAsync()
            let data = try await backend.fetchDataWithProxyFallback(
                url: url,
                preferredProxy: preferredProxy,
                allowMetadataMirrorFallback: true
            )
            let parsed = try WineCXRebasedCatalog.parseReleases(from: data)
            releases = parsed
            backend.appendConsole("[engine] fetched \(parsed.count) release(s) from \(WineCXRebasedCatalog.repository)")
        } catch {
            lastError = "拉取 \(WineCXRebasedCatalog.repository) 发行版列表失败：\(error.localizedDescription)"
            backend.appendConsole("[engine] failed to fetch \(WineCXRebasedCatalog.repository): \(error.localizedDescription)")
        }
    }

    @discardableResult
    func downloadAndInstall(
        _ release: WineCXRebasedRelease,
        asset: WineCXRebasedReleaseAsset,
        backend: BackendService,
        setAsDefault: Bool = false
    ) async -> Bool {
        guard !backend.isDownloadingEngine else { return false }
        guard let archiveURL = URL(string: asset.browserDownloadUrl) else {
            lastError = "无效的下载地址：\(asset.browserDownloadUrl)"
            return false
        }

        let engineID = WineCXRebasedCatalog.engineDirectoryName(forTag: release.tagName)
        let displayTitle = "WineCX Rebased (\(release.tagName))"

        installingTag = release.tagName
        lastError = nil
        backend.isDownloadingEngine = true
        backend.lastError = nil

        let operationID = backend.operations.start(
            kind: .engineInstall,
            title: "安装 \(displayTitle)",
            phase: "下载",
            detail: asset.name,
            cancellable: true
        )
        backend.activeDownloadOperationID = operationID
        backend.downloadProgressStore.updateEngineProgress(
            progress: 0.0,
            downloadedBytes: 0,
            expectedBytes: Int64(asset.size),
            phase: "downloading",
            statusText: "准备下载 \(displayTitle)…",
            force: true
        )

        let preferredProxy = await backend.resolvePreferredProxyAsync()
        backend.appendConsole(
            "[engine] installing \(displayTitle) from \(asset.browserDownloadUrl) (proxy: \(preferredProxy?.url ?? "direct"), setAsDefault: \(setAsDefault))"
        )

        let tmpArchive = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-\(UUID().uuidString)-\(asset.name)")
        let enginesRoot = backend.defaultEnginesRoot
        let stagingDir = enginesRoot
            .appendingPathComponent(".staging-\(engineID)-\(UUID().uuidString)", isDirectory: true)

        defer {
            Task.detached(priority: .utility) {
                let fm = FileManager.default
                try? fm.removeItem(at: tmpArchive)
                try? fm.removeItem(at: stagingDir)
            }
        }

        func failInstall(_ message: String) -> Bool {
            lastError = message
            backend.lastError = message
            backend.operations.fail(id: operationID, error: message)
            backend.activeDownloadOperationID = nil
            backend.isDownloadingEngine = false
            backend.downloadProgressStore.resetEngineProgress()
            installingTag = nil
            return false
        }

        var expectedSha256 = release.expectedSha256
        let hasPublishedSha256 = (expectedSha256 != nil || asset.sha256AssetUrl != nil)
        if expectedSha256 == nil, let sidecarUrl = asset.sha256AssetUrl {
            do {
                expectedSha256 = try await fetchSha256Sidecar(
                    url: sidecarUrl,
                    expectedFilename: asset.name,
                    preferredProxy: preferredProxy,
                    backend: backend
                )
            } catch {
                return failInstall("\(displayTitle) SHA-256 校验文件获取或解析失败，已中止安装：\(error.localizedDescription)")
            }
        } else if !hasPublishedSha256 {
            backend.appendConsole(
                "[engine] release \(release.tagName) has no published SHA-256 sidecar; enforcing official GitHub HTTPS download without third-party mirrors"
            )
        }

        let computedSha256: String
        do {
            computedSha256 = try await backend.downloadArchiveWithFallback(
                url: archiveURL,
                to: tmpArchive,
                expectedHint: Int64(asset.size),
                preferredProxy: preferredProxy,
                progressBase: 0.0,
                progressSpan: 0.84,
                label: displayTitle,
                operationID: operationID,
                expectedSha256: expectedSha256,
                requireSha256: hasPublishedSha256
            )
        } catch {
            return failInstall("\(displayTitle) 下载失败：\(error.localizedDescription)")
        }

        backend.downloadProgressStore.updateEngineProgress(
            progress: 0.86,
            phase: "verifying",
            statusText: "正在校验 SHA-256…",
            force: true
        )
        backend.operations.update(id: operationID, phase: "校验 SHA-256", detail: asset.name, progress: 0.86)

        if let expectedSha256, computedSha256.lowercased() != expectedSha256.lowercased() {
            await Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: tmpArchive)
            }.value
            return failInstall(
                "\(displayTitle) SHA-256 校验失败（期望 \(expectedSha256.prefix(16))…，实际 \(computedSha256.prefix(16))…）"
            )
        }

        backend.downloadProgressStore.updateEngineProgress(
            progress: 0.90,
            phase: "extracting",
            statusText: "正在解压 \(asset.name)…",
            force: true
        )
        backend.operations.update(id: operationID, phase: "解压与部署", detail: asset.name, progress: 0.90)

        let createDirsResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: enginesRoot, withIntermediateDirectories: true)
                try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        if case .failure(let error) = createDirsResult {
            return failInstall("无法创建引擎暂存目录：\(error.localizedDescription)")
        }

        let extractRes = await backend.extractWineArchive(archiveURL: tmpArchive, to: stagingDir)
        guard extractRes.exitCode == 0 else {
            return failInstall("\(displayTitle) 解压失败：\(extractRes.stderr)")
        }

        let resolvedRoot = await Task.detached(priority: .userInitiated) {
            WineCXRebasedCatalog.resolveExtractedWineRoot(in: stagingDir)
        }.value
        guard let wineRootURL = resolvedRoot,
              let wineBinaryURL = WineCXRebasedCatalog.resolveWineBinary(in: wineRootURL) else {
            return failInstall("解压后的 \(asset.name) 中未找到有效 Wine 可执行文件（已检查 engine/bin/wine、Wine/bin/wine、Libraries/Wine/bin/wine 与顶层 bin/wine）。")
        }

        // Keep the extracted relative tree intact so `@loader_path` links between Wine/bin and Wine/lib stay valid.
        let wineSubdir = WineCXRebasedCatalog.relativeSubdir(of: wineRootURL, inside: stagingDir)

        backend.downloadProgressStore.updateEngineProgress(
            progress: 0.94,
            statusText: "正在清除隔离属性并读取精确版本…",
            force: true
        )
        backend.operations.update(id: operationID, phase: "验证版本", detail: wineSubdir, progress: 0.94)

        await backend.stripQuarantineAttribute(at: stagingDir)

        let probedVersion = await Self.probeWineVersionClean(binaryURL: wineBinaryURL)
        let resolvedVersion: String
        if let probedVersion, !probedVersion.isEmpty {
            resolvedVersion = probedVersion
        } else if let hint = release.upstreamWineVersionHint, !hint.isEmpty {
            resolvedVersion = "wine-\(hint)"
        } else {
            resolvedVersion = release.tagName
        }

        let meta: [String: Any] = [
            "channel": WineEngineChannel.winecxPatched.rawValue,
            "display_name": displayTitle,
            "flavor": WineEngineFlavor.winecx.rawValue,
            "has_gstreamer": true,
            "id": engineID,
            "installed_at": Int(Date().timeIntervalSince1970),
            "license": "LGPL-2.1+",
            "sha256": computedSha256,
            "source_repo": WineCXRebasedCatalog.repository,
            "source_url": asset.browserDownloadUrl,
            "supports_d3dmetal": true,
            "supports_d3dmetal_abi": true,
            "supports_msync": true,
            "tag": release.tagName,
            "version": resolvedVersion,
            "wine_subdir": wineSubdir,
        ]
        if let metaData = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
            let writeResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    try metaData.write(
                        to: stagingDir.appendingPathComponent("vulmet-engine.json"),
                        options: .atomic
                    )
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            if case .failure(let error) = writeResult {
                return failInstall("写入 vulmet-engine.json 失败：\(error.localizedDescription)")
            }
        }

        let destDir = enginesRoot.appendingPathComponent(engineID, isDirectory: true)
        let deployResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let fm = FileManager.default
                if fm.fileExists(atPath: destDir.path) {
                    _ = try fm.replaceItemAt(
                        destDir,
                        withItemAt: stagingDir,
                        backupItemName: nil,
                        options: [.usingNewMetadataOnly]
                    )
                } else {
                    try fm.moveItem(at: stagingDir, to: destDir)
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        if case .failure(let error) = deployResult {
            return failInstall("部署 \(displayTitle) 到 Engines 目录失败：\(error.localizedDescription)")
        }

        let installedWineRoot = destDir.appendingPathComponent(wineSubdir, isDirectory: true).standardizedFileURL.path
        if setAsDefault {
            let supportDir = backend.vulmetSupportDir
            let saved = await Task.detached(priority: .userInitiated) {
                try? DefaultEngineConfigStore.writeDefaultWineRoot(installedWineRoot, supportDir: supportDir)
            }.value
            backend.defaultWineEngineRoot = saved ?? installedWineRoot
        }

        backend.appendConsole(
            "[engine] installed \(displayTitle) (\(resolvedVersion)) at \(installedWineRoot) (setAsDefault: \(setAsDefault))"
        )
        backend.isDownloadingEngine = false
        backend.activeDownloadOperationID = nil
        backend.downloadProgressStore.resetEngineProgress(progress: 1.0)
        installingTag = nil
        backend.finishOperation(
            id: operationID,
            phase: "安装完成",
            detail: displayTitle,
            autoDismissDelay: 2.0
        )
        await backend.refreshEngines()
        await backend.refreshDoctor()
        return true
    }

    private func fetchSha256Sidecar(
        url: String,
        expectedFilename: String,
        preferredProxy: (url: String, host: String, port: Int)?,
        backend: BackendService
    ) async throws -> String {
        guard let sidecarURL = URL(string: url),
              sidecarURL.scheme?.lowercased() == "https" else {
            throw DownloadChecksumError.sidecarFetchFailed(url: url, reason: "无效的 HTTPS 校验文件地址")
        }

        // Fetch the SHA-256 sidecar exclusively from the official upstream HTTPS origin
        // (never via third-party proxy mirrors) so a compromised mirror cannot forge both files.
        let systemProxy = await backend.resolveSystemProxyAsync()
        let hasSystemProxy = systemProxy.isEnabled || preferredProxy != nil
        let modes: [URLSessionProxyMode] = hasSystemProxy ? [.system, .direct] : [.direct]

        var fetchedData: Data?
        var lastError: Error?
        for mode in modes {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 15
            cfg.timeoutIntervalForResource = 30
            DownloadSourceResolver.applyNoCachePolicy(to: cfg)
            cfg.httpAdditionalHeaders = ["User-Agent": "Vulmet/0.3.0"]
            switch mode {
            case .system:
                break
            case .direct:
                cfg.connectionProxyDictionary = [:]
            case .explicit(let config):
                cfg.connectionProxyDictionary = config.urlSessionProxyDictionary() ?? [:]
            }
            let session = URLSession(configuration: cfg)
            defer { session.invalidateAndCancel() }
            do {
                let request = DownloadSourceResolver.makeNoCacheURLRequest(
                    url: sidecarURL,
                    timeout: 15,
                    additionalHeaders: ["User-Agent": "Vulmet/0.3.0"]
                )
                let (data, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw NSError(
                        domain: "VulmetHTTP",
                        code: http.statusCode,
                        userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]
                    )
                }
                fetchedData = data
                break
            } catch {
                lastError = error
            }
        }

        guard let data = fetchedData else {
            throw DownloadChecksumError.sidecarFetchFailed(
                url: url,
                reason: lastError?.localizedDescription ?? "请求失败"
            )
        }
        guard let text = String(data: data, encoding: .utf8),
              let parsed = LayerCatalog.parseSha256(from: text, expectedFilename: expectedFilename) else {
            throw DownloadChecksumError.sidecarParseFailed(url: url, filename: expectedFilename)
        }
        return parsed
    }

    private nonisolated static func drainPipeSafely(_ handle: FileHandle) -> Data {
        let fd = handle.fileDescriptor
        guard fd >= 0 else { return Data() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                result.append(contentsOf: buffer[0..<n])
            } else if n == 0 {
                break
            } else {
                if errno == EINTR { continue }
                break
            }
        }
        return result
    }

    private nonisolated static func probeWineVersionClean(binaryURL: URL) async -> String? {
        await Task.detached(priority: .utility) {
            Self.probeWineVersionCleanSync(binaryURL: binaryURL)
        }.value
    }

    private nonisolated static func probeWineVersionCleanSync(binaryURL: URL) -> String? {
        final class DataBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = Data()
            func set(_ data: Data) {
                lock.lock()
                value = data
                lock.unlock()
            }
            func get() -> Data {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let proc = Process()
        proc.executableURL = binaryURL
        proc.arguments = ["--version"]
        proc.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSHomeDirectory(),
            "LC_ALL": "C",
        ]
        proc.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            try? outPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForWriting.close()
            return nil
        }
        // Close parent-side write ends so EOF is delivered as soon as the child exits.
        try? outPipe.fileHandleForWriting.close()
        try? errPipe.fileHandleForWriting.close()
        defer {
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
        }

        // Drain stdout and stderr concurrently before waitUntilExit() to prevent 64 KB pipe buffer deadlock.
        let outBox = DataBox()
        let ioGroup = DispatchGroup()
        ioGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.set(Self.drainPipeSafely(outPipe.fileHandleForReading))
            ioGroup.leave()
        }
        ioGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            _ = Self.drainPipeSafely(errPipe.fileHandleForReading)
            ioGroup.leave()
        }
        ioGroup.wait()
        proc.waitUntilExit()
        let outData = outBox.get()
        guard proc.terminationStatus == 0,
              let text = String(data: outData, encoding: .utf8) else {
            return nil
        }
        return WineCXRebasedCatalog.parseVersionOutput(text)
    }
}
