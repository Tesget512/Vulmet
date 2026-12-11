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
        for line in batch.hudLines {
            hudManager.ingestLogLine(line)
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

        if item.runnerMode == .customWine {
            launchDirectWineItem(item, store: store, effectiveBackend: effectiveBackend)
            return
        }

        launchCrossOverItem(item, store: store)
    }

    func launchCrossOverItem(_ item: LibraryItem, store: LibraryStore) {
        let exe = item.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !exe.isEmpty else {
            lastError = "Executable path is empty."
            return
        }
        let bottleName = item.selectedBottle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bottleName.isEmpty else {
            lastError = "No CrossOver bottle selected."
            return
        }
        let bottleInfo = bottlesResponse?.bottles.first(where: { $0.bottle == bottleName })
        let bottlePath = bottleInfo?.bottlePath ?? resolveContainerRoot(prefixPath: nil, crossoverBottle: bottleName)
        let cxRoot = bottleInfo?.cxRoot
        let effectiveHUD = hudManager.effectiveMode(for: item.hudOverride) != .off
        let isSteamExe = SteamCompat.isSteamExecutable(exe)
        let isElectronApp = !isSteamExe && ChromiumCompatibility.isElectronOrChromiumApp(
            exePath: exe,
            mode: item.chromiumCompatMode,
            prefixPath: bottlePath
        )
        let backendKind = GraphicsBackendKind(rawValue: item.graphicsBackend.rawValue) ?? .d3dmetal

        var effectiveArgs = ChromiumCompatibility.mergeLaunchArguments(
            mode: item.chromiumCompatMode,
            existingArgs: splitShellArgs(item.arguments),
            isElectronOrChromium: isElectronApp,
            backend: backendKind
        )
        effectiveArgs = SteamCompat.mergeSteamLaunchArguments(
            exePath: exe,
            existingArgs: effectiveArgs,
            antiFlickerEnabled: globalSteamAntiFlicker && item.steamAntiFlicker,
            retinaEnabled: false,
            prefixDPI: 96
        )

        lastError = nil
        detectedMissingVerbs = []
        detectedLocaleEmulatorHint = false

        let itemID = item.id
        let preCmd = item.preLaunchCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawCwd = item.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let virtualDesktop = item.virtualDesktopEnabled ? item.virtualDesktopResolution : nil
        let itemLocale = item.locale
        let itemCustomEnv = item.customEnv
        let itemDLLOverrides = item.dllOverrides
        let finalArgs = effectiveArgs

        sessionLogStore.startSession(
            id: itemID,
            title: item.title,
            initialLog: "[Vulmet CrossOver] Preparing \(bottleName)...\n",
            insertAtFront: true
        )
        lastLaunchedItem = item
        store.markLaunched(id: itemID)
        hudManager.sessionStarted(id: itemID, override: item.hudOverride)

        Task { @MainActor [weak self] in
            guard let self else { return }
            let prepared = await Task.detached(priority: .userInitiated) { () -> (command: CrossOverLaunchCommand, isExec: Bool, workDir: String?, proxyDiscovery: AppLocalProxyDiscoveryResult) in
                let hostEnv = Self.buildHostEnvironmentSync()
                let systemProxy = Self.resolveSystemProxySync()
                let resolvedPrefix = bottlePath ?? ""
                let resolvedWorkDir = WineLaunchEnvironment.resolveLaunchWorkingDirectory(
                    workingDir: rawCwd.isEmpty ? nil : rawCwd,
                    exePath: exe,
                    prefixPath: resolvedPrefix
                )
                let proxyDiscovery = WineLaunchEnvironment.detectAppLocalProxyDetails(
                    exePath: exe,
                    prefixPath: resolvedPrefix,
                    workingDir: resolvedWorkDir
                )
                var effectiveCustomEnv = itemCustomEnv
                if let resolvedWorkDir, effectiveCustomEnv["PWD"] == nil {
                    effectiveCustomEnv["PWD"] = resolvedWorkDir
                }
                let mergedOverrides = WineLaunchEnvironment.mergeDLLOverrides(
                    defaults: [],
                    userMap: itemDLLOverrides,
                    existingEnvValue: itemCustomEnv["WINEDLLOVERRIDES"],
                    autoProxyOverrides: proxyDiscovery.overrides
                )
                if !mergedOverrides.isEmpty {
                    effectiveCustomEnv["WINEDLLOVERRIDES"] = mergedOverrides
                }
                let cmd = CrossOverBottleManager.buildLaunchCommand(
                    bottleName: bottleName,
                    bottlePath: bottlePath,
                    cxRoot: cxRoot,
                    exePath: exe,
                    arguments: finalArgs,
                    virtualDesktopResolution: virtualDesktop,
                    locale: itemLocale,
                    hudEnabled: effectiveHUD,
                    customEnv: effectiveCustomEnv,
                    baseEnv: hostEnv,
                    systemProxy: systemProxy
                )
                let fm = FileManager.default
                let isExec = fm.isExecutableFile(atPath: cmd.executable)
                return (cmd, isExec, resolvedWorkDir, proxyDiscovery)
            }.value

            guard prepared.isExec else {
                self.lastError = "未找到 CrossOver Wine 可执行文件：\(prepared.command.executable)"
                self.sessionLogStore.finishSession(id: itemID, exitCode: 127)
                self.hudManager.sessionEnded(id: itemID)
                return
            }

            let command = prepared.command
            let workDir = prepared.workDir
            let header = "[Vulmet CrossOver] \(command.executable) \(command.arguments.joined(separator: " "))\n"
            self.appendSessionLog(itemID: itemID, text: header)
            if !prepared.proxyDiscovery.overrides.isEmpty {
                let pairs = prepared.proxyDiscovery.overrides.keys.sorted().map { "\($0)=\(prepared.proxyDiscovery.overrides[$0] ?? "n,b")" }
                let hintSuffix = prepared.proxyDiscovery.modHints.isEmpty
                    ? ""
                    : " (mod loaders: \(prepared.proxyDiscovery.modHints.joined(separator: ", ")))"
                self.appendSessionLog(
                    itemID: itemID,
                    text: "[Vulmet CrossOver] App-local proxy DLL overrides: \(pairs.joined(separator: ";"))\(hintSuffix)\n"
                )
            }
            self.appendLiveLog("\n=== [\(item.title)] ===\n\(header)")

            if preCmd.isEmpty {
                self.spawnWineProcess(
                    itemID: itemID,
                    command: command,
                    workingDirectory: workDir,
                    prefixPath: bottlePath,
                    executableName: URL(fileURLWithPath: exe).lastPathComponent
                )
            } else {
                self.appendSessionLog(itemID: itemID, text: "[pre-launch] \(preCmd)\n")
                let preRes = await runPreLaunchCommand(preCmd, env: command.environment, itemID: itemID)
                if preRes.exitCode != 0 {
                    self.appendSessionLog(itemID: itemID, text: "\n[pre-launch exited with code \(preRes.exitCode)]\n")
                    self.sessionLogStore.finishSession(id: itemID, exitCode: preRes.exitCode)
                    self.lastError = "Pre-launch command failed (exit \(preRes.exitCode))."
                    return
                }
                guard self.sessionLogStore.isItemRunning(itemID) else { return }
                self.spawnWineProcess(
                    itemID: itemID,
                    command: command,
                    workingDirectory: workDir,
                    prefixPath: bottlePath,
                    executableName: URL(fileURLWithPath: exe).lastPathComponent
                )
            }
        }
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
            outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil; return }
                state.appendOut(data)
                if let text = String(data: data, encoding: .utf8) {
                    DispatchQueue.main.async { self?.appendSessionLog(itemID: itemID, text: text) }
                }
            }
            errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil; return }
                state.appendErr(data)
                if let text = String(data: data, encoding: .utf8) {
                    DispatchQueue.main.async { self?.appendSessionLog(itemID: itemID, text: text) }
                }
            }
            proc.terminationHandler = { terminated in
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                let remOut = outPipe.fileHandleForReading.readDataToEndOfFile()
                let remErr = errPipe.fileHandleForReading.readDataToEndOfFile()
                let res = state.finish(remOut: remOut, remErr: remErr)
                if res.shouldResume {
                    cont.resume(returning: ProcessResult(exitCode: terminated.terminationStatus, stdout: res.outStr, stderr: res.errStr))
                }
            }
            do {
                try proc.run()
                self.sessionProcesses[itemID] = proc
            } catch {
                if state.claimResume() {
                    cont.resume(returning: ProcessResult(exitCode: 127, stdout: "", stderr: error.localizedDescription))
                }
            }
        }
    }

    func spawnWineProcess(
        itemID: UUID,
        command: CrossOverLaunchCommand,
        workingDirectory: String?,
        prefixPath: String? = nil,
        executableName: String = ""
    ) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: command.executable)
        proc.arguments = command.arguments
        proc.environment = command.environment
        if let workingDirectory, !workingDirectory.isEmpty {
            proc.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
        }
        proc.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        let lineState = StreamingLineState()

        let forwardChunk: @Sendable (Data) -> Void = { [weak self] data in
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            let lines = lineState.append(text)
            guard !lines.isEmpty else { return }
            let visible = lines.filter { !LogNoiseFilter.shouldSuppress(line: $0) }
            guard !visible.isEmpty else { return }
            DispatchQueue.main.async {
                self?.appendVisibleSessionLines(itemID: itemID, lines: visible)
            }
        }

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            forwardChunk(data)
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            forwardChunk(data)
        }

        proc.terminationHandler = { [weak self] terminated in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            let remaining = lineState.finish().filter { !LogNoiseFilter.shouldSuppress(line: $0) }
            DispatchQueue.main.async {
                guard let self else { return }
                if !remaining.isEmpty {
                    self.appendVisibleSessionLines(itemID: itemID, lines: remaining)
                }
                self.flushSessionLogDecoder(itemID: itemID)
                self.appendSessionLog(itemID: itemID, text: "\n[process exited with code \(terminated.terminationStatus)]\n")
                if terminated.terminationStatus != 0, let sessionLog = self.sessionLogStore.appSessions[itemID]?.log {
                    let detected = MissingRuntimeDetector.detectOnAbnormalExit(
                        log: sessionLog,
                        exitCode: terminated.terminationStatus
                    )
                    self.mergeDetectedMissingRuntimes(detected)
                }
                self.sessionLogStore.finishSession(id: itemID, exitCode: terminated.terminationStatus)
                self.sessionProcesses.removeValue(forKey: itemID)
                self.hudManager.sessionEnded(id: itemID)
            }
        }

        do {
            try proc.run()
            sessionProcesses[itemID] = proc
            let resolvedPrefix = (prefixPath?.isEmpty == false) ? prefixPath : nil
            hudManager.updateSessionTarget(
                id: itemID,
                pid: proc.processIdentifier,
                prefixPath: resolvedPrefix,
                executableName: executableName
            )
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            sessionLogStore.finishSession(id: itemID, exitCode: 127)
            sessionProcesses.removeValue(forKey: itemID)
            lastError = error.localizedDescription
            appendSessionLog(itemID: itemID, text: "Launch error: \(error.localizedDescription)\n")
            hudManager.sessionEnded(id: itemID)
        }
    }

    func forceStopLibraryItem(_ item: LibraryItem?, killWineserver: Bool = false) async {
        let targetID = item?.id
        if let targetID {
            LiveProcessSyncService.shared.cancelHandoffSession(itemID: targetID)
            sessionLogStore.clearLiveRunningItemID(targetID)
        }
        let isSteamClientItem: Bool = {
            guard let item, item.runnerMode == .customWine else { return false }
            return item.isManagedSteamClient || (!item.isSteamGame && SteamCompat.isSteamExecutable(item.exePath))
        }()
        if isSteamClientItem, let item, !item.winePrefix.isEmpty {
            let resolvedRoot = resolveEffectiveEngine(for: item).resolution.wineRoot
            _ = await gracefulShutdownSteam(prefixPath: item.winePrefix, wineRoot: resolvedRoot)
            if let targetID {
                sessionProcesses.removeValue(forKey: targetID)
                sessionLogStore.finishSession(id: targetID)
                hudManager.sessionEnded(id: targetID)
            }
            if killWineserver {
                await launchPrefixTool(prefixPath: item.winePrefix, wineRoot: resolvedRoot, crossoverBottle: nil, tool: "kill")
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
            hudManager.sessionEnded(id: targetID)
        } else if let targetID, SteamGameSessionTracker.shared.isTracking(itemID: targetID) {
            await SteamGameSessionTracker.shared.stopTracking(itemID: targetID, terminateProcesses: true)
            sessionLogStore.finishSession(id: targetID)
            sessionLogStore.clearLiveRunningItemID(targetID)
            hudManager.sessionEnded(id: targetID)
        } else if item == nil {
            await SteamGameSessionTracker.shared.stopAll(terminateProcesses: true)
            for (sid, proc) in sessionProcesses {
                let pid = proc.processIdentifier
                if pid > 0 {
                    _ = await runExecutableDirect(path: "/usr/bin/pkill", arguments: ["-TERM", "-P", "\(pid)"])
                }
                proc.terminate()
                sessionLogStore.finishSession(id: sid)
                hudManager.sessionEnded(id: sid)
            }
            sessionProcesses.removeAll()
        }

        if let item, item.runnerMode == .customWine, !item.winePrefix.isEmpty, !isSteamClientItem {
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
                hudManager.sessionEnded(id: targetID)
            }
        }

        if killWineserver, let item {
            switch item.runnerMode {
            case .crossoverBottle:
                await launchPrefixTool(prefixPath: nil, wineRoot: nil, crossoverBottle: item.selectedBottle, tool: "kill")
            case .customWine:
                let resolvedRoot = resolveEffectiveEngine(for: item).resolution.wineRoot
                await launchPrefixTool(prefixPath: item.winePrefix, wineRoot: resolvedRoot, crossoverBottle: nil, tool: "kill")
            }
        }
        await LiveProcessSyncService.shared.reconcileNow()
    }

    func shellQuote(_ arg: String) -> String {
        if arg.isEmpty { return "''" }
        return "'" + arg.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    func exportAppShortcut(for item: LibraryItem, destinationAppURL: URL) async -> Result<URL, Error> {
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
        let effectiveHUD = hudManager.effectiveMode(for: item.hudOverride) != .off
        let splitArgs = splitShellArgs(item.arguments)
        let prefixSummary = prefixes.first(where: { $0.path == item.winePrefix })
        let isSteamExe = SteamCompat.isSteamExecutable(exe)
        let shortcutPrefixPath = item.runnerMode == .customWine ? item.winePrefix : nil
        let isElectronForShortcut = !isSteamExe && ChromiumCompatibility.isElectronOrChromiumApp(
            exePath: exe,
            mode: item.chromiumCompatMode,
            prefixPath: shortcutPrefixPath
        )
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
            prefixDPI: prefixSummary?.dpi ?? 96
        )
        let supportDir = vulmetSupportDir
        let accelVKDir = installedLayerPath(for: .accelvk)
        let d3dMetalRT = resolvedRuntimePath
        let baseEngine = item.runnerMode == .customWine ? resolveEffectiveEngine(for: item).engine : nil
        let bottleName = item.selectedBottle.trimmingCharacters(in: .whitespacesAndNewlines)
        let bottleInfo = item.runnerMode == .crossoverBottle
            ? bottlesResponse?.bottles.first(where: { $0.bottle == bottleName })
            : nil
        let resolvedBottlePath = item.runnerMode == .crossoverBottle
            ? (bottleInfo?.bottlePath ?? resolveContainerRoot(prefixPath: nil, crossoverBottle: bottleName))
            : nil
        let fallbackAppIcon = Bundle.main.resourceURL?.appendingPathComponent("AppIcon.icns")

        let bundleBuildResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let fm = FileManager.default
                let rawCwd = item.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)

                let shortcutInput: DesktopAppShortcutInput
                switch item.runnerMode {
                case .customWine:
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
                    }

                    let mesaCache = ShaderCacheManager.defaultMesaCacheRoot().path
                    let vkd3dCache = ShaderCacheManager.defaultVKD3DCacheRoot().path
                    let fullEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
                        backend: backendKind,
                        wineRoot: launchWineRoot,
                        frameworksDir: launchFWDir,
                        prefixPath: item.winePrefix,
                        accelVKDir: accelVKDir,
                        vkd3dCacheDir: backendKind == .accelvk ? vkd3dCache : nil,
                        mesaShaderCacheDir: backendKind == .accelvk ? mesaCache : nil,
                        d3dMetalRuntimeDir: d3dMetalRT.isEmpty ? nil : d3dMetalRT,
                        locale: item.locale,
                        userDLLOverrides: item.dllOverrides,
                        userEnv: item.customEnv,
                        baseEnv: [:],
                        hudEnabled: effectiveHUD,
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
                        workingDir: workDir
                    ))
                    let exportedEnv = DesktopAppShortcutBuilder.selectExportedEnvironment(
                        from: fullEnv,
                        userEnvKeys: Set(item.customEnv.keys)
                    )
                    shortcutInput = DesktopAppShortcutInput(
                        title: item.title,
                        wineBinary: launchWineBin,
                        exePath: exe,
                        workingDir: workDir,
                        arguments: mergedArgs,
                        preLaunchCommand: item.preLaunchCommand,
                        virtualDesktopResolution: item.virtualDesktopEnabled ? item.virtualDesktopResolution : nil,
                        crossoverBottle: nil,
                        environment: exportedEnv
                    )

                case .crossoverBottle:
                    guard !bottleName.isEmpty else {
                        throw NSError(domain: "VulmetExport", code: 4, userInfo: [NSLocalizedDescriptionKey: "CrossOver bottle name is empty."])
                    }
                    let bottlePath = resolvedBottlePath
                        ?? fm.homeDirectoryForCurrentUser
                            .appendingPathComponent("Library/Application Support/CrossOver/Bottles/\(bottleName)", isDirectory: true).path
                    let workDir = WineLaunchEnvironment.resolveLaunchWorkingDirectory(
                        workingDir: rawCwd.isEmpty ? nil : rawCwd,
                        exePath: exe,
                        prefixPath: bottlePath
                    )
                    let proxyDiscovery = WineLaunchEnvironment.detectAppLocalProxyDetails(
                        exePath: exe,
                        prefixPath: bottlePath,
                        workingDir: workDir
                    )
                    let cxRoot = bottleInfo?.cxRoot ?? "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver"
                    let cxWine = URL(fileURLWithPath: cxRoot).appendingPathComponent("bin/wine").path
                    var env: [String: String] = [
                        "CX_BOTTLE": bottleName,
                        "WINEPREFIX": bottlePath,
                    ]
                    if !item.locale.isEmpty {
                        env["LC_ALL"] = item.locale
                        env["LANG"] = item.locale
                    }
                    if effectiveHUD {
                        env["MTL_HUD_ENABLED"] = "1"
                    }
                    for (k, v) in item.customEnv where k != "WINEDLLOVERRIDES" && !k.isEmpty {
                        env[k] = v
                    }
                    let mergedOverrides = WineLaunchEnvironment.mergeDLLOverrides(
                        defaults: [],
                        userMap: item.dllOverrides,
                        existingEnvValue: item.customEnv["WINEDLLOVERRIDES"],
                        autoProxyOverrides: proxyDiscovery.overrides
                    )
                    if !mergedOverrides.isEmpty {
                        env["WINEDLLOVERRIDES"] = mergedOverrides
                    }
                    shortcutInput = DesktopAppShortcutInput(
                        title: item.title,
                        wineBinary: cxWine,
                        exePath: exe,
                        workingDir: workDir,
                        arguments: mergedArgs,
                        preLaunchCommand: item.preLaunchCommand,
                        virtualDesktopResolution: item.virtualDesktopEnabled ? item.virtualDesktopResolution : nil,
                        crossoverBottle: bottleName,
                        environment: env
                    )
                }

                if fm.fileExists(atPath: targetURL.path) {
                    try fm.removeItem(at: targetURL)
                }
                try fm.createDirectory(at: macOSURL, withIntermediateDirectories: true)
                try fm.createDirectory(at: resURL, withIntermediateDirectories: true)

                let shortID = String(item.id.uuidString.prefix(8)).lowercased()
                let cleanTitle = item.title
                    .replacingOccurrences(of: "\0", with: "")
                    .replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let bundleTitle = cleanTitle.isEmpty ? "VulmetApp" : cleanTitle
                let plist: [String: Any] = [
                    "CFBundleDevelopmentRegion": "en",
                    "CFBundleExecutable": "launcher",
                    "CFBundleIconFile": "AppIcon",
                    "CFBundleIdentifier": "com.tesget512.vulmet.shortcut.\(shortID)",
                    "CFBundleInfoDictionaryVersion": "6.0",
                    "CFBundleName": bundleTitle,
                    "CFBundleDisplayName": bundleTitle,
                    "CFBundlePackageType": "APPL",
                    "CFBundleShortVersionString": "1.0",
                    "CFBundleVersion": "1",
                    "NSHighResolutionCapable": true,
                ]
                let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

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
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            if !fm.fileExists(atPath: icnsDest.path),
               let appIcon = fallbackAppIcon,
               fm.fileExists(atPath: appIcon.path) {
                try? fm.copyItem(at: appIcon, to: icnsDest)
            }
        }.value

        _ = await runExecutableDirect(path: "/usr/bin/codesign", arguments: ["--force", "--deep", "-s", "-", targetURL.path])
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
        if item.runnerMode == .customWine && !item.winePrefix.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.winePrefix)])
        } else if item.runnerMode == .crossoverBottle,
                  let bottle = bottlesResponse?.bottles.first(where: { $0.bottle == item.selectedBottle }) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: bottle.bottlePath)])
        }
    }

    func containerDriveCURL(for item: LibraryItem) -> URL? {
        let rootPath: String
        switch item.runnerMode {
        case .customWine:
            rootPath = item.winePrefix
        case .crossoverBottle:
            rootPath = bottlesResponse?.bottles.first(where: { $0.bottle == item.selectedBottle })?.bottlePath ?? ""
        }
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
            let rootPath: String
            switch item.runnerMode {
            case .customWine:
                rootPath = item.winePrefix
            case .crossoverBottle:
                rootPath = bottlesResponse?.bottles.first(where: { $0.bottle == item.selectedBottle })?.bottlePath ?? ""
            }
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
        let bottlePath = bottlesResponse?.bottles.first(where: { $0.bottle == item.selectedBottle })?.bottlePath ?? ""
        let hasBottles = bottlesResponse != nil ? "1" : "0"
        return "\(item.runnerMode.rawValue)|\(item.winePrefix)|\(item.selectedBottle)|\(bottlePath)|\(hasBottles)|\(item.exePath)"
    }

    nonisolated static func computeItemHealthIssueSync(
        item: LibraryItem,
        bottlePathsByName: [String: String]?
    ) -> LibraryItemIssue? {
        let fm = FileManager.default
        switch item.runnerMode {
        case .customWine:
            if item.winePrefix.isEmpty || !fm.fileExists(atPath: item.winePrefix) {
                return .missingPrefix
            }
        case .crossoverBottle:
            if let bottlePathsByName,
               bottlePathsByName[item.selectedBottle] == nil {
                return .missingBottle
            }
        }
        let trimmed = item.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .missingExecutable }
        if fm.fileExists(atPath: trimmed) {
            return nil
        }
        if trimmed.count >= 2 && trimmed[trimmed.index(after: trimmed.startIndex)] == ":" && trimmed.uppercased().hasPrefix("C") {
            let rootPath: String
            switch item.runnerMode {
            case .customWine:
                rootPath = item.winePrefix
            case .crossoverBottle:
                rootPath = bottlePathsByName?[item.selectedBottle] ?? ""
            }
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
        let bottleMap: [String: String]? = bottlesResponse.map { resp in
            Dictionary(uniqueKeysWithValues: resp.bottles.map { ($0.bottle, $0.bottlePath) })
        }
        let keys = Dictionary(uniqueKeysWithValues: items.map { ($0.id, itemHealthCacheKey(for: $0)) })
        let evaluated = await Task.detached(priority: .utility) { () -> [UUID: LibraryItemIssue] in
            var map: [UUID: LibraryItemIssue] = [:]
            for item in items {
                if let issue = Self.computeItemHealthIssueSync(item: item, bottlePathsByName: bottleMap) {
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
                let bottleMap: [String: String]? = self.bottlesResponse.map { resp in
                    Dictionary(uniqueKeysWithValues: resp.bottles.map { ($0.bottle, $0.bottlePath) })
                }
                Task { @MainActor [weak self] in
                    let issue = await Task.detached(priority: .utility) {
                        Self.computeItemHealthIssueSync(item: item, bottlePathsByName: bottleMap)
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
            let rootPath: String
            switch item.runnerMode {
            case .customWine:
                rootPath = item.winePrefix
            case .crossoverBottle:
                rootPath = bottlesResponse?.bottles.first(where: { $0.bottle == item.selectedBottle })?.bottlePath ?? ""
            }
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
        switch item.runnerMode {
        case .customWine:
            return item.winePrefix
        case .crossoverBottle:
            return bottlesResponse?.bottles.first(where: { $0.bottle == item.selectedBottle })?.bottlePath ?? ""
        }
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
