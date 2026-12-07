import AppKit
import Foundation
import Port86Kit

// MARK: - Steam Domain Service

@MainActor
extension BackendService {
    func refreshSteamStatus() async {
        let prefixURL = managedSteamPrefixURL
        let nativeStatus = await Task.detached(priority: .utility) {
            Self.scanSteamStatusNative(steamPrefixURL: prefixURL)
        }.value
        steamStatus = nativeStatus
        steamState = .ready(nativeStatus)
    }

    func installSteam() async -> Bool {
        isSteamBusy = true
        defer { isSteamBusy = false }
        lastError = nil

        guard let engine = preferredWineEngine else {
            lastError = "未检测到已安装的 Wine 引擎，请先在「设置 → Wine 引擎」安装或导入 Wine。"
            return false
        }

        let steamPrefixURL = managedSteamPrefixURL
        let supportDir = port86SupportDir
        let operationID = operations.start(
            kind: .steamInstall,
            title: "安装 Steam",
            phase: "准备 Steam 容器…",
            detail: steamPrefixURL.path,
            cancellable: true
        )

        // 1. Reuse already-installed Steam container if present.
        if SteamIsolationManager.findSteamRoot(in: steamPrefixURL.path) != nil {
            operations.update(id: operationID, phase: "Steam 已安装", detail: steamPrefixURL.path, progress: 1.0)
            completeOperationWithAutoDismiss(id: operationID)
            await refreshSteamStatus()
            return true
        }

        // 2. Initialize managed Steam prefix if system.reg is absent.
        let fm = FileManager.default
        if !fm.fileExists(atPath: steamPrefixURL.appendingPathComponent("system.reg").path) {
            operations.update(id: operationID, phase: "初始化 Steam 隔离容器…", progress: 0.1)
            let initRes: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    try fm.createDirectory(at: steamPrefixURL, withIntermediateDirectories: true)
                    let bootEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
                        backend: .wine,
                        wineRoot: engine.wineRoot,
                        frameworksDir: engine.frameworksDir,
                        prefixPath: steamPrefixURL.path,
                        baseEnv: ProcessInfo.processInfo.environment
                    ))
                    let res = Self.runProcessSync(
                        executable: engine.runner,
                        arguments: ["wineboot", "--init"],
                        environment: bootEnv,
                        currentDirectory: steamPrefixURL.path
                    )
                    guard res.exitCode == 0 else {
                        throw NSError(
                            domain: "Port86Steam",
                            code: Int(res.exitCode),
                            userInfo: [NSLocalizedDescriptionKey: "wineboot --init failed: \(res.stderr)"]
                        )
                    }
                    let wineserver = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path
                    if fm.isExecutableFile(atPath: wineserver) {
                        _ = Self.runProcessSync(executable: wineserver, arguments: ["-w"], environment: bootEnv, currentDirectory: nil)
                    }
                    let isRetina = true
                    try WineRegistryEditor.applyRetinaMode(prefixPath: steamPrefixURL.path, enabled: isRetina, dpi: 144)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            if case .failure(let err) = initRes {
                lastError = err.localizedDescription
                operations.fail(id: operationID, error: err.localizedDescription)
                return false
            }
        }

        // 3. Download official SteamSetup.exe if missing or truncated.
        let setupURL = steamPrefixURL.appendingPathComponent("drive_c/Port86Downloads/SteamSetup.exe")
        let existingSize = ((try? fm.attributesOfItem(atPath: setupURL.path)[.size]) as? NSNumber)?.int64Value ?? 0
        if existingSize < 1_000_000 {
            operations.update(id: operationID, phase: "下载官方 SteamSetup.exe…", progress: 0.2)
            do {
                try await downloadFileWithProxyFallback(
                    url: SteamIsolationManager.steamSetupURL,
                    to: setupURL,
                    expectedHint: 2_600_000,
                    preferredProxy: resolvePreferredProxy(),
                    progressBase: 0.2,
                    progressSpan: 0.35,
                    label: "SteamSetup.exe",
                    operationID: operationID
                )
            } catch {
                lastError = "下载 Steam 安装包失败：\(error.localizedDescription)"
                operations.fail(id: operationID, error: lastError ?? error.localizedDescription)
                return false
            }
        }

        if cancelledOperationIDs.remove(operationID) != nil {
            operations.cancel(id: operationID)
            return false
        }

        // 4. Execute SteamSetup.exe silently inside MoltenVK-free .wine environment.
        operations.update(id: operationID, phase: "静默安装 Steam 客户端…", detail: setupURL.lastPathComponent, progress: 0.6)
        let wineEnv = Self.prepareMoltenVKFreeWineEnvironmentSync(
            engine: engine,
            prefixPath: steamPrefixURL.path,
            supportDir: supportDir,
            baseEnv: buildHostEnvironment()
        )
        let installRes = await runExecutableStreaming(
            path: engine.runner,
            arguments: [setupURL.path, "/S"],
            environment: wineEnv,
            currentDirectory: steamPrefixURL.path,
            operationID: operationID
        )

        if cancelledOperationIDs.remove(operationID) != nil {
            operations.cancel(id: operationID)
            return false
        }

        let wineserver = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path
        if fm.isExecutableFile(atPath: wineserver) {
            _ = await Task.detached(priority: .utility) {
                Self.runProcessSync(executable: wineserver, arguments: ["-w"], environment: wineEnv, currentDirectory: nil)
            }.value
        }

        guard installRes.exitCode == 0,
              SteamIsolationManager.findSteamRoot(in: steamPrefixURL.path) != nil else {
            let stderrSummary = LogNoiseFilter.errorSummary(installRes.stderr)
            let fallbackSummary = LogNoiseFilter.errorSummary(installRes.stdout)
            lastError = !stderrSummary.isEmpty ? stderrSummary : (!fallbackSummary.isEmpty ? fallbackSummary : "Steam 安装失败（exit \(installRes.exitCode)）")
            operations.fail(id: operationID, error: lastError ?? "Steam 安装失败")
            return false
        }

        operations.update(id: operationID, phase: "配置 Steam CEF 隔离补丁…", progress: 0.9)
        let dxvkLayer = installedLayerPath(for: .dxvk)
        let layersRoot = defaultLayersRoot
        let mode = steamMode
        let wineRoot = engine.wineRoot
        _ = await Task.detached(priority: .utility) {
            let sources = SteamIsolationManager.locateDXVKSources(
                dxvkLayerDir: dxvkLayer,
                wineRoot: wineRoot,
                layersDir: layersRoot
            )
            return try? SteamIsolationManager.patchSteamWebHelper(
                prefixPath: steamPrefixURL.path,
                mode: mode,
                resumeUpdates: false,
                dxvkSources: sources
            )
        }.value

        operations.update(id: operationID, phase: "Steam 安装完成", progress: 1.0)
        completeOperationWithAutoDismiss(id: operationID)
        await refreshPrefixes()
        await refreshSteamStatus()
        return true
    }

    func patchSteamWebHelper(mode: SteamCEFMode, resumeUpdates: Bool = false) async -> Bool {
        steamMode = mode
        isSteamBusy = true
        defer { isSteamBusy = false }
        lastError = nil

        let prefixPath = managedSteamPrefixURL.path
        let dxvkLayer = installedLayerPath(for: .dxvk)
        let wineRoot = preferredWineRoot
        let layersRoot = defaultLayersRoot
        let operationID = operations.start(
            kind: .graphicsLayer,
            title: "配置 Steam WebHelper 兼容补丁",
            phase: "写入 AppDefaults 与 CEF 隔离…",
            detail: mode.rawValue,
            cancellable: false
        )

        let result: Result<SteamIsolationResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let sources = SteamIsolationManager.locateDXVKSources(
                    dxvkLayerDir: dxvkLayer,
                    wineRoot: wineRoot.isEmpty ? nil : wineRoot,
                    layersDir: layersRoot
                )
                let res = try SteamIsolationManager.patchSteamWebHelper(
                    prefixPath: prefixPath,
                    mode: mode,
                    resumeUpdates: resumeUpdates,
                    dxvkSources: sources
                )
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let info):
            let summary = info.dxvkIsolated
                ? "[steam] Deployed isolated DXVK to \(info.cefDirs.count) CEF dir(s) + AppDefaults\\steamwebhelper.exe\\DllOverrides"
                : "[steam] Applied AppDefaults\\steamwebhelper.exe\\DllOverrides (builtin CEF fallback; updatesPaused=\(info.updatesPaused))"
            appendConsole(summary)
            operations.appendLog(id: operationID, text: summary)
            operations.update(id: operationID, phase: "完成", progress: 1.0)
            completeOperationWithAutoDismiss(id: operationID)
            await refreshSteamStatus()
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }

    func launchManagedSteam(
        appID: String? = nil,
        language: SteamLanguage = .simplifiedChinese
    ) async -> Bool {
        isSteamBusy = true
        defer { isSteamBusy = false }
        lastError = nil

        let prefixURL = managedSteamPrefixURL
        guard let steamRoot = SteamIsolationManager.findSteamRoot(in: prefixURL.path) else {
            lastError = "Steam 尚未安装在容器 \(prefixURL.path) 中，请先点击「安装 Steam」。"
            return false
        }
        guard !preferredWineRoot.isEmpty else {
            lastError = "未找到可用的 Wine 引擎，请先在「设置 → Wine 引擎」安装或导入 Wine。"
            return false
        }

        let steamExe = steamRoot.appendingPathComponent("steam.exe").path
        let prefixSummary = prefixes.first(where: { $0.path == prefixURL.path })
        let retinaOn = prefixSummary?.retinaMode ?? false
        let dpi = prefixSummary?.dpi ?? 96
        let dxvkIsolated = SteamIsolationManager.isDXVKIsolated(prefixPath: prefixURL.path)
        let launchArgs = SteamIsolationManager.buildSteamLaunchArguments(
            mode: steamMode,
            language: language,
            appID: appID,
            antiFlickerEnabled: globalSteamAntiFlicker,
            retinaEnabled: retinaOn,
            prefixDPI: dpi,
            dxvkIsolated: dxvkIsolated
        )
        let effectiveBackend = recommendedDefaultBackend(isElectron: false)
        var customEnv: [String: String] = [
            "PORT86_PROVIDER": ProductProvider.steam.rawValue,
        ]
        if !dxvkIsolated {
            customEnv["PORT86_CEF_MODE"] = steamMode.rawValue
        }
        if let appID, !appID.isEmpty {
            customEnv["PORT86_STEAM_APPID"] = appID
        }

        let item = LibraryItem(
            title: appID == nil ? "Steam" : "Steam (\(appID!))",
            provider: .steam,
            productID: appID.map(ProductID.steamGame) ?? ProductID.steamClient,
            productKind: appID == nil ? .launcher : .game,
            containerID: ContainerID.wine(prefixURL.path).rawValue,
            category: .game,
            exePath: steamExe,
            workingDir: steamRoot.path,
            arguments: launchArgs.joined(separator: " "),
            runnerMode: .customWine,
            wineRoot: preferredWineRoot,
            winePrefix: prefixURL.path,
            graphicsBackend: effectiveBackend,
            steamAntiFlicker: globalSteamAntiFlicker,
            customEnv: customEnv
        )
        launchDirectWineItem(item, store: nil, effectiveBackend: effectiveBackend)
        await refreshSteamStatus()
        return lastError == nil
    }

    @discardableResult
    func syncSteamLibrary(into store: LibraryStore) async -> Int {
        isSteamBusy = true
        defer { isSteamBusy = false }
        let operationID = operations.start(
            kind: .steamSync,
            title: "同步 Steam 游戏库",
            phase: "扫描 appmanifest",
            cancellable: false
        )
        let steamRootURL = SteamIsolationManager.findSteamRoot(in: managedSteamPrefixURL.path)
            ?? URL(fileURLWithPath: steamStatus?.steamRoot
                ?? managedSteamPrefixURL.appendingPathComponent("drive_c/Program Files (x86)/Steam").path)
        let scan = await Task.detached(priority: .utility) {
            Self.scanSteamGamesNative(steamRoot: steamRootURL)
        }.value
        steamScanResponse = scan
        guard let steamRoot = steamStatus?.steamRoot ?? scan.libraries.first?.path else {
            operations.complete(id: operationID)
            return 0
        }
        let steamExe = URL(fileURLWithPath: steamRoot)
            .appendingPathComponent("steam.exe")
            .path
        let wineRoot = preferredWineRoot
        let defaultBackend = recommendedDefaultBackend(isElectron: false)
        let existing = Set(
            store.items.flatMap {
                [$0.resolvedProductID, $0.customEnv["PORT86_STEAM_APPID"].map(ProductID.steamGame) ?? ""]
                    .filter { !$0.isEmpty }
            }
        )
        var added = 0
        for game in scan.apps where !existing.contains(ProductID.steamGame(game.appid)) {
            store.add(LibraryItem(
                title: game.name,
                provider: .steam,
                productID: ProductID.steamGame(game.appid),
                productKind: .game,
                containerID: ContainerID.wine(managedSteamPrefixURL.path).rawValue,
                category: .game,
                exePath: steamExe,
                workingDir: steamRoot,
                arguments: "-silent -applaunch \(game.appid)",
                runnerMode: .customWine,
                wineRoot: wineRoot,
                winePrefix: managedSteamPrefixURL.path,
                graphicsBackend: defaultBackend,
                customEnv: [
                    "PORT86_STEAM_APPID": game.appid,
                    "PORT86_CEF_MODE": steamMode.rawValue,
                ]
            ))
            added += 1
        }
        operations.update(
            id: operationID,
            phase: "完成",
            detail: "新增 \(added) 个游戏",
            progress: 1
        )
        completeOperationWithAutoDismiss(id: operationID)
        return added
    }

}
