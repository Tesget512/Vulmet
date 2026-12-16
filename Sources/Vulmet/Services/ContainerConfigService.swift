import AppKit
import Foundation
import VulmetKit

// MARK: - Container Configuration & Tools Service

@MainActor
extension BackendService {
    func applyDPI(prefixPath: String?, wineRoot: String?, dpi: Int) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            lastError = "A Wine container is required."
            return false
        }
        let engine = resolveWineEngine(forRoot: wineRoot ?? "")
        let supportDir = vulmetSupportDir
        let operationID = operations.start(
            kind: .containerConfig,
            title: "设置容器 DPI",
            phase: "写入注册表 LogPixels…",
            detail: "DPI \(dpi)",
            cancellable: false
        )
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let engineConfig = Self.resolveRegistryEngineConfigSync(
                    engine: engine,
                    targetRoot: targetRoot,
                    supportDir: supportDir
                )
                try WineRegistryEditor.applyDPI(
                    prefixPath: targetRoot,
                    dpi: dpi,
                    wineBinaryPath: engineConfig?.wineBinaryPath,
                    wineserverPath: engineConfig?.wineserverPath,
                    frameworksDir: engineConfig?.frameworksDir
                )
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success:
            appendConsole("[prefix] DPI set to \(dpi) for \(targetRoot)")
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }

    nonisolated static func readPrefixGamepadModeSync(prefixPath: String) -> GamepadInputMode {
        let sysRegURL = URL(fileURLWithPath: prefixPath, isDirectory: true).appendingPathComponent("system.reg")
        let text = WineRegistryEditor.readRegistryFileIfExists(at: sysRegURL)
        guard !text.isEmpty else {
            return .auto
        }
        return GamepadConfig.parseMode(fromSystemReg: text)
    }

    func applyNetworkProxyMode(
        prefixPath: String?,
        mode: NetworkProxyMode
    ) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            lastError = "A Wine container is required."
            return false
        }
        await Task.detached(priority: .userInitiated) {
            ContainerProxyPolicy.save(mode, prefixPath: targetRoot)
        }.value
        appendConsole("[prefix] Network proxy mode set to \(mode.rawValue) for \(targetRoot)")
        await refreshPrefixes()
        return true
    }

    func applyEmulateTiledResources(
        prefixPath: String?,
        enabled: Bool
    ) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            lastError = "A Wine container is required."
            return false
        }
        await Task.detached(priority: .userInitiated) {
            ContainerAccelVKPolicy.saveEmulateTiledResources(enabled, prefixPath: targetRoot)
        }.value
        appendConsole("[prefix] AccelVK emulate_tiled_resources set to \(enabled ? "on" : "off") for \(targetRoot)")
        await refreshPrefixes()
        return true
    }

    func applyGamepadMode(
        prefixPath: String?,
        wineRoot: String?,
        mode: GamepadInputMode
    ) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            lastError = "A Wine container is required."
            return false
        }
        let engine = resolveWineEngine(forRoot: wineRoot ?? "")
        let supportDir = vulmetSupportDir
        let operationID = operations.start(
            kind: .containerConfig,
            title: "设置手柄输入栈",
            phase: "写入 WineBus 注册表…",
            detail: mode.labelZH,
            cancellable: false
        )
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let engineConfig = Self.resolveRegistryEngineConfigSync(
                    engine: engine,
                    targetRoot: targetRoot,
                    supportDir: supportDir
                )
                try WineRegistryEditor.applyGamepadMode(
                    prefixPath: targetRoot,
                    mode: mode,
                    wineBinaryPath: engineConfig?.wineBinaryPath,
                    wineserverPath: engineConfig?.wineserverPath,
                    frameworksDir: engineConfig?.frameworksDir
                )
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success:
            appendConsole("[prefix] Gamepad WineBus mode set to \(mode.rawValue) for \(targetRoot)")
            completeOperationWithAutoDismiss(id: operationID)
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }

    func applyRetinaMode(prefixPath: String?, wineRoot: String?, enabled: Bool) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            lastError = "A Wine container is required."
            return false
        }
        let currentDPI: Int
        if let summary = prefixes.first(where: { $0.path == targetRoot }) {
            currentDPI = summary.dpi
        } else {
            currentDPI = await Task.detached(priority: .userInitiated) {
                let ureg = WineRegistryEditor.readRegistryFileIfExists(
                    at: URL(fileURLWithPath: targetRoot).appendingPathComponent("user.reg")
                )
                return Self.parseRegLogPixels(ureg) ?? 96
            }.value
        }
        let targetDPI = ContainerDisplayPolicy.desiredDPIOnRetinaToggle(enabled: enabled, currentDPI: currentDPI)
        return await applyDisplaySettings(
            prefixPath: targetRoot,
            wineRoot: wineRoot,
            retinaMode: enabled,
            dpi: targetDPI,
            title: enabled ? "开启高分辨率模式（Retina）" : "关闭高分辨率模式（Retina）"
        )
    }

    /// Atomically applies a container's linked `RetinaMode` + `LogPixels` DPI display settings
    /// in a single registry operation (used by Display Presets and Retina toggles).
    func applyDisplaySettings(
        prefixPath: String?,
        wineRoot: String?,
        retinaMode: Bool,
        dpi: Int,
        title: String? = nil,
        appModesInContainer: [AppHiDPIMode]? = nil
    ) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            lastError = "A Wine container is required."
            return false
        }
        let engine = resolveWineEngine(forRoot: wineRoot ?? "")
        let supportDir = vulmetSupportDir
        let opTitle = title ?? (retinaMode ? "应用显示预设（高分清晰）" : "应用显示预设（游戏性能优先）")
        let operationID = operations.start(
            kind: .containerConfig,
            title: opTitle,
            phase: "写入注册表 RetinaMode 与 LogPixels…",
            detail: "RetinaMode=\(retinaMode ? "Y" : "N") · DPI \(dpi)",
            cancellable: false
        )
        let ensureExplorerRetina: Bool? = appModesInContainer.map {
            ContainerDisplayPolicy.shouldForceExplorerRetina(
                containerRetinaMode: retinaMode,
                appModesInContainer: $0
            )
        }
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let engineConfig = Self.resolveRegistryEngineConfigSync(
                    engine: engine,
                    targetRoot: targetRoot,
                    supportDir: supportDir
                )
                try WineRegistryEditor.applyRetinaMode(
                    prefixPath: targetRoot,
                    enabled: retinaMode,
                    dpi: dpi,
                    wineBinaryPath: engineConfig?.wineBinaryPath,
                    wineserverPath: engineConfig?.wineserverPath,
                    frameworksDir: engineConfig?.frameworksDir
                )
                if let ensureExplorerRetina {
                    try WineRegistryEditor.syncAppRetinaMode(
                        prefixPath: targetRoot,
                        executableNames: [],
                        mode: .followContainer,
                        ensureExplorerRetina: ensureExplorerRetina,
                        wineBinaryPath: engineConfig?.wineBinaryPath,
                        wineserverPath: engineConfig?.wineserverPath,
                        frameworksDir: engineConfig?.frameworksDir
                    )
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success:
            appendConsole("[prefix] RetinaMode=\(retinaMode ? "Y" : "N") (DPI \(dpi)) for \(targetRoot)")
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }

    /// Synchronizes an application's per-process `AppDefaults\<exe>\Mac Driver\RetinaMode` rule
    /// (and `explorer.exe` coordination) into its container registry immediately after editing.
    func syncAppHiDPIRule(for item: LibraryItem, store: LibraryStore? = nil) async {
        let prefixPath = item.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefixPath.isEmpty else { return }
        let normalizedPrefix = URL(fileURLWithPath: prefixPath, isDirectory: true).standardizedFileURL.path
        let summary = prefixSummary(forPath: normalizedPrefix)
        let containerRetina = summary?.retinaMode ?? ContainerDisplayPolicy.defaultRetinaMode
        let engine = resolveEffectiveEngine(for: item).engine
        let supportDir = vulmetSupportDir
        let steamAppID = item.resolvedSteamAppID
        let exePath = item.exePath
        let mode = item.hiDPIMode

        var allModes: [AppHiDPIMode] = [mode]
        if let store {
            for entry in store.items where entry.id != item.id {
                let entryPrefix = URL(fileURLWithPath: entry.winePrefix, isDirectory: true).standardizedFileURL.path
                if entryPrefix == normalizedPrefix {
                    allModes.append(entry.hiDPIMode)
                }
            }
        }
        if let steamCfg = loadSteamClientConfig(),
           ContainerProcessMonitor.normalizePrefixPath(managedSteamPrefixURL.path) == ContainerProcessMonitor.normalizePrefixPath(normalizedPrefix) {
            allModes.append(steamCfg.hiDPIMode)
        }
        let ensureExplorerRetina = ContainerDisplayPolicy.shouldForceExplorerRetina(
            containerRetinaMode: containerRetina,
            appModesInContainer: allModes
        )

        let logLine: String? = await Task.detached(priority: .utility) {
            let targets = ContainerDisplayPolicy.resolveTargetExecutableNames(
                exePath: exePath,
                steamAppID: steamAppID.isEmpty ? nil : steamAppID,
                prefixPath: normalizedPrefix
            )
            guard !targets.isEmpty else { return nil }
            let engineConfig = Self.resolveRegistryEngineConfigSync(
                engine: engine,
                targetRoot: normalizedPrefix,
                supportDir: supportDir
            )
            do {
                let synced = try WineRegistryEditor.syncAppRetinaMode(
                    prefixPath: normalizedPrefix,
                    executableNames: targets,
                    mode: mode,
                    ensureExplorerRetina: ensureExplorerRetina,
                    wineBinaryPath: engineConfig?.wineBinaryPath,
                    wineserverPath: engineConfig?.wineserverPath,
                    frameworksDir: engineConfig?.frameworksDir
                )
                let val = mode.registryRetinaValue ?? "follow_container"
                return "[Vulmet Display] Synced AppDefaults RetinaMode=\(val) for \(synced.joined(separator: ", ")) (explorerRetina=\(ensureExplorerRetina))"
            } catch {
                return "[Vulmet Display] Warning: failed to sync AppDefaults RetinaMode for \(targets.joined(separator: ", ")): \(error.localizedDescription)"
            }
        }.value
        if let logLine {
            appendConsole(logLine)
        }
    }

    func applyWinver(
        prefixPath: String?,
        wineRoot: String?,
        version: String
    ) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            lastError = "A Wine container is required."
            return false
        }
        let engine = resolveWineEngine(forRoot: wineRoot ?? "")
        let supportDir = vulmetSupportDir
        let operationID = operations.start(
            kind: .containerConfig,
            title: "设置 Windows 版本",
            phase: "写入注册表 (\(version))…",
            detail: targetRoot,
            cancellable: false
        )
        let result: Result<WinverSpec, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let engineConfig = Self.resolveRegistryEngineConfigSync(
                    engine: engine,
                    targetRoot: targetRoot,
                    supportDir: supportDir
                )
                let spec = try WineRegistryEditor.applyWinver(
                    prefixPath: targetRoot,
                    version: version,
                    wineBinaryPath: engineConfig?.wineBinaryPath,
                    wineserverPath: engineConfig?.wineserverPath,
                    frameworksDir: engineConfig?.frameworksDir
                )
                return .success(spec)
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let spec):
            appendConsole("[prefix] Windows version set to \(spec.id) (\(spec.productName)) for \(targetRoot)")
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }


    func managePrefixDrives(
        prefixPath: String,
        setMapping: (letter: String, folderURL: URL)? = nil,
        removeLetter: String? = nil,
        zDrive: Bool? = nil
    ) async -> Bool {
        lastError = nil
        let operationID = operations.start(
            kind: .containerConfig,
            title: "更新盘符映射",
            phase: "更新 dosdevices 符号链接…",
            detail: prefixPath,
            cancellable: false
        )
        let mapping = setMapping.map { (letter: $0.letter, directory: $0.folderURL) }
        let result: Result<(zDriveEnabled: Bool, drives: [PrefixDriveEntry]), Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try PrefixCloneAndDrives.manageDrives(
                    prefixPath: prefixPath,
                    setMapping: mapping,
                    removeLetter: removeLetter,
                    zDriveEnabled: zDrive
                ))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let updated):
            appendConsole("[prefix] Updated drives for \(prefixPath): \(updated.drives.map(\.letter).joined(separator: ", "))")
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }


    func applyPrefixDLLOverrides(
        prefixPath: String,
        wineRoot: String?,
        specifications: String
    ) async -> Bool {
        lastError = nil
        let trimmed = specifications.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let engine = resolveWineEngine(forRoot: wineRoot ?? "")
        let supportDir = vulmetSupportDir
        let result: Result<[String: String], Error> = await Task.detached(priority: .userInitiated) {
            do {
                let engineConfig = Self.resolveRegistryEngineConfigSync(
                    engine: engine,
                    targetRoot: prefixPath,
                    supportDir: supportDir
                )
                let applied = try WineRegistryEditor.applyDLLOverrides(
                    prefixPath: prefixPath,
                    specifications: trimmed,
                    wineBinaryPath: engineConfig?.wineBinaryPath,
                    wineserverPath: engineConfig?.wineserverPath,
                    frameworksDir: engineConfig?.frameworksDir
                )
                return .success(applied)
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let applied):
            appendConsole("[prefix] Applied \(applied.count) DLL override(s) in \(prefixPath)")
            await refreshPrefixes()
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            return false
        }
    }


    func launchPrefixTool(prefixPath: String?, wineRoot: String?, tool: String) async {
        if tool == "kill" {
            if let prefixPath, !prefixPath.isEmpty {
                _ = await stopPrefixNative(prefixPath: prefixPath, wineRoot: wineRoot)
            }
            return
        }

        if tool == "terminal" {
            guard let prefixPath, !prefixPath.isEmpty else {
                lastError = "A Wine container is required."
                return
            }
            let resolvedPrefix = prefixPath
            let requestedRoot = wineRoot
                ?? prefixes.first(where: { $0.path == prefixPath })?.wineRoot
                ?? preferredWineEngine?.wineRoot
                ?? ""
            let engine = resolveWineEngine(forRoot: requestedRoot)
            let resolvedWineRoot = engine?.wineRoot ?? requestedRoot
            let supportDir = vulmetSupportDir
            let resolvedCleanFW = Self.resolveMoltenVKFreeFrameworksDirSync(
                sourceFrameworksDir: engine?.frameworksDir,
                supportDir: supportDir
            )

            guard !resolvedWineRoot.isEmpty else {
                lastError = "No Wine engine is available for this container."
                return
            }
            let launchScript = TerminalLaunchScript(
                containerName: URL(fileURLWithPath: resolvedPrefix).lastPathComponent,
                prefixPath: resolvedPrefix,
                wineRoot: resolvedWineRoot,
                runtimePath: resolvedRuntimePath,
                cliPath: "",
                frameworksDir: resolvedCleanFW
            )
            do {
                try await ContainerTerminalLauncher.open(launchScript)
            } catch {
                lastError = "Could not open Terminal.app: \(error.localizedDescription)"
            }
            return
        }

        guard let prefixPath, !prefixPath.isEmpty else {
            lastError = "A Wine container is required."
            return
        }
        guard let engine = resolveWineEngine(forRoot: wineRoot ?? "") else {
            lastError = "未找到可用的 Wine 引擎，请先在「设置 → Wine 引擎」安装或导入 Wine。"
            return
        }
        let supportDir = vulmetSupportDir
        let hostEnv = Self.buildHostEnvironmentSync()
        let resolvedLocale = WineLaunchEnvironment.resolvePreferredToolLocale(
            baseEnv: hostEnv,
            appLanguage: UserDefaults.standard.string(forKey: "appLanguage")
        )
        appendConsole("[prefix tool] \(engine.runner) \(tool) (WINEPREFIX=\(prefixPath), LANG=\(resolvedLocale))")
        let res = await Task.detached(priority: .userInitiated) {
            let env = Self.prepareMoltenVKFreeWineEnvironmentSync(
                engine: engine,
                prefixPath: prefixPath,
                supportDir: supportDir,
                locale: resolvedLocale,
                baseEnv: hostEnv
            )
            return Self.runProcessSync(
                executable: engine.runner,
                arguments: [tool],
                environment: env,
                currentDirectory: prefixPath
            )
        }.value
        if !res.stdout.isEmpty { appendConsole(res.stdout) }
        if !res.stderr.isEmpty { appendConsole(res.stderr) }
        let terminatedBySignal = res.exitCode == 9 || res.exitCode == 15 || res.exitCode == 137 || res.exitCode == 143
        if res.exitCode != 0 && !terminatedBySignal {
            let firstSignalLine = res.stderr
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { line in
                    !line.isEmpty
                        && !line.contains(":fixme:")
                        && !line.hasPrefix("[mvk-info]")
                }
            lastError = firstSignalLine.map { "启动 Wine 工具 \(tool) 失败（退出码 \(res.exitCode)）：\($0)" }
                ?? "启动 Wine 工具 \(tool) 失败（退出码 \(res.exitCode)）。"
        } else if tool == "winecfg" || tool == "regedit" || tool == "uninstaller" {
            await refreshPrefixes()
        }
    }

    /// Checks whether a container's effective engine changed since `last_booted_wine_root`.
    /// If changed (or forced), stops any old `wineserver` for the prefix, runs `wineboot -u`
    /// with the effective engine to refresh system DLLs while preserving `drive_c`, installed
    /// apps, Steam, saves, fonts, and registry, and updates `last_booted_wine_root`.
    @discardableResult
    nonisolated static func runWinebootUpdateIfNeededSync(
        prefixPath: String,
        effectiveEngine: WineEngineInfo,
        forceRun: Bool = false,
        onLog: ((String) -> Void)? = nil
    ) -> Bool {
        let trimmedPrefix = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrefix.isEmpty, !isCrossOverBottlePath(trimmedPrefix) else { return false }
        let prefixURL = URL(fileURLWithPath: trimmedPrefix, isDirectory: true).standardizedFileURL
        let sysRegPath = prefixURL.appendingPathComponent("system.reg").path
        guard FileManager.default.fileExists(atPath: sysRegPath) else { return false }

        let meta = WineFontManager.readPrefixMetadata(root: prefixURL)
        let slot = ContainerEngineSlotConfig.parse(metadata: meta)
        let effectiveRoot = ContainerEnginePolicy.normalizeWineRoot(effectiveEngine.wineRoot)
        guard !effectiveRoot.isEmpty else { return false }

        let needsUpdate = forceRun || ContainerEnginePolicy.needsWinebootUpdate(
            lastBootedWineRoot: slot.lastBootedWineRoot,
            effectiveWineRoot: effectiveRoot
        )
        if !needsUpdate {
            if ContainerEnginePolicy.normalizeWineRoot(meta[ContainerEnginePolicy.lastBootedWineRootKey] as? String).isEmpty {
                WineFontManager.updatePrefixMetadata(
                    root: prefixURL,
                    fields: [ContainerEnginePolicy.lastBootedWineRootKey: effectiveRoot]
                )
            }
            return false
        }

        let containerName = prefixURL.lastPathComponent
        onLog?("[Vulmet Engine] Container '\(containerName)' switched engine -> running wineboot -u (preserving prefix data)...")

        let fm = FileManager.default
        let hostEnv = buildHostEnvironmentSync()

        // Stop any running wineserver spawned by the previous engine first.
        if let prevRoot = slot.lastBootedWineRoot, !prevRoot.isEmpty {
            let prevServer = URL(fileURLWithPath: prevRoot, isDirectory: true)
                .appendingPathComponent("bin/wineserver").path
            if fm.isExecutableFile(atPath: prevServer) {
                var prevEnv = hostEnv
                prevEnv["WINEPREFIX"] = prefixURL.path
                _ = runProcessWithTimeoutSync(
                    executable: prevServer,
                    arguments: ["-k"],
                    environment: prevEnv,
                    timeoutSeconds: 8
                )
            }
        }

        let newServer = URL(fileURLWithPath: effectiveRoot, isDirectory: true)
            .appendingPathComponent("bin/wineserver").path
        let bootEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: effectiveEngine.wineRoot,
            frameworksDir: effectiveEngine.frameworksDir,
            prefixPath: prefixURL.path,
            userDLLOverrides: ["mscoree": "", "mshtml": ""],
            baseEnv: hostEnv
        ))
        if fm.isExecutableFile(atPath: newServer) {
            _ = runProcessWithTimeoutSync(
                executable: newServer,
                arguments: ["-k"],
                environment: bootEnv,
                timeoutSeconds: 8
            )
        }

        _ = runProcessWithTimeoutSync(
            executable: effectiveEngine.runner,
            arguments: ["wineboot", "-u"],
            environment: bootEnv,
            timeoutSeconds: 45
        )
        if fm.isExecutableFile(atPath: newServer) {
            _ = runProcessWithTimeoutSync(
                executable: newServer,
                arguments: ["-w"],
                environment: bootEnv,
                timeoutSeconds: 20
            )
        }

        WineFontManager.updatePrefixMetadata(
            root: prefixURL,
            fields: [ContainerEnginePolicy.lastBootedWineRootKey: effectiveRoot]
        )
        if let healed = try? WineFontManager.healStaleFontLinksIfNeeded(
            prefixPath: prefixURL.path,
            wineBinaryPath: effectiveEngine.runner,
            wineserverPath: newServer,
            frameworksDir: effectiveEngine.frameworksDir
        ), healed > 0 {
            onLog?("[Vulmet Fonts] Re-healed \(healed) FontLink\\SystemLink entry(ies) after wineboot -u")
        }
        return true
    }

    /// Switches a container slot's Wine engine policy (Follow Global Default vs Pinned Engine),
    /// stops any active wineserver, runs `wineboot -u` to refresh system DLLs without touching
    /// `drive_c` / saves / installed apps, and optionally normalizes hardcoded items in that container.
    @discardableResult
    func switchContainerEngine(
        prefixPath: String,
        followGlobal: Bool,
        pinnedWineRoot: String?,
        normalizeItemsIn store: LibraryStore? = nil
    ) async -> Bool {
        lastError = nil
        let prefixURL = URL(fileURLWithPath: prefixPath, isDirectory: true).standardizedFileURL
        let containerName = prefixURL.lastPathComponent
        let resolution = ContainerEnginePolicy.resolveEffectiveWineRoot(
            itemWineRoot: nil,
            containerWineRoot: pinnedWineRoot,
            containerFollowsGlobal: followGlobal,
            globalDefaultWineRoot: preferredWineRoot
        )
        guard let effectiveEngine = resolveWineEngine(forRoot: resolution.wineRoot) else {
            lastError = "未找到可用的 Wine 引擎，请先在「设置 → Wine 引擎」安装或导入 Wine。"
            return false
        }

        let opID = operations.start(
            kind: .containerConfig,
            title: "切换容器引擎：\(containerName)",
            phase: "更新容器槽位配置并平滑升级前缀…",
            detail: effectiveEngine.name,
            cancellable: false
        )

        let prevMeta = WineFontManager.readPrefixMetadata(root: prefixURL)
        let prevSlot = ContainerEngineSlotConfig.parse(metadata: prevMeta)
        let updatedFields = ContainerEnginePolicy.metadataFields(
            followGlobal: followGlobal,
            pinnedWineRoot: followGlobal ? nil : effectiveEngine.wineRoot,
            lastBootedWineRoot: prevSlot.lastBootedWineRoot
        )
        WineFontManager.updatePrefixMetadata(root: prefixURL, fields: updatedFields)

        let didBootUpdate = await Task.detached(priority: .userInitiated) { [weak self] in
            Self.runWinebootUpdateIfNeededSync(
                prefixPath: prefixURL.path,
                effectiveEngine: effectiveEngine,
                forceRun: false
            ) { line in
                Task { @MainActor [weak self] in
                    self?.appendConsole(line)
                    self?.appendLiveLog(line + "\n")
                    self?.operations.appendLog(id: opID, text: line)
                }
            }
        }.value

        var normalizedCount = 0
        if let store {
            normalizedCount = normalizeContainerItemsToInheritEngine(prefixPath: prefixURL.path, store: store)
        }

        let summaryNote = "[Vulmet Engine] Container '\(containerName)' engine policy -> \(followGlobal ? "follow_global" : "pinned") (\(effectiveEngine.name)), winebootUpdate=\(didBootUpdate), normalizedItems=\(normalizedCount)"
        appendConsole(summaryNote)
        operations.appendLog(id: opID, text: summaryNote)
        operations.update(
            id: opID,
            phase: "容器引擎切换完成",
            detail: normalizedCount > 0
                ? "\(effectiveEngine.name) · 已同步 \(normalizedCount) 个程序跟随容器"
                : effectiveEngine.name,
            progress: 1.0
        )
        completeOperationWithAutoDismiss(id: opID)
        await refreshPrefixes()
        return true
    }

    /// Normalizes hardcoded `LibraryItem.wineRoot` entries belonging to `prefixPath` to `""` (inherit container).
    @discardableResult
    func normalizeContainerItemsToInheritEngine(prefixPath: String, store: LibraryStore) -> Int {
        let records = store.items.map { item in
            EngineMigrationPlanner.ItemRecord(
                id: item.id,
                title: item.title,
                wineRoot: item.wineRoot,
                winePrefix: item.winePrefix
            )
        }
        let targets = Set(EngineMigrationPlanner.hardcodedItems(inContainerPath: prefixPath, items: records).map(\.id))
        guard !targets.isEmpty else { return 0 }
        var updated = 0
        for idx in store.items.indices where targets.contains(store.items[idx].id) {
            store.items[idx].wineRoot = ""
            updated += 1
        }
        if updated > 0 {
            store.save()
        }
        return updated
    }
}
