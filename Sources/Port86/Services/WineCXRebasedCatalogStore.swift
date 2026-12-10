import Foundation
import Port86Kit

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
        lastError = nil

        let url = WineCXRebasedCatalog.releasesAPIURL
        let preferredProxy = await backend.resolvePreferredProxyAsync()
        var res: ProcessResult
        if let preferredProxy {
            res = await backend.runExecutableDirect(
                path: "/usr/bin/curl",
                arguments: [
                    "-fsSL", "--max-time", "20",
                    "-x", preferredProxy.url,
                    "-H", "Accept: application/vnd.github+json",
                    url,
                ]
            )
            if res.exitCode != 0 {
                res = await backend.runExecutableDirect(
                    path: "/usr/bin/curl",
                    arguments: [
                        "-fsSL", "--max-time", "15",
                        "-H", "Accept: application/vnd.github+json",
                        url,
                    ]
                )
            }
        } else {
            res = await backend.runExecutableDirect(
                path: "/usr/bin/curl",
                arguments: [
                    "-fsSL", "--max-time", "15",
                    "-H", "Accept: application/vnd.github+json",
                    url,
                ]
            )
        }

        isFetching = false
        guard res.exitCode == 0 else {
            let detail = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            lastError = "拉取 \(WineCXRebasedCatalog.repository) 发行版列表失败：\(detail.isEmpty ? "exit \(res.exitCode)" : detail)"
            backend.appendConsole("[engine] failed to fetch \(WineCXRebasedCatalog.repository): \(detail)")
            return
        }
        guard let data = res.stdout.data(using: .utf8) else {
            lastError = "无法解析 GitHub Releases 响应编码。"
            return
        }
        do {
            let parsed = try WineCXRebasedCatalog.parseReleases(from: data)
            releases = parsed
            backend.appendConsole("[engine] fetched \(parsed.count) release(s) from \(WineCXRebasedCatalog.repository)")
        } catch {
            lastError = "解析 \(WineCXRebasedCatalog.repository) 发行版 JSON 失败：\(error.localizedDescription)"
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
        backend.downloadPhase = "downloading"
        backend.downloadProgress = 0.0
        backend.downloadedBytes = 0
        backend.expectedBytes = Int64(asset.size)
        backend.downloadStatusText = "准备下载 \(displayTitle)…"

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
            backend.downloadPhase = ""
            backend.downloadStatusText = ""
            installingTag = nil
            return false
        }

        do {
            try await backend.downloadArchiveWithFallback(
                url: archiveURL,
                to: tmpArchive,
                expectedHint: Int64(asset.size),
                preferredProxy: preferredProxy,
                progressBase: 0.0,
                progressSpan: 0.84,
                label: displayTitle,
                operationID: operationID
            )
        } catch {
            return failInstall("\(displayTitle) 下载失败：\(error.localizedDescription)")
        }

        backend.downloadPhase = "verifying"
        backend.downloadProgress = 0.86
        backend.downloadStatusText = "正在校验 SHA-256…"
        backend.operations.update(id: operationID, phase: "校验 SHA-256", detail: asset.name, progress: 0.86)

        let computedSha256: String
        do {
            computedSha256 = try await Task.detached(priority: .userInitiated) {
                try BackendService.computeFileSHA256(at: tmpArchive)
            }.value
        } catch {
            return failInstall("无法计算归档 SHA-256：\(error.localizedDescription)")
        }

        var expectedSha256 = release.expectedSha256
        if expectedSha256 == nil, let sidecarUrl = asset.sha256AssetUrl {
            expectedSha256 = await fetchSha256Sidecar(
                url: sidecarUrl,
                preferredProxy: preferredProxy,
                backend: backend
            )
        }
        if let expectedSha256, computedSha256.lowercased() != expectedSha256.lowercased() {
            return failInstall(
                "\(displayTitle) SHA-256 校验失败（期望 \(expectedSha256.prefix(16))…，实际 \(computedSha256.prefix(16))…）"
            )
        }

        backend.downloadPhase = "extracting"
        backend.downloadProgress = 0.90
        backend.downloadStatusText = "正在解压 \(asset.name)…"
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

        backend.downloadProgress = 0.94
        backend.downloadStatusText = "正在清除隔离属性并读取精确版本…"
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
                    try fm.removeItem(at: destDir)
                }
                try fm.moveItem(at: stagingDir, to: destDir)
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
            let supportDir = backend.port86SupportDir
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
        backend.downloadPhase = ""
        backend.downloadStatusText = ""
        installingTag = nil
        backend.completeOperationWithAutoDismiss(id: operationID)
        await backend.refreshBottles()
        await backend.refreshDoctor()
        return true
    }

    private func fetchSha256Sidecar(
        url: String,
        preferredProxy: (url: String, host: String, port: Int)?,
        backend: BackendService
    ) async -> String? {
        var args = ["-fsSL", "--max-time", "15"]
        if let preferredProxy {
            args += ["-x", preferredProxy.url]
        }
        args.append(url)
        var res = await backend.runExecutableDirect(path: "/usr/bin/curl", arguments: args)
        if res.exitCode != 0 && preferredProxy != nil {
            res = await backend.runExecutableDirect(path: "/usr/bin/curl", arguments: ["-fsSL", "--max-time", "15", url])
        }
        guard res.exitCode == 0 else { return nil }
        return WineCXRebasedCatalog.parseSha256SidecarText(res.stdout)
    }

    private nonisolated static func probeWineVersionClean(binaryURL: URL) async -> String? {
        await Task.detached(priority: .utility) {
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
                try? errPipe.fileHandleForReading.close()
                return nil
            }
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            _ = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            guard proc.terminationStatus == 0,
                  let text = String(data: outData, encoding: .utf8) else {
                return nil
            }
            return WineCXRebasedCatalog.parseVersionOutput(text)
        }.value
    }
}
