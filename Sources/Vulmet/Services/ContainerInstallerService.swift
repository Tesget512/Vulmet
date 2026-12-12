import AppKit
import Foundation
import VulmetKit

// MARK: - Container App Discovery, Installer & Uninstall Service
/// Handles green-folder symlink linking, installer runs, shortcut scanning, and safe software uninstallation.

@MainActor
extension BackendService {
    func linkGreenFolder(prefixPath: String?, sourceURL: URL, customName: String? = nil) async -> LinkFolderResponse? {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            lastError = "No target Wine container selected."
            return nil
        }
        let result: Result<NativeLinkFolderResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try WindowsAppDiscovery.linkGreenFolder(
                    prefixPath: targetRoot,
                    sourceURL: sourceURL,
                    customName: customName
                ))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let native):
            return LinkFolderResponse(
                ok: native.ok,
                sourcePath: native.sourcePath,
                linkPath: native.linkPath,
                windowsDir: native.windowsDir,
                candidates: native.candidates.map(Self.mapScannedExecutable),
                recommended: native.recommended.map(Self.mapScannedExecutable),
                autoSelect: native.autoSelect
            )
        case .failure(let err):
            lastError = err.localizedDescription
            return nil
        }
    }

    func scanFolderExecutables(folderURL: URL, prefixPath: String? = nil) async -> ScanExeResponse? {
        let native = await Task.detached(priority: .userInitiated) {
            try? WindowsAppDiscovery.scanFolderExecutables(folderURL: folderURL, prefixPath: prefixPath)
        }.value
        guard let native else { return nil }
        return ScanExeResponse(
            ok: native.ok,
            folder: native.folder,
            candidates: native.candidates.map(Self.mapScannedExecutable),
            recommended: native.recommended.map(Self.mapScannedExecutable),
            autoSelect: native.autoSelect
        )
    }

    func scanShortcuts(prefixPath: String?) async -> [DiscoveredShortcut] {
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            return []
        }
        let native = await Task.detached(priority: .userInitiated) {
            WindowsAppDiscovery.scanShortcuts(prefixPath: targetRoot)
        }.value
        return native.map(Self.mapDiscoveredShortcut)
    }

    func extractIcon(exeHostPath: String, outPngPath: String) async -> Bool {
        let exeURL = URL(fileURLWithPath: exeHostPath)
        let outURL = URL(fileURLWithPath: outPngPath)
        return await Task.detached(priority: .utility) {
            PEIconExtractor.extractIconPNG(from: exeURL, to: outURL)
        }.value
    }


    func inspectUninstallPlan(for item: LibraryItem) -> SoftwareUninstallPlan {
        return SoftwareUninstallGuard.inspect(
            executablePath: item.exePath,
            prefixPath: item.winePrefix
        )
    }

    func launchContainerUninstaller(for item: LibraryItem) async {
        guard !item.winePrefix.isEmpty else { return }
        await launchPrefixTool(
            prefixPath: item.winePrefix,
            wineRoot: item.wineRoot.isEmpty ? nil : item.wineRoot,
            tool: "uninstaller"
        )
    }

    func uninstallGreenSymlinkItem(
        _ item: LibraryItem,
        trashSource: Bool,
        store: LibraryStore
    ) async -> Bool {
        lastError = nil
        let plan = inspectUninstallPlan(for: item)
        guard case let .greenSymlink(symlinkURL, resolvedSourceURL, canTrashSource, sourceRefusalReason) = plan.kind else {
            lastError = "Target item is not a green-folder symbolic link."
            return false
        }
        if trashSource && (!canTrashSource || resolvedSourceURL == nil) {
            lastError = sourceRefusalReason ?? "Source folder cannot be safely moved to Trash."
            return false
        }

        if isItemRunning(item.id) {
            await forceStopLibraryItem(item, killWineserver: false)
        }

        let sourceToTrash = trashSource ? resolvedSourceURL : nil
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            let bgFM = FileManager.default
            do {
                let attrs = try bgFM.attributesOfItem(atPath: symlinkURL.path)
                guard (attrs[.type] as? FileAttributeType) == .typeSymbolicLink else {
                    throw NSError(
                        domain: "Vulmet.SoftwareUninstall",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Refused to remove '\(symlinkURL.path)' because it is no longer a symbolic link."]
                    )
                }
                try bgFM.removeItem(at: symlinkURL)
                if let sourceToTrash {
                    try bgFM.trashItem(at: sourceToTrash, resultingItemURL: nil)
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success:
            store.delete(id: item.id)
            appendConsole("[uninstall] Removed symlink \(symlinkURL.path)\(sourceToTrash.map { " and trashed \($0.path)" } ?? "")")
            return true
        case .failure(let error):
            lastError = error.localizedDescription
            return false
        }
    }

    func uninstallContainerAppByTrashing(
        _ item: LibraryItem,
        store: LibraryStore
    ) async -> Bool {
        lastError = nil
        let plan = inspectUninstallPlan(for: item)
        guard case let .containerInstalled(appDirectoryURL, canTrashDirectory, refusalReason) = plan.kind else {
            lastError = "Target item is not a container-installed application."
            return false
        }
        guard canTrashDirectory, let dirURL = appDirectoryURL else {
            lastError = refusalReason ?? "Target application directory cannot be safely moved to Trash."
            return false
        }
        let recheck = SoftwareUninstallGuard.validateContainerTrashDirectory(dirURL, inPrefix: item.winePrefix)
        guard recheck.allowed else {
            lastError = recheck.reason ?? "Target application directory failed safety validation."
            return false
        }

        if isItemRunning(item.id) {
            await forceStopLibraryItem(item, killWineserver: false)
        }

        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                try FileManager.default.trashItem(at: dirURL, resultingItemURL: nil)
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success:
            store.delete(id: item.id)
            appendConsole("[uninstall] Moved container app folder to Trash: \(dirURL.path)")
            return true
        case .failure(let error):
            lastError = error.localizedDescription
            return false
        }
    }

    func runInstallerApp(
        installerURL: URL,
        wineRoot: String,
        prefixPath: String,
        backend: GraphicsBackend,
        autoInit: Bool,
        cjkFonts: Bool,
        dpi: Int,
        preset: String,
        locale: String
    ) async -> InstallAppResponse? {
        _ = backend
        _ = cjkFonts
        _ = preset
        isInstallingApp = true
        installerCancelledByUser = false
        lastError = nil
        detectedMissingVerbs = []
        detectedLocaleEmulatorHint = false
        let operationID = operations.start(
            kind: .appInstall,
            title: "运行安装程序",
            phase: "准备安装",
            detail: installerURL.lastPathComponent,
            cancellable: true
        )
        installerOperationID = operationID

        guard let ctx = await prepareInstallerLaunchContext(
            installerURL: installerURL,
            wineRoot: wineRoot,
            prefixPath: prefixPath,
            autoInit: autoInit,
            dpi: dpi,
            locale: locale,
            operationID: operationID
        ) else {
            installerOperationID = nil
            isInstallingApp = false
            return nil
        }

        let driveC = URL(fileURLWithPath: ctx.targetRoot, isDirectory: true).appendingPathComponent("drive_c", isDirectory: true)
        let startedAt = Date()
        let snapshot = await Task.detached(priority: .userInitiated) {
            let beforeLnks = Set(WindowsAppDiscovery.findLnkFiles(driveC: driveC).map(\.path))
            let beforePF = WindowsAppDiscovery.snapshotProgramFilesDirs(prefixPath: ctx.targetRoot)
            return (beforeLnks, beforePF)
        }.value
        lastInstallSnapshotRoot = ctx.targetRoot
        lastInstallBeforeLnks = snapshot.0
        lastInstallBeforePF = snapshot.1
        lastInstallStartedAt = startedAt

        operations.update(id: operationID, phase: "正在运行安装程序…", detail: installerURL.lastPathComponent, progress: 0.35)
        liveLog = "[Vulmet Installer] \(ctx.executablePath) \(ctx.launchArgs.joined(separator: " "))\n[Vulmet Installer] WINEPREFIX=\(ctx.targetRoot)\n"
        let workDir = installerURL.deletingLastPathComponent()

        let result = await executeInstallerProcess(
            executablePath: ctx.executablePath,
            launchArgs: ctx.launchArgs,
            launchEnv: ctx.launchEnv,
            workDir: workDir
        )

        return await finalizeInstallerDiscovery(
            result: result,
            targetRoot: ctx.targetRoot,
            wineserverPath: ctx.wineserverPath,
            launchEnv: ctx.launchEnv,
            snapshot: snapshot,
            startedAt: startedAt,
            operationID: operationID
        )
    }

    private struct InstallerLaunchContext {
        let targetRoot: String
        let executablePath: String
        let launchArgs: [String]
        let launchEnv: [String: String]
        let wineserverPath: String?
    }

    private func prepareInstallerLaunchContext(
        installerURL: URL,
        wineRoot: String,
        prefixPath: String,
        autoInit: Bool,
        dpi: Int,
        locale: String,
        operationID: UUID
    ) async -> InstallerLaunchContext? {
        let targetRoot: String
        let executablePath: String
        var launchArgs: [String] = []
        let launchEnv: [String: String]
        let wineserverPath: String?

        let trimmedPrefix = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPrefix.isEmpty else {
                lastError = "目标 Wine 容器路径为空。"
                operations.fail(id: operationID, error: lastError ?? "Invalid prefix.")
                return nil
            }
            let engineValidation = validateStandaloneEngineForWinebootInit(requestedRoot: wineRoot)
            guard let engine = engineValidation.engine else {
                let err = engineValidation.preflight.errorMessageZH ?? WineEngineReadiness.missingEngineReasonZH
                lastError = err
                operations.fail(id: operationID, error: err)
                return nil
            }
            let stdPrefix = URL(fileURLWithPath: trimmedPrefix, isDirectory: true).standardizedFileURL
            let sysReg = stdPrefix.appendingPathComponent("system.reg").path
            let supportDir = vulmetSupportDir
            let cleanBaseEnv: [String: String] = {
                var e = ProcessInfo.processInfo.environment
                SteamCompat.stripInheritedProxyEnvironment(from: &e)
                return e
            }()
            let systemProxy = Self.resolveSystemProxySync()
            let resolvedEnv = await Task.detached(priority: .userInitiated) {
                var env = Self.prepareMoltenVKFreeWineEnvironmentSync(
                    engine: engine,
                    prefixPath: stdPrefix.path,
                    supportDir: supportDir,
                    locale: locale.isEmpty ? "zh_CN.UTF-8" : locale,
                    baseEnv: cleanBaseEnv
                )
                systemProxy.applyProxyEnvironment(to: &env)
                return env
            }.value

            if autoInit && !FileManager.default.fileExists(atPath: sysReg) {
                operations.update(id: operationID, phase: "初始化 Wine 容器…", detail: stdPrefix.lastPathComponent, progress: 0.15)
                let initDPI = dpi
                let initRetina = ContainerDisplayPolicy.defaultRetinaMode
                let bootEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
                    backend: .wine,
                    wineRoot: engine.wineRoot,
                    frameworksDir: engine.frameworksDir,
                    prefixPath: stdPrefix.path,
                    locale: locale.isEmpty ? "zh_CN.UTF-8" : locale,
                    baseEnv: cleanBaseEnv
                ))
                let initRes: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                    do {
                        try FileManager.default.createDirectory(at: stdPrefix, withIntermediateDirectories: true)
                        let boot = Self.runProcessSync(
                            executable: engine.runner,
                            arguments: ["wineboot", "--init"],
                            environment: bootEnv,
                            currentDirectory: stdPrefix.path
                        )
                        if boot.exitCode != 0 && !FileManager.default.fileExists(atPath: sysReg) {
                            throw NSError(domain: "VulmetInstaller", code: Int(boot.exitCode), userInfo: [
                                NSLocalizedDescriptionKey: boot.stderr.isEmpty ? "wineboot --init failed (exit \(boot.exitCode))" : boot.stderr
                            ])
                        }
                        let ws = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path
                        if FileManager.default.isExecutableFile(atPath: ws) {
                            _ = Self.runProcessSync(executable: ws, arguments: ["-w"], environment: bootEnv, currentDirectory: nil)
                        }
                        try WineRegistryEditor.applyRetinaMode(
                            prefixPath: stdPrefix.path,
                            enabled: initRetina,
                            dpi: initRetina
                                ? ContainerDisplayPolicy.desiredDPIOnRetinaToggle(enabled: true, currentDPI: initDPI)
                                : initDPI
                        )
                        return .success(())
                    } catch {
                        return .failure(error)
                    }
                }.value
                if case .failure(let err) = initRes {
                    lastError = err.localizedDescription
                    operations.fail(id: operationID, error: err.localizedDescription)
                    return nil
                }
            }
            _ = await Task.detached(priority: .userInitiated) {
                try? WineRegistryEditor.syncInternetSettingsProxy(
                    prefixPath: stdPrefix.path,
                    proxy: systemProxy
                )
            }.value

            targetRoot = stdPrefix.path
            executablePath = engine.runner
            launchEnv = resolvedEnv
            let ws = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path
            wineserverPath = FileManager.default.isExecutableFile(atPath: ws) ? ws : nil

        let driveC = URL(fileURLWithPath: targetRoot, isDirectory: true).appendingPathComponent("drive_c", isDirectory: true)
        let installerArg = WindowsAppDiscovery.hostToWindowsPath(installerURL, driveC: driveC) ?? installerURL.path
        if installerURL.pathExtension.lowercased() == "msi" {
            launchArgs += ["msiexec", "/i", installerArg]
        } else {
            launchArgs.append(installerArg)
        }
        return InstallerLaunchContext(
            targetRoot: targetRoot,
            executablePath: executablePath,
            launchArgs: launchArgs,
            launchEnv: launchEnv,
            wineserverPath: wineserverPath
        )
    }

    private func executeInstallerProcess(
        executablePath: String,
        launchArgs: [String],
        launchEnv: [String: String],
        workDir: URL
    ) async -> ProcessResult {
        await withCheckedContinuation { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executablePath)
            proc.arguments = launchArgs
            proc.environment = launchEnv
            if FileManager.default.fileExists(atPath: workDir.path) {
                proc.currentDirectoryURL = workDir
            }
            proc.standardInput = FileHandle.nullDevice

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            let capture = StreamCaptureState()
            let readGroup = DispatchGroup()
            let outCollector = BoundedPipeStreamCollector(group: readGroup) { [weak self] text in
                DispatchQueue.main.async { self?.appendLiveLog(text) }
            }
            let errCollector = BoundedPipeStreamCollector(group: readGroup) { [weak self] text in
                DispatchQueue.main.async { self?.appendLiveLog(text) }
            }
            outCollector.attach(to: outPipe.fileHandleForReading)
            errCollector.attach(to: errPipe.fileHandleForReading)

            proc.terminationHandler = { [weak self] terminated in
                let exitCode = terminated.terminationStatus
                DispatchQueue.global(qos: .userInitiated).async {
                    // Bounded post-exit drain so installer bootstrappers spawning background
                    // children or wineserver that inherit stdout/stderr FDs never hang continuation.
                    _ = readGroup.wait(timeout: .now() + 2.0)
                    let outData = outCollector.closeAndSnapshot(outPipe.fileHandleForReading)
                    let errData = errCollector.closeAndSnapshot(errPipe.fileHandleForReading)
                    let outStr = String(decoding: outData, as: UTF8.self)
                    let errStr = String(decoding: errData, as: UTF8.self)

                    DispatchQueue.main.async {
                        if self?.installerProcess === terminated {
                            self?.installerProcess = nil
                        }
                        if capture.claimResume() {
                            continuation.resume(returning: ProcessResult(exitCode: exitCode, stdout: outStr, stderr: errStr))
                        }
                    }
                }
            }

            do {
                let baselineWindowNumbers = InteractiveWindowActivator.snapshotOnScreenWindowNumbers()
                try proc.run()
                try? outPipe.fileHandleForWriting.close()
                try? errPipe.fileHandleForWriting.close()
                if proc.isRunning {
                    self.installerProcess = proc
                    if let prefixPath = launchEnv["WINEPREFIX"], !prefixPath.isEmpty {
                        InteractiveWindowActivator.scheduleOneShotActivation(
                            prefixPath: prefixPath,
                            seedPID: proc.processIdentifier,
                            baselineWindowNumbers: baselineWindowNumbers
                        )
                    }
                }
            } catch {
                _ = outCollector.closeAndSnapshot(outPipe.fileHandleForReading)
                try? outPipe.fileHandleForWriting.close()
                _ = errCollector.closeAndSnapshot(errPipe.fileHandleForReading)
                try? errPipe.fileHandleForWriting.close()
                if capture.claimResume() {
                    continuation.resume(returning: ProcessResult(exitCode: 1, stdout: "", stderr: error.localizedDescription))
                }
            }
        }
    }

    private func finalizeInstallerDiscovery(
        result: ProcessResult,
        targetRoot: String,
        wineserverPath: String?,
        launchEnv: [String: String],
        snapshot: (Set<String>, Set<String>),
        startedAt: Date,
        operationID: UUID
    ) async -> InstallAppResponse? {
        let wasCancelled = installerCancelledByUser
        if !wasCancelled, let wineserverPath {
            operations.update(id: operationID, phase: "等待安装程序写入快捷方式…", detail: "", progress: 0.85)
            await Task.detached(priority: .utility) {
                _ = Self.runProcessWithTimeoutSync(
                    executable: wineserverPath,
                    arguments: ["-w"],
                    environment: launchEnv,
                    timeoutSeconds: 10.0
                )
            }.value
        }

        await refreshPrefixes()
        installerCancelledByUser = false
        installerProcess = nil
        isInstallingApp = false

        if wasCancelled {
            operations.cancel(id: operationID)
            installerOperationID = nil
            return nil
        }

        let discovered = await Task.detached(priority: .userInitiated) {
            WindowsAppDiscovery.discoverInstallApps(
                prefixPath: targetRoot,
                beforeLnkPaths: snapshot.0,
                beforeProgramFilesDirs: snapshot.1,
                startedAt: startedAt,
                fallbackAll: result.exitCode == 0
            )
        }.value

        let response = InstallAppResponse(
            ok: result.exitCode == 0 || !discovered.discoveredApps.isEmpty,
            installerExitCode: Int(result.exitCode),
            root: targetRoot,
            newLnkCount: discovered.newLnkCount,
            isFallback: discovered.isFallback,
            discoveredApps: discovered.discoveredApps.map(Self.mapDiscoveredShortcut)
        )

        if response.ok {
            operations.update(id: operationID, phase: "安装扫描完成", detail: "发现 \(response.discoveredApps.count) 个应用", progress: 1.0)
            completeOperationWithAutoDismiss(id: operationID)
        } else {
            let errMsg = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            lastError = errMsg.isEmpty ? "安装程序退出失败 (exit \(result.exitCode))。" : errMsg
            operations.fail(
                id: operationID,
                error: lastError ?? "安装程序退出失败。"
            )
        }
        installerOperationID = nil
        return response
    }

    func cancelActiveInstaller(killPrefix: Bool, prefixPath: String? = nil, wineRoot: String? = nil) async {
        installerCancelledByUser = true
        if let proc = installerProcess, proc.isRunning {
            proc.terminate()
        }
        installerProcess = nil
        isInstallingApp = false
        if let installerOperationID {
            operations.appendLog(
                id: installerOperationID,
                text: "[Vulmet] Installer cancelled by user."
            )
            operations.cancel(id: installerOperationID)
            self.installerOperationID = nil
        }
        appendLiveLog(killPrefix
            ? "\n[Vulmet] Force stopping installer and wineserver...\n"
            : "\n[Vulmet] Stopped waiting on installer process.\n"
        )
        if killPrefix {
            await launchPrefixTool(prefixPath: prefixPath, wineRoot: wineRoot, tool: "kill")
        }
    }

    func finishActiveInstaller() {
        installerCancelledByUser = false
        if let proc = installerProcess, proc.isRunning {
            proc.terminate()
        }
        installerProcess = nil
        isInstallingApp = false
        if let installerOperationID {
            operations.update(
                id: installerOperationID,
                phase: "安装程序结束",
                progress: 1
            )
            operations.complete(id: installerOperationID)
            self.installerOperationID = nil
        }
    }

    func killStuckRedistributables(prefixPath: String?, wineRoot: String?) async -> Bool {
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            return false
        }
        let engine = resolveWineEngine(forRoot: wineRoot ?? "")
        let supportDir = vulmetSupportDir

        appendLiveLog("\n[Vulmet] Checking for stuck redistributable processes in \(targetRoot)...\n")
        let summary = await Task.detached(priority: .userInitiated) { () -> String in
            let marker = "WINEPREFIX=\(targetRoot)"
            let redistTokens = ["vc_redist", "vcredist", "dxsetup", "dxwebsetup", "msiexec", "ndp4", "dotnetfx"]
            let selfPID = getpid()
            let parentPID = getppid()
            var killedPIDs: [pid_t] = []

            let ps = Self.runProcessWithTimeoutSync(
                executable: "/bin/ps",
                arguments: ["eww", "-axo", "pid=,command="],
                environment: ProcessInfo.processInfo.environment,
                timeoutSeconds: 5.0
            )
            for rawLine in ps.stdout.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                guard Self.containsExactEnvMarker(line: line, marker: marker) else { continue }
                let low = line.lowercased()
                guard redistTokens.contains(where: { low.contains($0) }) else { continue }
                let firstToken = line.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                guard let pidVal = Int32(firstToken), pidVal != selfPID, pidVal != parentPID else { continue }
                if Darwin.kill(pidVal, SIGTERM) == 0 {
                    killedPIDs.append(pidVal)
                }
            }

            if !killedPIDs.isEmpty {
                try? await Task.sleep(nanoseconds: 500_000_000)
                for pid in killedPIDs {
                    _ = Darwin.kill(pid, SIGKILL)
                }
            }

            var taskkillNote = ""
            if let engine {
                let env = Self.prepareMoltenVKFreeWineEnvironmentSync(
                    engine: engine,
                    prefixPath: targetRoot,
                    supportDir: supportDir,
                    baseEnv: ProcessInfo.processInfo.environment
                )
                let tk = Self.runProcessWithTimeoutSync(
                    executable: engine.runner,
                    arguments: [
                        "taskkill", "/F",
                        "/IM", "vc_redist.x64.exe",
                        "/IM", "vc_redist.x86.exe",
                        "/IM", "vcredist_x64.exe",
                        "/IM", "vcredist_x86.exe",
                        "/IM", "DXSETUP.exe",
                        "/IM", "msiexec.exe",
                    ],
                    environment: env,
                    timeoutSeconds: 8.0
                )
                taskkillNote = ", taskkill exit=\(tk.exitCode)"
            }
            return "[Vulmet] Terminated \(killedPIDs.count) stuck redistributable host process(es)\(taskkillNote).\n"
        }.value
        appendLiveLog(summary)
        return true
    }

    func scanInstallNow(prefixPath: String?) async -> InstallAppResponse? {
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            return nil
        }
        let hasMatchingSnap = lastInstallSnapshotRoot == targetRoot
        let beforeLnks = hasMatchingSnap ? lastInstallBeforeLnks : []
        let beforePF = hasMatchingSnap ? lastInstallBeforePF : []
        let startedAt = hasMatchingSnap ? lastInstallStartedAt : nil

        appendLiveLog("\n[Vulmet] Scanning installed shortcuts & applications in \(targetRoot)...\n")
        let discovered = await Task.detached(priority: .userInitiated) {
            WindowsAppDiscovery.discoverInstallApps(
                prefixPath: targetRoot,
                beforeLnkPaths: beforeLnks,
                beforeProgramFilesDirs: beforePF,
                startedAt: startedAt,
                fallbackAll: true
            )
        }.value

        return InstallAppResponse(
            ok: true,
            installerExitCode: 0,
            root: targetRoot,
            newLnkCount: discovered.newLnkCount,
            isFallback: discovered.isFallback,
            discoveredApps: discovered.discoveredApps.map(Self.mapDiscoveredShortcut)
        )
    }

}
