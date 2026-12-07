import AppKit
import Foundation
import Port86Kit

private final class LatestLineState: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""

    func set(_ line: String) {
        lock.lock()
        value = line
        lock.unlock()
    }

    func latest() -> String {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

// MARK: - Container & Prefix Domain Service

@MainActor
extension BackendService {
    func refreshBottles() async {
        let supportDir = port86SupportDir
        let runtimePath = resolvedRuntimePath
        let (native, existingPaths) = await Task.detached(priority: .utility) { () -> (BottlesResponse, Set<String>) in
            let engines = Self.scanWineEnginesNative(supportDir: supportDir)
            let (cxInfo, bottlesDir, bottles) = Self.scanCrossOverInfoNative()
            let fm = FileManager.default
            let existing = Set(bottles.filter { fm.fileExists(atPath: $0.bottlePath) }.map(\.bottlePath))
            let rtOK = !runtimePath.isEmpty
            let rt = RuntimeSummary(ok: rtOK, runtimeDir: rtOK ? runtimePath : nil, error: nil, missing: nil, badArch: nil)
            let response = BottlesResponse(
                toolVersion: "Port86 Native",
                airconvVersion: 137,
                bottlesDir: bottlesDir,
                crossover: cxInfo,
                wineEngines: engines,
                runtime: rt,
                bottles: bottles
            )
            return (response, existing)
        }.value
        bottlesResponse = native
        setExistingBottlePaths(existingPaths)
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
        let prefixesRoot = defaultPrefixesRoot
        let (native, hasLocalOnDisk) = await Task.detached(priority: .utility) {
            let scanned = Self.scanPrefixesNative(supportDir: supportDir, extraPrefixes: nonEmptyExtra)
            let hasLocal = !scanned.prefixes.isEmpty || Self.checkManagedContainersOnDisk(prefixesRoot: prefixesRoot)
            return (scanned, hasLocal)
        }.value
        prefixesDir = native.prefixesDir
        prefixes = native.prefixes
        setHasLocalContainersOnDisk(hasLocalOnDisk)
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
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            lastError = "Prefix name is required."
            return nil
        }
        guard let engine = resolveWineEngine(forRoot: wineRoot) else {
            lastError = "未检测到已安装的 Wine 引擎，请先下载或导入 Wine 引擎。"
            return nil
        }

        let defaultRetina = retinaMode ?? ((NSScreen.main?.backingScaleFactor ?? 1.0) >= 2.0)
        let effectiveDPI = (defaultRetina && dpi <= 96) ? 144 : dpi
        let safeFolder = cleanName.replacingOccurrences(of: "/", with: "_")
        let targetURL = defaultPrefixesRoot.appendingPathComponent(safeFolder, isDirectory: true)
        let targetPath = targetURL.path

        lastError = nil
        let operationID = operations.start(
            kind: .containerInit,
            title: "创建容器 \(cleanName)",
            phase: "初始化 Wine 容器 (wineboot)…",
            detail: targetPath,
            cancellable: true
        )
        operationPrefixTargets[operationID] = (prefixPath: targetPath, wineRoot: engine.wineRoot)
        defer {
            operationPrefixTargets.removeValue(forKey: operationID)
        }

        var prefixInitialized = false

        // Stage 1 (0.00 - 0.35): Initialize prefix via cancellable process-group wineboot --init
        let prepResult: Result<(existedBefore: Bool, hostEnv: [String: String]), Error> = await Task.detached(priority: .userInitiated) {
            do {
                let bgFM = FileManager.default
                let existed = bgFM.fileExists(atPath: targetPath)
                try bgFM.createDirectory(at: targetURL, withIntermediateDirectories: true)
                let hostEnv = Self.buildHostEnvironmentSync()
                return .success((existed, hostEnv))
            } catch {
                return .failure(error)
            }
        }.value
        let existedBefore: Bool
        let hostEnv: [String: String]
        switch prepResult {
        case .success(let prepared):
            existedBefore = prepared.existedBefore
            hostEnv = prepared.hostEnv
        case .failure(let error):
            lastError = "创建容器目录失败：\(error.localizedDescription)"
            operations.fail(id: operationID, error: lastError ?? error.localizedDescription)
            return nil
        }

        // Headless wineboot --init registers wine.inf (including winevulkan.dll) and requires base frameworks.
        let bootEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: engine.wineRoot,
            frameworksDir: engine.frameworksDir,
            prefixPath: targetPath,
            userDLLOverrides: ["mscoree": "", "mshtml": ""],
            baseEnv: hostEnv
        ))
        let bootStartedAt = Date()
        let bootHeartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { break }
                let elapsed = NativeRuntimeInstaller.formatElapsed(Date().timeIntervalSince(bootStartedAt))
                self.operations.update(
                    id: operationID,
                    phase: "1/3 初始化 Wine 容器",
                    detail: "正在执行 wineboot --init（已耗时 \(elapsed)）",
                    progress: 0.15
                )
            }
        }
        let bootRes = await runExecutableStreaming(
            path: engine.runner,
            arguments: ["wineboot", "--init"],
            environment: bootEnv,
            currentDirectory: targetPath,
            operationID: operationID
        )
        bootHeartbeat.cancel()

        if cancelledOperationIDs.remove(operationID) != nil {
            _ = await stopPrefixNative(prefixPath: targetPath, wineRoot: engine.wineRoot)
            if !existedBefore {
                await Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: targetURL)
                }.value
            }
            operations.setCancelDetail(
                id: operationID,
                phase: "已取消",
                detail: "已取消创建容器，未完成目录已清理"
            )
            await refreshPrefixes()
            return nil
        }

        let wineserver = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path
        let hasSystemReg = await Task.detached(priority: .utility) { () -> Bool in
            let bgFM = FileManager.default
            if bgFM.isExecutableFile(atPath: wineserver) {
                _ = Self.runProcessSync(executable: wineserver, arguments: ["-w"], environment: bootEnv, currentDirectory: nil)
            }
            return bgFM.fileExists(atPath: targetURL.appendingPathComponent("system.reg").path)
        }.value

        if bootRes.exitCode != 0 && !hasSystemReg {
            let summary = LogNoiseFilter.errorSummary(bootRes.stderr)
            let msg = summary.isEmpty
                ? "wineboot --init 失败（exit \(bootRes.exitCode)）"
                : "wineboot --init 失败（exit \(bootRes.exitCode)）：\(summary)"
            if !existedBefore {
                await Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: targetURL)
                }.value
            }
            lastError = msg
            operations.fail(id: operationID, error: msg)
            await refreshPrefixes()
            return nil
        }

        let regResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                try Self.applyRetinaAndDPISync(
                    prefixPath: targetPath,
                    engine: engine,
                    retinaEnabled: defaultRetina,
                    dpi: effectiveDPI
                )
                WineFontManager.updatePrefixMetadata(
                    root: targetURL,
                    fields: ["wine_root": engine.wineRoot]
                )
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        if case .failure(let error) = regResult {
            lastError = "写入容器显示与元数据失败：\(error.localizedDescription)"
            operations.fail(id: operationID, error: lastError ?? error.localizedDescription)
            await refreshPrefixes()
            return nil
        }

        prefixInitialized = true
        operations.update(id: operationID, phase: "1/3 基础容器初始化完成", progress: 0.35)

        // Stage 2 (0.35 - 0.55): Fonts & smoothing within the same operation
        if cjkFonts {
            operations.update(id: operationID, phase: "2/3 配置中/日文字库…", progress: 0.38)
            _ = await applyCJKFonts(
                prefixPath: targetPath,
                wineRoot: engine.wineRoot,
                crossoverBottle: nil,
                mode: fontMode,
                smooth: fontSmooth,
                dpi: effectiveDPI,
                parentOperationID: operationID,
                progressRange: 0.35...0.55
            )
        } else if !fontSmooth.isEmpty {
            operations.update(id: operationID, phase: "2/3 配置字体平滑…", progress: 0.45)
            _ = await Task.detached(priority: .userInitiated) {
                try? WineFontManager.applyFontSmoothing(prefixPath: targetPath, mode: fontSmooth)
            }.value
        }

        if cancelledOperationIDs.remove(operationID) != nil {
            _ = await stopPrefixNative(prefixPath: targetPath, wineRoot: engine.wineRoot)
            await refreshPrefixes()
            selectedPrefixPath = targetPath
            operations.setCancelDetail(
                id: operationID,
                phase: "已中止",
                detail: "基础容器已创建，运行库安装已中止，可稍后点击修复运行库"
            )
            return prefixes.first(where: { $0.path == targetPath })
        }

        // Stage 3 (0.55 - 1.00): Runtimes (native vcrun2022 + managed winetricks tail verbs)
        let cleanPreset = preset.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !noWinetricks && !cleanPreset.isEmpty && cleanPreset != "none" {
            operations.update(id: operationID, phase: "3/3 安装运行库…", progress: 0.55)
            let rtOK = await runWinetricks(
                prefixPath: targetPath,
                wineRoot: engine.wineRoot,
                preset: cleanPreset,
                verbs: [],
                force: false,
                parentOperationID: operationID,
                progressRange: 0.55...1.0
            )
            if cancelledOperationIDs.remove(operationID) != nil {
                _ = await stopPrefixNative(prefixPath: targetPath, wineRoot: engine.wineRoot)
                await refreshPrefixes()
                selectedPrefixPath = targetPath
                operations.setCancelDetail(
                    id: operationID,
                    phase: "已中止",
                    detail: "基础容器已创建，运行库安装已中止，可稍后点击修复运行库"
                )
                return prefixes.first(where: { $0.path == targetPath })
            }
            if !rtOK && prefixInitialized {
                await refreshPrefixes()
                selectedPrefixPath = targetPath
                let reason = (lastError?.isEmpty == false ? lastError : nil) ?? "运行库安装未完成"
                operations.fail(id: operationID, error: "基础容器已创建，但运行库安装失败：\(reason)")
                return prefixes.first(where: { $0.path == targetPath })
            }
        }

        await refreshPrefixes()
        selectedPrefixPath = targetPath
        await refreshPrefixFonts(prefixPath: targetPath)
        operations.update(id: operationID, phase: "容器创建完成", detail: cleanName, progress: 1.0)
        completeOperationWithAutoDismiss(id: operationID)
        return prefixes.first(where: { $0.path == targetPath })
    }

    private static func mapManagedFontItem(_ item: ManagedPrefixFontItem) -> PrefixFontItem {
        PrefixFontItem(
            filename: item.filename,
            path: item.path,
            families: item.families,
            sizeBytes: item.sizeBytes,
            isSymlink: item.isSymlink,
            builtin: item.builtin,
            custom: item.custom
        )
    }

    func applyCJKFonts(
        prefixPath: String?,
        wineRoot: String?,
        crossoverBottle: String?,
        mode: String = "noto",
        smooth: String? = nil,
        dpi: Int? = nil,
        parentOperationID: UUID? = nil,
        progressRange: ClosedRange<Double> = 0.0...1.0
    ) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: crossoverBottle) else {
            lastError = "A Wine container or CrossOver bottle is required."
            return false
        }
        let ownsOperation = parentOperationID == nil
        let operationID = parentOperationID ?? operations.start(
            kind: .fontSetup,
            title: mode == "galgame-cn"
                ? "应用汉化视觉小说强覆写 (Galgame-CN)"
                : (mode == "noto" || mode == "lxgw" ? "应用开源中/日文字库" : "更新字体映射"),
            phase: "准备中文字体配置…",
            detail: mode,
            cancellable: true
        )
        let mapProgress: (Double) -> Double = { local in
            progressRange.lowerBound + min(1.0, max(0.0, local)) * (progressRange.upperBound - progressRange.lowerBound)
        }

        let normalized = (try? WineFontManager.normalizeFontMode(mode)) ?? mode.lowercased()
        let needsPanCJK = normalized == "noto" || normalized == "galgame-cn"
        let cachedFontURL = WineFontManager.cachedPanCJKFontURL(supportDir: port86SupportDir)
        let prefixFontURL = URL(fileURLWithPath: targetRoot, isDirectory: true)
            .appendingPathComponent("drive_c/windows/Fonts/\(WineFontManager.defaultPanCJKFilename)")
        var panCJKSource: URL? = nil
        var panCJKDownloadError: String? = nil

        if needsPanCJK {
            let existingFont = await Task.detached(priority: .userInitiated) { () -> URL? in
                if FontCatalog.validateFontFile(at: prefixFontURL).isValid {
                    return prefixFontURL
                }
                if FontCatalog.validateFontFile(at: cachedFontURL).isValid {
                    return cachedFontURL
                }
                return nil
            }.value
            if let existingFont {
                panCJKSource = existingFont
            } else {
                operations.update(
                    id: operationID,
                    phase: "下载开源泛 CJK 字体 (LXGW Neo XiHei Plus)…",
                    progress: mapProgress(0.15)
                )
                do {
                    let preferredProxy = await resolvePreferredProxyAsync()
                    try await downloadFileWithProxyFallback(
                        url: WineFontManager.defaultPanCJKDownloadURL,
                        to: cachedFontURL,
                        expectedHint: 24_000_000,
                        preferredProxy: preferredProxy,
                        progressBase: mapProgress(0.15),
                        progressSpan: mapProgress(0.80) - mapProgress(0.15),
                        label: WineFontManager.defaultPanCJKFilename,
                        operationID: operationID
                    )
                    let downloadedValid = await Task.detached(priority: .userInitiated) {
                        FontCatalog.validateFontFile(at: cachedFontURL).isValid
                    }.value
                    if downloadedValid {
                        panCJKSource = cachedFontURL
                    } else {
                        panCJKDownloadError = "已下载的字体文件校验失败"
                    }
                } catch {
                    if cancelledOperationIDs.contains(operationID) {
                        if ownsOperation {
                            cancelledOperationIDs.remove(operationID)
                        }
                        return false
                    }
                    panCJKDownloadError = error.localizedDescription
                    appendConsole("[fonts] Warning: could not download \(WineFontManager.defaultPanCJKFilename): \(error.localizedDescription)")
                }
            }
        }

        if cancelledOperationIDs.contains(operationID) {
            if ownsOperation {
                cancelledOperationIDs.remove(operationID)
            }
            return false
        }

        if needsPanCJK && panCJKSource == nil {
            let detailSuffix = panCJKDownloadError.map { "（\($0)）" } ?? ""
            let errMsg = "未能获取开源泛 CJK 字体 \(WineFontManager.defaultPanCJKFilename)\(detailSuffix)。请检查网络或代理设置后重试，或在容器字体设置中手动导入 CJK 字体文件。"
            lastError = errMsg
            appendConsole("[fonts] Error: \(errMsg)")
            operations.appendLog(id: operationID, text: "[fonts] Error: \(errMsg)")
            if ownsOperation {
                operations.fail(id: operationID, error: errMsg)
            }
            return false
        }

        operations.update(id: operationID, phase: "写入字体注册表与 OS/2 补丁…", progress: mapProgress(0.85))
        let effectiveWineRoot = wineRoot ?? preferredWineRoot
        let resolvedBottleName = crossoverBottle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let wineserverPath: String?
        if let bottle = resolvedBottleName, !bottle.isEmpty {
            let cxRoot = bottlesResponse?.bottles.first(where: { $0.bottle == bottle })?.cxRoot
                ?? "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver"
            wineserverPath = URL(fileURLWithPath: cxRoot, isDirectory: true)
                .appendingPathComponent("bin/wineserver").path
        } else if !effectiveWineRoot.isEmpty {
            wineserverPath = URL(fileURLWithPath: effectiveWineRoot, isDirectory: true)
                .appendingPathComponent("bin/wineserver").path
        } else {
            wineserverPath = nil
        }
        let result: Result<FontApplyResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                // Flush any idle live wineserver before mutating system.reg/user.reg so it does not overwrite our edits on exit.
                if let ws = wineserverPath, FileManager.default.isExecutableFile(atPath: ws) {
                    var wsEnv = ProcessInfo.processInfo.environment
                    wsEnv["WINEPREFIX"] = targetRoot
                    if let bottle = resolvedBottleName, !bottle.isEmpty {
                        wsEnv["CX_BOTTLE"] = bottle
                    }
                    _ = Self.runProcessWithTimeoutSync(
                        executable: ws,
                        arguments: ["-w"],
                        environment: wsEnv,
                        timeoutSeconds: 4.0
                    )
                }
                let res = try WineFontManager.applyCJKFontConfiguration(
                    prefixPath: targetRoot,
                    mode: mode,
                    panCJKFontSource: panCJKSource,
                    wineRoot: effectiveWineRoot.isEmpty ? nil : effectiveWineRoot,
                    smooth: smooth,
                    dpi: dpi
                )
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let applied):
            if needsPanCJK && !applied.panCJKFontInstalled {
                let errMsg = "泛 CJK 字体 \(WineFontManager.defaultPanCJKFilename) 未能写入容器 Fonts 目录，请检查容器目录权限后重试。"
                lastError = errMsg
                appendConsole("[fonts] Error: \(errMsg)")
                operations.appendLog(id: operationID, text: "[fonts] Error: \(errMsg)")
                if ownsOperation {
                    operations.fail(id: operationID, error: errMsg)
                }
                return false
            }
            let msg = "[fonts] Applied mode=\(applied.normalizedMode) panCJK=\(applied.panCJKFontInstalled) ttfPatched=\(applied.ttfPatched) count=\(applied.fonts.count)"
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            if ownsOperation {
                operations.update(id: operationID, phase: "完成", progress: 1.0)
                completeOperationWithAutoDismiss(id: operationID)
            } else {
                operations.update(id: operationID, phase: "字体配置完成", progress: mapProgress(1.0))
            }
            if let prefixPath, !prefixPath.isEmpty, prefixPath == selectedPrefixPath {
                selectedPrefixFonts = applied.fonts.map(Self.mapManagedFontItem)
            }
            if ownsOperation {
                await refreshPrefixes()
            }
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            if ownsOperation {
                operations.fail(id: operationID, error: err.localizedDescription)
            }
            return false
        }
    }

    func applyFontSmooth(
        prefixPath: String?,
        wineRoot: String?,
        crossoverBottle: String?,
        mode: String
    ) async -> Bool {
        _ = wineRoot
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: crossoverBottle) else {
            lastError = "A Wine container or CrossOver bottle is required."
            return false
        }
        let operationID = operations.start(
            kind: .fontSetup,
            title: "配置字体平滑",
            phase: "写入 user.reg FontSmoothing (\(mode))…",
            detail: targetRoot,
            cancellable: false
        )
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                try WineFontManager.applyFontSmoothing(prefixPath: targetRoot, mode: mode)
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success:
            appendConsole("[fonts] Font smoothing set to \(mode) for \(targetRoot)")
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }

    func cleanConflictingFonts(
        prefixPath: String,
        wineRoot: String?
    ) async -> Bool {
        _ = wineRoot
        lastError = nil
        let operationID = operations.start(
            kind: .fontSetup,
            title: "清理冲突字库",
            phase: "扫描并清理冲突字体文件…",
            detail: prefixPath,
            cancellable: false
        )
        let result: Result<FontCleanupResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try WineFontManager.cleanConflictingFonts(prefixPath: prefixPath))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let summary):
            let msg = "[fonts] Cleaned \(summary.removedFiles.count) conflicting font(s), freed \(formatByteCount(summary.freedBytes))"
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            if prefixPath == selectedPrefixPath {
                await refreshPrefixFonts(prefixPath: prefixPath)
            }
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }

    func importWindowsFontsDirectory(
        prefixPath: String?,
        wineRoot: String?,
        crossoverBottle: String?,
        directoryURL: URL,
        smooth: String? = nil
    ) async -> Bool {
        _ = wineRoot
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: crossoverBottle) else {
            lastError = "A Wine container or CrossOver bottle is required."
            return false
        }
        let operationID = operations.start(
            kind: .fontSetup,
            title: "导入 Windows 字体",
            phase: "复制并注册 Windows 字体目录…",
            detail: directoryURL.lastPathComponent,
            cancellable: false
        )
        let result: Result<(importedCount: Int, fonts: [ManagedPrefixFontItem]), Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try WineFontManager.importWindowsFontsDirectory(
                    prefixPath: targetRoot,
                    directoryURL: directoryURL,
                    smooth: smooth
                ))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let res):
            selectedPrefixFonts = res.fonts.map(Self.mapManagedFontItem)
            let msg = "[fonts] Imported \(res.importedCount) Windows font(s) into \(targetRoot)"
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }

    func refreshPrefixFonts(prefixPath: String?, crossoverBottle: String? = nil) async {
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: crossoverBottle) else {
            selectedPrefixFonts = []
            return
        }
        let fonts = await Task.detached(priority: .utility) {
            WineFontManager.listPrefixFonts(prefixPath: targetRoot)
        }.value
        selectedPrefixFonts = fonts.map(Self.mapManagedFontItem)
    }

    func addCustomFonts(prefixPath: String?, crossoverBottle: String? = nil, urls: [URL]) async -> Bool {
        guard !urls.isEmpty else { return false }
        lastError = nil
        let (validURLs, invalidReasons) = await Task.detached(priority: .userInitiated) { () -> ([URL], [String]) in
            var valid: [URL] = []
            var invalid: [String] = []
            for url in urls {
                switch FontCatalog.validateFontFile(at: url) {
                case .valid:
                    valid.append(url)
                case .invalid(let reason):
                    invalid.append(reason)
                }
            }
            return (valid, invalid)
        }.value
        if validURLs.isEmpty {
            lastError = invalidReasons.joined(separator: "; ")
            appendConsole("[fonts] validation failed: \(lastError ?? "")")
            return false
        }
        if !invalidReasons.isEmpty {
            appendConsole("[fonts] skipped invalid font(s): \(invalidReasons.joined(separator: "; "))")
        }
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: crossoverBottle) else {
            lastError = "A Wine container or CrossOver bottle is required."
            return false
        }
        let operationID = operations.start(
            kind: .fontSetup,
            title: "导入自定义字体",
            phase: "复制并注册 \(validURLs.count) 个字体…",
            detail: targetRoot,
            cancellable: false
        )
        let urlsToCopy = validURLs
        let result: Result<[ManagedPrefixFontItem], Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try WineFontManager.addCustomFonts(prefixPath: targetRoot, urls: urlsToCopy))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let updated):
            selectedPrefixFonts = updated.map(Self.mapManagedFontItem)
            appendConsole("[fonts] Added \(urlsToCopy.count) custom font(s) to \(targetRoot)")
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }

    func refreshContainerTemplates() async {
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
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath, crossoverBottle: crossoverBottle) else {
            lastError = "A Wine container or CrossOver bottle is required."
            return false
        }
        let operationID = operations.start(
            kind: .fontSetup,
            title: "移除自定义字体",
            phase: "移除 \(filename)…",
            detail: targetRoot,
            cancellable: false
        )
        let result: Result<[ManagedPrefixFontItem], Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try WineFontManager.removeCustomFont(prefixPath: targetRoot, filename: filename))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let updated):
            selectedPrefixFonts = updated.map(Self.mapManagedFontItem)
            appendConsole("[fonts] Removed font '\(filename)' from \(targetRoot)")
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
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
        let result: Result<PrefixCloneResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try PrefixCloneAndDrives.clonePrefix(sourcePath: sourcePath, newName: clean))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let cloned):
            lastClonePerformance = ClonePerformance(
                dest: cloned.destination,
                cowUsed: cloned.cowUsed,
                elapsedMs: cloned.elapsedMs
            )
            let msg = "[prefix] Cloned \(sourcePath) -> \(cloned.destination) (cow=\(cloned.cowUsed), \(cloned.elapsedMs) ms)"
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            operations.update(
                id: operationID,
                phase: cloned.cowUsed ? "APFS 克隆完成" : "完整复制完成",
                detail: "耗时 \(cloned.elapsedMs) ms",
                progress: 1
            )
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            if prefixes.contains(where: { $0.path == cloned.destination }) {
                selectedPrefixPath = cloned.destination
            }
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

    func runWinetricks(
        prefixPath: String,
        wineRoot: String?,
        preset: String?,
        verbs: [String],
        force: Bool = false,
        parentOperationID: UUID? = nil,
        progressRange: ClosedRange<Double> = 0.0...1.0
    ) async -> Bool {
        lastError = nil
        var operationSucceeded = false
        let ownsOperation = parentOperationID == nil
        let operationID = parentOperationID ?? operations.start(
            kind: .runtimeInstall,
            title: verbs.isEmpty ? "修复容器运行库" : "安装容器运行库",
            phase: "准备运行库安装…",
            cancellable: true
        )
        let mapProgress: (Double) -> Double = { local in
            progressRange.lowerBound + min(1.0, max(0.0, local)) * (progressRange.upperBound - progressRange.lowerBound)
        }
        defer {
            if ownsOperation {
                operationPrefixTargets.removeValue(forKey: operationID)
                if cancelledOperationIDs.remove(operationID) != nil {
                    operations.cancel(id: operationID)
                } else if operationSucceeded {
                    completeOperationWithAutoDismiss(id: operationID)
                } else {
                    operations.fail(
                        id: operationID,
                        error: (lastError?.isEmpty == false ? lastError : nil) ?? "运行库安装失败。"
                    )
                }
            }
            winetricksStepIndex = 0
            winetricksStepTotal = 0
            winetricksCurrentVerb = ""
        }

        guard let engine = resolveWineEngine(forRoot: wineRoot ?? "") else {
            lastError = "未检测到可用的 Wine 引擎，请先在「设置 → Wine 引擎」安装或导入 Wine。"
            return false
        }
        if ownsOperation {
            operationPrefixTargets[operationID] = (prefixPath: prefixPath, wineRoot: engine.wineRoot)
        }

        let supportDir = port86SupportDir
        let prefixURL = URL(fileURLWithPath: prefixPath, isDirectory: true)
        let prepMeta = await Task.detached(priority: .userInitiated) { () -> ([String], [String]) in
            let meta = WineFontManager.readPrefixMetadata(root: prefixURL)
            let recordedVerbs = (meta["winetricks_applied"] as? [String]) ?? []
            let installed = WinetricksRunner.readInstalledVerbs(
                prefixPath: prefixPath,
                recorded: recordedVerbs
            )
            let presets = (meta["presets_applied"] as? [String]) ?? []
            return (installed, presets)
        }.value
        var appliedVerbs = prepMeta.0
        var presetsApplied = prepMeta.1
        let selection = WinetricksRunner.selectVerbs(
            preset: preset,
            verbs: verbs,
            alreadyApplied: appliedVerbs,
            force: force
        )
        if selection.selected.isEmpty {
            appendConsole("[winetricks] All requested verbs already installed: \(selection.skipped.joined(separator: ", "))")
            operations.update(id: operationID, phase: "运行库均已安装", progress: mapProgress(1.0))
            operationSucceeded = true
            if ownsOperation { await refreshPrefixes() }
            return true
        }

        let partitioned = NativeRuntimeInstaller.partitionVerbs(selection.selected)
        let orderedTotal = partitioned.native.count + partitioned.winetricks.count
        winetricksStepTotal = orderedTotal
        var completedSteps = 0

        let baseWineEnv = await Task.detached(priority: .userInitiated) {
            Self.prepareMoltenVKFreeWineEnvironmentSync(
                engine: engine,
                prefixPath: prefixPath,
                supportDir: supportDir,
                userDLLOverrides: ["mscoree": "", "mshtml": ""],
                baseEnv: Self.buildHostEnvironmentSync()
            )
        }.value
        let wineserver = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path

        // Phase A: Native high-speed direct installers (e.g. vcrun2022) — zero winetricks / 7z dependency
        for nativeVerb in partitioned.native {
            if cancelledOperationIDs.contains(operationID) {
                lastError = nil
                if ownsOperation { await refreshPrefixes() }
                return false
            }
            guard let pkg = NativeRuntimeInstaller.package(for: nativeVerb) else { continue }
            completedSteps += 1
            winetricksStepIndex = completedSteps
            winetricksCurrentVerb = nativeVerb
            let stepStart = Double(completedSteps - 1) / Double(max(1, orderedTotal))
            let stepEnd = Double(completedSteps) / Double(max(1, orderedTotal))
            let stepSpan = stepEnd - stepStart

            let ok = await installNativeRuntimePackage(
                pkg,
                prefixPath: prefixPath,
                engine: engine,
                wineEnv: baseWineEnv,
                wineserver: wineserver,
                supportDir: supportDir,
                operationID: operationID,
                stepIndex: completedSteps,
                stepTotal: orderedTotal,
                progressBase: mapProgress(stepStart),
                progressSpan: mapProgress(stepEnd) - mapProgress(stepStart)
            )
            _ = stepSpan
            if cancelledOperationIDs.contains(operationID) {
                lastError = nil
                if ownsOperation { await refreshPrefixes() }
                return false
            }
            guard ok else {
                if ownsOperation { await refreshPrefixes() }
                return false
            }
            if !appliedVerbs.contains(where: { $0.lowercased() == nativeVerb.lowercased() }) {
                appliedVerbs.append(nativeVerb)
            }
            if let p = preset?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty,
               !presetsApplied.contains(p), completedSteps == orderedTotal {
                presetsApplied.append(p)
            }
            let verbsSnapshot = appliedVerbs
            let presetsSnapshot = presetsApplied
            await Task.detached(priority: .utility) {
                try? NativeRuntimeInstaller.recordInstalledVerb(nativeVerb, prefixPath: prefixPath)
                WineFontManager.updatePrefixMetadata(
                    root: prefixURL,
                    fields: [
                        "winetricks_applied": verbsSnapshot,
                        "presets_applied": presetsSnapshot,
                    ]
                )
            }.value
        }

        // Phase B: Auto-managed Winetricks only for remaining long-tail verbs
        if !partitioned.winetricks.isEmpty {
            let hostCheck = await Task.detached(priority: .userInitiated) {
                WinetricksRunner.inspectHostTools(supportDir: supportDir)
            }.value
            if !hostCheck.hasCabextract {
                lastError = "安装长尾组件（\(partitioned.winetricks.joined(separator: ", "))）需要可选工具 cabextract。请在终端执行：\(hostCheck.cabextractInstallHint)"
                return false
            }

            var winetricksPath = hostCheck.winetricksPath
            if winetricksPath == nil {
                let managedURL = WinetricksRunner.managedWinetricksURL(supportDir: supportDir)
                let dlStart = mapProgress(Double(completedSteps) / Double(max(1, orderedTotal)))
                operations.update(id: operationID, phase: "自动获取内建 Winetricks 托管脚本…", progress: dlStart)
                do {
                    let preferredProxy = await resolvePreferredProxyAsync()
                    try await downloadFileWithProxyFallback(
                        url: WinetricksRunner.upstreamDownloadURL,
                        to: managedURL,
                        expectedHint: 1_200_000,
                        preferredProxy: preferredProxy,
                        progressBase: dlStart,
                        progressSpan: 0.04,
                        label: "winetricks",
                        operationID: operationID
                    )
                    let validated: Result<Bool, Error> = await Task.detached(priority: .userInitiated) {
                        do {
                            let data = try Data(contentsOf: managedURL)
                            guard WinetricksRunner.isValidWinetricksScript(data) else {
                                try? FileManager.default.removeItem(at: managedURL)
                                return .success(false)
                            }
                            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: managedURL.path)
                            return .success(true)
                        } catch {
                            return .failure(error)
                        }
                    }.value
                    switch validated {
                    case .success(true):
                        winetricksPath = managedURL.path
                    case .success(false):
                        lastError = "下载的 Winetricks 脚本校验失败，请检查网络连接或代理设置。"
                        return false
                    case .failure(let err):
                        throw err
                    }
                } catch {
                    if cancelledOperationIDs.contains(operationID) {
                        lastError = nil
                        return false
                    }
                    lastError = "自动下载 Winetricks 失败：\(error.localizedDescription)"
                    return false
                }
            }
            guard let resolvedWinetricksPath = winetricksPath else {
                lastError = "未找到可用的 Winetricks 托管脚本。"
                return false
            }

            let wtProxyURL = await resolvePreferredProxyAsync()?.url
            let wtEnv = WinetricksRunner.buildEnvironment(
                wineEnv: baseWineEnv,
                wineBinary: engine.runner,
                wineRoot: engine.wineRoot,
                supportDir: supportDir,
                proxyURL: wtProxyURL
            )

            for verb in partitioned.winetricks {
                if cancelledOperationIDs.contains(operationID) {
                    lastError = nil
                    if ownsOperation { await refreshPrefixes() }
                    return false
                }
                completedSteps += 1
                winetricksStepIndex = completedSteps
                winetricksCurrentVerb = verb
                let localProg = Double(completedSteps - 1) / Double(max(1, orderedTotal))
                let verbStartedAt = Date()
                let latestLineBox = LatestLineState()

                operations.update(
                    id: operationID,
                    phase: "运行库 \(completedSteps)/\(orderedTotal) · \(verb)",
                    detail: "正在执行 \(verb)（已耗时 00:00）",
                    progress: mapProgress(localProg)
                )

                let heartbeatTask = Task { @MainActor [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        guard !Task.isCancelled, let self else { break }
                        let elapsed = NativeRuntimeInstaller.formatElapsed(Date().timeIntervalSince(verbStartedAt))
                        let latest = latestLineBox.latest()
                        let subtitle = latest.isEmpty
                            ? "正在执行 \(verb)（已耗时 \(elapsed)）"
                            : "正在执行 \(verb)（已耗时 \(elapsed)）· \(latest)"
                        self.operations.update(id: operationID, detail: subtitle)
                    }
                }

                let shArgs = WinetricksRunner.buildShellArguments(
                    winetricksPath: resolvedWinetricksPath,
                    verb: verb,
                    force: force
                )
                appendConsole("$ /bin/sh " + shArgs.joined(separator: " "))
                operations.appendLog(id: operationID, text: "[Port86] Executing managed winetricks verb: \(verb)")

                let res = await runExecutableStreaming(
                    path: "/bin/sh",
                    arguments: shArgs,
                    environment: wtEnv,
                    currentDirectory: prefixPath,
                    operationID: operationID,
                    onLine: { line in
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty && !LogNoiseFilter.shouldSuppress(line: trimmed) {
                            latestLineBox.set(String(trimmed.prefix(140)))
                        }
                    }
                )
                heartbeatTask.cancel()

                if cancelledOperationIDs.contains(operationID) {
                    _ = await stopPrefixNative(prefixPath: prefixPath, wineRoot: engine.wineRoot)
                    lastError = nil
                    if ownsOperation { await refreshPrefixes() }
                    return false
                }
                if res.exitCode != 0 {
                    let errSummary = LogNoiseFilter.errorSummary(res.stderr)
                    let outSummary = LogNoiseFilter.errorSummary(res.stdout)
                    lastError = !errSummary.isEmpty ? errSummary : (!outSummary.isEmpty ? outSummary : "Winetricks 安装 \(verb) 失败 (exit \(res.exitCode))")
                    operations.appendLog(id: operationID, text: "[Port86] \(lastError ?? "")")
                    if ownsOperation { await refreshPrefixes() }
                    return false
                }
                if !appliedVerbs.contains(where: { $0.lowercased() == verb.lowercased() }) {
                    appliedVerbs.append(verb)
                }
                if let p = preset?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty,
                   !presetsApplied.contains(p), completedSteps == orderedTotal {
                    presetsApplied.append(p)
                }
                let verbsSnapshot = appliedVerbs
                let presetsSnapshot = presetsApplied
                await Task.detached(priority: .utility) {
                    WineFontManager.updatePrefixMetadata(
                        root: prefixURL,
                        fields: [
                            "winetricks_applied": verbsSnapshot,
                            "presets_applied": presetsSnapshot,
                        ]
                    )
                }.value
            }
        }

        if ownsOperation {
            await refreshPrefixes()
        }
        operations.update(id: operationID, phase: "运行库安装完成", progress: mapProgress(1.0))
        operationSucceeded = true
        return true
    }

    private func installNativeRuntimePackage(
        _ pkg: NativeRuntimePackage,
        prefixPath: String,
        engine: WineEngineInfo,
        wineEnv: [String: String],
        wineserver: String,
        supportDir: URL,
        operationID: UUID,
        stepIndex: Int,
        stepTotal: Int,
        progressBase: Double,
        progressSpan: Double
    ) async -> Bool {
        let artifactCount = max(1, pkg.artifacts.count)
        let perArtifactSpan = progressSpan / Double(artifactCount)

        for (aIdx, artifact) in pkg.artifacts.enumerated() {
            if cancelledOperationIDs.contains(operationID) {
                return false
            }
            let artBase = progressBase + Double(aIdx) * perArtifactSpan
            let dlSpan = perArtifactSpan * 0.55
            let installBase = artBase + dlSpan
            let cachedURL = NativeRuntimeInstaller.cachedArtifactURL(for: artifact, supportDir: supportDir)

            let existingCheck = await Task.detached(priority: .userInitiated) {
                NativeRuntimeInstaller.validatePEExecutable(
                    at: cachedURL,
                    minBytes: artifact.minValidBytes
                )
            }.value
            if !existingCheck.isValid {
                await Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: cachedURL)
                }.value
                operations.update(
                    id: operationID,
                    phase: "运行库 \(stepIndex)/\(stepTotal) · 下载 \(artifact.displayName)",
                    detail: "正在连接微软官方 CDN 下载 \(artifact.displayName)…",
                    progress: artBase
                )
                operations.appendLog(id: operationID, text: "[Port86] Downloading native runtime \(artifact.displayName) from \(artifact.downloadURL.absoluteString)")
                do {
                    let preferredProxy = await resolvePreferredProxyAsync()
                    try await downloadFileWithProxyFallback(
                        url: artifact.downloadURL,
                        to: cachedURL,
                        expectedHint: artifact.expectedSizeBytes,
                        preferredProxy: preferredProxy,
                        progressBase: artBase,
                        progressSpan: dlSpan,
                        label: artifact.displayName,
                        operationID: operationID,
                        preferDirectFirst: pkg.preferDirectFirst
                    )
                } catch {
                    if cancelledOperationIDs.contains(operationID) {
                        return false
                    }
                    lastError = "下载 \(artifact.displayName) 失败：\(error.localizedDescription)"
                    operations.appendLog(id: operationID, text: "[Port86] \(lastError ?? "")")
                    return false
                }
            } else {
                operations.appendLog(id: operationID, text: "[Port86] Using verified cached \(artifact.displayName): \(cachedURL.path)")
            }

            let validation = await Task.detached(priority: .userInitiated) {
                NativeRuntimeInstaller.validatePEExecutable(
                    at: cachedURL,
                    minBytes: artifact.minValidBytes
                )
            }.value
            if case .invalid(let reason) = validation {
                await Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: cachedURL)
                }.value
                lastError = "\(artifact.displayName) PE 校验失败：\(reason)"
                operations.appendLog(id: operationID, text: "[Port86] \(lastError ?? "")")
                return false
            }

            if cancelledOperationIDs.contains(operationID) {
                return false
            }

            let execStartedAt = Date()
            let latestLineBox = LatestLineState()
            operations.update(
                id: operationID,
                phase: "运行库 \(stepIndex)/\(stepTotal) · 安装 \(artifact.displayName)",
                detail: "正在静默安装 \(artifact.displayName)（已耗时 00:00）",
                progress: installBase
            )
            operations.appendLog(
                id: operationID,
                text: "[Port86] Installing \(artifact.displayName) \(artifact.silentArguments.joined(separator: " "))"
            )

            let heartbeatTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled, let self else { break }
                    let elapsed = NativeRuntimeInstaller.formatElapsed(Date().timeIntervalSince(execStartedAt))
                    let latest = latestLineBox.latest()
                    let detail = latest.isEmpty
                        ? "正在静默安装 \(artifact.displayName)（已耗时 \(elapsed)）"
                        : "正在静默安装 \(artifact.displayName)（已耗时 \(elapsed)）· \(latest)"
                    self.operations.update(id: operationID, detail: detail)
                }
            }

            let res = await runExecutableStreaming(
                path: engine.runner,
                arguments: [cachedURL.path] + artifact.silentArguments,
                environment: wineEnv,
                currentDirectory: prefixPath,
                operationID: operationID,
                onLine: { line in
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty && !LogNoiseFilter.shouldSuppress(line: trimmed) {
                        latestLineBox.set(String(trimmed.prefix(140)))
                    }
                }
            )
            heartbeatTask.cancel()

            if cancelledOperationIDs.contains(operationID) {
                _ = await stopPrefixNative(prefixPath: prefixPath, wineRoot: engine.wineRoot)
                return false
            }

            let verifyPaths = artifact.verifyRelativePaths
            let missingForArtifact = await Task.detached(priority: .utility) { () -> [String] in
                let bgFM = FileManager.default
                if bgFM.isExecutableFile(atPath: wineserver) {
                    _ = Self.runProcessSync(executable: wineserver, arguments: ["-w"], environment: wineEnv, currentDirectory: nil)
                }
                return verifyPaths.filter {
                    !bgFM.fileExists(atPath: URL(fileURLWithPath: prefixPath).appendingPathComponent($0).path)
                }
            }.value
            let exitAcceptable = pkg.acceptedExitCodes.contains(res.exitCode)
            if !exitAcceptable && !missingForArtifact.isEmpty {
                let errSummary = LogNoiseFilter.errorSummary(res.stderr)
                let outSummary = LogNoiseFilter.errorSummary(res.stdout)
                let detail = !errSummary.isEmpty ? errSummary : (!outSummary.isEmpty ? outSummary : "退出码 \(res.exitCode)")
                lastError = "安装 \(artifact.displayName) 失败：\(detail)"
                operations.appendLog(id: operationID, text: "[Port86] \(lastError ?? "")")
                return false
            }
            if !missingForArtifact.isEmpty {
                lastError = "安装 \(artifact.displayName) 后缺少关键 DLL：\(missingForArtifact.joined(separator: ", "))"
                operations.appendLog(id: operationID, text: "[Port86] \(lastError ?? "")")
                return false
            }
            operations.appendLog(
                id: operationID,
                text: "[Port86] Verified \(artifact.displayName) (exit \(res.exitCode)): \(artifact.verifyRelativePaths.joined(separator: ", "))"
            )
        }
        return true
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

    func installDetectedVerb(_ verb: String, for item: LibraryItem?) async {
        let trimmedVerb = verb.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedVerb.isEmpty else { return }

        let itemPrefix = (item?.runnerMode == .customWine && item?.winePrefix.isEmpty == false)
            ? item?.winePrefix
            : nil
        let lastPrefix = (lastLaunchedItem?.runnerMode == .customWine && lastLaunchedItem?.winePrefix.isEmpty == false)
            ? lastLaunchedItem?.winePrefix
            : nil
        let targetPrefix = itemPrefix
            ?? lastPrefix
            ?? (selectedPrefixPath.isEmpty ? prefixes.first?.path : selectedPrefixPath)

        guard let targetPrefix, !targetPrefix.isEmpty else {
            lastError = "No standalone Wine prefix selected for runtime installation."
            return
        }

        let wine: String?
        if itemPrefix == targetPrefix, let root = item?.wineRoot, !root.isEmpty {
            wine = root
        } else if lastPrefix == targetPrefix, let root = lastLaunchedItem?.wineRoot, !root.isEmpty {
            wine = root
        } else {
            let prefixRoot = prefixes.first(where: { $0.path == targetPrefix })?.wineRoot
            wine = (prefixRoot?.isEmpty == false) ? prefixRoot : nil
        }

        appendLiveLog("\n[Port86] Installing detected missing runtime: \(trimmedVerb)\n")
        let ok = await runWinetricks(prefixPath: targetPrefix, wineRoot: wine, preset: nil, verbs: [trimmedVerb], force: false)
        if ok {
            let key = trimmedVerb.lowercased()
            detectedMissingVerbs.removeAll { $0.verb.lowercased() == key }
            appendLiveLog("[Port86] Runtime \(trimmedVerb) installed successfully.\n")
        }
    }

    func dismissDetectedVerb(_ verb: String) {
        let key = verb.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        detectedMissingVerbs.removeAll { $0.verb.lowercased() == key }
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
        let allowedRoot = defaultPrefixesRoot.standardizedFileURL.resolvingSymlinksInPath()
        let rawTarget = URL(fileURLWithPath: path).standardizedFileURL
        let validation: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
            if let vals = try? rawTarget.resourceValues(forKeys: [.isSymbolicLinkKey]),
               vals.isSymbolicLink == true {
                return .failure(NSError(domain: "Port86Delete", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Refusing to delete symbolic link prefix path: \(rawTarget.path)"
                ]))
            }
            let resolvedTarget = rawTarget.resolvingSymlinksInPath()
            let allowedBase = allowedRoot.path.hasSuffix("/") ? allowedRoot.path : allowedRoot.path + "/"
            guard resolvedTarget.path.hasPrefix(allowedBase),
                  resolvedTarget.path != allowedRoot.path,
                  !resolvedTarget.path.contains("/Applications/CrossOver.app") else {
                return .failure(NSError(domain: "Port86Delete", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Refusing to delete directory outside Port86 Prefixes: \(resolvedTarget.path)"
                ]))
            }
            return .success(resolvedTarget)
        }.value
        let resolvedTarget: URL
        switch validation {
        case .success(let target):
            resolvedTarget = target
        case .failure(let err):
            lastError = err.localizedDescription
            return false
        }

        await launchPrefixTool(prefixPath: resolvedTarget.path, wineRoot: nil, crossoverBottle: nil, tool: "kill")

        let trashResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            let bgFM = FileManager.default
            // Detach symlinks under drive_c/Port86Apps (and Program Files*) by unlinking ONLY the symlink entry itself.
            let driveC = resolvedTarget.appendingPathComponent("drive_c", isDirectory: true)
            for sub in ["Port86Apps", "Program Files", "Program Files (x86)"] {
                let parentDir = driveC.appendingPathComponent(sub, isDirectory: true)
                if let children = try? bgFM.contentsOfDirectory(at: parentDir, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) {
                    for child in children {
                        if let rv = try? child.resourceValues(forKeys: [.isSymbolicLinkKey]), rv.isSymbolicLink == true {
                            _ = Darwin.unlink(child.path)
                        }
                    }
                }
            }
            do {
                try bgFM.trashItem(at: resolvedTarget, resultingItemURL: nil)
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        switch trashResult {
        case .success:
            await refreshPrefixes()
            return true
        case .failure(let error):
            lastError = error.localizedDescription
            return false
        }
    }

    func inspectUninstallPlan(for item: LibraryItem) -> SoftwareUninstallPlan {
        if item.runnerMode == .crossoverBottle {
            let bottleRoot = resolveContainerRoot(prefixPath: nil, crossoverBottle: item.selectedBottle) ?? ""
            return SoftwareUninstallGuard.inspect(
                executablePath: item.exePath,
                prefixPath: bottleRoot,
                isCrossOverBottle: true,
                crossoverBottleName: item.selectedBottle
            )
        }
        return SoftwareUninstallGuard.inspect(
            executablePath: item.exePath,
            prefixPath: item.winePrefix,
            isCrossOverBottle: false,
            crossoverBottleName: ""
        )
    }

    func launchContainerUninstaller(for item: LibraryItem) async {
        if item.runnerMode == .crossoverBottle {
            await launchPrefixTool(
                prefixPath: nil,
                wineRoot: nil,
                crossoverBottle: item.selectedBottle,
                tool: "uninstaller"
            )
        } else {
            await launchPrefixTool(
                prefixPath: item.winePrefix,
                wineRoot: item.wineRoot.isEmpty ? nil : item.wineRoot,
                crossoverBottle: nil,
                tool: "uninstaller"
            )
        }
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
                        domain: "Port86.SoftwareUninstall",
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
            let preferredProxy = await resolvePreferredProxyAsync()
            let baseEnvWithProxy: [String: String] = {
                var e = ProcessInfo.processInfo.environment
                if e["https_proxy"] == nil && e["HTTPS_PROXY"] == nil, let proxy = preferredProxy {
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

        let result: ProcessResult = await withCheckedContinuation { continuation in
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
                        continuation.resume(returning: ProcessResult(exitCode: terminated.terminationStatus, stdout: done.outStr, stderr: done.errStr))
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
                    continuation.resume(returning: ProcessResult(exitCode: 1, stdout: "", stderr: error.localizedDescription))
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
    ) -> ProcessResult {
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
            return ProcessResult(exitCode: 1, stdout: "", stderr: error.localizedDescription)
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
        return ProcessResult(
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

}
