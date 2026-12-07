import AppKit
import Foundation
import Port86Kit

// MARK: - Container & Prefix Domain Service

@MainActor
extension BackendService {
    func refreshBottles() async {
        let supportDir = port86SupportDir
        let runtimePath = resolvedRuntimePath

        if !cliScriptPath.isEmpty {
            let res = await runCLI(arguments: ["bottles", "--json"])
            if res.exitCode == 0,
               let data = res.stdout.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(BottlesResponse.self, from: data) {
                bottlesResponse = decoded
                bottlesState = .ready(decoded)
                if let dir = decoded.runtime.runtimeDir, !dir.isEmpty {
                    resolvedRuntimePath = dir
                }
                if selectedBottleName.isEmpty || !decoded.bottles.contains(where: { $0.bottle == selectedBottleName }) {
                    if let first = decoded.bottles.first { selectBottle(first) }
                } else if let current = decoded.bottles.first(where: { $0.bottle == selectedBottleName }) {
                    editedOptions = current.options
                }
                return
            }
        }

        let native = await Task.detached(priority: .utility) { () -> BottlesResponse in
            let engines = Self.scanWineEnginesNative(supportDir: supportDir)
            let (cxInfo, bottlesDir, bottles) = Self.scanCrossOverInfoNative()
            let rtOK = !runtimePath.isEmpty
            let rt = RuntimeSummary(ok: rtOK, runtimeDir: rtOK ? runtimePath : nil, error: nil, missing: nil, badArch: nil)
            return BottlesResponse(
                toolVersion: "Port86 Native",
                airconvVersion: 137,
                bottlesDir: bottlesDir,
                crossover: cxInfo,
                wineEngines: engines,
                runtime: rt,
                bottles: bottles
            )
        }.value
        bottlesResponse = native
        bottlesState = .ready(native)
        if selectedBottleName.isEmpty || !native.bottles.contains(where: { $0.bottle == selectedBottleName }) {
            if let first = native.bottles.first { selectBottle(first) }
        } else if let current = native.bottles.first(where: { $0.bottle == selectedBottleName }) {
            editedOptions = current.options
        }
    }

    func selectBottle(_ info: BottleInfo) {
        selectedBottleName = info.bottle
        editedOptions = info.options
    }

    func refreshPrefixes(extraPrefixes: [String] = []) async {
        let nonEmptyExtra = extraPrefixes.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let supportDir = port86SupportDir
        let native = await Task.detached(priority: .utility) {
            Self.scanPrefixesNative(supportDir: supportDir, extraPrefixes: nonEmptyExtra)
        }.value
        prefixesDir = native.prefixesDir
        prefixes = native.prefixes
        prefixesState = .ready(native.prefixes)
        if selectedPrefixPath.isEmpty || !native.prefixes.contains(where: { $0.path == selectedPrefixPath }) {
            selectedPrefixPath = native.prefixes.first?.path ?? ""
        }
    }


    func createPrefix(
        name: String,
        wineRoot: String,
        cjkFonts: Bool,
        fontMode: String = "noto",
        fontSmooth: String = "rgb",
        dpi: Int,
        preset: String,
        noWinetricks: Bool = false,
        retinaMode: Bool? = nil
    ) async -> PrefixSummary? {
        let defaultRetina = retinaMode ?? ((NSScreen.main?.backingScaleFactor ?? 1.0) >= 2.0)
        let effectiveDPI = (defaultRetina && dpi <= 96) ? 144 : dpi

        if cliScriptPath.isEmpty {
            return await createPrefixNative(
                name: name,
                wineRoot: wineRoot,
                dpi: effectiveDPI,
                retinaMode: defaultRetina
            )
        }

        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            lastError = "Prefix name is required."
            return nil
        }
        guard !wineRoot.isEmpty || !detectedWineEngines.isEmpty else {
            lastError = "No standalone Wine engine installed. Download open-source WineCX or import a Wine engine first."
            return nil
        }

        let safeFolder = cleanName.replacingOccurrences(of: "/", with: "_")
        let targetPath = defaultPrefixesRoot.appendingPathComponent(safeFolder).path

        lastError = nil
        var args = [
            "prefix", "init",
            "--prefix", targetPath,
            "--wine", wineRoot.isEmpty ? "auto" : wineRoot,
            "--name", cleanName,
            "--font-mode", fontMode,
            "--smooth", fontSmooth,
            "--dpi", "\(effectiveDPI)",
            "--preset", preset,
            "--json",
        ]
        if cjkFonts { args.append("--cjk-fonts") }
        if noWinetricks { args.append("--no-winetricks") }
        appendConsole("$ gptk-x86 " + args.joined(separator: " "))

        let res = await runCLIStreaming(
            arguments: args,
            operation: OperationRequest(
                kind: .containerInit,
                title: "创建容器 \(cleanName)",
                cancellable: true
            )
        )
        if operations.operations.last?.status == .cancelled {
            lastError = nil
            return nil
        }
        if res.exitCode != 0 {
            lastError = res.stderr.isEmpty ? res.stdout : res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return nil
        }
        if defaultRetina {
            _ = await applyRetinaAndDPINative(
                prefixPath: targetPath,
                wineRoot: wineRoot.isEmpty ? preferredWineRoot : wineRoot,
                retinaEnabled: true,
                dpi: effectiveDPI
            )
        }
        await refreshPrefixes()
        selectedPrefixPath = targetPath
        await refreshPrefixFonts(prefixPath: targetPath)
        return prefixes.first(where: { $0.path == targetPath })
    }

    func applyCJKFonts(
        prefixPath: String?,
        wineRoot: String?,
        crossoverBottle: String?,
        mode: String = "noto",
        smooth: String? = nil,
        dpi: Int? = nil
    ) async -> Bool {
        lastError = nil
        var args = ["prefix", "cjk-fonts", "--mode", mode, "--json"]
        if let crossoverBottle, !crossoverBottle.isEmpty {
            args += ["--crossover", crossoverBottle]
        } else if let prefixPath, !prefixPath.isEmpty {
            args += ["--prefix", prefixPath]
            if let wineRoot, !wineRoot.isEmpty {
                args += ["--wine", wineRoot]
            }
        } else {
            return false
        }
        if let smooth, !smooth.isEmpty {
            args += ["--smooth", smooth]
        }
        if let dpi {
            args += ["--dpi", "\(dpi)"]
        }
        appendConsole("$ gptk-x86 " + args.joined(separator: " "))
        let res = await runCLIStreaming(
            arguments: args,
            operation: OperationRequest(
                kind: .fontSetup,
                title: mode == "galgame-cn"
                    ? "应用汉化视觉小说强覆写 (Galgame-CN)"
                    : (mode == "noto" ? "应用开源中/日文字库" : "更新字体映射"),
                cancellable: true
            )
        )
        if res.exitCode != 0 {
            lastError = res.stderr.isEmpty ? res.stdout : res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        await refreshPrefixes()
        if let prefixPath, !prefixPath.isEmpty, prefixPath == selectedPrefixPath {
            await refreshPrefixFonts(prefixPath: prefixPath)
        }
        return res.exitCode == 0
    }

    func applyFontSmooth(
        prefixPath: String?,
        wineRoot: String?,
        crossoverBottle: String?,
        mode: String
    ) async -> Bool {
        lastError = nil
        var args = ["prefix", "font-smooth", "--mode", mode, "--json"]
        if let crossoverBottle, !crossoverBottle.isEmpty {
            args += ["--crossover", crossoverBottle]
        } else if let prefixPath, !prefixPath.isEmpty {
            args += ["--prefix", prefixPath]
            if let wineRoot, !wineRoot.isEmpty {
                args += ["--wine", wineRoot]
            }
        } else {
            return false
        }
        appendConsole("$ gptk-x86 " + args.joined(separator: " "))
        let res = await runCLIStreaming(
            arguments: args,
            operation: OperationRequest(
                kind: .fontSetup,
                title: "配置字体平滑",
                cancellable: true
            )
        )
        if res.exitCode != 0 {
            lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        await refreshPrefixes()
        return res.exitCode == 0
    }

    func cleanConflictingFonts(
        prefixPath: String,
        wineRoot: String?
    ) async -> Bool {
        lastError = nil
        var args = ["prefix", "fonts", "--prefix", prefixPath, "--clean-conflicts", "--json"]
        if let wineRoot, !wineRoot.isEmpty {
            args += ["--wine", wineRoot]
        }
        appendConsole("$ gptk-x86 " + args.joined(separator: " "))
        let res = await runCLIStreaming(
            arguments: args,
            operation: OperationRequest(
                kind: .fontSetup,
                title: "清理冲突字库",
                cancellable: true
            )
        )
        if res.exitCode != 0 {
            lastError = res.stderr.isEmpty ? res.stdout : res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        await refreshPrefixes()
        if prefixPath == selectedPrefixPath {
            await refreshPrefixFonts(prefixPath: prefixPath)
        }
        return res.exitCode == 0
    }

    func importWindowsFontsDirectory(
        prefixPath: String?,
        wineRoot: String?,
        crossoverBottle: String?,
        directoryURL: URL,
        smooth: String? = nil
    ) async -> Bool {
        lastError = nil
        var args = ["prefix", "fonts", "--import-windows-dir", directoryURL.path, "--json"]
        if let crossoverBottle, !crossoverBottle.isEmpty {
            args += ["--crossover", crossoverBottle]
        } else if let prefixPath, !prefixPath.isEmpty {
            args += ["--prefix", prefixPath]
            if let wineRoot, !wineRoot.isEmpty {
                args += ["--wine", wineRoot]
            }
        } else {
            return false
        }
        if let smooth, !smooth.isEmpty {
            args += ["--smooth", smooth]
        }
        appendConsole("$ gptk-x86 " + args.joined(separator: " "))
        let res = await runCLIStreaming(
            arguments: args,
            operation: OperationRequest(
                kind: .fontSetup,
                title: "导入 Windows 字体",
                cancellable: true
            )
        )
        if res.exitCode != 0 {
            lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let data = res.stdout.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(PrefixFontsResponse.self, from: data) {
            selectedPrefixFonts = decoded.fonts
        }
        await refreshPrefixes()
        return res.exitCode == 0
    }

    func refreshPrefixFonts(prefixPath: String?, crossoverBottle: String? = nil) async {
        var args = ["prefix", "fonts", "--list", "--json"]
        if let crossoverBottle, !crossoverBottle.isEmpty {
            args += ["--crossover", crossoverBottle]
        } else if let prefixPath, !prefixPath.isEmpty {
            args += ["--prefix", prefixPath]
        } else {
            selectedPrefixFonts = []
            return
        }
        let res = await runCLI(arguments: args)
        guard res.exitCode == 0, let data = res.stdout.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(PrefixFontsResponse.self, from: data) else {
            return
        }
        selectedPrefixFonts = decoded.fonts
    }

    func addCustomFonts(prefixPath: String?, crossoverBottle: String? = nil, urls: [URL]) async -> Bool {
        guard !urls.isEmpty else { return false }
        lastError = nil
        var validURLs: [URL] = []
        var invalidReasons: [String] = []
        for url in urls {
            switch FontCatalog.validateFontFile(at: url) {
            case .valid:
                validURLs.append(url)
            case .invalid(let reason):
                invalidReasons.append(reason)
            }
        }
        if validURLs.isEmpty {
            lastError = invalidReasons.joined(separator: "; ")
            appendConsole("[fonts] validation failed: \(lastError ?? "")")
            return false
        }
        if !invalidReasons.isEmpty {
            appendConsole("[fonts] skipped invalid font(s): \(invalidReasons.joined(separator: "; "))")
        }
        var args = ["prefix", "fonts", "--json"]
        if let crossoverBottle, !crossoverBottle.isEmpty {
            args += ["--crossover", crossoverBottle]
        } else if let prefixPath, !prefixPath.isEmpty {
            args += ["--prefix", prefixPath]
        } else {
            return false
        }
        args.append("--add")
        args.append(contentsOf: validURLs.map(\.path))
        appendConsole("$ gptk-x86 " + args.joined(separator: " "))
        let res = await runCLIStreaming(
            arguments: args,
            operation: OperationRequest(
                kind: .fontSetup,
                title: "导入自定义字体",
                cancellable: true
            )
        )
        if res.exitCode != 0 {
            lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let data = res.stdout.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(PrefixFontsResponse.self, from: data) {
            selectedPrefixFonts = decoded.fonts
        }
        await refreshPrefixes()
        return res.exitCode == 0
    }

    func refreshContainerTemplates() async {
        if !cliScriptPath.isEmpty {
            let res = await runCLI(arguments: ["prefix", "template", "--json"])
            if res.exitCode == 0,
               let data = res.stdout.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let templates = json["templates"] as? [[String: Any]] {
                containerTemplateCount = templates.filter { ($0["ready"] as? Bool) == true }.count
                return
            }
        }
        let templatesRoot = port86SupportDir.appendingPathComponent("Templates", isDirectory: true)
        let count = await Task.detached(priority: .utility) {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: templatesRoot.path)) ?? []
            return entries.filter { !$0.hasPrefix(".") }.count
        }.value
        containerTemplateCount = count
    }

    func cleanContainerTemplates() async -> Int {
        let supportDir = port86SupportDir
        let removed = await Task.detached(priority: .utility) {
            (try? WineRegistryEditor.cleanTemplates(supportDir: supportDir)) ?? 0
        }.value
        containerTemplateCount = 0
        return removed
    }

    func removeCustomFont(prefixPath: String?, crossoverBottle: String? = nil, filename: String) async -> Bool {
        lastError = nil
        var args = ["prefix", "fonts", "--json"]
        if let crossoverBottle, !crossoverBottle.isEmpty {
            args += ["--crossover", crossoverBottle]
        } else if let prefixPath, !prefixPath.isEmpty {
            args += ["--prefix", prefixPath]
        } else {
            return false
        }
        args += ["--remove", filename]
        appendConsole("$ gptk-x86 " + args.joined(separator: " "))
        let res = await runCLIStreaming(
            arguments: args,
            operation: OperationRequest(
                kind: .fontSetup,
                title: "移除自定义字体",
                cancellable: true
            )
        )
        if res.exitCode != 0 {
            lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let data = res.stdout.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(PrefixFontsResponse.self, from: data) {
            selectedPrefixFonts = decoded.fonts
        }
        await refreshPrefixes()
        return res.exitCode == 0
    }

    func applyDPI(prefixPath: String?, wineRoot: String?, crossoverBottle: String?, dpi: Int) async -> Bool {
        lastError = nil
        _ = wineRoot
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: crossoverBottle) else {
            lastError = "A Wine container or CrossOver bottle is required."
            return false
        }
        let operationID = operations.start(
            kind: .containerConfig,
            title: "设置容器 DPI",
            phase: "写入注册表 LogPixels…",
            detail: "DPI \(dpi)",
            cancellable: false
        )
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                try WineRegistryEditor.applyDPI(prefixPath: targetRoot, dpi: dpi)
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
            let ureg = (try? String(contentsOf: URL(fileURLWithPath: targetRoot).appendingPathComponent("user.reg"), encoding: .utf8)) ?? ""
            currentDPI = Self.parseRegLogPixels(ureg) ?? 96
        }
        let targetDPI: Int
        if enabled {
            targetDPI = currentDPI <= 96 ? 144 : currentDPI
        } else {
            targetDPI = currentDPI == 144 ? 96 : currentDPI
        }
        return await applyRetinaAndDPINative(
            prefixPath: targetRoot,
            wineRoot: wineRoot,
            retinaEnabled: enabled,
            dpi: targetDPI
        )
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
                let spec = try WineRegistryEditor.applyWinver(prefixPath: targetRoot, version: version)
                let sysReg = URL(fileURLWithPath: targetRoot).appendingPathComponent("system.reg").path
                if !isCrossOver, let engine, FileManager.default.fileExists(atPath: sysReg) {
                    let env = Self.prepareMoltenVKFreeWineEnvironmentSync(
                        engine: engine,
                        prefixPath: targetRoot,
                        supportDir: supportDir,
                        userDLLOverrides: ["mscoree": "", "mshtml": ""],
                        baseEnv: ProcessInfo.processInfo.environment
                    )
                    _ = Self.runProcessSync(
                        executable: engine.runner,
                        arguments: ["wineboot", "-u"],
                        environment: env,
                        currentDirectory: targetRoot
                    )
                    let wineserver = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path
                    if FileManager.default.isExecutableFile(atPath: wineserver) {
                        _ = Self.runProcessSync(executable: wineserver, arguments: ["-w"], environment: env, currentDirectory: nil)
                    }
                    // Re-apply registry keys after wineboot -u in case wineboot reset NT version fields.
                    _ = try WineRegistryEditor.applyWinver(prefixPath: targetRoot, version: version)
                }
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

    func clonePrefix(sourcePath: String, newName: String) async -> Bool {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            lastError = "Clone name cannot be empty."
            return false
        }
        lastError = nil
        let operationID = operations.start(
            kind: .containerClone,
            title: "克隆容器 \(clean)",
            phase: "APFS CoW 复制",
            cancellable: false
        )
        let args = ["prefix", "clone", "--source", sourcePath, "--name", clean, "--json"]
        appendConsole("$ gptk-x86 " + args.joined(separator: " "))
        let res = await runCLI(arguments: args)
        if !res.stdout.isEmpty { appendConsole(res.stdout) }
        if !res.stderr.isEmpty { appendConsole(res.stderr) }
        var clonedDest: String?
        if res.exitCode == 0,
           let data = res.stdout.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(PrefixCloneResponse.self, from: data) {
            clonedDest = decoded.dest
            lastClonePerformance = ClonePerformance(
                dest: decoded.dest,
                cowUsed: decoded.cowUsed,
                elapsedMs: decoded.elapsedMs
            )
            operations.update(
                id: operationID,
                phase: decoded.cowUsed ? "APFS 克隆完成" : "完整复制完成",
                detail: decoded.elapsedMs.map { "耗时 \($0) ms" } ?? "",
                progress: 1
            )
            operations.complete(id: operationID)
        } else if res.exitCode != 0 {
            lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            operations.fail(
                id: operationID,
                error: lastError ?? "容器克隆失败。"
            )
        } else {
            operations.complete(id: operationID)
        }
        await refreshPrefixes()
        if let clonedDest, prefixes.contains(where: { $0.path == clonedDest }) {
            selectedPrefixPath = clonedDest
        }
        return res.exitCode == 0
    }

    func managePrefixDrives(
        prefixPath: String,
        setMapping: (letter: String, folderURL: URL)? = nil,
        removeLetter: String? = nil,
        zDrive: Bool? = nil
    ) async -> Bool {
        lastError = nil
        var args = ["prefix", "drives", "--prefix", prefixPath, "--json"]
        if let setMapping {
            args += ["--set", "\(setMapping.letter)=\(setMapping.folderURL.path)"]
        }
        if let removeLetter, !removeLetter.isEmpty {
            args += ["--remove", removeLetter]
        }
        if let zDrive {
            args += ["--z-drive", zDrive ? "on" : "off"]
        }
        appendConsole("$ gptk-x86 " + args.joined(separator: " "))
        let res = await runCLIStreaming(
            arguments: args,
            operation: OperationRequest(
                kind: .containerConfig,
                title: "更新盘符映射",
                cancellable: true
            )
        )
        if res.exitCode != 0 {
            lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        await refreshPrefixes()
        return res.exitCode == 0
    }

    func runWinetricks(prefixPath: String, wineRoot: String?, preset: String?, verbs: [String], force: Bool = false) async -> Bool {
        lastError = nil
        var operationSucceeded = false
        let operationID = operations.start(
            kind: .runtimeInstall,
            title: verbs.isEmpty ? "修复容器运行库" : "安装容器运行库",
            phase: "准备 Winetricks",
            cancellable: true
        )
        defer {
            if cancelledOperationIDs.remove(operationID) != nil {
                operations.cancel(id: operationID)
            } else if operationSucceeded {
                operations.complete(id: operationID)
            } else {
                operations.fail(
                    id: operationID,
                    error: lastError?.isEmpty == false ? lastError! : "运行库安装失败。"
                )
            }
            winetricksStepIndex = 0
            winetricksStepTotal = 0
            winetricksCurrentVerb = ""
        }

        if (preset == nil || preset?.isEmpty == true) && verbs.count > 1 {
            winetricksStepTotal = verbs.count
            for (idx, verb) in verbs.enumerated() {
                winetricksStepIndex = idx + 1
                winetricksCurrentVerb = verb
                operations.update(
                    id: operationID,
                    phase: "Winetricks \(idx + 1)/\(verbs.count)",
                    detail: verb,
                    progress: Double(idx) / Double(max(1, verbs.count))
                )
                var args = ["prefix", "winetricks", "--prefix", prefixPath, "--json"]
                if let wineRoot, !wineRoot.isEmpty {
                    args += ["--wine", wineRoot]
                }
                args += ["--verbs", verb]
                if force { args.append("--force") }
                appendConsole("$ gptk-x86 " + args.joined(separator: " "))
                let res = await runCLIStreaming(
                    arguments: args,
                    existingOperationID: operationID
                )
                if !res.stdout.isEmpty { appendConsole(res.stdout) }
                if cancelledOperationIDs.contains(operationID) {
                    lastError = nil
                    await refreshPrefixes()
                    return false
                }
                if res.exitCode != 0 {
                    if let data = res.stdout.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let missingDep = obj["missing_dependency"] as? String,
                       missingDep == "cabextract" {
                        let hint = (obj["install_hint"] as? String) ?? "brew install cabextract"
                        lastError = "Winetricks 缺少 cabextract 依赖。请在终端执行：\(hint)"
                    } else {
                        lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    await refreshPrefixes()
                    return false
                }
            }
            await refreshPrefixes()
            operationSucceeded = true
            return true
        }

        winetricksStepTotal = verbs.isEmpty ? 0 : 1
        winetricksStepIndex = verbs.isEmpty ? 0 : 1
        winetricksCurrentVerb = verbs.first ?? (preset ?? "")
        operations.update(
            id: operationID,
            phase: preset.map { "预设 \($0)" } ?? "Winetricks",
            detail: verbs.joined(separator: ", ")
        )
        var args = ["prefix", "winetricks", "--prefix", prefixPath, "--json"]
        if let wineRoot, !wineRoot.isEmpty {
            args += ["--wine", wineRoot]
        }
        if let preset, !preset.isEmpty {
            args += ["--preset", preset]
        }
        if !verbs.isEmpty {
            args.append("--verbs")
            args.append(contentsOf: verbs)
        }
        if force {
            args.append("--force")
        }
        appendConsole("$ gptk-x86 " + args.joined(separator: " "))
        let res = await runCLIStreaming(
            arguments: args,
            existingOperationID: operationID
        )
        if !res.stdout.isEmpty { appendConsole(res.stdout) }
        if cancelledOperationIDs.contains(operationID) {
            lastError = nil
            await refreshPrefixes()
            return false
        }
        if res.exitCode != 0 {
            if let data = res.stdout.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let missingDep = obj["missing_dependency"] as? String,
               missingDep == "cabextract" {
                let hint = (obj["install_hint"] as? String) ?? "brew install cabextract"
                lastError = "Winetricks 缺少 cabextract 依赖。请在终端执行：\(hint)"
            } else {
                lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        await refreshPrefixes()
        operationSucceeded = res.exitCode == 0
        return res.exitCode == 0
    }

    func applyPrefixDLLOverrides(
        prefixPath: String,
        wineRoot: String?,
        specifications: String
    ) async -> Bool {
        _ = wineRoot
        lastError = nil
        let trimmed = specifications.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let result: Result<[String: String], Error> = await Task.detached(priority: .userInitiated) {
            do {
                let applied = try WineRegistryEditor.applyDLLOverrides(
                    prefixPath: prefixPath,
                    specifications: trimmed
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

    func autoFixDetectedVerbs(for item: LibraryItem?) async {
        let verbs = Array(Set(detectedMissingVerbs.map(\.verb))).sorted()
        guard !verbs.isEmpty else { return }
        let targetPrefix = item?.winePrefix.isEmpty == false ? item?.winePrefix : (selectedPrefixPath.isEmpty ? prefixes.first?.path : selectedPrefixPath)
        guard let targetPrefix, !targetPrefix.isEmpty else {
            lastError = "No standalone Wine prefix selected for winetricks auto-fix."
            return
        }
        let wine = item?.wineRoot.isEmpty == false ? item?.wineRoot : nil
        appendLiveLog("\n[Port86] Running winetricks auto-fix: \(verbs.joined(separator: ", "))\n")
        let ok = await runWinetricks(prefixPath: targetPrefix, wineRoot: wine, preset: nil, verbs: verbs, force: false)
        if ok {
            detectedMissingVerbs.removeAll()
            appendLiveLog("[Port86] Winetricks auto-fix completed.\n")
        }
    }

    func linkGreenFolder(prefixPath: String?, crossoverBottle: String?, sourceURL: URL, customName: String? = nil) async -> LinkFolderResponse? {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: crossoverBottle) else {
            lastError = "No target prefix or CrossOver bottle selected."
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

    func scanShortcuts(prefixPath: String?, crossoverBottle: String?) async -> [DiscoveredShortcut] {
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: crossoverBottle) else {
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

    func deletePrefixDirectory(path: String) async -> Bool {
        let fm = FileManager.default
        let allowedRoot = defaultPrefixesRoot.standardizedFileURL.resolvingSymlinksInPath()
        let rawTarget = URL(fileURLWithPath: path).standardizedFileURL
        if let vals = try? rawTarget.resourceValues(forKeys: [.isSymbolicLinkKey]),
           vals.isSymbolicLink == true {
            lastError = "Refusing to delete symbolic link prefix path: \(rawTarget.path)"
            return false
        }
        let resolvedTarget = rawTarget.resolvingSymlinksInPath()
        let allowedBase = allowedRoot.path.hasSuffix("/") ? allowedRoot.path : allowedRoot.path + "/"
        guard resolvedTarget.path.hasPrefix(allowedBase),
              resolvedTarget.path != allowedRoot.path,
              !resolvedTarget.path.contains("/Applications/CrossOver.app") else {
            lastError = "Refusing to delete directory outside Port86 Prefixes: \(resolvedTarget.path)"
            return false
        }

        await launchPrefixTool(prefixPath: resolvedTarget.path, wineRoot: nil, crossoverBottle: nil, tool: "kill")

        // Detach symlinks under drive_c/Port86Apps (and Program Files*) by unlinking ONLY the symlink entry itself.
        let driveC = resolvedTarget.appendingPathComponent("drive_c", isDirectory: true)
        for sub in ["Port86Apps", "Program Files", "Program Files (x86)"] {
            let parentDir = driveC.appendingPathComponent(sub, isDirectory: true)
            if let children = try? fm.contentsOfDirectory(at: parentDir, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) {
                for child in children {
                    if let rv = try? child.resourceValues(forKeys: [.isSymbolicLinkKey]), rv.isSymbolicLink == true {
                        _ = Darwin.unlink(child.path)
                    }
                }
            }
        }

        do {
            try fm.trashItem(at: resolvedTarget, resultingItemURL: nil)
            await refreshPrefixes()
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func runInstallerApp(
        installerURL: URL,
        mode: LaunchTargetMode,
        selectedBottle: String,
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

        let targetRoot: String
        let executablePath: String
        var launchArgs: [String] = []
        let launchEnv: [String: String]
        let wineserverPath: String?

        switch mode {
        case .crossoverBottle:
            let bottleInfo = bottlesResponse?.bottles.first(where: { $0.bottle == selectedBottle })
            guard let bottleRoot = bottleInfo?.bottlePath ?? resolveContainerRoot(prefixPath: nil, crossoverBottle: selectedBottle) else {
                lastError = "CrossOver container not found: \(selectedBottle)"
                operations.fail(id: operationID, error: lastError ?? "Container not found.")
                installerOperationID = nil
                isInstallingApp = false
                return nil
            }
            let cxRoot = bottleInfo?.cxRoot ?? "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver"
            let cxWine = URL(fileURLWithPath: cxRoot).appendingPathComponent("bin/wine").path
            guard FileManager.default.isExecutableFile(atPath: cxWine) else {
                lastError = "CrossOver Wine executable not found: \(cxWine)"
                operations.fail(id: operationID, error: lastError ?? "Wine not found.")
                installerOperationID = nil
                isInstallingApp = false
                return nil
            }
            targetRoot = bottleRoot
            executablePath = cxWine
            launchArgs += ["--bottle", selectedBottle]
            var env = ProcessInfo.processInfo.environment
            env["WINEPREFIX"] = bottleRoot
            env["CX_BOTTLE"] = selectedBottle
            if !locale.isEmpty {
                env["LC_ALL"] = locale
                env["LANG"] = locale
            }
            launchEnv = env
            let ws = URL(fileURLWithPath: cxRoot).appendingPathComponent("bin/wineserver").path
            wineserverPath = FileManager.default.isExecutableFile(atPath: ws) ? ws : nil

        case .customWine:
            let trimmedPrefix = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPrefix.isEmpty else {
                lastError = "目标 Wine 容器路径为空。"
                operations.fail(id: operationID, error: lastError ?? "Invalid prefix.")
                installerOperationID = nil
                isInstallingApp = false
                return nil
            }
            guard let engine = resolveWineEngine(forRoot: wineRoot) else {
                lastError = "未找到可用的 Wine 引擎，请先在「设置 → Wine 引擎」安装或导入 Wine。"
                operations.fail(id: operationID, error: lastError ?? "No Wine engine.")
                installerOperationID = nil
                isInstallingApp = false
                return nil
            }
            let stdPrefix = URL(fileURLWithPath: trimmedPrefix, isDirectory: true).standardizedFileURL
            let sysReg = stdPrefix.appendingPathComponent("system.reg").path
            let supportDir = port86SupportDir
            let baseEnvWithProxy: [String: String] = {
                var e = ProcessInfo.processInfo.environment
                if e["https_proxy"] == nil && e["HTTPS_PROXY"] == nil, let proxy = resolvePreferredProxy() {
                    e["http_proxy"] = proxy.url
                    e["https_proxy"] = proxy.url
                    e["HTTP_PROXY"] = proxy.url
                    e["HTTPS_PROXY"] = proxy.url
                }
                return e
            }()
            let resolvedEnv = await Task.detached(priority: .userInitiated) {
                Self.prepareMoltenVKFreeWineEnvironmentSync(
                    engine: engine,
                    prefixPath: stdPrefix.path,
                    supportDir: supportDir,
                    locale: locale.isEmpty ? "zh_CN.UTF-8" : locale,
                    baseEnv: baseEnvWithProxy
                )
            }.value

            if autoInit && !FileManager.default.fileExists(atPath: sysReg) {
                operations.update(id: operationID, phase: "初始化 Wine 容器…", detail: stdPrefix.lastPathComponent, progress: 0.15)
                let initDPI = dpi
                let initRetina = (NSScreen.main?.backingScaleFactor ?? 1.0) >= 2.0
                let bootEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
                    backend: .wine,
                    wineRoot: engine.wineRoot,
                    frameworksDir: engine.frameworksDir,
                    prefixPath: stdPrefix.path,
                    locale: locale.isEmpty ? "zh_CN.UTF-8" : locale,
                    baseEnv: baseEnvWithProxy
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
                            throw NSError(domain: "Port86Installer", code: Int(boot.exitCode), userInfo: [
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
                            dpi: initRetina && initDPI <= 96 ? 144 : initDPI
                        )
                        return .success(())
                    } catch {
                        return .failure(error)
                    }
                }.value
                if case .failure(let err) = initRes {
                    lastError = err.localizedDescription
                    operations.fail(id: operationID, error: err.localizedDescription)
                    installerOperationID = nil
                    isInstallingApp = false
                    return nil
                }
            }

            targetRoot = stdPrefix.path
            executablePath = engine.runner
            launchEnv = resolvedEnv
            let ws = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path
            wineserverPath = FileManager.default.isExecutableFile(atPath: ws) ? ws : nil
        }

        let driveC = URL(fileURLWithPath: targetRoot, isDirectory: true).appendingPathComponent("drive_c", isDirectory: true)
        let installerArg = WindowsAppDiscovery.hostToWindowsPath(installerURL, driveC: driveC) ?? installerURL.path
        if installerURL.pathExtension.lowercased() == "msi" {
            launchArgs += ["msiexec", "/i", installerArg]
        } else {
            launchArgs.append(installerArg)
        }

        let startedAt = Date()
        let snapshot = await Task.detached(priority: .userInitiated) {
            let beforeLnks = Set(WindowsAppDiscovery.findLnkFiles(driveC: driveC).map(\.path))
            let beforePF = WindowsAppDiscovery.snapshotProgramFilesDirs(prefixPath: targetRoot)
            return (beforeLnks, beforePF)
        }.value
        lastInstallSnapshotRoot = targetRoot
        lastInstallBeforeLnks = snapshot.0
        lastInstallBeforePF = snapshot.1
        lastInstallStartedAt = startedAt

        operations.update(id: operationID, phase: "正在运行安装程序…", detail: installerURL.lastPathComponent, progress: 0.35)
        liveLog = "[Port86 Installer] \(executablePath) \(launchArgs.joined(separator: " "))\n[Port86 Installer] WINEPREFIX=\(targetRoot)\n"
        let workDir = installerURL.deletingLastPathComponent()

        let result: CLIResult = await withCheckedContinuation { continuation in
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

            outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; return }
                capture.appendOut(d)
                if let t = String(data: d, encoding: .utf8) {
                    DispatchQueue.main.async { self?.appendLiveLog(t) }
                }
            }
            errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; return }
                capture.appendErr(d)
                if let t = String(data: d, encoding: .utf8) {
                    DispatchQueue.main.async { self?.appendLiveLog(t) }
                }
            }

            proc.terminationHandler = { [weak self] terminated in
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                let remOut = outPipe.fileHandleForReading.readDataToEndOfFile()
                let remErr = errPipe.fileHandleForReading.readDataToEndOfFile()
                let done = capture.finish(remOut: remOut, remErr: remErr)

                DispatchQueue.main.async {
                    if self?.installerProcess === terminated {
                        self?.installerProcess = nil
                    }
                    if let t = String(data: remOut, encoding: .utf8), !t.isEmpty { self?.appendLiveLog(t) }
                    if let t = String(data: remErr, encoding: .utf8), !t.isEmpty { self?.appendLiveLog(t) }
                    if done.shouldResume {
                        continuation.resume(returning: CLIResult(exitCode: terminated.terminationStatus, stdout: done.outStr, stderr: done.errStr))
                    }
                }
            }

            do {
                try proc.run()
                self.installerProcess = proc
            } catch {
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                if capture.claimResume() {
                    continuation.resume(returning: CLIResult(exitCode: 1, stdout: "", stderr: error.localizedDescription))
                }
            }
        }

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

    func cancelActiveInstaller(killPrefix: Bool, prefixPath: String? = nil, wineRoot: String? = nil, crossoverBottle: String? = nil) async {
        installerCancelledByUser = true
        if let proc = installerProcess, proc.isRunning {
            proc.terminate()
        }
        installerProcess = nil
        isInstallingApp = false
        if let installerOperationID {
            operations.appendLog(
                id: installerOperationID,
                text: "[Port86] Installer cancelled by user."
            )
            operations.cancel(id: installerOperationID)
            self.installerOperationID = nil
        }
        appendLiveLog(killPrefix
            ? "\n[Port86] Force stopping installer and wineserver...\n"
            : "\n[Port86] Stopped waiting on installer process.\n"
        )
        if killPrefix {
            await launchPrefixTool(prefixPath: prefixPath, wineRoot: wineRoot, crossoverBottle: crossoverBottle, tool: "kill")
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

    func killStuckRedistributables(prefixPath: String?, wineRoot: String?, crossoverBottle: String?) async -> Bool {
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: crossoverBottle) else {
            return false
        }
        let trimmedBottle = crossoverBottle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isCrossOver = !trimmedBottle.isEmpty
        let engine = isCrossOver ? nil : resolveWineEngine(forRoot: wineRoot ?? "")
        let supportDir = port86SupportDir

        appendLiveLog("\n[Port86] Checking for stuck redistributable processes in \(targetRoot)...\n")
        let summary = await Task.detached(priority: .userInitiated) { () -> String in
            let marker = isCrossOver ? "CX_BOTTLE=\(trimmedBottle)" : "WINEPREFIX=\(targetRoot)"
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
            if !isCrossOver, let engine {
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
            return "[Port86] Terminated \(killedPIDs.count) stuck redistributable host process(es)\(taskkillNote).\n"
        }.value
        appendLiveLog(summary)
        return true
    }

    func scanInstallNow(prefixPath: String?, crossoverBottle: String?) async -> InstallAppResponse? {
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: crossoverBottle) else {
            return nil
        }
        let hasMatchingSnap = lastInstallSnapshotRoot == targetRoot
        let beforeLnks = hasMatchingSnap ? lastInstallBeforeLnks : []
        let beforePF = hasMatchingSnap ? lastInstallBeforePF : []
        let startedAt = hasMatchingSnap ? lastInstallStartedAt : nil

        appendLiveLog("\n[Port86] Scanning installed shortcuts & applications in \(targetRoot)...\n")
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

    // MARK: - Pure-Swift Model Mappers & Process Helpers

    private nonisolated static func mapScannedExecutable(_ native: NativeScannedExecutable) -> ScannedExecutable {
        ScannedExecutable(
            name: native.name,
            path: native.path,
            relativePath: native.relativePath,
            depth: native.depth,
            size: native.size,
            score: native.score,
            reasons: native.reasons,
            windowsPath: native.windowsPath,
            windowsWorkdir: native.windowsWorkdir
        )
    }

    private nonisolated static func mapDiscoveredShortcut(_ native: NativeDiscoveredShortcut) -> DiscoveredShortcut {
        DiscoveredShortcut(
            lnkPath: native.lnkPath,
            title: native.title,
            name: native.name,
            targetWinPath: native.targetWinPath,
            targetHostPath: native.targetHostPath,
            workingDir: native.workingDir,
            arguments: native.arguments,
            iconLocation: native.iconLocation
        )
    }

    private nonisolated static func containsExactEnvMarker(line: String, marker: String) -> Bool {
        var searchStart = line.startIndex
        while let range = line.range(of: marker, range: searchStart..<line.endIndex) {
            let beforeOK = range.lowerBound == line.startIndex
                || line[line.index(before: range.lowerBound)].isWhitespace
            let afterOK = range.upperBound == line.endIndex
                || line[range.upperBound].isWhitespace
            if beforeOK && afterOK {
                return true
            }
            searchStart = range.upperBound
        }
        return false
    }

    private nonisolated static func runProcessWithTimeoutSync(
        executable: String,
        arguments: [String],
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) -> CLIResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = environment
        proc.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            return CLIResult(exitCode: 1, stdout: "", stderr: error.localizedDescription)
        }
        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            proc.terminate()
            Thread.sleep(forTimeInterval: 0.2)
            if proc.isRunning {
                _ = Darwin.kill(proc.processIdentifier, SIGKILL)
            }
        }
        proc.waitUntilExit()
        group.wait()
        return CLIResult(
            exitCode: proc.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }


    func prepareDefaultContainer() async -> PrefixSummary? {
        let isRetina = (NSScreen.main?.backingScaleFactor ?? 1.0) >= 2.0
        return await createPrefix(
            name: "DefaultApps",
            wineRoot: preferredWineRoot,
            cjkFonts: true,
            dpi: isRetina ? 144 : 96,
            preset: "app",
            noWinetricks: false,
            retinaMode: isRetina
        )
    }


    func applyPatch(bottleName: String, options: BottleOptions) async {
        lastError = nil
        var args = ["install", "--crossover", bottleName]
        args.append(contentsOf: optionArguments(from: options, includeClearDirs: true))
        appendConsole("$ gptk-x86 " + args.joined(separator: " "))
        let res = await runCLIStreaming(
            arguments: args,
            operation: OperationRequest(
                kind: .graphicsLayer,
                title: "部署 D3DMetal-x86",
                cancellable: true
            )
        )
        if res.exitCode != 0 {
            lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        await refreshBottles()
    }

    func restoreBottle(bottleName: String) async {
        lastError = nil
        let args = ["uninstall", "--crossover", bottleName]
        appendConsole("$ gptk-x86 " + args.joined(separator: " "))
        let res = await runCLIStreaming(
            arguments: args,
            operation: OperationRequest(
                kind: .graphicsLayer,
                title: "恢复 CrossOver 容器",
                cancellable: false
            )
        )
        if res.exitCode != 0 {
            lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        await refreshBottles()
    }

}
