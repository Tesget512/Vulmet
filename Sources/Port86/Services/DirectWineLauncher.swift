import AppKit
import CryptoKit
import Foundation
import Port86Kit

// MARK: - Pure Swift Direct Wine Launcher & Isolated AccelVK Runtime Builder

@MainActor
extension BackendService {
    nonisolated static func prepareIsolatedAccelVKRuntimeSync(
        engine: WineEngineInfo,
        accelVKDir: String,
        supportDir: URL
    ) throws -> IsolatedAccelVKRuntimeResult {
        try IsolatedAccelVKRuntimeBuilder.prepare(
            sourceWineRoot: engine.wineRoot,
            sourceRunner: engine.runner,
            sourceFrameworksDir: engine.frameworksDir,
            accelVKDir: accelVKDir,
            cacheBaseDir: supportDir.appendingPathComponent("RuntimeCache", isDirectory: true)
        )
    }

    func launchDirectWineItem(
        _ item: LibraryItem,
        store: LibraryStore? = nil,
        effectiveBackend: GraphicsBackend
    ) {
        let exe = item.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !exe.isEmpty else {
            lastError = "Executable path is empty."
            return
        }
        guard !item.winePrefix.isEmpty, FileManager.default.fileExists(atPath: item.winePrefix) else {
            lastError = "目标 Wine 容器目录不存在：\(item.winePrefix)"
            return
        }
        guard let baseEngine = resolveWineEngine(forRoot: item.wineRoot) else {
            lastError = "未找到可用的 Wine 引擎，请先在「设置 → Wine 引擎」安装或导入 Wine。"
            return
        }

        let accelVKDir = installedLayerPath(for: .accelvk)
        if effectiveBackend == .accelvk && (accelVKDir == nil || accelVKDir!.isEmpty) {
            lastError = "尚未安装 AccelVK，请先在「设置 → 图形转译层」一键安装 AccelVK 三件套。"
            return
        }

        let itemID = item.id
        lastError = nil
        detectedMissingVerbs = []
        detectedLocaleEmulatorHint = false

        let effectiveHUD = hudManager.effectiveMode(for: item.hudOverride)
        let hudActive = effectiveHUD != .off

        appSessions[itemID] = AppRunSession(
            id: itemID,
            title: item.title,
            isRunning: true,
            startedAt: Date(),
            endedAt: nil,
            exitCode: nil,
            log: "[Port86 Direct] Preparing \(effectiveBackend.rawValue) runtime...\n"
        )
        sessionOrder.removeAll { $0 == itemID }
        sessionOrder.append(itemID)
        activeLogFilterID = itemID
        lastLaunchedItem = item
        store?.markLaunched(id: itemID)
        hudManager.sessionStarted(id: itemID, override: item.hudOverride)

        let prefixSummary = prefixes.first(where: { $0.path == item.winePrefix })
        let prefixRetina = prefixSummary?.retinaMode ?? false
        let prefixDPI = prefixSummary?.dpi ?? 96
        let steamAntiFlickerOn = globalSteamAntiFlicker && item.steamAntiFlicker
        let supportDir = port86SupportDir
        let vkd3dDir = installedLayerPath(for: .vkd3dProton)
        let dxvkUpstreamDir = installedLayerPath(for: .dxvkUpstream)
        let accelVer = graphicsLayers.first(where: { $0.kind == ManagedLayerKind.accelvk.rawValue })?.version
        let vkd3dVer = graphicsLayers.first(where: { $0.kind == ManagedLayerKind.vkd3dProton.rawValue })?.version
        let dxvkVer = graphicsLayers.first(where: { $0.kind == ManagedLayerKind.dxvkUpstream.rawValue })?.version
        let d3dMetalRT = resolvedRuntimePath
        let preCmd = item.preLaunchCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let splitArgs = splitShellArgs(item.arguments)
        let backendKind = GraphicsBackendKind(rawValue: effectiveBackend.rawValue) ?? .wine

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            // Resolve proxy into baseEnv off @MainActor to avoid blocking socket poll().
            var baseEnv = ProcessInfo.processInfo.environment
            if baseEnv["https_proxy"] == nil && baseEnv["HTTPS_PROXY"] == nil,
               let proxy = Self.resolvePreferredProxySync() {
                baseEnv["http_proxy"] = proxy.url
                baseEnv["https_proxy"] = proxy.url
                baseEnv["HTTP_PROXY"] = proxy.url
                baseEnv["HTTPS_PROXY"] = proxy.url
            }

            var launchWineRoot = baseEngine.wineRoot
            var launchFWDir = baseEngine.frameworksDir
            var launchWineBin = baseEngine.runner

            if backendKind == .wine, let fwDir = baseEngine.frameworksDir, !fwDir.isEmpty {
                let cacheBase = supportDir.appendingPathComponent("RuntimeCache", isDirectory: true)
                if let cleanFW = try? IsolatedAccelVKRuntimeBuilder.prepareMoltenVKFreeFrameworks(
                    sourceFrameworksDir: fwDir,
                    cacheBaseDir: cacheBase
                ) {
                    launchFWDir = cleanFW
                }
            }

            if backendKind == .accelvk, let accelDir = accelVKDir {
                // Ensure vkd3d-proton / DXVK DLLs are deployed into prefix if missing
                let marker = URL(fileURLWithPath: item.winePrefix).appendingPathComponent(".port86-accelvk.json")
                if !FileManager.default.fileExists(atPath: marker.path),
                   (vkd3dDir != nil || dxvkUpstreamDir != nil) {
                    _ = try? Self.deployAccelVKDLLsSync(
                        prefixPath: item.winePrefix,
                        vkd3dDir: vkd3dDir,
                        dxvkDir: dxvkUpstreamDir,
                        accelvkVersion: accelVer,
                        vkd3dVersion: vkd3dVer,
                        dxvkVersion: dxvkVer
                    )
                }
                do {
                    let isolated = try Self.prepareIsolatedAccelVKRuntimeSync(
                        engine: baseEngine,
                        accelVKDir: accelDir,
                        supportDir: supportDir
                    )
                    launchWineRoot = isolated.wineRoot
                    launchFWDir = isolated.frameworksDir
                    launchWineBin = isolated.wineBinary
                } catch {
                    await MainActor.run {
                        self.appendSessionLog(itemID: itemID, text: "[Port86] ERROR: \(error.localizedDescription)\n")
                        self.lastError = error.localizedDescription
                        if var s = self.appSessions[itemID] {
                            s.isRunning = false
                            s.exitCode = 1
                            s.endedAt = Date()
                            self.appSessions[itemID] = s
                        }
                        self.hudManager.sessionEnded(id: itemID)
                    }
                    return
                }
            }

            let vkd3dCache = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Caches/Port86/vkd3d-proton", isDirectory: true)
            if backendKind == .accelvk {
                try? FileManager.default.createDirectory(at: vkd3dCache, withIntermediateDirectories: true)
            }

            var steamInhibitClearedNote: String? = nil
            if SteamCompat.isSteamExecutable(exe),
               let steamRoot = SteamIsolationManager.findSteamRoot(in: item.winePrefix),
               (try? SteamIsolationManager.clearUpdateInhibitIfSteamUIMissing(steamRoot: steamRoot)) == true {
                steamInhibitClearedNote = "[Port86 Steam] Cleared stale BootStrapperInhibitAll from Steam.cfg because steamui.dll is missing (allowing initial Steam self-update)."
            }

            let isElectronApp = ChromiumCompatibility.isElectronOrChromiumApp(
                exePath: exe,
                mode: item.chromiumCompatMode
            )

            let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
                backend: backendKind,
                wineRoot: launchWineRoot,
                frameworksDir: launchFWDir,
                prefixPath: item.winePrefix,
                accelVKDir: accelVKDir,
                vkd3dCacheDir: vkd3dCache.path,
                d3dMetalRuntimeDir: d3dMetalRT.isEmpty ? nil : d3dMetalRT,
                locale: item.locale,
                userDLLOverrides: item.dllOverrides,
                userEnv: item.customEnv,
                baseEnv: baseEnv,
                hudEnabled: hudActive,
                msync: item.options.msync,
                esync: item.options.esync,
                dxvkDisableMetalArgBuffers: item.dxvkDisableMetalArgBuffers,
                dxvkHud: item.dxvkHud,
                dxvkFrameRate: item.dxvkFrameRate,
                dxmtHud: item.dxmtHud,
                isElectronOrChromium: isElectronApp
            ))

            var appArgs = ChromiumCompatibility.mergeLaunchArguments(
                mode: item.chromiumCompatMode,
                existingArgs: splitArgs
            )
            appArgs = SteamCompat.mergeSteamLaunchArguments(
                exePath: exe,
                existingArgs: appArgs,
                antiFlickerEnabled: steamAntiFlickerOn,
                retinaEnabled: prefixRetina,
                prefixDPI: prefixDPI
            )

            var wineArgs: [String] = []
            if item.virtualDesktopEnabled {
                let res = item.virtualDesktopResolution.trimmingCharacters(in: .whitespacesAndNewlines)
                if !res.isEmpty {
                    wineArgs += ["explorer", "/desktop=Port86,\(res)"]
                }
            }
            wineArgs.append(exe)
            wineArgs.append(contentsOf: appArgs)

            let workDir: String?
            let rawCwd = item.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawCwd.isEmpty, FileManager.default.fileExists(atPath: rawCwd) {
                workDir = rawCwd
            } else if FileManager.default.fileExists(atPath: exe) {
                workDir = URL(fileURLWithPath: exe).deletingLastPathComponent().path
            } else {
                workDir = nil
            }

            let summaryLines = [
                "[Port86 Direct] backend=\(backendKind.rawValue) wine=\(launchWineBin)",
                "[Port86 Direct] WINEPREFIX=\(item.winePrefix)",
                "[Port86 Direct] WINEDLLOVERRIDES=\(env["WINEDLLOVERRIDES"] ?? "")",
                env["VK_ICD_FILENAMES"].map { "[Port86 Direct] VK_ICD_FILENAMES=\($0)" } ?? "",
                "[Port86 Direct] DYLD_FALLBACK_LIBRARY_PATH=\(env["DYLD_FALLBACK_LIBRARY_PATH"] ?? "")",
                "[Port86 Direct] ARGS=\(wineArgs.joined(separator: " "))",
                steamInhibitClearedNote ?? "",
                isElectronApp ? "[Port86 Direct] Electron/Chromium mode: stdout -> /dev/null, ELECTRON_NO_ATTACH_CONSOLE=1" : "",
            ].filter { !$0.isEmpty }.joined(separator: "\n") + "\n"

            await MainActor.run {
                self.appendSessionLog(itemID: itemID, text: summaryLines)
            }

            if !preCmd.isEmpty {
                let preRes = Self.runProcessSync(
                    executable: "/bin/sh",
                    arguments: ["-c", preCmd],
                    environment: env,
                    currentDirectory: workDir
                )
                await MainActor.run {
                    self.appendSessionLog(itemID: itemID, text: "[pre-launch] exit \(preRes.exitCode)\n")
                }
            }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: launchWineBin)
            proc.arguments = wineArgs
            proc.environment = env
            if let workDir {
                proc.currentDirectoryURL = URL(fileURLWithPath: workDir)
            }
            proc.standardInput = FileHandle.nullDevice

            // Never attach an anonymous Pipe to stdout for Electron/Chromium so Node.js
            // process.stdout does not crash with `Error: open EBADF`.
            let outPipe: Pipe? = isElectronApp ? nil : Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe ?? FileHandle.nullDevice
            proc.standardError = errPipe
            let lineState = StreamingLineState()

            let forwardChunk: @Sendable (Data) -> Void = { [weak self] data in
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                let lines = lineState.append(text)
                guard !lines.isEmpty else { return }
                let visible = lines.filter { !LogNoiseFilter.shouldSuppress(line: $0) }
                let hudLines = lines.filter { AccelVKWSIStatsParser.parse(line: $0) != nil }
                guard !visible.isEmpty || !hudLines.isEmpty else { return }
                DispatchQueue.main.async {
                    guard let self else { return }
                    if !visible.isEmpty {
                        self.appendVisibleSessionLines(itemID: itemID, lines: visible)
                    }
                    for line in hudLines {
                        self.hudManager.ingestLogLine(line)
                    }
                }
            }

            if let outPipe {
                outPipe.fileHandleForReading.readabilityHandler = { h in
                    let d = h.availableData
                    if d.isEmpty { h.readabilityHandler = nil; return }
                    forwardChunk(d)
                }
            }
            errPipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; return }
                forwardChunk(d)
            }

            proc.terminationHandler = { [weak self] p in
                outPipe?.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                let remOut = outPipe?.fileHandleForReading.readDataToEndOfFile() ?? Data()
                let remErr = errPipe.fileHandleForReading.readDataToEndOfFile()
                var trailingLines: [String] = []
                if let s = String(data: remOut, encoding: .utf8), !s.isEmpty {
                    trailingLines.append(contentsOf: lineState.append(s))
                }
                if let s = String(data: remErr, encoding: .utf8), !s.isEmpty {
                    trailingLines.append(contentsOf: lineState.append(s))
                }
                trailingLines.append(contentsOf: lineState.finish())
                let visibleTrailing = trailingLines.filter { !LogNoiseFilter.shouldSuppress(line: $0) }
                let code = p.terminationStatus
                DispatchQueue.main.async {
                    guard let self else { return }
                    if !visibleTrailing.isEmpty {
                        self.appendVisibleSessionLines(itemID: itemID, lines: visibleTrailing)
                    }
                    self.flushSessionLogDecoder(itemID: itemID)
                    self.appendSessionLog(itemID: itemID, text: "\n[Process exited with code \(code)]\n")
                    if code != 0 {
                        let combinedLog = [
                            self.appSessions[itemID]?.log ?? "",
                            trailingLines.joined(separator: "\n"),
                        ].joined(separator: "\n")
                        let detected = MissingRuntimeDetector.detectOnAbnormalExit(log: combinedLog, exitCode: code)
                        self.mergeDetectedMissingRuntimes(detected)
                    }
                    self.sessionProcesses.removeValue(forKey: itemID)
                    if var s = self.appSessions[itemID] {
                        s.isRunning = false
                        s.exitCode = code
                        s.endedAt = Date()
                        self.appSessions[itemID] = s
                    }
                    self.hudManager.sessionEnded(id: itemID)
                }
            }

            do {
                try proc.run()
                let pid = proc.processIdentifier
                let executableName = URL(fileURLWithPath: exe).lastPathComponent
                let targetPrefix = item.winePrefix.isEmpty ? nil : item.winePrefix
                await MainActor.run {
                    self.sessionProcesses[itemID] = proc
                    self.hudManager.updateSessionTarget(
                        id: itemID,
                        pid: pid,
                        prefixPath: targetPrefix,
                        executableName: executableName
                    )
                }
            } catch {
                await MainActor.run {
                    self.lastError = "启动失败：\(error.localizedDescription)"
                    self.appendSessionLog(itemID: itemID, text: "[launch error] \(error.localizedDescription)\n")
                    if var s = self.appSessions[itemID] {
                        s.isRunning = false
                        s.exitCode = 1
                        s.endedAt = Date()
                        self.appSessions[itemID] = s
                    }
                    self.hudManager.sessionEnded(id: itemID)
                }
            }
        }
    }

    func restartSteamForNetworkChange(prefixPath: String? = nil, store: LibraryStore) async {
        let targetPrefix = prefixPath ?? managedSteamPrefixURL.path
        let opID = operations.start(
            kind: .steamLaunch,
            title: "重启 Steam（应用网络/hosts）",
            phase: "正在结束容器中的 Steam 进程…",
            cancellable: false
        )
        steamHostsStatus = await Task.detached(priority: .utility) {
            SteamCompat.inspectHostsFile()
        }.value
        _ = await stopPrefixNative(prefixPath: targetPrefix)
        try? await Task.sleep(nanoseconds: 700_000_000)

        // Find Steam item or build direct launch item for steam.exe
        let steamExe = URL(fileURLWithPath: targetPrefix)
            .appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe").path
        let steamExists = await Task.detached(priority: .userInitiated) {
            FileManager.default.fileExists(atPath: steamExe)
        }.value
        if steamExists {
            let item = store.items.first(where: { SteamCompat.isSteamExecutable($0.exePath) && $0.winePrefix == targetPrefix })
                ?? LibraryItem(
                    title: "Steam",
                    provider: .steam,
                    productID: ProductID.steamClient,
                    productKind: .launcher,
                    containerID: ContainerID.wine(targetPrefix).rawValue,
                    category: .game,
                    exePath: steamExe,
                    workingDir: URL(fileURLWithPath: steamExe).deletingLastPathComponent().path,
                    runnerMode: .customWine,
                    wineRoot: preferredWineRoot,
                    winePrefix: targetPrefix,
                    graphicsBackend: recommendedDefaultBackend(isElectron: false)
                )
            launchLibraryItem(item, store: store)
            completeOperationWithAutoDismiss(id: opID)
        } else {
            operations.fail(id: opID, error: "容器内未找到 steam.exe：\(steamExe)")
            lastError = "容器内未找到 steam.exe。"
        }
    }
}
