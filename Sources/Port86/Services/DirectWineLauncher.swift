import AppKit
import CryptoKit
import Foundation
import Port86Kit

// MARK: - Pure Swift Direct Wine Launcher & Isolated AccelVK Runtime Builder

struct IsolatedAccelVKRuntime: Sendable {
    let wineRoot: String
    let frameworksDir: String?
    let wineBinary: String
    let cacheDir: String
}

private struct IsolatedRuntimeStamp: Codable {
    let sourceWineRoot: String
    let sourceFrameworksDir: String?
    let accelvkDir: String
    let accelvkLibMTime: Int
    let schemaVersion: Int
}

@MainActor
extension BackendService {
    nonisolated static func prepareIsolatedAccelVKRuntimeSync(
        engine: WineEngineInfo,
        accelVKDir: String,
        supportDir: URL
    ) throws -> IsolatedAccelVKRuntime {
        let fm = FileManager.default
        let accelLib = URL(fileURLWithPath: accelVKDir).appendingPathComponent("libvulkan.1.dylib")
        guard fm.fileExists(atPath: accelLib.path) else {
            throw NSError(domain: "Port86AccelVK", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "AccelVK 缺少 libvulkan.1.dylib：\(accelLib.path)"
            ])
        }
        let libMTime = Int(((try? fm.attributesOfItem(atPath: accelLib.path)[.modificationDate] as? Date)?.timeIntervalSince1970) ?? 0)

        let keyStr = "\(engine.wineRoot)|\(engine.frameworksDir ?? "")|\(accelVKDir)|v2"
        let keyHash = SHA256.hash(data: Data(keyStr.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let cacheRoot = supportDir
            .appendingPathComponent("RuntimeCache", isDirectory: true)
            .appendingPathComponent("AccelVK-\(keyHash)", isDirectory: true)
        let stampURL = cacheRoot.appendingPathComponent(".port86-accelvk-runtime.json")

        let desiredStamp = IsolatedRuntimeStamp(
            sourceWineRoot: engine.wineRoot,
            sourceFrameworksDir: engine.frameworksDir,
            accelvkDir: accelVKDir,
            accelvkLibMTime: libMTime,
            schemaVersion: 2
        )

        // Determine relative layout inside the clone
        let srcWineURL = URL(fileURLWithPath: engine.wineRoot, isDirectory: true).standardizedFileURL
        let srcFWURL = engine.frameworksDir.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
        let cloneParentPackage: Bool
        let sourceCopyRoot: URL
        let relWineSubpath: String
        let relFWSubpath: String?

        if let fw = srcFWURL, fw.deletingLastPathComponent() == srcWineURL.deletingLastPathComponent() {
            cloneParentPackage = true
            sourceCopyRoot = srcWineURL.deletingLastPathComponent()
            relWineSubpath = srcWineURL.lastPathComponent
            relFWSubpath = fw.lastPathComponent
        } else {
            cloneParentPackage = false
            sourceCopyRoot = srcWineURL
            relWineSubpath = ""
            relFWSubpath = nil
        }

        let clonedBase = cacheRoot.appendingPathComponent("runtime", isDirectory: true)
        let clonedWineRoot = relWineSubpath.isEmpty ? clonedBase : clonedBase.appendingPathComponent(relWineSubpath, isDirectory: true)
        let clonedFWDir: URL?
        if let relFW = relFWSubpath {
            clonedFWDir = clonedBase.appendingPathComponent(relFW, isDirectory: true)
        } else if srcFWURL != nil {
            clonedFWDir = cacheRoot.appendingPathComponent("frameworks", isDirectory: true)
        } else {
            clonedFWDir = nil
        }

        // Check whether existing isolated clone is fresh & valid
        let runnerName = URL(fileURLWithPath: engine.runner).lastPathComponent
        let expectedRunner = clonedWineRoot.appendingPathComponent("bin/\(runnerName)").path
        if let data = try? Data(contentsOf: stampURL),
           let existing = try? JSONDecoder().decode(IsolatedRuntimeStamp.self, from: data),
           existing.sourceWineRoot == desiredStamp.sourceWineRoot,
           existing.sourceFrameworksDir == desiredStamp.sourceFrameworksDir,
           existing.accelvkDir == desiredStamp.accelvkDir,
           existing.accelvkLibMTime == desiredStamp.accelvkLibMTime,
           existing.schemaVersion == desiredStamp.schemaVersion,
           fm.isExecutableFile(atPath: expectedRunner),
           fm.fileExists(atPath: clonedWineRoot.appendingPathComponent("lib/libMoltenVK.dylib").path),
           fm.fileExists(atPath: clonedWineRoot.appendingPathComponent("lib64/libMoltenVK.dylib").path) {
            return IsolatedAccelVKRuntime(
                wineRoot: clonedWineRoot.path,
                frameworksDir: clonedFWDir?.path,
                wineBinary: expectedRunner,
                cacheDir: cacheRoot.path
            )
        }

        // Rebuild clean isolated CoW clone (never modifies source engine or /Applications/CrossOver.app)
        let tmpStage = supportDir
            .appendingPathComponent("RuntimeCache", isDirectory: true)
            .appendingPathComponent("AccelVK-\(keyHash).tmp-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try fm.createDirectory(at: tmpStage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpStage) }

        func cowCopy(from src: URL, to dst: URL) throws {
            var res = runProcessSync(
                executable: "/bin/cp",
                arguments: ["-cR", src.path, dst.path],
                environment: [:],
                currentDirectory: nil
            )
            if res.exitCode != 0 {
                try? fm.removeItem(at: dst)
                res = runProcessSync(
                    executable: "/bin/cp",
                    arguments: ["-R", src.path, dst.path],
                    environment: [:],
                    currentDirectory: nil
                )
            }
            if res.exitCode != 0 {
                throw NSError(domain: "Port86AccelVK", code: Int(res.exitCode), userInfo: [
                    NSLocalizedDescriptionKey: "克隆隔离 Wine 运行时失败：\(res.stderr)"
                ])
            }
        }

        let stageRuntime = tmpStage.appendingPathComponent("runtime", isDirectory: true)
        try cowCopy(from: sourceCopyRoot, to: stageRuntime)
        if !cloneParentPackage, let fw = srcFWURL {
            try cowCopy(from: fw, to: tmpStage.appendingPathComponent("frameworks", isDirectory: true))
        }

        let stageWineRoot = relWineSubpath.isEmpty ? stageRuntime : stageRuntime.appendingPathComponent(relWineSubpath, isDirectory: true)
        let stageFWDir: URL?
        if let relFW = relFWSubpath {
            stageFWDir = stageRuntime.appendingPathComponent(relFW, isDirectory: true)
        } else if srcFWURL != nil {
            stageFWDir = tmpStage.appendingPathComponent("frameworks", isDirectory: true)
        } else {
            stageFWDir = nil
        }

        // 1. Remove ALL MoltenVK, Vulkan loader, and apple_gptk copies inside the isolated clone
        func purgeVulkanArtifacts(in dir: URL) {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
            for item in items {
                let name = item.lastPathComponent
                if name.hasPrefix("libMoltenVK") || name.hasPrefix("libvulkan") || name == "apple_gptk" {
                    try? fm.removeItem(at: item)
                }
            }
        }

        let libDir = stageWineRoot.appendingPathComponent("lib", isDirectory: true)
        let lib64Dir = stageWineRoot.appendingPathComponent("lib64", isDirectory: true)
        try fm.createDirectory(at: libDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: lib64Dir, withIntermediateDirectories: true)

        purgeVulkanArtifacts(in: libDir)
        purgeVulkanArtifacts(in: lib64Dir)
        purgeVulkanArtifacts(in: libDir.appendingPathComponent("wine/x86_64-unix", isDirectory: true))
        purgeVulkanArtifacts(in: lib64Dir.appendingPathComponent("wine/x86_64-unix", isDirectory: true))

        var symlinkTargetDirs: [URL] = [libDir, lib64Dir]

        if let stageFWDir, fm.fileExists(atPath: stageFWDir.path) {
            purgeVulkanArtifacts(in: stageFWDir)
            try? fm.removeItem(at: stageFWDir.appendingPathComponent("renderer/apple_gptk", isDirectory: true))
            try? fm.removeItem(at: stageFWDir.appendingPathComponent("GStreamer.framework/Versions/1.0/lib/libMoltenVK.dylib"))
            symlinkTargetDirs.append(stageFWDir)

            let mvkCX = stageFWDir.appendingPathComponent("moltenvkcx", isDirectory: true)
            if fm.fileExists(atPath: mvkCX.path) {
                purgeVulkanArtifacts(in: mvkCX)
                symlinkTargetDirs.append(mvkCX)
            }
        }

        // 2. Symlink libMoltenVK.dylib, libvulkan.1.dylib, libvulkan.dylib -> AccelVK libvulkan.1.dylib
        //    in ALL required locations: wineRoot/lib/, wineRoot/lib64/, and frameworks[/moltenvkcx]/
        let symlinkNames = ["libMoltenVK.dylib", "libvulkan.1.dylib", "libvulkan.dylib"]
        for targetDir in symlinkTargetDirs {
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
            for linkName in symlinkNames {
                let linkURL = targetDir.appendingPathComponent(linkName)
                try? fm.removeItem(at: linkURL)
                try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: accelLib.path)
            }
        }

        let stampData = try JSONEncoder().encode(desiredStamp)
        try stampData.write(to: tmpStage.appendingPathComponent(".port86-accelvk-runtime.json"), options: .atomic)

        try? fm.removeItem(at: cacheRoot)
        try fm.moveItem(at: tmpStage, to: cacheRoot)

        return IsolatedAccelVKRuntime(
            wineRoot: clonedWineRoot.path,
            frameworksDir: clonedFWDir?.path,
            wineBinary: expectedRunner,
            cacheDir: cacheRoot.path
        )
    }

    func launchDirectWineItem(
        _ item: LibraryItem,
        store: LibraryStore,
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
        store.markLaunched(id: itemID)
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

        // Resolve proxy into baseEnv if configured
        var baseEnv = ProcessInfo.processInfo.environment
        if baseEnv["https_proxy"] == nil && baseEnv["HTTPS_PROXY"] == nil,
           let proxy = resolvePreferredProxy() {
            baseEnv["http_proxy"] = proxy.url
            baseEnv["https_proxy"] = proxy.url
            baseEnv["HTTP_PROXY"] = proxy.url
            baseEnv["HTTPS_PROXY"] = proxy.url
        }

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            var launchWineRoot = baseEngine.wineRoot
            var launchFWDir = baseEngine.frameworksDir
            var launchWineBin = baseEngine.runner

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
                dxmtHud: item.dxmtHud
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

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            let forwardChunk: @Sendable (Data) -> Void = { [weak self] data in
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.appendSessionLog(itemID: itemID, text: text)
                    for line in text.components(separatedBy: .newlines) where !line.isEmpty {
                        self.hudManager.ingestLogLine(line)
                    }
                }
            }

            outPipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; return }
                forwardChunk(d)
            }
            errPipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; return }
                forwardChunk(d)
            }

            proc.terminationHandler = { [weak self] p in
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                let remOut = outPipe.fileHandleForReading.readDataToEndOfFile()
                let remErr = errPipe.fileHandleForReading.readDataToEndOfFile()
                let code = p.terminationStatus
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let s = String(data: remOut, encoding: .utf8), !s.isEmpty {
                        self.appendSessionLog(itemID: itemID, text: s)
                    }
                    if let s = String(data: remErr, encoding: .utf8), !s.isEmpty {
                        self.appendSessionLog(itemID: itemID, text: s)
                    }
                    self.flushSessionLogDecoder(itemID: itemID)
                    self.appendSessionLog(itemID: itemID, text: "\n[Process exited with code \(code)]\n")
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
                await MainActor.run {
                    self.sessionProcesses[itemID] = proc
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
        if FileManager.default.fileExists(atPath: steamExe) {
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
