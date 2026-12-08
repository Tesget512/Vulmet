import AppKit
import Foundation
import Port86Kit

// MARK: - Container Configuration, Tools & CrossOver Overlay Service

@MainActor
extension BackendService {
    func applyDPI(prefixPath: String?, wineRoot: String?, crossoverBottle: String?, dpi: Int) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: crossoverBottle) else {
            lastError = "A Wine container or CrossOver bottle is required."
            return false
        }
        let isCrossOver = !(crossoverBottle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || Self.isCrossOverBottlePath(targetRoot)
        let engine = isCrossOver ? nil : resolveWineEngine(forRoot: wineRoot ?? "")
        let supportDir = port86SupportDir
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
                    isCrossOver: isCrossOver,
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
        guard let text = try? String(contentsOf: sysRegURL, encoding: .utf8) else {
            return .auto
        }
        return GamepadConfig.parseMode(fromSystemReg: text)
    }

    func applyGamepadMode(
        prefixPath: String?,
        wineRoot: String?,
        mode: GamepadInputMode
    ) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: nil) else {
            lastError = "A Wine container is required."
            return false
        }
        let engine = resolveWineEngine(forRoot: wineRoot ?? "")
        let supportDir = port86SupportDir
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
                    isCrossOver: false,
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

    func applyRetinaMode(prefixPath: String?, wineRoot: String?, crossoverBottle: String?, enabled: Bool) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: crossoverBottle) else {
            lastError = "A Wine container or CrossOver bottle is required."
            return false
        }
        let currentDPI: Int
        if let summary = prefixes.first(where: { $0.path == targetRoot }) {
            currentDPI = summary.dpi
        } else {
            currentDPI = await Task.detached(priority: .userInitiated) {
                let ureg = (try? String(contentsOf: URL(fileURLWithPath: targetRoot).appendingPathComponent("user.reg"), encoding: .utf8)) ?? ""
                return Self.parseRegLogPixels(ureg) ?? 96
            }.value
        }
        let targetDPI: Int
        if enabled {
            targetDPI = currentDPI <= 96 ? 144 : currentDPI
        } else {
            targetDPI = currentDPI == 144 ? 96 : currentDPI
        }
        let isCrossOver = !(crossoverBottle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || Self.isCrossOverBottlePath(targetRoot)
        let engine = isCrossOver ? nil : resolveWineEngine(forRoot: wineRoot ?? "")
        let supportDir = port86SupportDir
        let operationID = operations.start(
            kind: .containerConfig,
            title: enabled ? "开启 Retina 高清模式" : "关闭 Retina 高清模式",
            phase: "写入注册表 RetinaMode 与 LogPixels…",
            detail: "DPI \(targetDPI)",
            cancellable: false
        )
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let engineConfig = Self.resolveRegistryEngineConfigSync(
                    engine: engine,
                    targetRoot: targetRoot,
                    isCrossOver: isCrossOver,
                    supportDir: supportDir
                )
                try WineRegistryEditor.applyRetinaMode(
                    prefixPath: targetRoot,
                    enabled: enabled,
                    dpi: targetDPI,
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
            appendConsole("[prefix] RetinaMode=\(enabled ? "Y" : "N") (DPI \(targetDPI)) for \(targetRoot)")
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }

    func applyWinver(
        prefixPath: String?,
        wineRoot: String?,
        crossoverBottle: String?,
        version: String
    ) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: crossoverBottle) else {
            lastError = "A Wine container or CrossOver bottle is required."
            return false
        }
        let isCrossOver = !(crossoverBottle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || Self.isCrossOverBottlePath(targetRoot)
        let engine = isCrossOver ? nil : resolveWineEngine(forRoot: wineRoot ?? "")
        let supportDir = port86SupportDir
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
                    isCrossOver: isCrossOver,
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
        let isCrossOver = Self.isCrossOverBottlePath(prefixPath)
        let engine = isCrossOver ? nil : resolveWineEngine(forRoot: wineRoot ?? "")
        let supportDir = port86SupportDir
        let result: Result<[String: String], Error> = await Task.detached(priority: .userInitiated) {
            do {
                let engineConfig = Self.resolveRegistryEngineConfigSync(
                    engine: engine,
                    targetRoot: prefixPath,
                    isCrossOver: isCrossOver,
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


    func launchPrefixTool(prefixPath: String?, wineRoot: String?, crossoverBottle: String?, tool: String) async {
        let trimmedBottle = crossoverBottle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isCrossOver = !trimmedBottle.isEmpty

        if tool == "kill" {
            if isCrossOver {
                let bottleInfo = bottlesResponse?.bottles.first(where: { $0.bottle == trimmedBottle })
                guard let bottleRoot = bottleInfo?.bottlePath ?? resolveContainerRoot(prefixPath: nil, crossoverBottle: trimmedBottle) else {
                    return
                }
                let cxRoot = bottleInfo?.cxRoot ?? "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver"
                let wsBin = URL(fileURLWithPath: cxRoot).appendingPathComponent("bin/wineserver").path
                guard FileManager.default.isExecutableFile(atPath: wsBin) else { return }
                var env = ProcessInfo.processInfo.environment
                env["WINEPREFIX"] = bottleRoot
                env["CX_BOTTLE"] = trimmedBottle
                _ = await Task.detached(priority: .userInitiated) {
                    Self.runProcessSync(executable: wsBin, arguments: ["-k"], environment: env, currentDirectory: nil)
                }.value
                return
            }
            if let prefixPath, !prefixPath.isEmpty {
                _ = await stopPrefixNative(prefixPath: prefixPath, wineRoot: wineRoot)
            }
            return
        }

        if tool == "terminal" {
            let resolvedPrefix: String
            let resolvedWineRoot: String
            let resolvedBottle: String?
            let resolvedCleanFW: String?

            if isCrossOver {
                guard let bottle = bottlesResponse?.bottles.first(
                    where: { $0.bottle == trimmedBottle }
                ) else {
                    lastError = "CrossOver container not found: \(trimmedBottle)"
                    return
                }
                resolvedPrefix = bottle.bottlePath
                resolvedWineRoot = bottle.cxRoot
                    ?? "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver"
                resolvedBottle = trimmedBottle
                resolvedCleanFW = nil
            } else if let prefixPath, !prefixPath.isEmpty {
                resolvedPrefix = prefixPath
                let requestedRoot = wineRoot
                    ?? prefixes.first(where: { $0.path == prefixPath })?.wineRoot
                    ?? preferredWineEngine?.wineRoot
                    ?? ""
                let engine = resolveWineEngine(forRoot: requestedRoot)
                resolvedWineRoot = engine?.wineRoot ?? requestedRoot
                resolvedBottle = nil
                let supportDir = port86SupportDir
                resolvedCleanFW = Self.resolveMoltenVKFreeFrameworksDirSync(
                    sourceFrameworksDir: engine?.frameworksDir,
                    supportDir: supportDir
                )
            } else {
                lastError = "A Wine container or CrossOver bottle is required."
                return
            }

            guard !resolvedWineRoot.isEmpty else {
                lastError = "No Wine engine is available for this container."
                return
            }
            let launchScript = TerminalLaunchScript(
                containerName: URL(fileURLWithPath: resolvedPrefix).lastPathComponent,
                prefixPath: resolvedPrefix,
                wineRoot: resolvedWineRoot,
                runtimePath: resolvedBottle == nil ? resolvedRuntimePath : nil,
                cliPath: "",
                crossoverBottle: resolvedBottle,
                frameworksDir: resolvedCleanFW
            )
            do {
                try await ContainerTerminalLauncher.open(launchScript)
            } catch {
                lastError = "Could not open Terminal.app: \(error.localizedDescription)"
            }
            return
        }

        if isCrossOver {
            let bottleInfo = bottlesResponse?.bottles.first(where: { $0.bottle == trimmedBottle })
            guard let bottleRoot = bottleInfo?.bottlePath ?? resolveContainerRoot(prefixPath: nil, crossoverBottle: trimmedBottle) else {
                lastError = "CrossOver container not found: \(trimmedBottle)"
                return
            }
            let cxRoot = bottleInfo?.cxRoot ?? "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver"
            let cxWine = URL(fileURLWithPath: cxRoot).appendingPathComponent("bin/wine").path
            guard FileManager.default.isExecutableFile(atPath: cxWine) else {
                lastError = "CrossOver Wine executable not found: \(cxWine)"
                return
            }
            var env = ProcessInfo.processInfo.environment
            env["WINEPREFIX"] = bottleRoot
            env["CX_BOTTLE"] = trimmedBottle
            appendConsole("[prefix tool] \(cxWine) --bottle \(trimmedBottle) \(tool)")
            let res = await Task.detached(priority: .userInitiated) {
                Self.runProcessSync(
                    executable: cxWine,
                    arguments: ["--bottle", trimmedBottle, tool],
                    environment: env,
                    currentDirectory: bottleRoot
                )
            }.value
            if !res.stdout.isEmpty { appendConsole(res.stdout) }
            if !res.stderr.isEmpty { appendConsole(res.stderr) }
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
        let supportDir = port86SupportDir
        appendConsole("[prefix tool] \(engine.runner) \(tool) (WINEPREFIX=\(prefixPath))")
        let res = await Task.detached(priority: .userInitiated) {
            let env = Self.prepareMoltenVKFreeWineEnvironmentSync(
                engine: engine,
                prefixPath: prefixPath,
                supportDir: supportDir,
                baseEnv: ProcessInfo.processInfo.environment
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
    }


    func applyPatch(bottleName: String, options: BottleOptions) async {
        lastError = nil
        guard let bottlePath = resolveContainerRoot(prefixPath: nil, crossoverBottle: bottleName) else {
            lastError = "未找到 CrossOver 容器：\(bottleName)"
            return
        }
        let operationID = operations.start(
            kind: .graphicsLayer,
            title: "部署 D3DMetal-x86",
            phase: "生成隔离覆盖层并更新 cxbottle.conf…",
            detail: bottleName,
            cancellable: false
        )
        let runtimeURL: URL? = resolvedRuntimePath.isEmpty ? nil : URL(fileURLWithPath: resolvedRuntimePath, isDirectory: true)
        let supportDir = port86SupportDir
        let envOpts = CrossOverBottleEnvOptions(
            hud: options.hud,
            extendedHud: options.extendedHud,
            metalfx: options.metalfx,
            metalfxSpatial: options.metalfxSpatial,
            metalfxSpatialFactor: options.metalfxSpatialFactor,
            msync: options.msync,
            esync: options.esync,
            dxrEnabled: options.dxrEnabled,
            gpuErrors: options.gpuErrors,
            debugMetal: options.debugMetal,
            nativeVcruntime: options.nativeVcruntime,
            cacheDir: options.cacheDir,
            logDir: options.logDir
        )
        let result: Result<CrossOverBottleInspection, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let inspected = try CrossOverBottleManager.applyOverlayAndOptions(
                    bottleURL: URL(fileURLWithPath: bottlePath, isDirectory: true),
                    options: envOpts,
                    runtimeDir: runtimeURL,
                    supportDir: supportDir
                )
                return .success(inspected)
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let inspected):
            let msg = "[crossover] Updated bottle '\(inspected.bottleName)' (installed=\(inspected.installed), cxRoot=\(inspected.cxRoot ?? "stock"))"
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            completeOperationWithAutoDismiss(id: operationID)
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
        }
        await refreshBottles()
    }

    func restoreBottle(bottleName: String) async {
        lastError = nil
        guard let bottlePath = resolveContainerRoot(prefixPath: nil, crossoverBottle: bottleName) else {
            lastError = "未找到 CrossOver 容器：\(bottleName)"
            return
        }
        let operationID = operations.start(
            kind: .graphicsLayer,
            title: "恢复 CrossOver 容器",
            phase: "还原 cxbottle.conf 并清理隔离覆盖层…",
            detail: bottleName,
            cancellable: false
        )
        let result: Result<(restoredConf: String, removedOverlay: String?), Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try CrossOverBottleManager.restoreBottle(
                    at: URL(fileURLWithPath: bottlePath, isDirectory: true)
                ))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let restored):
            let msg = "[crossover] Restored \(restored.restoredConf)" + (restored.removedOverlay.map { " (removed overlay \($0))" } ?? "")
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            completeOperationWithAutoDismiss(id: operationID)
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
        }
        await refreshBottles()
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
        onLog?("[Port86 Engine] Container '\(containerName)' switched engine -> running wineboot -u (preserving prefix data)...")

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

        let summaryNote = "[Port86 Engine] Container '\(containerName)' engine policy -> \(followGlobal ? "follow_global" : "pinned") (\(effectiveEngine.name)), winebootUpdate=\(didBootUpdate), normalizedItems=\(normalizedCount)"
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
                winePrefix: item.winePrefix,
                isCrossOver: item.runnerMode == .crossoverBottle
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
