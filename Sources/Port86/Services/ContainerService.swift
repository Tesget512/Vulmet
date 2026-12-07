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
        let res = await runCLI(arguments: ["prefix", "template", "--clean", "--json"])
        guard res.exitCode == 0,
              let data = res.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return 0
        }
        containerTemplateCount = 0
        return (json["removed"] as? Int) ?? 0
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
        var args = ["prefix", "dpi", "--dpi", "\(dpi)", "--json"]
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
                kind: .containerConfig,
                title: "设置容器 DPI",
                cancellable: true
            )
        )
        if res.exitCode != 0 {
            lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        await refreshPrefixes()
        return res.exitCode == 0
    }

    func applyRetinaMode(prefixPath: String?, wineRoot: String?, crossoverBottle: String?, enabled: Bool) async -> Bool {
        lastError = nil
        if let prefixPath, !prefixPath.isEmpty, (crossoverBottle == nil || crossoverBottle!.isEmpty) {
            let currentDPI = prefixes.first(where: { $0.path == prefixPath })?.dpi ?? 96
            let targetDPI: Int
            if enabled {
                targetDPI = currentDPI <= 96 ? 144 : currentDPI
            } else {
                targetDPI = currentDPI == 144 ? 96 : currentDPI
            }
            return await applyRetinaAndDPINative(
                prefixPath: prefixPath,
                wineRoot: wineRoot,
                retinaEnabled: enabled,
                dpi: targetDPI
            )
        }
        var args = ["prefix", "retina", "--mode", enabled ? "on" : "off", "--json"]
        if let crossoverBottle, !crossoverBottle.isEmpty {
            args += ["--crossover", crossoverBottle]
        } else {
            return false
        }
        appendConsole("$ gptk-x86 " + args.joined(separator: " "))
        let res = await runCLIStreaming(
            arguments: args,
            operation: OperationRequest(
                kind: .containerConfig,
                title: "设置 RetinaMode",
                cancellable: true
            )
        )
        if res.exitCode != 0 {
            lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        await refreshPrefixes()
        return res.exitCode == 0
    }

    func applyWinver(
        prefixPath: String?,
        wineRoot: String?,
        crossoverBottle: String?,
        version: String
    ) async -> Bool {
        lastError = nil
        var args = ["prefix", "winver", "--version", version, "--json"]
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
                kind: .containerConfig,
                title: "设置 Windows 版本",
                cancellable: true
            )
        )
        if res.exitCode != 0 {
            lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        await refreshPrefixes()
        return res.exitCode == 0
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
        let specs = specifications
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !specs.isEmpty else { return true }
        var args = [
            "prefix", "dll-overrides",
            "--prefix", prefixPath,
            "--json",
        ]
        if let wineRoot, !wineRoot.isEmpty {
            args.insert(contentsOf: ["--wine", wineRoot], at: 3)
        }
        for spec in specs {
            args.insert(contentsOf: ["--set", spec], at: args.count - 1)
        }
        let res = await runCLIStreaming(arguments: args)
        if res.exitCode != 0 {
            lastError = res.stderr.isEmpty ? res.stdout : res.stderr
            return false
        }
        await refreshPrefixes()
        return true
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
        var args = ["prefix", "link-folder", "--source", sourceURL.path, "--json"]
        if let crossoverBottle, !crossoverBottle.isEmpty {
            args += ["--crossover", crossoverBottle]
        } else if let prefixPath, !prefixPath.isEmpty {
            args += ["--prefix", prefixPath]
        } else {
            lastError = "No target prefix or CrossOver bottle selected."
            return nil
        }
        if let customName, !customName.isEmpty {
            args += ["--name", customName]
        }
        let res = await runCLI(arguments: args)
        if res.exitCode != 0 {
            lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return nil
        }
        guard let data = res.stdout.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(LinkFolderResponse.self, from: data)
    }

    func scanFolderExecutables(folderURL: URL, prefixPath: String? = nil) async -> ScanExeResponse? {
        var args = ["prefix", "scan-exe", "--folder", folderURL.path, "--json"]
        if let prefixPath, !prefixPath.isEmpty {
            args += ["--prefix", prefixPath]
        }
        let res = await runCLI(arguments: args)
        if res.exitCode != 0 {
            return nil
        }
        guard let data = res.stdout.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ScanExeResponse.self, from: data)
    }

    func scanShortcuts(prefixPath: String?, crossoverBottle: String?) async -> [DiscoveredShortcut] {
        var args = ["prefix", "scan-shortcuts", "--json"]
        if let crossoverBottle, !crossoverBottle.isEmpty {
            args += ["--crossover", crossoverBottle]
        } else if let prefixPath, !prefixPath.isEmpty {
            args += ["--prefix", prefixPath]
        } else {
            return []
        }
        let res = await runCLI(arguments: args)
        guard res.exitCode == 0,
              let data = res.stdout.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ScanShortcutsResponse.self, from: data) else {
            return []
        }
        return decoded.shortcuts
    }

    func extractIcon(exeHostPath: String, outPngPath: String) async -> Bool {
        let res = await runCLI(arguments: ["prefix", "extract-icon", "--exe", exeHostPath, "--out", outPngPath, "--json"])
        return res.exitCode == 0 && FileManager.default.fileExists(atPath: outPngPath)
    }

    func launchPrefixTool(prefixPath: String?, wineRoot: String?, crossoverBottle: String?, tool: String) async {
        if tool == "kill", let prefixPath, !prefixPath.isEmpty, (crossoverBottle == nil || crossoverBottle!.isEmpty) {
            _ = await stopPrefixNative(prefixPath: prefixPath, wineRoot: wineRoot)
            return
        }
        if cliScriptPath.isEmpty, let prefixPath, !prefixPath.isEmpty, (crossoverBottle == nil || crossoverBottle!.isEmpty) {
            if let engine = resolveWineEngine(forRoot: wineRoot ?? "") {
                let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
                    backend: .wine,
                    wineRoot: engine.wineRoot,
                    frameworksDir: engine.frameworksDir,
                    prefixPath: prefixPath,
                    baseEnv: ProcessInfo.processInfo.environment
                ))
                _ = await Task.detached(priority: .userInitiated) {
                    Self.runProcessSync(executable: engine.runner, arguments: [tool], environment: env, currentDirectory: prefixPath)
                }.value
            }
            return
        }
        if tool == "terminal" {
            guard !cliScriptPath.isEmpty else {
                lastError = "gptk-x86 CLI script not found."
                return
            }
            let resolvedPrefix: String
            let resolvedWineRoot: String
            let resolvedBottle: String?

            if let crossoverBottle, !crossoverBottle.isEmpty {
                guard let bottle = bottlesResponse?.bottles.first(
                    where: { $0.bottle == crossoverBottle }
                ) else {
                    lastError = "CrossOver container not found: \(crossoverBottle)"
                    return
                }
                resolvedPrefix = bottle.bottlePath
                resolvedWineRoot = bottle.cxRoot
                    ?? "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver"
                resolvedBottle = crossoverBottle
            } else if let prefixPath, !prefixPath.isEmpty {
                resolvedPrefix = prefixPath
                resolvedWineRoot = wineRoot
                    ?? prefixes.first(where: { $0.path == prefixPath })?.wineRoot
                    ?? preferredWineEngine?.wineRoot
                    ?? ""
                resolvedBottle = nil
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
                cliPath: cliScriptPath,
                crossoverBottle: resolvedBottle
            )
            do {
                try await ContainerTerminalLauncher.open(launchScript)
            } catch {
                lastError = "Could not open Terminal.app: \(error.localizedDescription)"
            }
            return
        }

        var args = ["prefix", "tool"]
        if let crossoverBottle, !crossoverBottle.isEmpty {
            args += ["--crossover", crossoverBottle]
        } else if let prefixPath, !prefixPath.isEmpty {
            args += ["--prefix", prefixPath]
            if let wineRoot, !wineRoot.isEmpty {
                args += ["--wine", wineRoot]
            }
        } else {
            return
        }
        args.append(tool)
        appendConsole("$ gptk-x86 " + args.joined(separator: " "))
        let res = await runCLI(arguments: args)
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
        guard !cliScriptPath.isEmpty else {
            lastError = "gptk-x86 CLI script not found."
            return nil
        }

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

        var args = ["prefix", "install-app", "--installer", installerURL.path, "--backend", backend.rawValue]
        switch mode {
        case .crossoverBottle:
            args += ["--crossover", selectedBottle]
        case .customWine:
            args += ["--prefix", prefixPath, "--wine", wineRoot.isEmpty ? "auto" : wineRoot]
            if autoInit { args.append("--auto-init") }
            if cjkFonts { args.append("--cjk-fonts") }
            args += ["--dpi", "\(dpi)", "--preset", preset]
        }
        if !locale.isEmpty {
            args += ["--locale", locale]
        }

        liveLog = "$ gptk-x86 " + args.joined(separator: " ") + "\n"
        let script = cliScriptPath
        let env = buildCLIEnvironment()

        let result: CLIResult = await withCheckedContinuation { continuation in
            let proc = Process()
            proc.executableURL = BackendService.resolvedPython3URL()
            proc.arguments = [script] + args
            proc.environment = env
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

        await refreshPrefixes()
        let wasCancelled = installerCancelledByUser
        installerCancelledByUser = false
        installerProcess = nil
        isInstallingApp = false

        let marker = "PORT86_INSTALL_RESULT_JSON:"
        for line in result.stdout.components(separatedBy: .newlines).reversed() {
            if let range = line.range(of: marker) {
                let jsonStr = String(line[range.upperBound...])
                if let data = jsonStr.data(using: .utf8),
                   let parsed = try? JSONDecoder().decode(InstallAppResponse.self, from: data) {
                    if parsed.ok {
                        operations.complete(id: operationID)
                    } else {
                        operations.fail(
                            id: operationID,
                            error: "安装程序返回失败状态。"
                        )
                    }
                    installerOperationID = nil
                    return parsed
                }
            }
        }
        if result.exitCode != 0 && !wasCancelled {
            lastError = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            operations.fail(
                id: operationID,
                error: lastError ?? "安装程序退出失败。"
            )
            installerOperationID = nil
            return InstallAppResponse(
                ok: false,
                installerExitCode: Int(result.exitCode),
                root: mode == .customWine ? prefixPath : "",
                newLnkCount: 0,
                isFallback: false,
                discoveredApps: []
            )
        }
        if wasCancelled {
            operations.cancel(id: operationID)
        } else {
            operations.complete(id: operationID)
        }
        installerOperationID = nil
        return nil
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
        var args = ["prefix", "kill-redist", "--json"]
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
        appendLiveLog("\n$ gptk-x86 " + args.joined(separator: " ") + "\n")
        let res = await runCLI(arguments: args)
        if !res.stdout.isEmpty { appendLiveLog(res.stdout + "\n") }
        if !res.stderr.isEmpty { appendLiveLog(res.stderr + "\n") }
        return res.exitCode == 0
    }

    func scanInstallNow(prefixPath: String?, crossoverBottle: String?) async -> InstallAppResponse? {
        var args = ["prefix", "scan-install", "--json"]
        if let crossoverBottle, !crossoverBottle.isEmpty {
            args += ["--crossover", crossoverBottle]
        } else if let prefixPath, !prefixPath.isEmpty {
            args += ["--prefix", prefixPath]
        } else {
            return nil
        }
        appendLiveLog("\n$ gptk-x86 " + args.joined(separator: " ") + "\n")
        let res = await runCLI(arguments: args)
        guard res.exitCode == 0,
              let data = res.stdout.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(InstallAppResponse.self, from: data) else {
            if !res.stderr.isEmpty {
                lastError = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return nil
        }
        return parsed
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
