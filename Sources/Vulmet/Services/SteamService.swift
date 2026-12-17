import AppKit
import Foundation
import VulmetKit

/// Multi-drive Steam discovery, managed Steam installation/isolation, and decoupled game session launching.
struct DiscoveredSteamContainer: Identifiable, Equatable, Sendable {
    let prefixPath: String
    let prefixName: String
    let steamRootPath: String

    var id: String {
        ContainerProcessMonitor.normalizePrefixPath(prefixPath)
    }
}

// MARK: - Steam Domain Service

@MainActor
extension BackendService {
    var steamClientConfigURL: URL {
        SteamClientConfigStore.defaultURL(supportDir: vulmetSupportDir)
    }

    func loadSteamClientConfig() -> SteamClientConfig? {
        if !steamClientConfigCacheLoaded {
            cachedSteamClientConfig = SteamClientConfigStore.load(from: steamClientConfigURL)
            steamClientConfigCacheLoaded = true
        }
        return cachedSteamClientConfig
    }

    func saveSteamClientConfig(from item: LibraryItem) {
        let trimmedLocale = item.locale.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedVDRes = item.virtualDesktopResolution.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = SteamClientConfig(
            graphicsBackend: item.graphicsBackend.rawValue,
            uiScaleMode: item.steamUIScaleOverride,
            hiDPIMode: item.hiDPIMode,
            arguments: item.arguments.trimmingCharacters(in: .whitespacesAndNewlines),
            locale: trimmedLocale.isEmpty ? "zh_CN.UTF-8" : trimmedLocale,
            hudOverride: item.hudOverride,
            steamAntiFlicker: item.steamAntiFlicker,
            networkProxyMode: item.networkProxyMode,
            wineRoot: item.wineRoot.trimmingCharacters(in: .whitespacesAndNewlines),
            dllOverrides: item.dllOverrides,
            customEnv: item.customEnv,
            virtualDesktopEnabled: item.virtualDesktopEnabled,
            virtualDesktopResolution: trimmedVDRes.isEmpty ? "1280x720" : trimmedVDRes,
            preLaunchCommand: item.preLaunchCommand.trimmingCharacters(in: .whitespacesAndNewlines),
            noCache: item.noCache,
            dxvkHud: item.dxvkHud,
            dxvkFrameRate: item.dxvkFrameRate,
            dxvkDisableMetalArgBuffers: item.dxvkDisableMetalArgBuffers,
            dxmtHud: item.dxmtHud
        )
        do {
            try SteamClientConfigStore.save(config, to: steamClientConfigURL)
            cachedSteamClientConfig = config
            steamClientConfigCacheLoaded = true
        } catch {
            lastError = "保存 Steam 配置失败：\(error.localizedDescription)"
        }
        objectWillChange.send()
    }

    func resetSteamClientConfig() {
        SteamClientConfigStore.reset(at: steamClientConfigURL)
        cachedSteamClientConfig = nil
        steamClientConfigCacheLoaded = true
        objectWillChange.send()
    }

    func applySteamClientConfig(to baseItem: LibraryItem) -> LibraryItem {
        var item = baseItem
        guard let config = loadSteamClientConfig() else {
            item.steamAntiFlicker = globalSteamAntiFlicker
            return item
        }
        if let rawBackend = config.graphicsBackend,
           let parsedBackend = GraphicsBackend(rawValue: rawBackend) {
            item.graphicsBackend = parsedBackend
        }
        item.steamUIScaleOverride = config.uiScaleMode
        item.hiDPIMode = config.hiDPIMode
        item.arguments = config.arguments
        let trimmedLocale = config.locale.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLocale.isEmpty {
            item.locale = trimmedLocale
        }
        item.hudOverride = config.hudOverride
        item.steamAntiFlicker = config.steamAntiFlicker
        item.networkProxyMode = config.networkProxyMode
        let trimmedWineRoot = config.wineRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedWineRoot.isEmpty {
            item.wineRoot = trimmedWineRoot
        }
        item.dllOverrides = config.dllOverrides
        item.customEnv = config.customEnv
        item.virtualDesktopEnabled = config.virtualDesktopEnabled
        if !config.virtualDesktopResolution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            item.virtualDesktopResolution = config.virtualDesktopResolution
        }
        item.preLaunchCommand = config.preLaunchCommand
        item.noCache = config.noCache
        item.dxvkHud = config.dxvkHud
        item.dxvkFrameRate = config.dxvkFrameRate
        item.dxvkDisableMetalArgBuffers = config.dxvkDisableMetalArgBuffers
        item.dxmtHud = config.dxmtHud
        return item
    }

    private static func joinShellArgs(_ args: [String]) -> String {
        args.map { token in
            if token.isEmpty || token.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" }) {
                let escaped = token.replacingOccurrences(of: "\"", with: "\\\"")
                return "\"\(escaped)\""
            }
            return token
        }.joined(separator: " ")
    }

    func refreshSteamStatus() async {
        let prefixURL = managedSteamPrefixURL
        let nativeStatus = await Task.detached(priority: .utility) {
            Self.scanSteamStatusNative(steamPrefixURL: prefixURL)
        }.value
        steamStatus = nativeStatus
        steamState = .ready(nativeStatus)
    }

    func installSteam(request: SteamInstallRequest? = nil, store: LibraryStore? = nil) async -> Bool {
        isSteamBusy = true
        defer { isSteamBusy = false }
        lastError = nil

        let defaultRetina = ContainerDisplayPolicy.defaultRetinaMode
        let effectiveRequest: SteamInstallRequest
        if let request {
            effectiveRequest = request
        } else {
            let existingPaths = prefixes.map(\.path)
            let preferredExisting = SteamInstallPolicy.preferredExistingPrefixPath(
                selectedPrefixPath: selectedPrefixPath,
                existingPrefixPaths: existingPaths
            )
            if !preferredExisting.isEmpty {
                let matched = prefixes.first(where: { $0.path == preferredExisting })
                effectiveRequest = SteamInstallRequest(
                    target: .existingContainer(prefixPath: preferredExisting, wineRoot: matched?.wineRoot)
                )
            } else {
                effectiveRequest = SteamInstallRequest(
                    target: .newContainer(
                        name: "Steam",
                        wineRoot: preferredWineRoot,
                        retinaMode: defaultRetina,
                        dpi: ContainerDisplayPolicy.defaultDPI
                    )
                )
            }
        }

        let steamPrefixURL: URL
        let requestedWineRoot: String
        let targetRetinaMode: Bool
        let targetDPI: Int
        let isCreatingNewContainer: Bool
        let applyPanCJKFonts: Bool

        switch effectiveRequest.target {
        case .newContainer(let rawName, let wineRoot, let retinaMode, let dpi, let cjkFonts):
            let cleanName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeFolder = (cleanName.isEmpty ? "Steam" : cleanName).replacingOccurrences(of: "/", with: "_")
            steamPrefixURL = defaultPrefixesRoot.appendingPathComponent(safeFolder, isDirectory: true)
            requestedWineRoot = wineRoot
            targetRetinaMode = retinaMode
            targetDPI = retinaMode
                ? ContainerDisplayPolicy.desiredDPIOnRetinaToggle(enabled: true, currentDPI: dpi)
                : dpi
            isCreatingNewContainer = true
            applyPanCJKFonts = cjkFonts
        case .existingContainer(let prefixPath, let wineRoot):
            steamPrefixURL = URL(fileURLWithPath: prefixPath, isDirectory: true).standardizedFileURL
            requestedWineRoot = wineRoot ?? ""
            targetRetinaMode = defaultRetina
            targetDPI = ContainerDisplayPolicy.defaultDPI
            isCreatingNewContainer = false
            applyPanCJKFonts = false
        }

        let engineValidation = validateStandaloneEngineForWinebootInit(requestedRoot: requestedWineRoot)
        guard let engine = engineValidation.engine else {
            lastError = engineValidation.preflight.errorMessageZH ?? WineEngineReadiness.missingEngineReasonZH
            return false
        }

        let supportDir = vulmetSupportDir
        let operationID = operations.start(
            kind: .steamInstall,
            title: "安装 Steam（\(steamPrefixURL.lastPathComponent)）",
            phase: "准备 Steam 容器…",
            detail: steamPrefixURL.path,
            cancellable: true
        )
        operationPrefixTargets[operationID] = (prefixPath: steamPrefixURL.path, wineRoot: engine.wineRoot)
        defer {
            operationPrefixTargets.removeValue(forKey: operationID)
        }

        let wineserver = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path

        let preflight = await Task.detached(priority: .userInitiated) { () -> (existedBefore: Bool, alreadyInstalled: Bool, hasSystemReg: Bool) in
            let bgFM = FileManager.default
            let existed = bgFM.fileExists(atPath: steamPrefixURL.path)
            let installed = SteamIsolationManager.findSteamRoot(in: steamPrefixURL.path) != nil
            let hasReg = bgFM.fileExists(atPath: steamPrefixURL.appendingPathComponent("system.reg").path)
            return (existed, installed, hasReg)
        }.value
        let existedBefore = preflight.existedBefore

        // 1. Reuse already-installed Steam container if present.
        if preflight.alreadyInstalled {
            let defaultBackendKind = GraphicsBackendKind(rawValue: recommendedDefaultBackend(isElectron: false).rawValue) ?? .wine
            let webViewPolicy = SteamWebViewPolicy.resolve(
                backend: defaultBackendKind,
                antiFlickerEnabled: globalSteamAntiFlicker
            )
            let engineRunner = engine.runner
            let engineWineserver = URL(fileURLWithPath: engine.wineRoot, isDirectory: true)
                .appendingPathComponent("bin/wineserver").path
            let engineFW = engine.frameworksDir
            let existingSteamRoot = await Task.detached(priority: .utility) { () -> URL? in
                _ = try? SteamWebViewPolicyApplier.apply(
                    webViewPolicy,
                    prefixPath: steamPrefixURL.path,
                    wineBinaryPath: engineRunner,
                    wineserverPath: engineWineserver,
                    frameworksDir: engineFW
                )
                return SteamIsolationManager.findSteamRoot(in: steamPrefixURL.path)
            }.value
            setManagedSteamPrefixPath(steamPrefixURL.path)
            if let store, let existingSteamRoot {
                await registerSteamInLibraryIfNeeded(
                    steamRoot: existingSteamRoot,
                    prefixPath: steamPrefixURL.path,
                    store: store
                )
            }
            operations.update(id: operationID, phase: "Steam 已安装", detail: steamPrefixURL.path, progress: 1.0)
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            await refreshSteamStatus()
            return true
        }

        // 2. Initialize target Steam prefix if system.reg is absent.
        if !preflight.hasSystemReg {
            operations.update(id: operationID, phase: "初始化 Steam 容器 (wineboot)…", detail: steamPrefixURL.path, progress: 0.1)
            let createRes: Result<[String: String], Error> = await Task.detached(priority: .userInitiated) {
                do {
                    try FileManager.default.createDirectory(at: steamPrefixURL, withIntermediateDirectories: true)
                    return .success(Self.buildHostEnvironmentSync())
                } catch {
                    return .failure(error)
                }
            }.value
            let hostEnv: [String: String]
            switch createRes {
            case .success(let env):
                hostEnv = env
            case .failure(let error):
                lastError = "无法创建 Steam 容器目录：\(error.localizedDescription)"
                operations.fail(id: operationID, error: lastError ?? error.localizedDescription)
                return false
            }

            // Headless wineboot --init requires base frameworks to register wine.inf cleanly.
            let bootEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
                backend: .wine,
                wineRoot: engine.wineRoot,
                frameworksDir: engine.frameworksDir,
                prefixPath: steamPrefixURL.path,
                userDLLOverrides: ["mscoree": "", "mshtml": ""],
                baseEnv: hostEnv
            ))
            let bootRes = await runExecutableStreaming(
                path: engine.runner,
                arguments: ["wineboot", "--init"],
                environment: bootEnv,
                currentDirectory: steamPrefixURL.path,
                operationID: operationID
            )

            if cancelledOperationIDs.remove(operationID) != nil {
                _ = await stopPrefixNative(prefixPath: steamPrefixURL.path, wineRoot: engine.wineRoot)
                if isCreatingNewContainer && !existedBefore {
                    await Task.detached(priority: .utility) {
                        try? FileManager.default.removeItem(at: steamPrefixURL)
                    }.value
                }
                operations.setCancelDetail(id: operationID, phase: "已取消", detail: "Steam 容器初始化已中止")
                await refreshPrefixes()
                return false
            }

            let hasSysRegAfterBoot = await Task.detached(priority: .utility) { () -> Bool in
                let bgFM = FileManager.default
                if bgFM.isExecutableFile(atPath: wineserver) {
                    _ = Self.runProcessSync(executable: wineserver, arguments: ["-w"], environment: bootEnv, currentDirectory: nil)
                }
                return bgFM.fileExists(atPath: steamPrefixURL.appendingPathComponent("system.reg").path)
            }.value

            if bootRes.exitCode != 0 && !hasSysRegAfterBoot {
                let filteredErr = LogNoiseFilter.errorSummary(bootRes.stderr)
                let msg = filteredErr.isEmpty
                    ? "Steam 容器初始化失败（exit \(bootRes.exitCode)）"
                    : "Steam 容器初始化失败（exit \(bootRes.exitCode)）：\(filteredErr)"
                lastError = msg
                operations.appendLog(id: operationID, text: "[Vulmet] \(msg)")
                operations.fail(id: operationID, error: msg)
                return false
            }

            let displayRes: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    try WineRegistryEditor.applyRetinaMode(
                        prefixPath: steamPrefixURL.path,
                        enabled: targetRetinaMode,
                        dpi: targetDPI
                    )
                    let followGlobal = requestedWineRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let slotFields = ContainerEnginePolicy.metadataFields(
                        followGlobal: followGlobal,
                        pinnedWineRoot: followGlobal ? nil : engine.wineRoot,
                        lastBootedWineRoot: engine.wineRoot
                    ).merging([ContainerDisplayPolicy.metadataRetinaModeKey: targetRetinaMode]) { _, new in new }
                    WineFontManager.updatePrefixMetadata(
                        root: steamPrefixURL,
                        fields: slotFields
                    )
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            if case .failure(let error) = displayRes {
                lastError = "写入 Steam 容器显示设置失败：\(error.localizedDescription)"
                operations.fail(id: operationID, error: lastError ?? error.localizedDescription)
                return false
            }

            if isCreatingNewContainer && applyPanCJKFonts {
                operations.update(
                    id: operationID,
                    phase: "配置泛 CJK 字体 (LXGWNeoXiHeiPlus + FontLink)…",
                    detail: steamPrefixURL.path,
                    progress: 0.14
                )
                let fontsOK = await applyCJKFonts(
                    prefixPath: steamPrefixURL.path,
                    wineRoot: engine.wineRoot,
                    mode: "noto",
                    smooth: nil,
                    dpi: targetDPI,
                    parentOperationID: operationID,
                    progressRange: 0.14...0.22
                )
                if cancelledOperationIDs.remove(operationID) != nil {
                    _ = await stopPrefixNative(prefixPath: steamPrefixURL.path, wineRoot: engine.wineRoot)
                    if !existedBefore {
                        await Task.detached(priority: .utility) {
                            try? FileManager.default.removeItem(at: steamPrefixURL)
                        }.value
                    }
                    operations.setCancelDetail(id: operationID, phase: "已取消", detail: "已取消 Steam 字体配置")
                    await refreshPrefixes()
                    return false
                }
                if !fontsOK {
                    operations.appendLog(
                        id: operationID,
                        text: "[Vulmet] Warning: Pan-CJK font setup did not complete (\(lastError ?? "unknown")); continuing Steam installation."
                    )
                    lastError = nil
                }
            }
        }

        // 3. Download official SteamSetup.exe into shared runtime cache and validate PE MZ header + min size.
        let setupURL = NativeRuntimeInstaller.cacheDirectoryURL(supportDir: supportDir)
            .appendingPathComponent("SteamSetup.exe")
        let precheck = await Task.detached(priority: .userInitiated) {
            NativeRuntimeInstaller.validatePEExecutable(
                at: setupURL,
                minBytes: SteamIsolationManager.steamSetupMinValidBytes
            )
        }.value
        if !precheck.isValid {
            await Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: setupURL)
            }.value
            operations.update(id: operationID, phase: "下载官方 SteamSetup.exe…", progress: 0.2)
            do {
                let preferredProxy = await resolvePreferredProxyAsync()
                try await downloadFileWithProxyFallback(
                    url: SteamIsolationManager.steamSetupURL,
                    to: setupURL,
                    expectedHint: 2_600_000,
                    preferredProxy: preferredProxy,
                    progressBase: 0.2,
                    progressSpan: 0.35,
                    label: "SteamSetup.exe",
                    operationID: operationID,
                    preferDirectFirst: true
                )
            } catch {
                if cancelledOperationIDs.remove(operationID) != nil {
                    operations.setCancelDetail(id: operationID, phase: "已取消", detail: "已取消下载 SteamSetup.exe")
                    await refreshPrefixes()
                    return false
                }
                lastError = "下载 Steam 安装包失败：\(error.localizedDescription)"
                operations.appendLog(id: operationID, text: "[Vulmet] \(lastError ?? "")")
                operations.fail(id: operationID, error: lastError ?? error.localizedDescription)
                return false
            }
        }

        let validation = await Task.detached(priority: .userInitiated) {
            NativeRuntimeInstaller.validatePEExecutable(
                at: setupURL,
                minBytes: SteamIsolationManager.steamSetupMinValidBytes
            )
        }.value
        if case .invalid(let reason) = validation {
            await Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: setupURL)
            }.value
            let msg = "SteamSetup.exe 校验失败：\(reason)"
            lastError = msg
            operations.appendLog(id: operationID, text: "[Vulmet] \(msg)")
            operations.fail(id: operationID, error: msg)
            return false
        }

        if cancelledOperationIDs.remove(operationID) != nil {
            operations.setCancelDetail(id: operationID, phase: "已取消", detail: "已取消 Steam 安装")
            await refreshPrefixes()
            return false
        }

        // 4. Execute SteamSetup.exe interactively (without forced /S silent flag) inside MoltenVK-free .wine environment.
        let installStartedAt = Date()
        operations.update(
            id: operationID,
            phase: "运行 Steam 安装向导…",
            detail: "正在运行 SteamSetup.exe 安装向导（已耗时 00:00）",
            progress: 0.6
        )
        let systemProxy = await resolveSystemProxyAsync()
        let wineEnv = await Task.detached(priority: .userInitiated) {
            _ = try? WineRegistryEditor.syncInternetSettingsProxy(
                prefixPath: steamPrefixURL.path,
                proxy: systemProxy
            )
            var env = Self.prepareMoltenVKFreeWineEnvironmentSync(
                engine: engine,
                prefixPath: steamPrefixURL.path,
                supportDir: supportDir,
                userDLLOverrides: ["mscoree": "", "mshtml": ""],
                baseEnv: Self.buildHostEnvironmentSync()
            )
            systemProxy.applyProxyEnvironment(to: &env)
            return env
        }.value
        let heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { break }
                let elapsed = NativeRuntimeInstaller.formatElapsed(Date().timeIntervalSince(installStartedAt))
                self.operations.update(
                    id: operationID,
                    detail: "正在运行 SteamSetup.exe 安装向导（已耗时 \(elapsed)）"
                )
            }
        }
        let installerArgs = SteamInstallPolicy.installerArguments(setupPath: setupURL.path)
        let baselineWindowNumbers = InteractiveWindowActivator.snapshotOnScreenWindowNumbers()
        InteractiveWindowActivator.scheduleOneShotActivation(
            prefixPath: steamPrefixURL.path,
            baselineWindowNumbers: baselineWindowNumbers
        )
        let installRes = await runExecutableStreaming(
            path: engine.runner,
            arguments: installerArgs,
            environment: wineEnv,
            currentDirectory: steamPrefixURL.path,
            operationID: operationID
        )
        heartbeatTask.cancel()

        if cancelledOperationIDs.remove(operationID) != nil {
            _ = await stopPrefixNative(prefixPath: steamPrefixURL.path, wineRoot: engine.wineRoot)
            operations.setCancelDetail(id: operationID, phase: "已取消", detail: "已中止 Steam 安装进程")
            await refreshPrefixes()
            return false
        }

        let installedRoot = await Task.detached(priority: .utility) { () -> URL? in
            if FileManager.default.isExecutableFile(atPath: wineserver) {
                _ = Self.runProcessSync(executable: wineserver, arguments: ["-w"], environment: wineEnv, currentDirectory: nil)
            }
            return SteamIsolationManager.findSteamRoot(in: steamPrefixURL.path)
        }.value
        guard installRes.exitCode == 0, let steamRootForPatch = installedRoot else {
            let stderrSummary = LogNoiseFilter.errorSummary(installRes.stderr)
            let fallbackSummary = LogNoiseFilter.errorSummary(installRes.stdout)
            let coreReason: String
            if !stderrSummary.isEmpty {
                coreReason = stderrSummary
            } else if !fallbackSummary.isEmpty {
                coreReason = fallbackSummary
            } else if installRes.exitCode == 0 && installedRoot == nil {
                coreReason = "安装程序返回退出码 0，但未在容器内检测到 steam.exe（Program Files (x86)/Steam）"
            } else {
                coreReason = "未捕获到额外错误输出，请展开日志查看完整诊断"
            }
            let fullError = "Steam 安装失败（退出码 \(installRes.exitCode)）：\(coreReason)"
            lastError = fullError
            operations.appendLog(id: operationID, text: "[Vulmet] \(fullError)")
            operations.fail(id: operationID, error: fullError)
            await refreshPrefixes()
            return false
        }

        setManagedSteamPrefixPath(steamPrefixURL.path)
        selectedPrefixPath = steamPrefixURL.path

        operations.update(id: operationID, phase: "配置 Steam CEF 隔离补丁…", progress: 0.9)
        let dxvkLayer = installedLayerPath(for: .dxvk) ?? installedLayerPath(for: .dxvkUpstream)
        let layersRoot = defaultLayersRoot
        let mode = steamMode
        let wineRoot = engine.wineRoot
        let engineRunner = engine.runner
        let engineWineserver = URL(fileURLWithPath: engine.wineRoot, isDirectory: true)
            .appendingPathComponent("bin/wineserver").path
        let engineFW = engine.frameworksDir
        let defaultBackendKind = GraphicsBackendKind(rawValue: recommendedDefaultBackend(isElectron: false).rawValue) ?? .wine
        let webViewPolicy = SteamWebViewPolicy.resolve(
            backend: defaultBackendKind,
            antiFlickerEnabled: globalSteamAntiFlicker
        )
        let patchOutcome = await Task.detached(priority: .utility) { () -> (bootstrapReady: Bool, result: SteamIsolationResult?) in
            let bootstrapReady = SteamIsolationManager.isBootstrapComplete(steamRoot: steamRootForPatch)
            if !bootstrapReady {
                _ = try? SteamIsolationManager.clearUpdateInhibitIfSteamUIMissing(steamRoot: steamRootForPatch)
            }
            let sources = SteamIsolationManager.locateDXVKSources(
                dxvkLayerDir: dxvkLayer,
                wineRoot: wineRoot,
                layersDir: layersRoot
            )
            let res = try? SteamIsolationManager.patchSteamWebHelper(
                prefixPath: steamPrefixURL.path,
                mode: mode,
                resumeUpdates: !bootstrapReady,
                dxvkSources: sources,
                disableGPUAccelWebViews: webViewPolicy.disableGPUAccelWebViews,
                policy: webViewPolicy,
                wineBinaryPath: engineRunner,
                wineserverPath: engineWineserver,
                frameworksDir: engineFW
            )
            if res == nil {
                _ = try? SteamWebViewPolicyApplier.apply(
                    webViewPolicy,
                    prefixPath: steamPrefixURL.path,
                    wineBinaryPath: engineRunner,
                    wineserverPath: engineWineserver,
                    frameworksDir: engineFW
                )
            }
            return (bootstrapReady, res)
        }.value
        if !patchOutcome.bootstrapReady {
            operations.appendLog(
                id: operationID,
                text: "[Vulmet Steam] steamui.dll / bin/cef not yet present; leaving Steam self-update enabled so first launch can complete bootstrap."
            )
        }

        if let store {
            await registerSteamInLibraryIfNeeded(
                steamRoot: steamRootForPatch,
                prefixPath: steamPrefixURL.path,
                store: store
            )
        }

        operations.update(id: operationID, phase: "Steam 安装完成", progress: 1.0)
        completeOperationWithAutoDismiss(id: operationID)
        await refreshPrefixes()
        await refreshSteamStatus()
        return true
    }

    /// Registers an installed Steam client into `LibraryStore` as a normal Home item so it
    /// participates equally in library management alongside any other Windows app.
    private func registerSteamInLibraryIfNeeded(
        steamRoot: URL,
        prefixPath: String,
        store: LibraryStore
    ) async {
        let normalizedPrefix = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
        let alreadyInLibrary = store.items.contains { item in
            guard !item.isLegacyCrossOverItem, !item.isSteamGame else { return false }
            let itemPrefix = ContainerProcessMonitor.normalizePrefixPath(item.winePrefix)
            guard itemPrefix == normalizedPrefix else { return false }
            return item.isManagedSteamClient || SteamCompat.isSteamExecutable(item.exePath)
        }
        guard !alreadyInLibrary else { return }

        let hostExeURL: URL = {
            for candidate in ["Steam.exe", "steam.exe"] {
                let url = steamRoot.appendingPathComponent(candidate)
                if FileManager.default.fileExists(atPath: url.path) {
                    return url
                }
            }
            return steamRoot.appendingPathComponent("Steam.exe")
        }()

        let windowsExePath: String
        let windowsWorkDir: String
        if steamRoot.path.contains("/Program Files (x86)/") {
            windowsExePath = "C:\\Program Files (x86)\\Steam\\\(hostExeURL.lastPathComponent)"
            windowsWorkDir = "C:\\Program Files (x86)\\Steam"
        } else {
            windowsExePath = "C:\\Program Files\\Steam\\\(hostExeURL.lastPathComponent)"
            windowsWorkDir = "C:\\Program Files\\Steam"
        }

        let newID = UUID()
        let iconDestPath = store.iconDestinationPath(for: newID)
        let extractedIcon = await Task.detached(priority: .utility) { () -> String in
            let ok = PEIconExtractor.extractIconPNG(
                from: hostExeURL,
                to: URL(fileURLWithPath: iconDestPath)
            )
            return ok ? iconDestPath : ""
        }.value

        let item = LibraryItem(
            id: newID,
            title: "Steam",
            provider: .manual,
            productID: ProductID.manual(path: windowsExePath),
            productKind: .game,
            containerID: ContainerID.wine(prefixPath).rawValue,
            category: .app,
            exePath: windowsExePath,
            workingDir: windowsWorkDir,
            arguments: "",
            iconPath: extractedIcon,
            wineRoot: "",
            winePrefix: prefixPath,
            graphicsBackend: recommendedDefaultBackend(isElectron: false),
            steamAntiFlicker: globalSteamAntiFlicker
        )
        store.add(item)
    }

    func patchSteamWebHelper(mode: SteamCEFMode, resumeUpdates: Bool = false) async -> Bool {
        steamMode = mode
        isSteamBusy = true
        defer { isSteamBusy = false }
        lastError = nil

        let prefixPath = managedSteamPrefixURL.path
        let dxvkLayer = installedLayerPath(for: .dxvk) ?? installedLayerPath(for: .dxvkUpstream)
        let wineRoot = preferredWineRoot
        let resolvedEngine = resolveWineEngine(forRoot: wineRoot)
        let engineRunner = resolvedEngine?.runner
        let engineWineserver = resolvedEngine.map {
            URL(fileURLWithPath: $0.wineRoot, isDirectory: true).appendingPathComponent("bin/wineserver").path
        }
        let engineFW = resolvedEngine?.frameworksDir
        let layersRoot = defaultLayersRoot
        let defaultBackendKind = GraphicsBackendKind(rawValue: recommendedDefaultBackend(isElectron: false).rawValue) ?? .wine
        let webViewPolicy = SteamWebViewPolicy.resolve(
            backend: defaultBackendKind,
            antiFlickerEnabled: globalSteamAntiFlicker
        )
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
                    dxvkSources: sources,
                    disableGPUAccelWebViews: webViewPolicy.disableGPUAccelWebViews,
                    policy: webViewPolicy,
                    wineBinaryPath: engineRunner,
                    wineserverPath: engineWineserver,
                    frameworksDir: engineFW
                )
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let info):
            let gpuAccelTag = "GPUAccelWebViews=\(info.gpuAccelWebViewsDisabled ? 0 : 1)"
            let summary = info.dxvkIsolated
                ? "[steam] Deployed isolated DXVK to \(info.cefDirs.count) CEF dir(s) + AppDefaults\\steamwebhelper.exe\\DllOverrides + \(gpuAccelTag)"
                : "[steam] Applied AppDefaults\\steamwebhelper.exe\\DllOverrides + \(gpuAccelTag) (builtin CEF fallback; updatesPaused=\(info.updatesPaused))"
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
        let config = loadSteamClientConfig()
        let configuredBackendRaw = config?.graphicsBackend ?? recommendedDefaultBackend(isElectron: false).rawValue
        let configuredBackendKind = GraphicsBackendKind(rawValue: configuredBackendRaw) ?? .wine
        let effectiveBackendKind = SteamCompat.resolveEffectiveSteamBackend(
            requested: configuredBackendKind,
            hasAMDRDNA: rdnaDetection.isAMDRDNA,
            accelVKInstalled: installedLayerPath(for: .accelvk) != nil,
            dxvkUpstreamInstalled: installedLayerPath(for: .dxvkUpstream) != nil,
            d3dMetalAvailable: isD3DMetalAvailable,
            dxvkInstalled: installedLayerPath(for: .dxvk) != nil,
            dxmtInstalled: installedLayerPath(for: .dxmt) != nil,
            hasNVIDIAGPU: nvidiaDetection.hasNVIDIAGPU,
            nvidiaNVKReady: isNVIDIANVKReady,
            preferredDiscreteVendor: preferredDiscreteGPUVendor
        ).effective
        let webViewPolicy = SteamWebViewPolicy.resolve(
            backend: effectiveBackendKind,
            antiFlickerEnabled: config?.steamAntiFlicker ?? globalSteamAntiFlicker
        )
        let configuredWineRootPreflight = config?.wineRoot.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let preflightEngine = resolveWineEngine(forRoot: configuredWineRootPreflight)
        let preflightRunner = preflightEngine?.runner
        let preflightWineserver = preflightEngine.map {
            URL(fileURLWithPath: $0.wineRoot, isDirectory: true).appendingPathComponent("bin/wineserver").path
        }
        let preflightFW = preflightEngine?.frameworksDir
        let launchCheck = await Task.detached(priority: .userInitiated) { () -> (URL?, Bool, Bool, SteamPrefixDisplaySettings?) in
            let root = SteamIsolationManager.findSteamRoot(in: prefixURL.path)
            var clearedInhibit = false
            if let root {
                clearedInhibit = (try? SteamIsolationManager.clearUpdateInhibitIfSteamUIMissing(steamRoot: root)) ?? false
            }
            _ = try? SteamWebViewPolicyApplier.apply(
                webViewPolicy,
                prefixPath: prefixURL.path,
                wineBinaryPath: preflightRunner,
                wineserverPath: preflightWineserver,
                frameworksDir: preflightFW
            )
            let isolated = SteamIsolationManager.isDXVKIsolated(prefixPath: prefixURL.path)
            let liveDisplay = SteamCompat.readPrefixDisplaySettings(prefixPath: prefixURL.path)
            return (root, isolated, clearedInhibit, liveDisplay)
        }.value
        guard let steamRoot = launchCheck.0 else {
            lastError = "Steam 尚未安装在容器 \(prefixURL.path) 中，请先点击「安装 Steam」。"
            return false
        }
        if launchCheck.2 {
            let note = "[Vulmet Steam] Cleared stale BootStrapperInhibitAll from Steam.cfg because steamui.dll is missing (allowing initial Steam self-update)."
            appendConsole(note)
            appendLiveLog(note + "\n")
        }
        let configuredWineRoot = config?.wineRoot.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stdPrefixPath = prefixURL.standardizedFileURL.path
        let prefixSummary = prefixSummary(forPath: stdPrefixPath)
        let slotMeta = prefixSummary == nil
            ? ContainerEngineSlotConfig.parse(metadata: WineFontManager.readPrefixMetadata(root: prefixURL))
            : nil
        let resolvedEngineInfo = ContainerEnginePolicy.resolveEffectiveWineRoot(
            itemWineRoot: configuredWineRoot,
            containerWineRoot: prefixSummary?.wineRoot ?? slotMeta?.pinnedWineRoot,
            containerFollowsGlobal: prefixSummary?.followGlobalEngine ?? slotMeta?.followGlobalEngine ?? true,
            globalDefaultWineRoot: preferredWineRoot
        )
        guard !resolvedEngineInfo.wineRoot.isEmpty, resolveWineEngine(forRoot: resolvedEngineInfo.wineRoot) != nil else {
            lastError = "未找到可用的 Wine 引擎，请先在「设置 → Wine 引擎」安装或导入 Wine。"
            return false
        }

        let steamExe = steamRoot.appendingPathComponent("steam.exe").path
        let retinaOn = launchCheck.3?.retinaMode ?? prefixSummary?.retinaMode ?? false
        let dpi = launchCheck.3?.dpi ?? prefixSummary?.dpi ?? 96
        let dxvkIsolated = launchCheck.1
        let effectiveBackend = config?.graphicsBackend.flatMap(GraphicsBackend.init(rawValue:))
            ?? recommendedDefaultBackend(isElectron: false)
        let backendKind = GraphicsBackendKind(rawValue: effectiveBackend.rawValue) ?? .wine
        let effectiveScaleMode = config?.uiScaleMode ?? globalSteamUIScale
        let configuredLocale = config?.locale.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let effectiveLocale = configuredLocale.isEmpty ? "zh_CN.UTF-8" : configuredLocale
        let activeAppID = appID.flatMap { raw -> String? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        let userArgs = splitShellArgs(config?.arguments ?? "")
        let userHasLanguage = userArgs.contains { $0.lowercased() == "-language" }
        let userHasSilent = userArgs.contains { $0.lowercased() == "-silent" }
        let baseArgs = SteamIsolationManager.buildSteamLaunchArguments(
            mode: steamMode,
            language: userHasLanguage ? nil : language,
            appID: activeAppID,
            antiFlickerEnabled: config?.steamAntiFlicker ?? globalSteamAntiFlicker,
            retinaEnabled: false,
            prefixDPI: 96,
            dxvkIsolated: dxvkIsolated,
            backend: backendKind
        )
        let filteredBaseArgs = userHasSilent
            ? baseArgs.filter { $0.lowercased() != "-silent" }
            : baseArgs
        let combinedArgs = userArgs + filteredBaseArgs

        var customEnv = config?.customEnv ?? [:]
        // Legacy compatibility: honor read-only `PORT86_PROVIDER` / `PORT86_CEF_MODE` overrides when `VULMET_*` is absent.
        if customEnv["VULMET_PROVIDER"] == nil && customEnv["PORT86_PROVIDER"] == nil {
            customEnv["VULMET_PROVIDER"] = ProductProvider.steam.rawValue
        }
        if !dxvkIsolated && backendKind != .accelvk && backendKind != .nvidiaNVK && backendKind != .dxvk && customEnv["VULMET_CEF_MODE"] == nil && customEnv["PORT86_CEF_MODE"] == nil {
            customEnv["VULMET_CEF_MODE"] = steamMode.rawValue
        }
        if let activeAppID {
            customEnv["VULMET_STEAM_APPID"] = activeAppID
        }

        let hostDisplayIsHiDPI = HostDisplayMetrics.currentMainScreen().isHiDPI
        let scaled = SteamCompat.resolveSteamScalingEnvironment(
            exePath: steamExe,
            existingArgs: combinedArgs,
            existingEnv: customEnv,
            scaleMode: effectiveScaleMode,
            retinaEnabled: retinaOn,
            prefixDPI: dpi,
            hostDisplayIsHiDPI: hostDisplayIsHiDPI
        )

        var item = LibraryItem(
            id: activeAppID == nil ? BackendService.steamClientItemID : UUID(),
            title: activeAppID.map { "Steam (\($0))" } ?? "Steam",
            provider: .steam,
            productID: activeAppID.map(ProductID.steamGame) ?? ProductID.steamClient,
            productKind: activeAppID == nil ? .launcher : .game,
            containerID: ContainerID.wine(prefixURL.path).rawValue,
            category: .game,
            exePath: steamExe,
            workingDir: steamRoot.path,
            arguments: Self.joinShellArgs(scaled.args),
            wineRoot: configuredWineRoot,
            winePrefix: prefixURL.path,
            graphicsBackend: effectiveBackend,
            hudOverride: config?.hudOverride ?? .inherit,
            hiDPIMode: config?.hiDPIMode ?? .followContainer,
            steamAntiFlicker: config?.steamAntiFlicker ?? globalSteamAntiFlicker,
            steamUIScaleOverride: config?.uiScaleMode,
            networkProxyMode: config?.networkProxyMode,
            locale: effectiveLocale,
            dllOverrides: config?.dllOverrides ?? [:],
            virtualDesktopEnabled: config?.virtualDesktopEnabled ?? false,
            virtualDesktopResolution: config?.virtualDesktopResolution ?? "1280x720",
            customEnv: scaled.env,
            noCache: config?.noCache ?? false,
            dxvkHud: config?.dxvkHud ?? "",
            dxvkFrameRate: config?.dxvkFrameRate ?? 0,
            dxvkDisableMetalArgBuffers: config?.dxvkDisableMetalArgBuffers ?? true,
            dxmtHud: config?.dxmtHud ?? false,
            preLaunchCommand: config?.preLaunchCommand ?? ""
        )
        item.options.emulateTiledResources = ContainerAccelVKPolicy.readEmulateTiledResources(prefixPath: prefixURL.path)
        launchDirectWineItem(item, store: nil, effectiveBackend: effectiveBackend)
        await refreshSteamStatus()
        return lastError == nil
    }

    /// Unified launcher for synced Steam game cards. Applies the game's own backend, Wine engine,
    /// locale, HUD, and environment settings while handling both cold-start Steam and already-running
    /// Steam IPC (`-applaunch <appid>`).
    @discardableResult
    func launchSyncedSteamGame(
        _ gameItem: LibraryItem,
        store: LibraryStore?,
        language: SteamLanguage = .simplifiedChinese
    ) async -> Bool {
        guard !isItemRunning(gameItem.id) else { return true }
        let appID = gameItem.resolvedSteamAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SteamArtworkResolver.isValidAppID(appID) else {
            lastError = "未找到有效的 Steam AppID：\(gameItem.title)"
            return false
        }

        lastError = nil
        let prefixPath = gameItem.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? managedSteamPrefixURL.path
            : gameItem.winePrefix
        let prefixURL = URL(fileURLWithPath: prefixPath, isDirectory: true).standardizedFileURL
        let config = loadSteamClientConfig()
        let resolution = backendResolution(for: gameItem)
        let requestedSteamBackend = GraphicsBackendKind(rawValue: resolution.effective.rawValue) ?? .wine
        let effectiveSteamBackend = SteamCompat.resolveEffectiveSteamBackend(
            requested: requestedSteamBackend,
            hasAMDRDNA: rdnaDetection.isAMDRDNA,
            accelVKInstalled: installedLayerPath(for: .accelvk) != nil,
            dxvkUpstreamInstalled: installedLayerPath(for: .dxvkUpstream) != nil,
            d3dMetalAvailable: isD3DMetalAvailable,
            dxvkInstalled: installedLayerPath(for: .dxvk) != nil,
            dxmtInstalled: installedLayerPath(for: .dxmt) != nil,
            hasNVIDIAGPU: nvidiaDetection.hasNVIDIAGPU,
            nvidiaNVKReady: isNVIDIANVKReady,
            preferredDiscreteVendor: preferredDiscreteGPUVendor
        ).effective
        let antiFlickerPref = gameItem.steamAntiFlicker && (config?.steamAntiFlicker ?? globalSteamAntiFlicker)
        let webViewPolicy = SteamWebViewPolicy.resolve(
            backend: effectiveSteamBackend,
            antiFlickerEnabled: antiFlickerPref
        )
        let gameWineRootPreflight = gameItem.wineRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        let gamePolicyEngine = resolveWineEngine(
            forRoot: gameWineRootPreflight.isEmpty
                ? (prefixSummary(forPath: prefixURL.standardizedFileURL.path)?.wineRoot ?? preferredWineRoot)
                : gameWineRootPreflight
        )
        let gamePolicyRunner = gamePolicyEngine?.runner
        let gamePolicyWineserver = gamePolicyEngine.map {
            URL(fileURLWithPath: $0.wineRoot, isDirectory: true).appendingPathComponent("bin/wineserver").path
        }
        let gamePolicyFW = gamePolicyEngine?.frameworksDir

        let prep = await Task.detached(priority: .userInitiated) { () -> (
            steamRoot: URL?,
            steamRunning: Bool,
            dxvkIsolated: Bool,
            clearedInhibit: Bool,
            liveDisplay: SteamPrefixDisplaySettings?
        ) in
            let root = SteamLibraryScanner.resolveSteamRoot(
                prefixPath: prefixURL.path,
                itemExePath: gameItem.exePath,
                itemWorkingDir: gameItem.workingDir
            )
            let procs = ContainerProcessMonitor.runningProcesses(forPrefix: prefixURL.path)
            let steamRunning = procs.contains(where: { $0.windowsExecutableName.lowercased() == "steam.exe" })
            var clearedInhibit = false
            if !steamRunning, let root {
                clearedInhibit = (try? SteamIsolationManager.clearUpdateInhibitIfSteamUIMissing(steamRoot: root)) ?? false
            }
            _ = try? SteamWebViewPolicyApplier.apply(
                webViewPolicy,
                prefixPath: prefixURL.path,
                wineBinaryPath: gamePolicyRunner,
                wineserverPath: gamePolicyWineserver,
                frameworksDir: gamePolicyFW
            )
            let isolated = SteamIsolationManager.isDXVKIsolated(prefixPath: prefixURL.path)
            let liveDisplay = SteamCompat.readPrefixDisplaySettings(prefixPath: prefixURL.path)
            return (root, steamRunning, isolated, clearedInhibit, liveDisplay)
        }.value

        guard let steamRoot = prep.steamRoot else {
            lastError = "Steam 尚未安装在容器 \(prefixURL.path) 中，请先点击「安装 Steam」。"
            return false
        }
        if prep.clearedInhibit {
            let note = "[Vulmet Steam] Cleared stale BootStrapperInhibitAll from Steam.cfg because steamui.dll is missing."
            appendConsole(note)
            appendLiveLog(note + "\n")
        }

        let itemWineRoot = gameItem.wineRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        let cfgWineRoot = config?.wineRoot.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let explicitOverrideRoot = !itemWineRoot.isEmpty ? itemWineRoot : cfgWineRoot
        let steamPrefixSummary = prefixSummary(forPath: prefixURL.path)
        let steamSlotMeta = steamPrefixSummary == nil
            ? ContainerEngineSlotConfig.parse(metadata: WineFontManager.readPrefixMetadata(root: prefixURL))
            : nil
        let resolvedGameEngine = ContainerEnginePolicy.resolveEffectiveWineRoot(
            itemWineRoot: explicitOverrideRoot,
            containerWineRoot: steamPrefixSummary?.wineRoot ?? steamSlotMeta?.pinnedWineRoot,
            containerFollowsGlobal: steamPrefixSummary?.followGlobalEngine ?? steamSlotMeta?.followGlobalEngine ?? true,
            globalDefaultWineRoot: preferredWineRoot
        )
        guard !resolvedGameEngine.wineRoot.isEmpty, resolveWineEngine(forRoot: resolvedGameEngine.wineRoot) != nil else {
            lastError = "未找到可用的 Wine 引擎，请先在「设置 → Wine 引擎」安装或导入 Wine。"
            return false
        }

        let effectiveBackend = GraphicsBackend(rawValue: resolution.effective.rawValue) ?? gameItem.graphicsBackend
        let backendKind = GraphicsBackendKind(rawValue: effectiveBackend.rawValue) ?? .wine
        let steamExe = SteamLibraryScanner.steamExecutableURL(in: steamRoot).path

        // Extract any user-supplied extra arguments while avoiding duplicated -silent / -applaunch <appid>.
        let rawTokens = splitShellArgs(gameItem.arguments)
        var extraUserArgs: [String] = []
        var idx = 0
        while idx < rawTokens.count {
            let tok = rawTokens[idx]
            let lower = tok.lowercased()
            if lower == "-silent" {
                idx += 1
                continue
            }
            if lower == "-applaunch" {
                idx += 1
                if idx < rawTokens.count && rawTokens[idx] == appID {
                    idx += 1
                }
                continue
            }
            extraUserArgs.append(tok)
            idx += 1
        }

        var mergedEnv = gameItem.customEnv
        // Legacy compatibility: honor read-only `PORT86_PROVIDER` / `PORT86_CEF_MODE` overrides when `VULMET_*` is absent.
        if mergedEnv["VULMET_PROVIDER"] == nil && mergedEnv["PORT86_PROVIDER"] == nil {
            mergedEnv["VULMET_PROVIDER"] = ProductProvider.steam.rawValue
        }
        mergedEnv["VULMET_STEAM_APPID"] = appID
        if !prep.dxvkIsolated && backendKind != .accelvk && backendKind != .nvidiaNVK && backendKind != .dxvk && mergedEnv["VULMET_CEF_MODE"] == nil && mergedEnv["PORT86_CEF_MODE"] == nil {
            mergedEnv["VULMET_CEF_MODE"] = steamMode.rawValue
        }

        let finalArgs: [String]
        let effectiveVirtualDesktop: Bool
        if prep.steamRunning {
            // Steam is already alive in this prefix: send crisp IPC launch without wrapping in explorer /desktop.
            finalArgs = ["-applaunch", appID] + extraUserArgs
            effectiveVirtualDesktop = false
        } else {
            let userHasLanguage = extraUserArgs.contains { $0.lowercased() == "-language" }
            let baseArgs = SteamIsolationManager.buildSteamLaunchArguments(
                mode: steamMode,
                language: userHasLanguage ? nil : language,
                appID: appID,
                antiFlickerEnabled: antiFlickerPref,
                retinaEnabled: false,
                prefixDPI: 96,
                dxvkIsolated: prep.dxvkIsolated,
                backend: backendKind
            )
            finalArgs = baseArgs + extraUserArgs
            effectiveVirtualDesktop = gameItem.virtualDesktopEnabled
        }

        var launchItem = gameItem
        launchItem.exePath = steamExe
        launchItem.workingDir = steamRoot.path
        launchItem.winePrefix = prefixURL.path
        launchItem.wineRoot = explicitOverrideRoot
        launchItem.graphicsBackend = effectiveBackend
        launchItem.arguments = Self.joinShellArgs(finalArgs)
        launchItem.customEnv = mergedEnv
        launchItem.steamAntiFlicker = antiFlickerPref
        launchItem.steamUIScaleOverride = gameItem.steamUIScaleOverride ?? config?.uiScaleMode
        launchItem.virtualDesktopEnabled = effectiveVirtualDesktop
        if launchItem.locale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let cfgLocale = config?.locale.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            launchItem.locale = cfgLocale.isEmpty ? "zh_CN.UTF-8" : cfgLocale
        }

        launchDirectWineItem(
            launchItem,
            store: store,
            effectiveBackend: effectiveBackend,
            steamIPCHandoff: prep.steamRunning
        )
        return lastError == nil
    }

    /// Discovers every Wine container that currently has a Steam installation (whether installed
    /// by Vulmet or manually by the user in any container such as `DefaultApps`).
    func discoverSteamContainers(libraryItems: [LibraryItem] = []) async -> [DiscoveredSteamContainer] {
        let knownPrefixes = prefixes.map { (path: $0.path, name: $0.name) }
        let itemHints: [(prefixPath: String, exePath: String, workingDir: String)] = libraryItems.compactMap { item in
            guard !item.isLegacyCrossOverItem, !item.winePrefix.isEmpty else { return nil }
            guard item.isSteamClient || item.isSteamGame else { return nil }
            return (item.winePrefix, item.exePath, item.workingDir)
        }
        let managedPrefixPath = managedSteamPrefixURL.path
        return await Task.detached(priority: .userInitiated) {
            var ordered: [DiscoveredSteamContainer] = []
            var seen = Set<String>()

            func consider(prefixPath: String, preferredName: String?, exeHint: String? = nil, workDirHint: String? = nil) {
                let norm = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
                guard !norm.isEmpty, !seen.contains(norm) else { return }
                guard let steamRoot = SteamLibraryScanner.resolveSteamRoot(
                    prefixPath: norm,
                    itemExePath: exeHint,
                    itemWorkingDir: workDirHint
                ) else {
                    return
                }
                seen.insert(norm)
                let displayName = (preferredName?.isEmpty == false)
                    ? preferredName!
                    : URL(fileURLWithPath: norm).lastPathComponent
                ordered.append(DiscoveredSteamContainer(
                    prefixPath: norm,
                    prefixName: displayName,
                    steamRootPath: steamRoot.path
                ))
            }

            for hint in itemHints {
                let matchedName = knownPrefixes.first(where: {
                    ContainerProcessMonitor.normalizePrefixPath($0.path) == ContainerProcessMonitor.normalizePrefixPath(hint.prefixPath)
                })?.name
                consider(
                    prefixPath: hint.prefixPath,
                    preferredName: matchedName,
                    exeHint: hint.exePath,
                    workDirHint: hint.workingDir
                )
            }
            for entry in knownPrefixes {
                consider(prefixPath: entry.path, preferredName: entry.name)
            }
            consider(prefixPath: managedPrefixPath, preferredName: nil)

            return ordered.sorted { lhs, rhs in
                lhs.prefixName.localizedCaseInsensitiveCompare(rhs.prefixName) == .orderedAscending
            }
        }.value
    }

    /// Scans Steam games for a specific Wine container (parsing its `libraryfolders.vdf`,
    /// mounted drives in `dosdevices/`, and any user-added extra library directories).
    func scanSteamGames(
        inPrefix prefixPath: String,
        steamRootOverride: URL? = nil,
        itemExePath: String? = nil,
        itemWorkingDir: String? = nil,
        extraLibraryURLs: [URL] = []
    ) async -> (steamRoot: URL?, response: SteamScanResponse) {
        let normPrefix = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
        return await Task.detached(priority: .userInitiated) {
            let resolvedRoot = steamRootOverride ?? SteamLibraryScanner.resolveSteamRoot(
                prefixPath: normPrefix,
                itemExePath: itemExePath,
                itemWorkingDir: itemWorkingDir
            )
            guard let steamRoot = resolvedRoot else {
                return (nil, SteamScanResponse(ok: false, apps: [], libraries: [], skipped: []))
            }
            let response = SteamLibraryScanner.scanGames(
                inPrefix: normPrefix,
                steamRoot: steamRoot,
                extraLibraryURLs: extraLibraryURLs
            )
            return (steamRoot, response)
        }.value
    }

    /// Returns already-imported Steam AppIDs for `prefixPath` in `store`.
    func importedSteamAppIDs(in store: LibraryStore, prefixPath: String) -> Set<String> {
        let targetPrefix = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
        var ids = Set<String>()
        for item in store.items where item.isSteamGame {
            let itemPrefix = ContainerProcessMonitor.normalizePrefixPath(item.winePrefix)
            if itemPrefix.isEmpty || itemPrefix == targetPrefix {
                let appID = item.resolvedSteamAppID.trimmingCharacters(in: .whitespacesAndNewlines)
                if !appID.isEmpty {
                    ids.insert(appID)
                }
            }
        }
        return ids
    }

    /// Imports selected scanned Steam games into Home (`store`), bound to `prefixPath` and `steamRoot`.
    @discardableResult
    func importScannedSteamGames(
        _ games: [SteamGame],
        prefixPath: String,
        steamRoot: URL,
        into store: LibraryStore
    ) async -> Int {
        isSteamBusy = true
        defer { isSteamBusy = false }
        let normPrefix = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
        let containerName = URL(fileURLWithPath: normPrefix).lastPathComponent
        let operationID = operations.start(
            kind: .steamSync,
            title: "导入 Steam 游戏（\(containerName)）",
            phase: "写入主页并补全封面…",
            cancellable: false
        )
        let pruned = store.pruneAutoSyncedSteamNonGameTools()
        let steamExe = SteamLibraryScanner.steamExecutableURL(in: steamRoot).path
        let defaultBackend = recommendedDefaultBackend(isElectron: false)
        let defaultBackendKind = GraphicsBackendKind(rawValue: defaultBackend.rawValue) ?? .wine
        var existingAppIDs = importedSteamAppIDs(in: store, prefixPath: normPrefix)

        var added = 0
        for game in games where game.installed
            && !SteamLibraryMerger.isNonGameTool(game)
            && !existingAppIDs.contains(game.appid) {
            existingAppIDs.insert(game.appid)
            var gameEnv: [String: String] = [
                "VULMET_STEAM_APPID": game.appid,
            ]
            if defaultBackendKind != .accelvk && defaultBackendKind != .nvidiaNVK && defaultBackendKind != .dxvk {
                gameEnv["VULMET_CEF_MODE"] = steamMode.rawValue
            }
            store.add(LibraryItem(
                title: game.name,
                provider: .steam,
                productID: ProductID.steamGame(game.appid),
                productKind: .game,
                containerID: ContainerID.wine(normPrefix).rawValue,
                category: .game,
                exePath: steamExe,
                workingDir: steamRoot.path,
                arguments: "-silent -applaunch \(game.appid)",
                wineRoot: "",
                winePrefix: normPrefix,
                graphicsBackend: defaultBackend,
                customEnv: gameEnv,
                steamAppID: game.appid
            ))
            added += 1
        }
        let proxyURL = (await resolvePreferredProxyAsync()).flatMap { URL(string: $0.url) }
        await SteamArtworkService.backfillMissingArtwork(
            in: store,
            managedSteamPrefixPath: normPrefix,
            preferredProxyURL: proxyURL
        )
        let detailText = pruned > 0
            ? "新增 \(added) 个游戏，已清理 \(pruned) 个非游戏工具项"
            : "新增 \(added) 个游戏"
        operations.update(
            id: operationID,
            phase: "完成",
            detail: detailText,
            progress: 1
        )
        completeOperationWithAutoDismiss(id: operationID)
        return added
    }

    @discardableResult
    func syncSteamLibrary(into store: LibraryStore, prefixPath: String? = nil) async -> Int {
        let targetPrefix: String
        if let prefixPath, !prefixPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            targetPrefix = prefixPath
        } else if SteamLibraryScanner.resolveSteamRoot(prefixPath: managedSteamPrefixURL.path) != nil {
            targetPrefix = managedSteamPrefixURL.path
        } else if let first = (await discoverSteamContainers(libraryItems: store.items)).first {
            targetPrefix = first.prefixPath
        } else {
            targetPrefix = managedSteamPrefixURL.path
        }
        let result = await scanSteamGames(inPrefix: targetPrefix)
        steamScanResponse = result.response
        guard let steamRoot = result.steamRoot else {
            return 0
        }
        return await importScannedSteamGames(
            result.response.apps,
            prefixPath: targetPrefix,
            steamRoot: steamRoot,
            into: store
        )
    }

    /// Cleanly shuts down all Steam processes inside `prefixPath` by first issuing `steam.exe -shutdown`
    /// and waiting up to 6 seconds, then falling back to terminating ONLY lingering `isSteamProcess` PIDs
    /// inside `prefixPath` (never killing `wineserver` or unrelated sibling apps in the same container).
    @discardableResult
    func gracefulShutdownSteam(prefixPath: String, wineRoot: String? = nil) async -> Bool {
        let normPrefix = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
        guard !normPrefix.isEmpty else { return false }

        SteamLifecycleGuard.shared.markShuttingDown(prefixPath: normPrefix)

        let initialProcs = await Task.detached(priority: .userInitiated) {
            ContainerProcessMonitor.runningProcesses(forPrefix: normPrefix)
                .filter { $0.isSteamProcess }
        }.value
        guard !initialProcs.isEmpty else { return true }

        let engine = resolveWineEngine(forRoot: wineRoot ?? "")
            ?? resolveWineEngine(forRoot: preferredWineRoot)
            ?? detectedWineEngines.first
        let steamRoot = await Task.detached(priority: .userInitiated) {
            SteamIsolationManager.findSteamRoot(in: normPrefix)
        }.value

        if let engine, let steamRoot {
            let steamExeURL: URL = {
                for name in ["Steam.exe", "steam.exe"] {
                    let url = steamRoot.appendingPathComponent(name)
                    if FileManager.default.fileExists(atPath: url.path) {
                        return url
                    }
                }
                return steamRoot.appendingPathComponent("Steam.exe")
            }()
            let supportDir = vulmetSupportDir
            await Task.detached(priority: .userInitiated) {
                let env = Self.prepareMoltenVKFreeWineEnvironmentSync(
                    engine: engine,
                    prefixPath: normPrefix,
                    supportDir: supportDir,
                    userDLLOverrides: ["mscoree": "", "mshtml": ""],
                    baseEnv: Self.buildHostEnvironmentSync()
                )
                _ = Self.runProcessSync(
                    executable: engine.runner,
                    arguments: [steamExeURL.path, "-shutdown"],
                    environment: env,
                    currentDirectory: steamRoot.path
                )
            }.value
        }

        let deadline = Date().addingTimeInterval(10.0)
        while Date() < deadline {
            let remaining = await Task.detached(priority: .utility) {
                ContainerProcessMonitor.runningProcesses(forPrefix: normPrefix)
                    .filter { $0.isSteamProcess }
            }.value
            if remaining.isEmpty {
                try? await Task.sleep(nanoseconds: 400_000_000)
                return true
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }

        let lingering = await Task.detached(priority: .userInitiated) {
            ContainerProcessMonitor.runningProcesses(forPrefix: normPrefix)
                .filter { $0.isSteamProcess }
                .sorted { lhs, rhs in
                    let lhsIsMain = lhs.windowsExecutableName.lowercased() == "steam.exe"
                    let rhsIsMain = rhs.windowsExecutableName.lowercased() == "steam.exe"
                    if lhsIsMain != rhsIsMain { return lhsIsMain }
                    return lhs.pid < rhs.pid
                }
        }.value
        for proc in lingering {
            _ = await ContainerProcessMonitor.terminateSingleProcess(
                pid: proc.pid,
                expectedPrefixPath: normPrefix,
                gracePeriodMs: 1000
            )
        }
        let finalRemaining = await Task.detached(priority: .utility) {
            ContainerProcessMonitor.runningProcesses(forPrefix: normPrefix)
                .filter { $0.isSteamProcess }
        }.value
        return finalRemaining.isEmpty
    }

}
