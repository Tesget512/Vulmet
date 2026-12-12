import AppKit
import Foundation
import VulmetKit

// MARK: - Container Runtime & Winetricks Service
/// Runs native silent runtime installers, Winetricks verbs, and container configuration utilities (`winecfg`/`regedit`).

@MainActor
extension BackendService {
    func runWinetricks(
        prefixPath: String,
        wineRoot: String?,
        preset: String?,
        verbs: [String],
        force: Bool = false,
        parentOperationID: UUID? = nil,
        progressRange: ClosedRange<Double> = 0.0...1.0,
        onOperationID: ((UUID) -> Void)? = nil,
        onLogLine: (@Sendable (String) -> Void)? = nil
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
        onOperationID?(operationID)
        let mapProgress: (Double) -> Double = { local in
            progressRange.lowerBound + min(1.0, max(0.0, local)) * (progressRange.upperBound - progressRange.lowerBound)
        }
        func emitBrowserLog(_ text: String) {
            operations.appendLog(id: operationID, text: text)
            onLogLine?(text)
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

        let supportDir = vulmetSupportDir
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
            force: force,
            prefixPath: prefixPath
        )
        for skipped in selection.skipReasons {
            let msg = "[Vulmet] 跳过 \(skipped.verb)：\(skipped.reason)"
            appendConsole(msg)
            emitBrowserLog(msg)
        }
        if selection.selected.isEmpty {
            let summary = selection.skipped.isEmpty
                ? "无需安装运行库"
                : "运行库均已安装或已去重跳过：\(selection.skipped.joined(separator: ", "))"
            appendConsole("[runtime] \(summary)")
            emitBrowserLog("[Vulmet] \(summary)")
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
        let nativeOK = await installNativeRuntimeVerbs(
            partitioned.native,
            prefixPath: prefixPath,
            prefixURL: prefixURL,
            engine: engine,
            baseWineEnv: baseWineEnv,
            wineserver: wineserver,
            supportDir: supportDir,
            preset: preset,
            operationID: operationID,
            ownsOperation: ownsOperation,
            orderedTotal: orderedTotal,
            completedSteps: &completedSteps,
            appliedVerbs: &appliedVerbs,
            presetsApplied: &presetsApplied,
            mapProgress: mapProgress,
            onLogLine: onLogLine
        )
        guard nativeOK else { return false }

        // Phase B: Auto-managed Winetricks only for remaining long-tail verbs
        if !partitioned.winetricks.isEmpty {
            let tailOK = await executeManagedWinetricksVerbs(
                partitioned.winetricks,
                prefixPath: prefixPath,
                prefixURL: prefixURL,
                engine: engine,
                baseWineEnv: baseWineEnv,
                supportDir: supportDir,
                preset: preset,
                force: force,
                operationID: operationID,
                ownsOperation: ownsOperation,
                orderedTotal: orderedTotal,
                completedSteps: &completedSteps,
                appliedVerbs: &appliedVerbs,
                presetsApplied: &presetsApplied,
                mapProgress: mapProgress,
                onLogLine: onLogLine
            )
            guard tailOK else { return false }
        }

        if ownsOperation {
            await refreshPrefixes()
        }
        onLogLine?("[Vulmet] 全部所选组件安装完成。")
        operations.update(id: operationID, phase: "运行库安装完成", progress: mapProgress(1.0))
        operationSucceeded = true
        return true
    }

    private func installNativeRuntimeVerbs(
        _ verbs: [String],
        prefixPath: String,
        prefixURL: URL,
        engine: WineEngineInfo,
        baseWineEnv: [String: String],
        wineserver: String,
        supportDir: URL,
        preset: String?,
        operationID: UUID,
        ownsOperation: Bool,
        orderedTotal: Int,
        completedSteps: inout Int,
        appliedVerbs: inout [String],
        presetsApplied: inout [String],
        mapProgress: (Double) -> Double,
        onLogLine: (@Sendable (String) -> Void)? = nil
    ) async -> Bool {
        for nativeVerb in verbs {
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

            onLogLine?("[Vulmet] [\(completedSteps)/\(orderedTotal)] 使用原生静默安装器部署 \(nativeVerb) (\(pkg.displayName))…")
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
            if cancelledOperationIDs.contains(operationID) {
                lastError = nil
                onLogLine?("[Vulmet] 已取消安装 \(nativeVerb)。")
                if ownsOperation { await refreshPrefixes() }
                return false
            }
            guard ok else {
                if let err = lastError, !err.isEmpty {
                    onLogLine?("[Vulmet] 错误：\(err)")
                }
                if ownsOperation { await refreshPrefixes() }
                return false
            }
            onLogLine?("[Vulmet] 已完成原生安装 \(nativeVerb)。")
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
        return true
    }

    private func resolveManagedWinetricksScript(
        verbs: [String],
        supportDir: URL,
        operationID: UUID,
        progressStart: Double
    ) async -> String? {
        let hostCheck = await Task.detached(priority: .userInitiated) {
            WinetricksRunner.inspectHostTools(supportDir: supportDir)
        }.value
        if !hostCheck.hasCabextract {
            lastError = "安装长尾组件（\(verbs.joined(separator: ", "))）需要可选工具 cabextract。请在终端执行：\(hostCheck.cabextractInstallHint)"
            return nil
        }

        if let existingPath = hostCheck.winetricksPath {
            return existingPath
        }
        let managedURL = WinetricksRunner.managedWinetricksURL(supportDir: supportDir)
        operations.update(id: operationID, phase: "自动获取内建 Winetricks 托管脚本…", progress: progressStart)
        do {
            let preferredProxy = await resolvePreferredProxyAsync()
            // Winetricks is an executable host shell script without a pinned upstream SHA-256:
            // `expectedSha256: nil` enforces official HTTPS origin only (never third-party mirrors),
            // and `postDownloadValidator` verifies the staged script before atomic promotion.
            _ = try await downloadFileWithProxyFallback(
                url: WinetricksRunner.upstreamDownloadURL,
                to: managedURL,
                expectedHint: 1_200_000,
                preferredProxy: preferredProxy,
                progressBase: progressStart,
                progressSpan: 0.04,
                label: "winetricks",
                operationID: operationID,
                expectedSha256: nil,
                postDownloadValidator: { stagedURL in
                    let data = try Data(contentsOf: stagedURL)
                    guard WinetricksRunner.isValidWinetricksScript(data) else {
                        throw NSError(
                            domain: "VulmetWinetricks",
                            code: 1,
                            userInfo: [
                                NSLocalizedDescriptionKey: "下载的 Winetricks 脚本校验失败，请检查网络连接或代理设置。"
                            ]
                        )
                    }
                }
            )
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: managedURL.path)
            }.value
            return managedURL.path
        } catch {
            if cancelledOperationIDs.contains(operationID) {
                lastError = nil
                return nil
            }
            lastError = "自动下载 Winetricks 失败：\(error.localizedDescription)"
            return nil
        }
    }

    private func executeManagedWinetricksVerbs(
        _ verbs: [String],
        prefixPath: String,
        prefixURL: URL,
        engine: WineEngineInfo,
        baseWineEnv: [String: String],
        supportDir: URL,
        preset: String?,
        force: Bool,
        operationID: UUID,
        ownsOperation: Bool,
        orderedTotal: Int,
        completedSteps: inout Int,
        appliedVerbs: inout [String],
        presetsApplied: inout [String],
        mapProgress: (Double) -> Double,
        onLogLine: (@Sendable (String) -> Void)? = nil
    ) async -> Bool {
        let dlStart = mapProgress(Double(completedSteps) / Double(max(1, orderedTotal)))
        guard let resolvedWinetricksPath = await resolveManagedWinetricksScript(
            verbs: verbs,
            supportDir: supportDir,
            operationID: operationID,
            progressStart: dlStart
        ) else {
            if let err = lastError, !err.isEmpty {
                onLogLine?("[Vulmet] \(err)")
            }
            return false
        }

        let systemProxy = await resolveSystemProxyAsync()
        let wtEnv = WinetricksRunner.buildEnvironment(
            wineEnv: baseWineEnv,
            wineBinary: engine.runner,
            wineRoot: engine.wineRoot,
            supportDir: supportDir,
            systemProxy: systemProxy
        )
        let proxySummary = systemProxy.preferredEndpoint?.urlString ?? "直连（未启用系统代理）"
        onLogLine?("[Vulmet] Winetricks 脚本：\(resolvedWinetricksPath)")
        onLogLine?("[Vulmet] 网络环境：\(proxySummary)")

        for verb in verbs {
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
            operations.appendLog(id: operationID, text: "[Vulmet] Executing managed winetricks verb: \(verb)")
            onLogLine?("$ /bin/sh " + shArgs.joined(separator: " "))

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
                        onLogLine?(trimmed)
                    }
                }
            )
            heartbeatTask.cancel()

            if cancelledOperationIDs.contains(operationID) {
                _ = await stopPrefixNative(prefixPath: prefixPath, wineRoot: engine.wineRoot)
                lastError = nil
                onLogLine?("[Vulmet] 已取消执行 \(verb)。")
                if ownsOperation { await refreshPrefixes() }
                return false
            }
            if res.exitCode != 0 {
                let errSummary = LogNoiseFilter.errorSummary(res.stderr)
                let outSummary = LogNoiseFilter.errorSummary(res.stdout)
                lastError = !errSummary.isEmpty ? errSummary : (!outSummary.isEmpty ? outSummary : "Winetricks 安装 \(verb) 失败 (exit \(res.exitCode))")
                operations.appendLog(id: operationID, text: "[Vulmet] \(lastError ?? "")")
                onLogLine?("[Vulmet] 错误：\(lastError ?? "")")
                if ownsOperation { await refreshPrefixes() }
                return false
            }
            onLogLine?("[Vulmet] 已完成 \(verb) (exit 0)。")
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
        let dlSpanTotal = progressSpan * 0.55
        let installBase = progressBase + dlSpanTotal
        let installSpan = progressSpan - dlSpanTotal

        guard let downloadedByID = await ensureNativeArtifactsDownloaded(
            pkg,
            supportDir: supportDir,
            operationID: operationID,
            stepIndex: stepIndex,
            stepTotal: stepTotal,
            progressBase: progressBase,
            progressSpan: dlSpanTotal
        ) else {
            return false
        }

        switch pkg.strategy {
        case let .exeInstaller(dllOverrides, replaceWineBuiltinRelativePaths):
            return await executeNativeExeInstallerPackage(
                pkg,
                downloadedByID: downloadedByID,
                dllOverrides: dllOverrides,
                replaceWineBuiltinRelativePaths: replaceWineBuiltinRelativePaths,
                prefixPath: prefixPath,
                engine: engine,
                wineEnv: wineEnv,
                wineserver: wineserver,
                operationID: operationID,
                stepIndex: stepIndex,
                stepTotal: stepTotal,
                installBase: installBase,
                installSpan: installSpan
            )

        case let .sdkCabExtract(mappings, dllOverrides):
            return await executeSDKCabExtractPackage(
                pkg,
                downloadedByID: downloadedByID,
                mappings: mappings,
                dllOverrides: dllOverrides,
                prefixPath: prefixPath,
                engine: engine,
                wineEnv: wineEnv,
                wineserver: wineserver,
                operationID: operationID,
                stepIndex: stepIndex,
                stepTotal: stepTotal,
                installBase: installBase
            )

        case let .directXRedistExtract(cabPatternsX86, cabPatternsX64, dllPatterns, dllOverrides, registerXACT):
            return await executeDirectXRedistPackage(
                pkg,
                downloadedByID: downloadedByID,
                cabPatternsX86: cabPatternsX86,
                cabPatternsX64: cabPatternsX64,
                dllPatterns: dllPatterns,
                dllOverrides: dllOverrides,
                registerXACT: registerXACT,
                prefixPath: prefixPath,
                engine: engine,
                wineEnv: wineEnv,
                wineserver: wineserver,
                operationID: operationID,
                stepIndex: stepIndex,
                stepTotal: stepTotal,
                installBase: installBase
            )
        }
    }

    private func ensureNativeArtifactsDownloaded(
        _ pkg: NativeRuntimePackage,
        supportDir: URL,
        operationID: UUID,
        stepIndex: Int,
        stepTotal: Int,
        progressBase: Double,
        progressSpan: Double
    ) async -> [String: URL]? {
        let artifactCount = max(1, pkg.artifacts.count)
        let perArtifactSpan = progressSpan / Double(artifactCount)
        var resolved: [String: URL] = [:]

        for (aIdx, artifact) in pkg.artifacts.enumerated() {
            if cancelledOperationIDs.contains(operationID) {
                return nil
            }
            let artBase = progressBase + Double(aIdx) * perArtifactSpan
            let cachedURL = NativeRuntimeInstaller.cachedArtifactURL(for: artifact, supportDir: supportDir)

            let existingValid = await Task.detached(priority: .userInitiated) { () -> Bool in
                let formatCheck = artifact.isCabArchive
                    ? NativeRuntimeInstaller.validateCabArchive(at: cachedURL, minBytes: artifact.minValidBytes)
                    : NativeRuntimeInstaller.validatePEExecutable(at: cachedURL, minBytes: artifact.minValidBytes)
                guard formatCheck.isValid else { return false }
                if let expectedSha = artifact.sha256, !expectedSha.isEmpty {
                    return (try? DownloadSourceResolver.verifyFileSHA256(
                        at: cachedURL,
                        expectedHex: expectedSha,
                        removeOnMismatch: true
                    )) != nil
                }
                return true
            }.value

            if !existingValid {
                await Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: cachedURL)
                }.value
                operations.update(
                    id: operationID,
                    phase: "运行库 \(stepIndex)/\(stepTotal) · 下载 \(artifact.displayName)",
                    detail: "正在下载 \(artifact.displayName)…",
                    progress: artBase
                )
                operations.appendLog(id: operationID, text: "[Vulmet] Downloading native runtime \(artifact.displayName) from \(artifact.downloadURL.absoluteString)")
                let minBytes = artifact.minValidBytes
                let isCab = artifact.isCabArchive
                let validator: @Sendable (URL) throws -> Void = { fileURL in
                    let check = isCab
                        ? NativeRuntimeInstaller.validateCabArchive(at: fileURL, minBytes: minBytes)
                        : NativeRuntimeInstaller.validatePEExecutable(at: fileURL, minBytes: minBytes)
                    if case .invalid(let reason) = check {
                        throw NSError(
                            domain: "VulmetRuntimeValidate",
                            code: -1,
                            userInfo: [NSLocalizedDescriptionKey: reason]
                        )
                    }
                }
                do {
                    let preferredProxy = await resolvePreferredProxyAsync()
                    try await downloadFileWithProxyFallback(
                        url: artifact.downloadURL,
                        to: cachedURL,
                        expectedHint: artifact.expectedSizeBytes,
                        preferredProxy: preferredProxy,
                        progressBase: artBase,
                        progressSpan: perArtifactSpan,
                        label: artifact.displayName,
                        operationID: operationID,
                        preferDirectFirst: pkg.preferDirectFirst,
                        expectedSha256: artifact.sha256,
                        postDownloadValidator: validator
                    )
                } catch {
                    if cancelledOperationIDs.contains(operationID) {
                        return nil
                    }
                    lastError = "下载 \(artifact.displayName) 失败：\(error.localizedDescription)"
                    operations.appendLog(id: operationID, text: "[Vulmet] \(lastError ?? "")")
                    return nil
                }
            } else {
                operations.appendLog(id: operationID, text: "[Vulmet] Using verified cached \(artifact.displayName): \(cachedURL.path)")
            }

            resolved[artifact.id] = cachedURL
        }
        return resolved
    }

    private func applyNativeDLLOverrides(
        _ dllOverrides: [String: String],
        prefixPath: String,
        engine: WineEngineInfo,
        wineserver: String,
        operationID: UUID
    ) async {
        guard !dllOverrides.isEmpty else { return }
        let pairs = dllOverrides.sorted(by: { $0.key < $1.key }).map { (dll: $0.key, mode: $0.value) }
        let wineBin = engine.runner
        let fwDir = engine.frameworksDir
        let errMsg = await Task.detached(priority: .userInitiated) { () -> String? in
            do {
                _ = try WineRegistryEditor.applyDLLOverrides(
                    prefixPath: prefixPath,
                    overrides: pairs,
                    wineBinaryPath: wineBin,
                    wineserverPath: wineserver,
                    frameworksDir: fwDir
                )
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
        if let errMsg {
            operations.appendLog(id: operationID, text: "[Vulmet] Warning applying DLL overrides: \(errMsg)")
        } else {
            operations.appendLog(
                id: operationID,
                text: "[Vulmet] Applied \(pairs.count) DLL override(s): \(pairs.prefix(6).map { "\($0.dll)=\($0.mode)" }.joined(separator: ", "))"
            )
        }
    }

    private func executeNativeExeInstallerPackage(
        _ pkg: NativeRuntimePackage,
        downloadedByID: [String: URL],
        dllOverrides: [String: String],
        replaceWineBuiltinRelativePaths: [String],
        prefixPath: String,
        engine: WineEngineInfo,
        wineEnv: [String: String],
        wineserver: String,
        operationID: UUID,
        stepIndex: Int,
        stepTotal: Int,
        installBase: Double,
        installSpan: Double
    ) async -> Bool {
        // Temporarily move aside Wine builtin stubs (e.g. msvcp140.dll, Wine bug #57518)
        // so Microsoft's silent installer writes genuine native DLLs instead of skipping them.
        let backupTempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-builtin-bak-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let backedUpStubs: [(original: URL, backup: URL)] = await Task.detached(priority: .userInitiated) {
            guard !replaceWineBuiltinRelativePaths.isEmpty else { return [] }
            let fm = FileManager.default
            let prefixRoot = URL(fileURLWithPath: prefixPath, isDirectory: true)
            var moved: [(URL, URL)] = []
            for rel in replaceWineBuiltinRelativePaths {
                let target = prefixRoot.appendingPathComponent(rel)
                if fm.fileExists(atPath: target.path), NativeRuntimeInstaller.isWineBuiltinDLL(at: target) {
                    try? fm.createDirectory(at: backupTempDir, withIntermediateDirectories: true)
                    let bak = backupTempDir.appendingPathComponent(rel.replacingOccurrences(of: "/", with: "_"))
                    if (try? fm.moveItem(at: target, to: bak)) != nil {
                        moved.append((target, bak))
                    }
                }
            }
            return moved
        }.value

        func restoreBackedUpStubs() async {
            guard !backedUpStubs.isEmpty || FileManager.default.fileExists(atPath: backupTempDir.path) else {
                return
            }
            await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                for pair in backedUpStubs {
                    if !fm.fileExists(atPath: pair.original.path), fm.fileExists(atPath: pair.backup.path) {
                        try? fm.moveItem(at: pair.backup, to: pair.original)
                    }
                }
                try? fm.removeItem(at: backupTempDir)
            }.value
        }

        func runInstallArtifacts() async -> Bool {
            let count = max(1, pkg.artifacts.count)
            for (aIdx, artifact) in pkg.artifacts.enumerated() {
                guard let cachedURL = downloadedByID[artifact.id] else { continue }
                if cancelledOperationIDs.contains(operationID) {
                    return false
                }
                let stepProgress = installBase + (Double(aIdx) / Double(count)) * installSpan

                let execStartedAt = Date()
                let latestLineBox = LatestLineState()
                operations.update(
                    id: operationID,
                    phase: "运行库 \(stepIndex)/\(stepTotal) · 安装 \(artifact.displayName)",
                    detail: "正在静默安装 \(artifact.displayName)（已耗时 00:00）",
                    progress: stepProgress
                )
                operations.appendLog(
                    id: operationID,
                    text: "[Vulmet] Installing \(artifact.displayName) \(artifact.silentArguments.joined(separator: " "))"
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
                    operations.appendLog(id: operationID, text: "[Vulmet] \(lastError ?? "")")
                    return false
                }
                if !missingForArtifact.isEmpty {
                    lastError = "安装 \(artifact.displayName) 后缺少关键 DLL：\(missingForArtifact.joined(separator: ", "))"
                    operations.appendLog(id: operationID, text: "[Vulmet] \(lastError ?? "")")
                    return false
                }
                operations.appendLog(
                    id: operationID,
                    text: "[Vulmet] Verified \(artifact.displayName) (exit \(res.exitCode)): \(artifact.verifyRelativePaths.joined(separator: ", "))"
                )
            }
            return true
        }

        let installedOK = await runInstallArtifacts()
        // Restore any unreplaced Wine builtin stubs synchronously/awaited before returning
        // so subsequent verification or app launch never races with a detached cleanup task.
        await restoreBackedUpStubs()
        guard installedOK else {
            return false
        }

        await applyNativeDLLOverrides(
            dllOverrides,
            prefixPath: prefixPath,
            engine: engine,
            wineserver: wineserver,
            operationID: operationID
        )
        return true
    }

    private func executeSDKCabExtractPackage(
        _ pkg: NativeRuntimePackage,
        downloadedByID: [String: URL],
        mappings: [SDKCabExtractMapping],
        dllOverrides: [String: String],
        prefixPath: String,
        engine: WineEngineInfo,
        wineEnv: [String: String],
        wineserver: String,
        operationID: UUID,
        stepIndex: Int,
        stepTotal: Int,
        installBase: Double
    ) async -> Bool {
        operations.update(
            id: operationID,
            phase: "运行库 \(stepIndex)/\(stepTotal) · 部署 \(pkg.verb)",
            detail: "正在原生提取 \(pkg.displayName)…",
            progress: installBase
        )

        let supportDirSnapshot = vulmetSupportDir
        let hostCheck = await Task.detached(priority: .userInitiated) {
            WinetricksRunner.inspectHostTools(supportDir: supportDirSnapshot)
        }.value
        let cabextractPath = hostCheck.cabextractPath
        let wineRunner = engine.runner

        let extractErr: String? = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let prefixRoot = URL(fileURLWithPath: prefixPath, isDirectory: true)
            let tempDir = fm.temporaryDirectory.appendingPathComponent("vulmet-sdkcab-\(UUID().uuidString.prefix(8))", isDirectory: true)
            defer { try? fm.removeItem(at: tempDir) }
            do {
                try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
            } catch {
                return "无法创建临时解压目录：\(error.localizedDescription)"
            }

            for mapping in mappings {
                guard let cabURL = downloadedByID[mapping.artifactID] else {
                    return "缺少下载的 CAB 工件：\(mapping.artifactID)"
                }
                let subTmp = tempDir.appendingPathComponent(mapping.artifactID, isDirectory: true)
                try? fm.createDirectory(at: subTmp, withIntermediateDirectories: true)

                if let cabextractPath {
                    let res = Self.runProcessSync(
                        executable: cabextractPath,
                        arguments: ["-q", "-d", subTmp.path, "-L", "-F", mapping.memberFilename, cabURL.path],
                        environment: ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"],
                        currentDirectory: subTmp.path
                    )
                    guard res.exitCode == 0 else {
                        return "cabextract 提取 \(mapping.memberFilename) 失败（退出码 \(res.exitCode)）：\(res.stderr)"
                    }
                } else {
                    // Zero-dependency fallback via Wine built-in expand.exe
                    let res = Self.runProcessSync(
                        executable: wineRunner,
                        arguments: ["expand", cabURL.path, "-F:\(mapping.memberFilename)", subTmp.path],
                        environment: wineEnv,
                        currentDirectory: subTmp.path
                    )
                    guard res.exitCode == 0 else {
                        return "Wine expand 提取 \(mapping.memberFilename) 失败（退出码 \(res.exitCode)）"
                    }
                }

                let extractedCandidates = (try? fm.contentsOfDirectory(at: subTmp, includingPropertiesForKeys: nil)) ?? []
                guard let extractedFile = extractedCandidates.first(where: {
                    $0.lastPathComponent.caseInsensitiveCompare(mapping.memberFilename) == .orderedSame
                }) else {
                    return "CAB 提取后未找到目标文件 \(mapping.memberFilename)"
                }
                let destURL = prefixRoot.appendingPathComponent(mapping.destinationRelativePath)
                try? fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: destURL)
                do {
                    try fm.copyItem(at: extractedFile, to: destURL)
                } catch {
                    return "部署 \(destURL.lastPathComponent) 失败：\(error.localizedDescription)"
                }
            }
            return nil
        }.value

        if let extractErr {
            lastError = "\(pkg.verb) 部署失败：\(extractErr)"
            operations.appendLog(id: operationID, text: "[Vulmet] \(lastError ?? "")")
            return false
        }

        await applyNativeDLLOverrides(
            dllOverrides,
            prefixPath: prefixPath,
            engine: engine,
            wineserver: wineserver,
            operationID: operationID
        )

        let missing = await Task.detached(priority: .utility) {
            NativeRuntimeInstaller.missingVerificationFiles(for: pkg, prefixPath: prefixPath)
        }.value
        if !missing.isEmpty {
            lastError = "部署 \(pkg.verb) 后缺少关键 DLL：\(missing.joined(separator: ", "))"
            operations.appendLog(id: operationID, text: "[Vulmet] \(lastError ?? "")")
            return false
        }
        operations.appendLog(id: operationID, text: "[Vulmet] Verified native SDK deployment for \(pkg.verb)")
        return true
    }

    private func executeDirectXRedistPackage(
        _ pkg: NativeRuntimePackage,
        downloadedByID: [String: URL],
        cabPatternsX86: [String],
        cabPatternsX64: [String],
        dllPatterns: [String],
        dllOverrides: [String: String],
        registerXACT: Bool,
        prefixPath: String,
        engine: WineEngineInfo,
        wineEnv: [String: String],
        wineserver: String,
        operationID: UUID,
        stepIndex: Int,
        stepTotal: Int,
        installBase: Double
    ) async -> Bool {
        guard let redistURL = pkg.artifacts.first.flatMap({ downloadedByID[$0.id] }) else {
            lastError = "缺少 DirectX Redist 安装包缓存。"
            return false
        }
        operations.update(
            id: operationID,
            phase: "运行库 \(stepIndex)/\(stepTotal) · 部署 \(pkg.verb)",
            detail: "正在从微软 DirectX Redist 原生提取 \(pkg.verb) DLL…",
            progress: installBase
        )
        operations.appendLog(id: operationID, text: "[Vulmet] Deploying \(pkg.verb) natively from \(redistURL.lastPathComponent)")

        let supportDirSnapshot = vulmetSupportDir
        let hostCheck = await Task.detached(priority: .userInitiated) {
            WinetricksRunner.inspectHostTools(supportDir: supportDirSnapshot)
        }.value
        let cabextractPath = hostCheck.cabextractPath
        let wineRunner = engine.runner

        let deployResult: Result<[NativeRuntimeInstaller.XACTRegistrationCommand], Error> = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let prefixRoot = URL(fileURLWithPath: prefixPath, isDirectory: true)
            let sys32Dir = prefixRoot.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
            let syswow64Dir = prefixRoot.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
            try? fm.createDirectory(at: sys32Dir, withIntermediateDirectories: true)
            try? fm.createDirectory(at: syswow64Dir, withIntermediateDirectories: true)

            if let cabextractPath {
                let tempDir = fm.temporaryDirectory.appendingPathComponent("vulmet-dx-\(UUID().uuidString.prefix(8))", isDirectory: true)
                defer { try? fm.removeItem(at: tempDir) }
                do {
                    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                } catch {
                    return .failure(error)
                }

                func extractArch(cabPatterns: [String], destDir: URL, tag: String) throws -> [String] {
                    guard !cabPatterns.isEmpty else { return [] }
                    let cabDir = tempDir.appendingPathComponent("cabs-\(tag)", isDirectory: true)
                    try fm.createDirectory(at: cabDir, withIntermediateDirectories: true)
                    let toolEnv = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]
                    for pattern in cabPatterns {
                        let res = Self.runProcessSync(
                            executable: cabextractPath,
                            arguments: ["-q", "-d", cabDir.path, "-L", "-F", pattern, redistURL.path],
                            environment: toolEnv,
                            currentDirectory: cabDir.path
                        )
                        guard res.exitCode == 0 else {
                            throw NSError(
                                domain: "VulmetDirectX",
                                code: Int(res.exitCode),
                                userInfo: [NSLocalizedDescriptionKey: "cabextract 提取 \(pattern) 失败：\(res.stderr)"]
                            )
                        }
                    }
                    let innerCabs = ((try? fm.contentsOfDirectory(at: cabDir, includingPropertiesForKeys: nil)) ?? [])
                        .filter { $0.pathExtension.lowercased() == "cab" }
                        .sorted { $0.lastPathComponent < $1.lastPathComponent }
                    guard !innerCabs.isEmpty else {
                        throw NSError(
                            domain: "VulmetDirectX",
                            code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "DirectX Redist 中未匹配到 \(tag) CAB 归档"]
                        )
                    }
                    var deployed: [String] = []
                    for cab in innerCabs {
                        for dllPat in dllPatterns {
                            let res = Self.runProcessSync(
                                executable: cabextractPath,
                                arguments: ["-q", "-d", destDir.path, "-L", "-F", dllPat, cab.path],
                                environment: toolEnv,
                                currentDirectory: destDir.path
                            )
                            if res.exitCode == 0 {
                                deployed.append(cab.lastPathComponent)
                            }
                        }
                    }
                    return deployed
                }

                do {
                    _ = try extractArch(cabPatterns: cabPatternsX86, destDir: syswow64Dir, tag: "x86")
                    _ = try extractArch(cabPatterns: cabPatternsX64, destDir: sys32Dir, tag: "x64")
                    let xactCommands = registerXACT
                        ? NativeRuntimeInstaller.xactRegistrationCommands(prefixPath: prefixPath)
                        : []
                    return .success(xactCommands)
                } catch {
                    return .failure(error)
                }
            } else {
                // Zero-dependency fallback: self-extract directx_Jun2010_redist.exe via Wine & run DXSETUP /silent
                let winTempRel = "drive_c/windows/temp/vulmet_dx_\(UUID().uuidString.prefix(8))"
                let hostTempDir = prefixRoot.appendingPathComponent(winTempRel, isDirectory: true)
                defer { try? fm.removeItem(at: hostTempDir) }
                do {
                    try fm.createDirectory(at: hostTempDir, withIntermediateDirectories: true)
                } catch {
                    return .failure(error)
                }
                let winPath = "C:\\" + winTempRel.dropFirst("drive_c/".count).replacingOccurrences(of: "/", with: "\\")
                let extractRes = Self.runProcessSync(
                    executable: wineRunner,
                    arguments: [redistURL.path, "/Q", "/T:\(winPath)"],
                    environment: wineEnv,
                    currentDirectory: prefixPath
                )
                guard extractRes.exitCode == 0 else {
                    return .failure(NSError(
                        domain: "VulmetDirectX",
                        code: Int(extractRes.exitCode),
                        userInfo: [NSLocalizedDescriptionKey: "DirectX Redist 静默解压失败（退出码 \(extractRes.exitCode)）"]
                    ))
                }
                let dxsetup = hostTempDir.appendingPathComponent("DXSETUP.exe")
                let setupRes = Self.runProcessSync(
                    executable: wineRunner,
                    arguments: [dxsetup.path, "/silent"],
                    environment: wineEnv,
                    currentDirectory: hostTempDir.path
                )
                if fm.isExecutableFile(atPath: wineserver) {
                    _ = Self.runProcessSync(executable: wineserver, arguments: ["-w"], environment: wineEnv, currentDirectory: nil)
                }
                guard setupRes.exitCode == 0 || setupRes.exitCode == 3010 else {
                    return .failure(NSError(
                        domain: "VulmetDirectX",
                        code: Int(setupRes.exitCode),
                        userInfo: [NSLocalizedDescriptionKey: "DXSETUP /silent 执行失败（退出码 \(setupRes.exitCode)）"]
                    ))
                }
                return .success([])
            }
        }.value

        let xactCommandsToRegister: [NativeRuntimeInstaller.XACTRegistrationCommand]
        switch deployResult {
        case .success(let commands):
            xactCommandsToRegister = commands
        case .failure(let error):
            lastError = "部署 \(pkg.verb) 失败：\(error.localizedDescription)"
            operations.appendLog(id: operationID, text: "[Vulmet] \(lastError ?? "")")
            return false
        }

        await applyNativeDLLOverrides(
            dllOverrides,
            prefixPath: prefixPath,
            engine: engine,
            wineserver: wineserver,
            operationID: operationID
        )

        if registerXACT && !xactCommandsToRegister.isEmpty {
            operations.appendLog(
                id: operationID,
                text: "[Vulmet] Registering \(xactCommandsToRegister.count) XACT/XAudio2 DLL(s) via arch-matched regsvr32 /s"
            )
            await Task.detached(priority: .utility) {
                for cmd in xactCommandsToRegister {
                    _ = Self.runProcessSync(
                        executable: wineRunner,
                        arguments: cmd.wineArguments,
                        environment: wineEnv,
                        currentDirectory: prefixPath
                    )
                }
                if FileManager.default.isExecutableFile(atPath: wineserver) {
                    _ = Self.runProcessSync(executable: wineserver, arguments: ["-w"], environment: wineEnv, currentDirectory: nil)
                }
            }.value
        }

        let missing = await Task.detached(priority: .utility) {
            NativeRuntimeInstaller.missingVerificationFiles(for: pkg, prefixPath: prefixPath)
        }.value
        if !missing.isEmpty {
            lastError = "部署 \(pkg.verb) 后缺少关键 DLL：\(missing.joined(separator: ", "))"
            operations.appendLog(id: operationID, text: "[Vulmet] \(lastError ?? "")")
            return false
        }
        operations.appendLog(id: operationID, text: "[Vulmet] Verified native DirectX deployment for \(pkg.verb)")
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
        appendLiveLog("\n[Vulmet] Running winetricks auto-fix: \(verbs.joined(separator: ", "))\n")
        let ok = await runWinetricks(prefixPath: targetPrefix, wineRoot: wine, preset: nil, verbs: verbs, force: false)
        if ok {
            detectedMissingVerbs.removeAll()
            appendLiveLog("[Vulmet] Winetricks auto-fix completed.\n")
        }
    }

    func installDetectedVerb(_ verb: String, for item: LibraryItem?) async {
        let trimmedVerb = verb.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedVerb.isEmpty else { return }

        let itemPrefix = (item?.isLegacyCrossOverItem == false && item?.winePrefix.isEmpty == false)
            ? item?.winePrefix
            : nil
        let lastPrefix = (lastLaunchedItem?.isLegacyCrossOverItem == false && lastLaunchedItem?.winePrefix.isEmpty == false)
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

        appendLiveLog("\n[Vulmet] Installing detected missing runtime: \(trimmedVerb)\n")
        let ok = await runWinetricks(prefixPath: targetPrefix, wineRoot: wine, preset: nil, verbs: [trimmedVerb], force: false)
        if ok {
            let key = trimmedVerb.lowercased()
            detectedMissingVerbs.removeAll { $0.verb.lowercased() == key }
            appendLiveLog("[Vulmet] Runtime \(trimmedVerb) installed successfully.\n")
        }
    }

    func dismissDetectedVerb(_ verb: String) {
        let key = verb.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        detectedMissingVerbs.removeAll { $0.verb.lowercased() == key }
    }

}
