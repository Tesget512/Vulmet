import AppKit
import Foundation
import VulmetKit

// MARK: - App Launch, Session Logging & Shortcut Domain Service
/// Dispatches library item launches, manages active child sessions, and builds desktop `.app` shortcuts.

@MainActor
extension BackendService {
    func appendConsole(_ line: String) {
        guard !line.isEmpty else { return }
        sessionLogStore.appendConsoleLog(line)
        if let operationID = operations.active.last?.id {
            operations.appendLog(id: operationID, text: line)
        }
    }

    func shellQuoteForLog(_ value: String) -> String {
        if value.isEmpty { return "''" }
        return "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    func appendLiveLog(_ text: String) {
        guard !text.isEmpty else { return }
        sessionLogStore.appendLiveLog(text)
        if let installerOperationID {
            operations.appendLog(id: installerOperationID, text: text)
        }
        inspectLogChunk(text)
    }

    func appendSessionLog(itemID: UUID, text: String) {
        guard !text.isEmpty else { return }
        var decoder = sessionLineDecoders[itemID] ?? StreamingLineDecoder()
        let lines = decoder.append(text)
        sessionLineDecoders[itemID] = decoder
        appendVisibleSessionLines(itemID: itemID, lines: lines)
    }

    func appendVisibleSessionLines(itemID: UUID, lines: [String]) {
        let visible = lines.filter { !LogNoiseFilter.shouldSuppress(line: $0) }
        guard !visible.isEmpty else { return }
        let text = visible.joined(separator: "\n") + "\n"
        sessionLogStore.appendSessionLog(itemID: itemID, text: text)
        appendLiveLog(text)
    }

    /// Applies a pre-filtered, off-main-thread coalesced log batch without re-running
    /// `LogNoiseFilter` or `MissingRuntimeDetector` on the MainActor.
    func appendPreFilteredSessionBatch(itemID: UUID, batch: CoalescedLogBatch) {
        if !batch.text.isEmpty {
            sessionLogStore.appendSessionLog(itemID: itemID, text: batch.text)
            sessionLogStore.appendLiveLog(batch.text)
            if let installerOperationID {
                operations.appendLog(id: installerOperationID, text: batch.text)
            }
        }
        if batch.detectedLocaleEmulatorHint && !detectedLocaleEmulatorHint {
            detectedLocaleEmulatorHint = true
        }
        if !batch.detectedRuntimes.isEmpty {
            mergeDetectedMissingRuntimes(batch.detectedRuntimes)
        }
    }

    func flushSessionLogDecoder(itemID: UUID) {
        guard var decoder = sessionLineDecoders.removeValue(forKey: itemID) else {
            return
        }
        appendVisibleSessionLines(itemID: itemID, lines: decoder.finish())
    }

    func clearLog(for sessionID: UUID?) {
        sessionLogStore.clearLog(for: sessionID)
        if sessionID == nil {
            if !detectedMissingVerbs.isEmpty {
                detectedMissingVerbs = []
            }
            if detectedLocaleEmulatorHint {
                detectedLocaleEmulatorHint = false
            }
        }
    }

    func dismissFinishedSession(_ id: UUID) {
        guard !sessionLogStore.isItemRunning(id) else { return }
        sessionLogStore.dismissFinishedSession(id)
        sessionLineDecoders.removeValue(forKey: id)
    }

    func inspectLogChunk(_ text: String) {
        if text.contains("LepCreateProcess") || text.localizedCaseInsensitiveContains("0xC0000142") {
            if !detectedLocaleEmulatorHint {
                detectedLocaleEmulatorHint = true
            }
        }
        let detected = MissingRuntimeDetector.detect(in: text)
        if !detected.isEmpty {
            mergeDetectedMissingRuntimes(detected)
        }
    }

    func mergeDetectedMissingRuntimes(_ detected: [DetectedMissingRuntime]) {
        for runtime in detected {
            let suggestion = MissingDllSuggestion(
                dllName: runtime.dllName,
                verb: runtime.verb,
                reason: runtime.reason
            )
            if !detectedMissingVerbs.contains(where: {
                $0.id.caseInsensitiveCompare(suggestion.id) == .orderedSame
            }) {
                detectedMissingVerbs.append(suggestion)
            }
        }
    }


    func splitShellArgs(_ raw: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var inQuote: Character? = nil
        var idx = raw.startIndex
        while idx < raw.endIndex {
            let ch = raw[idx]
            let nextIdx = raw.index(after: idx)
            let nextChar: Character? = nextIdx < raw.endIndex ? raw[nextIdx] : nil
            if ch == "\\" {
                if let q = inQuote, nextChar == q {
                    cur.append(q)
                    idx = raw.index(after: nextIdx)
                    continue
                }
                if inQuote == nil, let nc = nextChar, (nc == "\"" || nc == "'") {
                    cur.append(nc)
                    idx = raw.index(after: nextIdx)
                    continue
                }
                cur.append(ch)
                idx = nextIdx
                continue
            }
            if let q = inQuote {
                if ch == q {
                    inQuote = nil
                } else {
                    cur.append(ch)
                }
            } else if ch == "\"" || ch == "'" {
                inQuote = ch
            } else if ch.isWhitespace {
                if !cur.isEmpty {
                    out.append(cur)
                    cur.removeAll()
                }
            } else {
                cur.append(ch)
            }
            idx = nextIdx
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    func launchLibraryItem(
        _ item: LibraryItem,
        store: LibraryStore,
        steamLanguage: SteamLanguage = .simplifiedChinese
    ) {
        guard !isItemRunning(item.id) else { return }
        if item.isSteamGame {
            Task {
                _ = await launchSyncedSteamGame(item, store: store, language: steamLanguage)
            }
            return
        }
        let resolution = backendResolution(for: item)
        let effectiveBackend = GraphicsBackend(rawValue: resolution.effective.rawValue) ?? item.graphicsBackend

        if let legacyBottle = item.legacyCrossOverBottleName {
            lastError = "「\(item.title)」来自已停用的旧版 CrossOver 容器（\(legacyBottle)）。请编辑该项目并重新绑定到一个独立 Wine 容器，或从库中移除。"
            return
        }

        launchDirectWineItem(item, store: store, effectiveBackend: effectiveBackend)
    }

    func runPreLaunchCommand(_ command: String, env: [String: String], itemID: UUID) async -> ProcessResult {
        await withCheckedContinuation { cont in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = ["-lc", command]
            proc.environment = env
            proc.standardInput = FileHandle.nullDevice

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            let state = StreamCaptureState()
            let readGroup = DispatchGroup()
            let outCollector = BoundedPipeStreamCollector(group: readGroup) { [weak self] text in
                DispatchQueue.main.async { self?.appendSessionLog(itemID: itemID, text: text) }
            }
            let errCollector = BoundedPipeStreamCollector(group: readGroup) { [weak self] text in
                DispatchQueue.main.async { self?.appendSessionLog(itemID: itemID, text: text) }
            }
            outCollector.attach(to: outPipe.fileHandleForReading)
            errCollector.attach(to: errPipe.fileHandleForReading)

            proc.terminationHandler = { [weak self] terminated in
                let exitCode = terminated.terminationStatus
                DispatchQueue.global(qos: .userInitiated).async {
                    // Bounded post-exit drain so detached children inheriting stdout/stderr FDs
                    // never deadlock terminationHandler or leak the CheckedContinuation.
                    _ = readGroup.wait(timeout: .now() + 2.0)
                    let outData = outCollector.closeAndSnapshot(outPipe.fileHandleForReading)
                    let errData = errCollector.closeAndSnapshot(errPipe.fileHandleForReading)
                    let outStr = String(decoding: outData, as: UTF8.self)
                    let errStr = String(decoding: errData, as: UTF8.self)

                    DispatchQueue.main.async {
                        if self?.sessionProcesses[itemID] === terminated {
                            self?.sessionProcesses.removeValue(forKey: itemID)
                        }
                        if state.claimResume() {
                            cont.resume(returning: ProcessResult(exitCode: exitCode, stdout: outStr, stderr: errStr))
                        }
                    }
                }
            }

            do {
                try proc.run()
                try? outPipe.fileHandleForWriting.close()
                try? errPipe.fileHandleForWriting.close()
                if proc.isRunning {
                    self.sessionProcesses[itemID] = proc
                }
            } catch {
                _ = outCollector.closeAndSnapshot(outPipe.fileHandleForReading)
                try? outPipe.fileHandleForWriting.close()
                _ = errCollector.closeAndSnapshot(errPipe.fileHandleForReading)
                try? errPipe.fileHandleForWriting.close()
                if state.claimResume() {
                    cont.resume(returning: ProcessResult(exitCode: 127, stdout: "", stderr: error.localizedDescription))
                }
            }
        }
    }

    func forceStopLibraryItem(_ item: LibraryItem?, killWineserver: Bool = false) async {
        let targetID = item?.id
        if let targetID {
            LiveProcessSyncService.shared.cancelHandoffSession(itemID: targetID)
            sessionLogStore.clearLiveRunningItemID(targetID)
        }
        let isSteamClientItem: Bool = {
            guard let item, !item.isLegacyCrossOverItem else { return false }
            return item.isManagedSteamClient || (!item.isSteamGame && SteamCompat.isSteamExecutable(item.exePath))
        }()
        if isSteamClientItem, let item, !item.winePrefix.isEmpty {
            let resolvedRoot = resolveEffectiveEngine(for: item).resolution.wineRoot
            _ = await gracefulShutdownSteam(prefixPath: item.winePrefix, wineRoot: resolvedRoot)
            if let targetID {
                sessionProcesses.removeValue(forKey: targetID)
                sessionLogStore.finishSession(id: targetID)
            }
            if killWineserver {
                await launchPrefixTool(prefixPath: item.winePrefix, wineRoot: resolvedRoot, tool: "kill")
            }
            await LiveProcessSyncService.shared.reconcileNow()
            return
        }
        if let targetID, let proc = sessionProcesses[targetID] {
            await SteamGameSessionTracker.shared.stopTracking(itemID: targetID, terminateProcesses: true)
            // Never terminate a Steam host process when stopping a Steam game card.
            if item?.isSteamGame != true {
                let pid = proc.processIdentifier
                if pid > 0 {
                    _ = await runExecutableDirect(path: "/usr/bin/pkill", arguments: ["-TERM", "-P", "\(pid)"])
                }
                proc.terminate()
            }
            sessionLogStore.finishSession(id: targetID)
            sessionLogStore.clearLiveRunningItemID(targetID)
            sessionProcesses.removeValue(forKey: targetID)
        } else if let targetID, SteamGameSessionTracker.shared.isTracking(itemID: targetID) {
            await SteamGameSessionTracker.shared.stopTracking(itemID: targetID, terminateProcesses: true)
            sessionLogStore.finishSession(id: targetID)
            sessionLogStore.clearLiveRunningItemID(targetID)
        } else if item == nil {
            await SteamGameSessionTracker.shared.stopAll(terminateProcesses: true)
            for (sid, proc) in sessionProcesses {
                let pid = proc.processIdentifier
                if pid > 0 {
                    _ = await runExecutableDirect(path: "/usr/bin/pkill", arguments: ["-TERM", "-P", "\(pid)"])
                }
                proc.terminate()
                sessionLogStore.finishSession(id: sid)
            }
            sessionProcesses.removeAll()
        }

        if let item, !item.isLegacyCrossOverItem, !item.winePrefix.isEmpty, !isSteamClientItem {
            let normPrefix = ContainerProcessMonitor.normalizePrefixPath(item.winePrefix)
            var installDirName: String? = nil
            if item.isSteamGame,
               let steamRoot = SteamLibraryScanner.resolveSteamRoot(
                   prefixPath: normPrefix,
                   itemExePath: item.exePath,
                   itemWorkingDir: item.workingDir
               ),
               let dir = SteamArtworkResolver.resolveGameInstallDirectory(
                   appID: item.resolvedSteamAppID,
                   steamRoot: steamRoot,
                   prefixPath: normPrefix
               ) {
                installDirName = dir.lastPathComponent
            }
            let matchInput = LibraryItemProcessMatchInput(
                id: item.id,
                prefixPath: normPrefix,
                exePath: item.exePath,
                workingDir: item.workingDir,
                isSteamClient: false,
                isSteamGame: item.isSteamGame,
                steamGameInstallDirName: installDirName
            )
            let matchedProcs = await Task.detached(priority: .userInitiated) {
                let live = ContainerProcessMonitor.runningProcesses(forPrefix: normPrefix)
                return LibraryItemProcessMatcher.matchProcesses(for: matchInput, in: live)
            }.value
            for proc in matchedProcs {
                _ = await ContainerProcessMonitor.terminateSingleProcess(
                    pid: proc.pid,
                    expectedPrefixPath: normPrefix,
                    gracePeriodMs: 1200
                )
            }
            if let targetID {
                sessionLogStore.finishSession(id: targetID)
            }
        }

        if killWineserver, let item {
            if !item.winePrefix.isEmpty {
                let resolvedRoot = resolveEffectiveEngine(for: item).resolution.wineRoot
                await launchPrefixTool(prefixPath: item.winePrefix, wineRoot: resolvedRoot, tool: "kill")
            }
        }
        await LiveProcessSyncService.shared.reconcileNow()
    }

    func shellQuote(_ arg: String) -> String {
        if arg.isEmpty { return "''" }
        return "'" + arg.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    func exportAppShortcut(for item: LibraryItem, destinationAppURL: URL) async -> Result<URL, Error> {
        if let legacyBottle = item.legacyCrossOverBottleName {
            return .failure(NSError(
                domain: "VulmetExport",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "「\(item.title)」来自已停用的旧版 CrossOver 容器（\(legacyBottle)），请先重新绑定独立 Wine 容器。"]
            ))
        }
        let exe = item.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !exe.isEmpty else {
            return .failure(NSError(domain: "VulmetExport", code: 1, userInfo: [NSLocalizedDescriptionKey: "Executable path is empty."]))
        }
        let targetURL = destinationAppURL.pathExtension.lowercased() == "app"
            ? destinationAppURL
            : destinationAppURL.appendingPathExtension("app")
        let contentsURL = targetURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        let resURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)

        let resolution = backendResolution(for: item)
        let effectiveBackend = GraphicsBackend(rawValue: resolution.effective.rawValue) ?? item.graphicsBackend
        let backendKind = GraphicsBackendKind(rawValue: effectiveBackend.rawValue) ?? .wine
        let hudSettings = hudManager.effectiveSettings(for: item.hudOverride)
        let splitArgs = splitShellArgs(item.arguments)
        let prefixSummary = prefixes.first(where: { $0.path == item.winePrefix })
        let isSteamExe = SteamCompat.isSteamExecutable(exe)
        let shortcutPrefixPath: String? = item.winePrefix.isEmpty ? nil : item.winePrefix
        let isElectronForShortcut = !isSteamExe && ChromiumCompatibility.isElectronOrChromiumApp(
            exePath: exe,
            mode: item.chromiumCompatMode,
            prefixPath: shortcutPrefixPath
        )
        let hostDisplayIsHiDPI = HostDisplayMetrics.currentMainScreen().isHiDPI
        let mergedArgs = SteamCompat.mergeSteamLaunchArguments(
            exePath: exe,
            existingArgs: ChromiumCompatibility.mergeLaunchArguments(
                mode: item.chromiumCompatMode,
                existingArgs: splitArgs,
                isElectronOrChromium: isElectronForShortcut,
                backend: backendKind
            ),
            antiFlickerEnabled: globalSteamAntiFlicker && item.steamAntiFlicker,
            retinaEnabled: prefixSummary?.retinaMode ?? false,
            prefixDPI: prefixSummary?.dpi ?? 96,
            hostDisplayIsHiDPI: hostDisplayIsHiDPI
        )
        let supportDir = vulmetSupportDir
        let accelVKDir = installedLayerPath(for: .accelvk)
        let capturedNVKInspection = nvkInspection
        let d3dMetalRT = resolvedRuntimePath
        let baseEngine = resolveEffectiveEngine(for: item).engine

        if FileManager.default.fileExists(atPath: targetURL.path) {
            _ = await runExecutableDirect(
                path: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                arguments: ["-u", targetURL.path]
            )
        }

        let bundleBuildResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let fm = FileManager.default
                let rawCwd = item.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)

                guard !item.winePrefix.isEmpty else {
                        throw NSError(domain: "VulmetExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "Wine container path is empty."])
                    }
                guard let baseEngine else {
                    throw NSError(domain: "VulmetExport", code: 3, userInfo: [NSLocalizedDescriptionKey: "未找到可用的 Wine 引擎，请先在「设置 → Wine 引擎」安装或导入 Wine。"])
                }

                    let workDir = WineLaunchEnvironment.resolveLaunchWorkingDirectory(
                        workingDir: rawCwd.isEmpty ? nil : rawCwd,
                        exePath: exe,
                        prefixPath: item.winePrefix
                    )
                    let proxyDiscovery = WineLaunchEnvironment.detectAppLocalProxyDetails(
                        exePath: exe,
                        prefixPath: item.winePrefix,
                        workingDir: workDir
                    )

                    var launchWineRoot = baseEngine.wineRoot
                    var launchFWDir = baseEngine.frameworksDir
                    var launchWineBin = baseEngine.runner

                    if backendKind == .wine {
                        launchFWDir = Self.resolveMoltenVKFreeFrameworksDirSync(
                            sourceFrameworksDir: baseEngine.frameworksDir,
                            supportDir: supportDir
                        )
                    } else if backendKind == .accelvk, let accelDir = accelVKDir {
                        let isolated = try Self.prepareIsolatedAccelVKRuntimeSync(
                            engine: baseEngine,
                            accelVKDir: accelDir,
                            supportDir: supportDir
                        )
                        launchWineRoot = isolated.wineRoot
                        launchFWDir = isolated.frameworksDir
                        launchWineBin = isolated.wineBinary
                    } else if backendKind == .nvidiaNVK, let nvkRoot = capturedNVKInspection.rootPath {
                        let isolated = try Self.prepareIsolatedNVKRuntimeSync(
                            engine: baseEngine,
                            nvkProviderDir: nvkRoot,
                            supportDir: supportDir
                        )
                        launchWineRoot = isolated.wineRoot
                        launchFWDir = isolated.frameworksDir
                        launchWineBin = isolated.wineBinary
                    }

                    let mesaCache = backendKind == .nvidiaNVK
                        ? ShaderCacheManager.defaultNVKMesaCacheRoot().path
                        : ShaderCacheManager.defaultMesaCacheRoot().path
                    let vkd3dCache = backendKind == .nvidiaNVK
                        ? ShaderCacheManager.defaultNVKVKD3DCacheRoot().path
                        : ShaderCacheManager.defaultVKD3DCacheRoot().path
                    let effectiveEmulateTiled = item.options.emulateTiledResources
                        || ContainerAccelVKPolicy.readEmulateTiledResources(prefixPath: item.winePrefix)
                    let effectiveMetalHUD = item.options.hud
                        || ContainerMetalHUDPolicy.readMetalHUDEnabled(prefixPath: item.winePrefix)
                    let effectiveNVKNativeHUD = item.options.nvkNativeHUD
                        || ContainerNVKPolicy.readNativeHUD(prefixPath: item.winePrefix)
                    let effectiveNVKDLSS = (item.options.nvkDLSSEnabled || ContainerNVKPolicy.readDLSSEnabled(prefixPath: item.winePrefix))
                        && capturedNVKInspection.supportsDLSS
                    let effectiveNVKMacDrvShim = item.options.nvkMacDrvInputShimEnabled
                        && ContainerNVKPolicy.readMacDrvInputShimEnabled(prefixPath: item.winePrefix)
                    let amdShimDir = backendKind == .accelvk
                        ? AMDCompatibilityShim.resolveLayerRoot(supportDir: supportDir)
                        : nil
                    let macDrvInputShimPath = MacDrvInputShim.resolveDylibPath(supportDir: supportDir)
                    let fullEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
                        backend: backendKind,
                        wineRoot: launchWineRoot,
                        frameworksDir: launchFWDir,
                        prefixPath: item.winePrefix,
                        accelVKDir: accelVKDir,
                        vkd3dCacheDir: (backendKind == .accelvk || backendKind == .nvidiaNVK) ? vkd3dCache : nil,
                        mesaShaderCacheDir: (backendKind == .accelvk || backendKind == .nvidiaNVK) ? mesaCache : nil,
                        d3dMetalRuntimeDir: d3dMetalRT.isEmpty ? nil : d3dMetalRT,
                        locale: item.locale,
                        userDLLOverrides: item.dllOverrides,
                        userEnv: item.customEnv,
                        baseEnv: [:],
                        hudSettings: backendKind == .accelvk ? hudSettings : nil,
                        metalHUDEnabled: backendKind.supportsMetalHUD && effectiveMetalHUD,
                        msync: item.options.msync,
                        esync: item.options.esync,
                        dxvkDisableMetalArgBuffers: item.dxvkDisableMetalArgBuffers,
                        dxvkHud: item.dxvkHud,
                        dxvkFrameRate: item.dxvkFrameRate,
                        dxmtHud: item.dxmtHud,
                        isElectronOrChromium: ChromiumCompatibility.isElectronOrChromiumApp(
                            exePath: exe,
                            mode: item.chromiumCompatMode,
                            prefixPath: item.winePrefix
                        ),
                        appLocalProxyOverrides: proxyDiscovery.overrides,
                        workingDir: workDir,
                        emulateTiledResources: effectiveEmulateTiled,
                        amdShimDir: amdShimDir,
                        macDrvInputShimPath: macDrvInputShimPath,
                        nvkProviderDir: backendKind == .nvidiaNVK ? capturedNVKInspection.rootPath : nil,
                        nvkSupportsD3D12: backendKind == .nvidiaNVK && capturedNVKInspection.supportsD3D12,
                        nvkSupportsDLSS: backendKind == .nvidiaNVK && capturedNVKInspection.supportsDLSS,
                        nvkNativeHUDEnabled: backendKind == .nvidiaNVK && effectiveNVKNativeHUD,
                        nvkDLSSEnabled: backendKind == .nvidiaNVK && effectiveNVKDLSS,
                        nvkMacDrvInputShimEnabled: effectiveNVKMacDrvShim
                    ))
                    let exportedEnv = DesktopAppShortcutBuilder.selectExportedEnvironment(
                        from: fullEnv,
                        userEnvKeys: Set(item.customEnv.keys)
                    )
                    let shortcutInput = DesktopAppShortcutInput(
                        title: item.title,
                        wineBinary: launchWineBin,
                        exePath: exe,
                        workingDir: workDir,
                        arguments: mergedArgs,
                        preLaunchCommand: item.preLaunchCommand,
                        virtualDesktopResolution: item.virtualDesktopEnabled ? item.virtualDesktopResolution : nil,
                        environment: exportedEnv
                    )

                if fm.fileExists(atPath: targetURL.path) {
                    try fm.removeItem(at: targetURL)
                }
                try fm.createDirectory(at: macOSURL, withIntermediateDirectories: true)
                try fm.createDirectory(at: resURL, withIntermediateDirectories: true)

                let script = DesktopAppShortcutBuilder.buildLauncherScript(shortcutInput)
                let launcherURL = macOSURL.appendingPathComponent("launcher")
                try script.write(to: launcherURL, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcherURL.path)
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        if case .failure(let error) = bundleBuildResult {
            return .failure(error)
        }

        let icnsDest = resURL.appendingPathComponent("AppIcon.icns")
        await generateIcnsIcon(fromPath: item.iconPath, to: icnsDest)

        let shortID = String(item.id.uuidString.prefix(8)).lowercased()
        let plistWriteResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let hasCustomIcon = FileManager.default.fileExists(atPath: icnsDest.path)
                let plist = DesktopAppShortcutBuilder.buildInfoPlist(
                    shortID: shortID,
                    title: item.title,
                    exePath: exe,
                    hasCustomIcon: hasCustomIcon
                )
                let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        if case .failure(let error) = plistWriteResult {
            return .failure(error)
        }

        let launcherURL = macOSURL.appendingPathComponent("launcher")
        _ = await runExecutableDirect(path: "/usr/bin/codesign", arguments: ["--force", "-s", "-", launcherURL.path])
        _ = await runExecutableDirect(path: "/usr/bin/codesign", arguments: ["--force", "-s", "-", targetURL.path])
        return .success(targetURL)
    }

    func generateIcnsIcon(fromPath rawPath: String, to icnsURL: URL) async {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let fm = FileManager.default
        guard !trimmed.isEmpty, fm.fileExists(atPath: trimmed) else { return }
        if trimmed.lowercased().hasSuffix(".icns") {
            try? fm.copyItem(atPath: trimmed, toPath: icnsURL.path)
            return
        }
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("vulmet-iconset-\(UUID().uuidString)", isDirectory: true)
        let iconsetDir = tmpDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
        defer { try? fm.removeItem(at: tmpDir) }
        try? fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

        let sizes: [(Int, String)] = [
            (16, "icon_16x16.png"),
            (32, "icon_16x16@2x.png"),
            (32, "icon_32x32.png"),
            (64, "icon_32x32@2x.png"),
            (128, "icon_128x128.png"),
            (256, "icon_128x128@2x.png"),
            (256, "icon_256x256.png"),
            (512, "icon_256x256@2x.png"),
            (512, "icon_512x512.png"),
        ]
        for (px, filename) in sizes {
            let out = iconsetDir.appendingPathComponent(filename)
            _ = await runExecutableDirect(
                path: "/usr/bin/sips",
                arguments: ["-s", "format", "png", "-z", "\(px)", "\(px)", trimmed, "--out", out.path]
            )
        }
        _ = await runExecutableDirect(
            path: "/usr/bin/iconutil",
            arguments: ["-c", "icns", iconsetDir.path, "-o", icnsURL.path]
        )
    }

    func revealItemDirectory(_ item: LibraryItem) {
        if let linked = item.linkedSourceFolder, FileManager.default.fileExists(atPath: linked) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: linked)])
            return
        }
        if let host = resolveHostPath(forPath: item.exePath, item: item) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: host)])
            return
        }
        if !item.winePrefix.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.winePrefix)])
        }
    }

    func containerDriveCURL(for item: LibraryItem) -> URL? {
        let rootPath = item.winePrefix
        guard !rootPath.isEmpty else { return nil }
        return URL(fileURLWithPath: rootPath).appendingPathComponent("drive_c", isDirectory: true)
    }

    func relativePath(of childPath: String, inside parentPath: String) -> String? {
        let parent = parentPath.hasSuffix("/") && parentPath.count > 1 ? String(parentPath.dropLast()) : parentPath
        if childPath == parent {
            return ""
        }
        let prefix = parent == "/" ? "/" : parent + "/"
        if childPath.hasPrefix(prefix) {
            return String(childPath.dropFirst(prefix.count))
        }
        return nil
    }

    func hostPathToContainerPath(_ hostURL: URL, item: LibraryItem) -> String {
        guard let driveC = containerDriveCURL(for: item) else {
            return hostURL.path
        }
        let lexHost = hostURL.standardizedFileURL.path
        let resHost = hostURL.resolvingSymlinksInPath().path
        let lexDriveC = driveC.standardizedFileURL.path
        let resDriveC = driveC.resolvingSymlinksInPath().path

        if let rel = relativePath(of: lexHost, inside: lexDriveC) ?? relativePath(of: resHost, inside: resDriveC) {
            if rel.isEmpty {
                return "C:\\"
            }
            return "C:\\" + rel.replacingOccurrences(of: "/", with: "\\")
        }

        // Also check symlinked folders under drive_c/VulmetApps/<name> (and legacy Port86Apps)
        // Legacy compatibility: keep `Port86Apps` so existing portable apps remain discoverable without relinking.
        for appsFolderName in ["VulmetApps", "Port86Apps"] {
            let appsDir = driveC.appendingPathComponent(appsFolderName, isDirectory: true)
            if let entries = try? FileManager.default.contentsOfDirectory(
                at: appsDir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) {
                for entry in entries {
                    let targetResolved = entry.resolvingSymlinksInPath().path
                    if let rel = relativePath(of: resHost, inside: targetResolved) {
                        let baseWin = "C:\\\(appsFolderName)\\\(entry.lastPathComponent)"
                        if rel.isEmpty {
                            return baseWin
                        }
                        return baseWin + "\\" + rel.replacingOccurrences(of: "/", with: "\\")
                    }
                }
            }
        }

        return hostURL.path
    }

    func initialDirectoryURL(for rawPath: String, item: LibraryItem) -> URL? {
        let fm = FileManager.default
        if let resolved = resolveHostPath(forPath: rawPath, item: item) {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: resolved, isDirectory: &isDir) {
                let u = URL(fileURLWithPath: resolved)
                return isDir.boolValue ? u : u.deletingLastPathComponent()
            }
        }
        if let driveC = containerDriveCURL(for: item), fm.fileExists(atPath: driveC.path) {
            return driveC
        }
        return nil
    }

    func resolveHostPathStrict(forPath rawPath: String, item: LibraryItem) -> String? {
        let fm = FileManager.default
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if fm.fileExists(atPath: trimmed) {
            return trimmed
        }
        if trimmed.count >= 2 && trimmed[trimmed.index(after: trimmed.startIndex)] == ":" && trimmed.uppercased().hasPrefix("C") {
            let rootPath = item.winePrefix
            guard !rootPath.isEmpty else { return nil }
            let rel = String(trimmed.dropFirst(2))
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let host = URL(fileURLWithPath: rootPath).appendingPathComponent("drive_c").appendingPathComponent(rel).path
            return fm.fileExists(atPath: host) ? host : nil
        }
        return nil
    }

    private func itemHealthCacheKey(for item: LibraryItem) -> String {
        return "\(item.legacyCrossOverBottleName ?? "")|\(item.winePrefix)|\(item.exePath)"
    }

    nonisolated static func computeItemHealthIssueSync(
        item: LibraryItem
    ) -> LibraryItemIssue? {
        let fm = FileManager.default
        if let legacyBottle = item.legacyCrossOverBottleName {
            return .legacyCrossOverUnsupported(bottleName: legacyBottle)
        }
        if item.winePrefix.isEmpty || !fm.fileExists(atPath: item.winePrefix) {
            return .missingPrefix
        }
        let trimmed = item.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .missingExecutable }
        if fm.fileExists(atPath: trimmed) {
            return nil
        }
        if trimmed.count >= 2 && trimmed[trimmed.index(after: trimmed.startIndex)] == ":" && trimmed.uppercased().hasPrefix("C") {
            let rootPath = item.winePrefix
            guard !rootPath.isEmpty else { return .missingExecutable }
            let rel = String(trimmed.dropFirst(2))
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let host = URL(fileURLWithPath: rootPath).appendingPathComponent("drive_c").appendingPathComponent(rel).path
            return fm.fileExists(atPath: host) ? nil : .missingExecutable
        }
        return .missingExecutable
    }

    func refreshItemHealth(items: [LibraryItem]) async {
        let keys = Dictionary(uniqueKeysWithValues: items.map { ($0.id, itemHealthCacheKey(for: $0)) })
        let evaluated = await Task.detached(priority: .utility) { () -> [UUID: LibraryItemIssue] in
            var map: [UUID: LibraryItemIssue] = [:]
            for item in items {
                if let issue = Self.computeItemHealthIssueSync(item: item) {
                    map[item.id] = issue
                }
            }
            return map
        }.value
        applyItemHealthUpdate(issues: evaluated, checkedKeys: keys, replaceAll: true)
    }

    func itemHealthIssue(_ item: LibraryItem) -> LibraryItemIssue? {
        let key = itemHealthCacheKey(for: item)
        if itemHealthCheckedKeys[item.id] != key && !itemHealthPendingIDs.contains(item.id) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.itemHealthCheckedKeys[item.id] != key,
                      !self.itemHealthPendingIDs.contains(item.id) else {
                    return
                }
                self.itemHealthPendingIDs.insert(item.id)
                Task { @MainActor [weak self] in
                    let issue = await Task.detached(priority: .utility) {
                        Self.computeItemHealthIssueSync(item: item)
                    }.value
                    guard let self else { return }
                    self.itemHealthPendingIDs.remove(item.id)
                    var map: [UUID: LibraryItemIssue] = [:]
                    if let issue { map[item.id] = issue }
                    self.applyItemHealthUpdate(issues: map, checkedKeys: [item.id: key], replaceAll: false)
                }
            }
        }
        return itemHealthIssues[item.id]
    }

    func resolveHostPath(forPath rawPath: String, item: LibraryItem) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if FileManager.default.fileExists(atPath: trimmed) {
            return trimmed
        }
        if trimmed.count >= 2 && trimmed[trimmed.index(after: trimmed.startIndex)] == ":" && trimmed.uppercased().hasPrefix("C") {
            let rootPath = item.winePrefix
            if !rootPath.isEmpty {
                let rel = String(trimmed.dropFirst(2))
                    .replacingOccurrences(of: "\\", with: "/")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let host = URL(fileURLWithPath: rootPath).appendingPathComponent("drive_c").appendingPathComponent(rel).path
                if FileManager.default.fileExists(atPath: host) {
                    return host
                }
                return URL(fileURLWithPath: host).deletingLastPathComponent().path
            }
        }
        return nil
    }

    func revealInFinder(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func containerRootPath(for item: LibraryItem) -> String {
        item.winePrefix
    }

    func saveDirectories(for item: LibraryItem) -> [ContainerSaveDirectory] {
        let root = containerRootPath(for: item)
        guard !root.isEmpty else { return [] }
        return ContainerSaveDirectoryLocator.listSaveDirectories(forContainerRoot: root)
    }

    func openSaveDirectory(_ directory: ContainerSaveDirectory, for item: LibraryItem) {
        let root = containerRootPath(for: item)
        guard !root.isEmpty else { return }
        let bestPath = ContainerSaveDirectoryLocator.bestOpenablePath(for: directory, containerRoot: root)
        NSWorkspace.shared.open(URL(fileURLWithPath: bestPath, isDirectory: true))
    }
}
