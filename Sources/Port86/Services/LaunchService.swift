import AppKit
import Foundation
import Port86Kit

// MARK: - App Launch, Session Logging & Shortcut Domain Service

@MainActor
extension BackendService {
    func appendConsole(_ line: String) {
        if !line.isEmpty, let operationID = operations.active.last?.id {
            operations.appendLog(id: operationID, text: line)
        }
    }

    func shellQuoteForLog(_ value: String) -> String {
        if value.isEmpty { return "''" }
        return "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    func appendLiveLog(_ text: String) {
        if !text.isEmpty {
            liveLog += text
            liveLog = LogBuffer.clampedTail(
                liveLog,
                limit: 65_536,
                keeping: 49_152
            )
            if let installerOperationID {
                operations.appendLog(id: installerOperationID, text: text)
            }
            inspectLogChunk(text)
        }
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
        if var session = appSessions[itemID] {
            session.log += text
            session.log = LogBuffer.clampedTail(
                session.log,
                limit: 65_536,
                keeping: 49_152
            )
            appSessions[itemID] = session
        }
        appendLiveLog(text)
    }

    func flushSessionLogDecoder(itemID: UUID) {
        guard var decoder = sessionLineDecoders.removeValue(forKey: itemID) else {
            return
        }
        appendVisibleSessionLines(itemID: itemID, lines: decoder.finish())
    }

    func clearLog(for sessionID: UUID?) {
        if let sessionID {
            if var session = appSessions[sessionID] {
                session.log = ""
                appSessions[sessionID] = session
            }
        } else {
            liveLog = ""
            detectedMissingVerbs = []
            detectedLocaleEmulatorHint = false
        }
    }

    func dismissFinishedSession(_ id: UUID) {
        guard appSessions[id]?.isRunning != true else { return }
        appSessions.removeValue(forKey: id)
        sessionLineDecoders.removeValue(forKey: id)
        sessionOrder.removeAll { $0 == id }
        if activeLogFilterID == id {
            activeLogFilterID = nil
        }
    }

    func inspectLogChunk(_ text: String) {
        if text.contains("LepCreateProcess") || text.localizedCaseInsensitiveContains("0xC0000142") {
            detectedLocaleEmulatorHint = true
        }
        for line in text.components(separatedBy: .newlines) {
            let low = line.lowercased()
            guard low.contains("not found") || low.contains("import_dll") || low.contains("failed to load module") else {
                continue
            }
            let candidates: [(pattern: String, verb: String, label: String)] = [
                ("mfc140", "vcrun2022", "MFC / VC++ 2022"),
                ("vcruntime140", "vcrun2022", "VC++ 2022 Runtime"),
                ("msvcp140", "vcrun2022", "VC++ 2022 Runtime"),
                ("concrt140", "vcrun2022", "VC++ 2022 Runtime"),
                ("vcomp140", "vcrun2022", "VC++ 2022 OpenMP"),
                ("mfc120", "vcrun2013", "VC++ 2013 Runtime"),
                ("msvcr120", "vcrun2013", "VC++ 2013 Runtime"),
                ("msvcp120", "vcrun2013", "VC++ 2013 Runtime"),
                ("mfc100", "vcrun2010", "VC++ 2010 Runtime"),
                ("msvcr100", "vcrun2010", "VC++ 2010 Runtime"),
                ("d3dcompiler_47", "d3dcompiler_47", "D3DCompiler 47"),
                ("d3dcompiler_43", "d3dcompiler_43", "D3DCompiler 43"),
                ("d3dx9_", "d3dcompiler_43", "DirectX 9 Runtime"),
                ("d3dx10_", "d3dcompiler_43", "DirectX 10 Runtime"),
                ("d3dx11_", "d3dcompiler_43", "DirectX 11 Runtime"),
                ("riched20", "riched20", "RichEdit 2.0"),
                ("riched32", "riched20", "RichEdit 2.0"),
                ("gdiplus", "gdiplus", "GDI+ Graphics"),
                ("mscoree", "dotnet48", ".NET Framework 4.8"),
            ]
            for c in candidates where low.contains(c.pattern) {
                if !detectedMissingVerbs.contains(where: { $0.verb == c.verb }) {
                    detectedMissingVerbs.append(MissingDllSuggestion(dllName: c.pattern, verb: c.verb, reason: c.label))
                }
            }
        }
    }


    func optionArguments(from opts: BottleOptions, includeClearDirs: Bool) -> [String] {
        var args: [String] = []
        args.append(opts.hud ? "--hud" : "--no-hud")
        args.append(opts.extendedHud ? "--extended-hud" : "--no-extended-hud")
        args.append(opts.metalfx ? "--metalfx" : "--no-metalfx")
        if opts.metalfxSpatial {
            let clamped = max(1.0, min(4.0, opts.metalfxSpatialFactor))
            args.append("--metalfx-spatial=\(String(format: "%.2f", clamped))")
        } else {
            args.append("--no-metalfx-spatial")
        }
        args.append(opts.msync ? "--msync" : "--no-msync")
        args.append(opts.esync ? "--esync" : "--no-esync")
        args.append(opts.dxrEnabled ? "--dxr" : "--no-dxr")
        args.append(opts.gpuErrors ? "--gpu-errors" : "--no-gpu-errors")
        args.append(opts.debugMetal ? "--debug-metal" : "--no-debug-metal")
        if includeClearDirs {
            args.append(opts.nativeVcruntime ? "--native-vcruntime" : "--no-native-vcruntime")
        }

        let cdir = opts.cacheDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cdir.isEmpty {
            args += ["--cache-dir", cdir]
        } else if includeClearDirs {
            args.append("--clear-cache-dir")
        }

        let ldir = opts.logDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ldir.isEmpty {
            args += ["--log-dir", ldir]
        } else if includeClearDirs {
            args.append("--clear-log-dir")
        }
        return args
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
                if inQuote == nil, (nextChar == "\"" || nextChar == "'") {
                    cur.append(nextChar!)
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

    func buildRunArguments(item: LibraryItem, dryRun: Bool) -> [String]? {
        let exe = item.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !exe.isEmpty else {
            lastError = "Executable path is empty."
            return nil
        }

        var args = ["run"]
        switch item.runnerMode {
        case .crossoverBottle:
            guard !item.selectedBottle.isEmpty else {
                lastError = "No CrossOver bottle selected."
                return nil
            }
            args += ["--crossover", item.selectedBottle]
        case .customWine:
            guard !item.winePrefix.isEmpty else {
                lastError = "Target Wine prefix is required."
                return nil
            }
            guard FileManager.default.fileExists(atPath: item.winePrefix) else {
                lastError = "目标 Wine 容器目录不存在：\(item.winePrefix)"
                return nil
            }
            if !item.wineRoot.isEmpty && item.wineRoot != "auto" && !FileManager.default.fileExists(atPath: item.wineRoot) {
                lastError = "指定的 Wine 引擎目录不存在：\(item.wineRoot)"
                return nil
            }
            args += ["--wine", item.wineRoot.isEmpty ? "auto" : item.wineRoot, "--prefix", item.winePrefix]
        }

        let backendResolution = backendResolution(for: item)
        if let warning = backendResolution.warning {
            lastError = warning
            return nil
        }
        let effectiveBackend = GraphicsBackend(rawValue: backendResolution.effective.rawValue) ?? .d3dmetal

        args += ["--backend", effectiveBackend.rawValue]
        let cwd = item.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cwd.isEmpty {
            args += ["--cwd", cwd]
        }
        let loc = item.locale.trimmingCharacters(in: .whitespacesAndNewlines)
        if !loc.isEmpty {
            args += ["--locale", loc]
        }
        var effectiveOverrides = item.dllOverrides
        if effectiveBackend == .wineNative {
            for def in WineLaunchEnvironment.wineModeDefaultOverrides {
                let exists = effectiveOverrides.keys.contains { $0.lowercased() == def.dll.lowercased() }
                if !exists {
                    effectiveOverrides[def.dll] = def.mode
                }
            }
        } else if effectiveBackend == .accelvk {
            for def in WineLaunchEnvironment.accelVKModeDefaultOverrides {
                let exists = effectiveOverrides.keys.contains { $0.lowercased() == def.dll.lowercased() }
                if !exists {
                    effectiveOverrides[def.dll] = def.mode
                }
            }
        }
        for key in effectiveOverrides.keys.sorted() {
            if let mode = effectiveOverrides[key], !key.isEmpty {
                args += ["--dll-override", "\(key)=\(mode)"]
            }
        }
        if item.virtualDesktopEnabled {
            let res = item.virtualDesktopResolution.trimmingCharacters(in: .whitespacesAndNewlines)
            if !res.isEmpty {
                args += ["--virtual-desktop", res]
            }
        }
        var mergedEnv = item.customEnv
        if effectiveBackend == .dxvk {
            if mergedEnv["MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS"] == nil {
                mergedEnv["MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS"] = item.dxvkDisableMetalArgBuffers ? "0" : "1"
            }
            let hud = item.dxvkHud.trimmingCharacters(in: .whitespacesAndNewlines)
            if !hud.isEmpty && mergedEnv["DXVK_HUD"] == nil {
                mergedEnv["DXVK_HUD"] = hud
            }
            if item.dxvkFrameRate > 0 && mergedEnv["DXVK_FRAME_RATE"] == nil {
                mergedEnv["DXVK_FRAME_RATE"] = "\(item.dxvkFrameRate)"
            }
        } else if effectiveBackend == .dxmt {
            if item.dxmtHud && mergedEnv["DXMT_HUD"] == nil {
                mergedEnv["DXMT_HUD"] = "1"
            }
        }
        for key in mergedEnv.keys.sorted() {
            if let val = mergedEnv[key], !key.isEmpty {
                args += ["--env", "\(key)=\(val)"]
            }
        }

        if dryRun { args.append("--dry-run") }
        var effectiveOpts = item.options
        if effectiveBackend == .dxmt && item.dxmtHud {
            effectiveOpts.hud = true
        }
        if item.noCache { effectiveOpts.cacheDir = "" }
        args.append(contentsOf: optionArguments(from: effectiveOpts, includeClearDirs: false))
        if item.noCache { args.append("--no-cache") }
        if item.profile { args.append("--profile") }
        args.append("--")
        args.append(exe)
        let prefixSummary = prefixes.first(where: { $0.path == item.winePrefix })
        var effectiveArgs = ChromiumCompatibility.mergeLaunchArguments(
            mode: item.chromiumCompatMode,
            existingArgs: splitShellArgs(item.arguments)
        )
        effectiveArgs = SteamCompat.mergeSteamLaunchArguments(
            exePath: exe,
            existingArgs: effectiveArgs,
            antiFlickerEnabled: globalSteamAntiFlicker && item.steamAntiFlicker,
            retinaEnabled: prefixSummary?.retinaMode ?? false,
            prefixDPI: prefixSummary?.dpi ?? 96
        )
        args.append(contentsOf: effectiveArgs)
        return args
    }

    func launchLibraryItem(_ item: LibraryItem, store: LibraryStore) {
        guard !isItemRunning(item.id) else { return }
        let resolution = backendResolution(for: item)
        let effectiveBackend = GraphicsBackend(rawValue: resolution.effective.rawValue) ?? item.graphicsBackend

        // Use pure-Swift direct Wine launcher for standalone Wine containers whenever:
        // - backend is `.accelvk` (isolated CoW runtime + RADV ICD)
        // - backend is `.wineNative` (forced builtin overrides + WineD3D GL, zero MoltenVK/DXVK hijack)
        // - or `gptk-x86` CLI is absent (standalone decoupled mode)
        if item.runnerMode == .customWine && (effectiveBackend == .accelvk || effectiveBackend == .wineNative || cliScriptPath.isEmpty) {
            launchDirectWineItem(item, store: store, effectiveBackend: effectiveBackend)
            return
        }

        guard !cliScriptPath.isEmpty else {
            lastError = "CrossOver 容器启动需要 D3DMetal-x86 CLI，可在「设置 → 图形转译层」一键下载安装。"
            return
        }
        guard let args = buildRunArguments(item: item, dryRun: false) else { return }

        lastError = nil
        detectedMissingVerbs = []
        detectedLocaleEmulatorHint = false

        let itemID = item.id
        let preCmd = item.preLaunchCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let header = "$ gptk-x86 " + args.joined(separator: " ") + "\n"
        appSessions[itemID] = AppRunSession(
            id: itemID,
            title: item.title,
            isRunning: true,
            startedAt: Date(),
            endedAt: nil,
            exitCode: nil,
            log: header
        )
        sessionOrder.removeAll { $0 == itemID }
        sessionOrder.insert(itemID, at: 0)
        activeLogFilterID = itemID
        appendLiveLog("\n=== [\(item.title)] ===\n\(header)")
        lastLaunchedItem = item
        store.markLaunched(id: itemID)
        hudManager.sessionStarted(id: itemID, override: item.hudOverride)

        if preCmd.isEmpty {
            spawnWineProcess(itemID: itemID, args: args)
        } else {
            appendSessionLog(itemID: itemID, text: "[pre-launch] \(preCmd)\n")
            let cliEnv = buildCLIEnvironment()
            Task { @MainActor in
                let preRes = await runPreLaunchCommand(preCmd, env: cliEnv, itemID: itemID)
                if preRes.exitCode != 0 {
                    self.appendSessionLog(itemID: itemID, text: "\n[pre-launch exited with code \(preRes.exitCode)]\n")
                    if var s = self.appSessions[itemID] {
                        s.isRunning = false
                        s.endedAt = Date()
                        s.exitCode = preRes.exitCode
                        self.appSessions[itemID] = s
                    }
                    self.lastError = "Pre-launch command failed (exit \(preRes.exitCode))."
                    return
                }
                guard self.appSessions[itemID]?.isRunning == true else { return }
                self.spawnWineProcess(itemID: itemID, args: args)
            }
        }
    }

    func runPreLaunchCommand(_ command: String, env: [String: String], itemID: UUID) async -> CLIResult {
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
                    cont.resume(returning: CLIResult(exitCode: terminated.terminationStatus, stdout: res.outStr, stderr: res.errStr))
                }
            }
            do {
                try proc.run()
                self.sessionProcesses[itemID] = proc
            } catch {
                if state.claimResume() {
                    cont.resume(returning: CLIResult(exitCode: 127, stdout: "", stderr: error.localizedDescription))
                }
            }
        }
    }

    func spawnWineProcess(itemID: UUID, args: [String]) {
        let proc = Process()
        proc.executableURL = BackendService.resolvedPython3URL()
        proc.arguments = [cliScriptPath] + args
        proc.environment = buildCLIEnvironment()
        proc.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            if let text = String(data: data, encoding: .utf8) {
                DispatchQueue.main.async { self?.appendSessionLog(itemID: itemID, text: text) }
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            if let text = String(data: data, encoding: .utf8) {
                DispatchQueue.main.async { self?.appendSessionLog(itemID: itemID, text: text) }
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.flushSessionLogDecoder(itemID: itemID)
                self.appendSessionLog(itemID: itemID, text: "\n[process exited with code \(terminated.terminationStatus)]\n")
                if var session = self.appSessions[itemID] {
                    session.isRunning = false
                    session.endedAt = Date()
                    session.exitCode = terminated.terminationStatus
                    self.appSessions[itemID] = session
                }
                self.sessionProcesses.removeValue(forKey: itemID)
                self.hudManager.sessionEnded(id: itemID)
            }
        }

        do {
            try proc.run()
            sessionProcesses[itemID] = proc
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            if var session = appSessions[itemID] {
                session.isRunning = false
                session.endedAt = Date()
                session.exitCode = 127
                appSessions[itemID] = session
            }
            sessionProcesses.removeValue(forKey: itemID)
            lastError = error.localizedDescription
            appendSessionLog(itemID: itemID, text: "Launch error: \(error.localizedDescription)\n")
            hudManager.sessionEnded(id: itemID)
        }
    }

    func forceStopLibraryItem(_ item: LibraryItem?, killWineserver: Bool = false) async {
        let targetID = item?.id
        if let targetID, let proc = sessionProcesses[targetID] {
            let pid = proc.processIdentifier
            if pid > 0 {
                _ = await runExecutableDirect(path: "/usr/bin/pkill", arguments: ["-TERM", "-P", "\(pid)"])
            }
            proc.terminate()
            if var session = appSessions[targetID] {
                session.isRunning = false
                session.endedAt = Date()
                appSessions[targetID] = session
            }
            sessionProcesses.removeValue(forKey: targetID)
            hudManager.sessionEnded(id: targetID)
        } else if item == nil {
            for (sid, proc) in sessionProcesses {
                let pid = proc.processIdentifier
                if pid > 0 {
                    _ = await runExecutableDirect(path: "/usr/bin/pkill", arguments: ["-TERM", "-P", "\(pid)"])
                }
                proc.terminate()
                if var session = appSessions[sid] {
                    session.isRunning = false
                    session.endedAt = Date()
                    appSessions[sid] = session
                }
                hudManager.sessionEnded(id: sid)
            }
            sessionProcesses.removeAll()
        }

        if killWineserver, let item {
            switch item.runnerMode {
            case .crossoverBottle:
                await launchPrefixTool(prefixPath: nil, wineRoot: nil, crossoverBottle: item.selectedBottle, tool: "kill")
            case .customWine:
                await launchPrefixTool(prefixPath: item.winePrefix, wineRoot: item.wineRoot, crossoverBottle: nil, tool: "kill")
            }
        }
    }

    func shellQuote(_ arg: String) -> String {
        if arg.isEmpty { return "''" }
        return "'" + arg.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    func exportAppShortcut(for item: LibraryItem, destinationAppURL: URL) async -> Result<URL, Error> {
        guard let args = buildRunArguments(item: item, dryRun: false) else {
            return .failure(NSError(domain: "Port86Export", code: 1, userInfo: [NSLocalizedDescriptionKey: lastError ?? "Invalid app configuration."]))
        }
        let fm = FileManager.default
        let targetURL = destinationAppURL.pathExtension.lowercased() == "app"
            ? destinationAppURL
            : destinationAppURL.appendingPathExtension("app")
        let contentsURL = targetURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        let resURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)

        do {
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
            let bundleTitle = cleanTitle.isEmpty ? "Port86App" : cleanTitle
            let plist: [String: Any] = [
                "CFBundleDevelopmentRegion": "en",
                "CFBundleExecutable": "launcher",
                "CFBundleIconFile": "AppIcon",
                "CFBundleIdentifier": "com.tesget512.port86.shortcut.\(shortID)",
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

            let bundledCLI = "/Applications/Port86.app/Contents/Resources/bin/gptk-x86"
            let bundledRuntime = "/Applications/Port86.app/Contents/Resources/runtime"
            let cliFallback = cliScriptPath
            let runtimeFallback = resolvedRuntimePath
            let preCmd = item.preLaunchCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            let preLine = preCmd.isEmpty ? "" : "/bin/zsh -lc \(shellQuote(preCmd)) || exit $?\n"
            let argString = args.map(shellQuote).joined(separator: " ")

            let script = """
            #!/bin/zsh
            set -e
            export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"
            CLI=""
            for cand in \(shellQuote(bundledCLI)) \(shellQuote(cliFallback)) "/usr/local/bin/gptk-x86" "/opt/homebrew/bin/gptk-x86"; do
              if [ -n "$cand" ] && [ -x "$cand" ]; then
                CLI="$cand"
                break
              fi
            done
            if [ -z "$CLI" ]; then
              /usr/bin/osascript -e 'display alert "Port86 快捷方式错误" message "未找到 gptk-x86 CLI。请确认 Port86.app 位于 /Applications/Port86.app。" as critical'
              exit 1
            fi
            for rt in \(shellQuote(bundledRuntime)) \(shellQuote(runtimeFallback)); do
              if [ -n "$rt" ] && [ -d "$rt/x86_64-windows" ]; then
                export GPTK_X86_RUNTIME_DIR="$rt"
                break
              fi
            done
            \(preLine)exec /usr/bin/python3 "$CLI" \(argString)
            """
            let launcherURL = macOSURL.appendingPathComponent("launcher")
            try script.write(to: launcherURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcherURL.path)

            let icnsDest = resURL.appendingPathComponent("AppIcon.icns")
            await generateIcnsIcon(fromPath: item.iconPath, to: icnsDest)
            if !fm.fileExists(atPath: icnsDest.path),
               let appIcon = Bundle.main.resourceURL?.appendingPathComponent("AppIcon.icns"),
               fm.fileExists(atPath: appIcon.path) {
                try? fm.copyItem(at: appIcon, to: icnsDest)
            }

            _ = await runExecutableDirect(path: "/usr/bin/codesign", arguments: ["--force", "--deep", "-s", "-", targetURL.path])
            return .success(targetURL)
        } catch {
            return .failure(error)
        }
    }

    func generateIcnsIcon(fromPath rawPath: String, to icnsURL: URL) async {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let fm = FileManager.default
        guard !trimmed.isEmpty, fm.fileExists(atPath: trimmed) else { return }
        if trimmed.lowercased().hasSuffix(".icns") {
            try? fm.copyItem(atPath: trimmed, toPath: icnsURL.path)
            return
        }
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("port86-iconset-\(UUID().uuidString)", isDirectory: true)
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

        // Also check symlinked folders under drive_c/Port86Apps/<name>
        let port86Apps = driveC.appendingPathComponent("Port86Apps", isDirectory: true)
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: port86Apps,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries {
                let targetResolved = entry.resolvingSymlinksInPath().path
                if let rel = relativePath(of: resHost, inside: targetResolved) {
                    let baseWin = "C:\\Port86Apps\\\(entry.lastPathComponent)"
                    if rel.isEmpty {
                        return baseWin
                    }
                    return baseWin + "\\" + rel.replacingOccurrences(of: "/", with: "\\")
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

    func itemHealthIssue(_ item: LibraryItem) -> LibraryItemIssue? {
        let fm = FileManager.default
        switch item.runnerMode {
        case .customWine:
            if item.winePrefix.isEmpty || !fm.fileExists(atPath: item.winePrefix) {
                return .missingPrefix
            }
        case .crossoverBottle:
            if let bottles = bottlesResponse?.bottles,
               !bottles.contains(where: { $0.bottle == item.selectedBottle }) {
                return .missingBottle
            }
        }
        if resolveHostPathStrict(forPath: item.exePath, item: item) == nil {
            return .missingExecutable
        }
        return nil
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
}
