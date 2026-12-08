import AppKit
import Foundation
import Port86Kit

// MARK: - Container Runtime & Winetricks Service

@MainActor
extension BackendService {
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
            mapProgress: mapProgress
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
                mapProgress: mapProgress
            )
            guard tailOK else { return false }
        }

        if ownsOperation {
            await refreshPrefixes()
        }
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
        mapProgress: (Double) -> Double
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
            try await downloadFileWithProxyFallback(
                url: WinetricksRunner.upstreamDownloadURL,
                to: managedURL,
                expectedHint: 1_200_000,
                preferredProxy: preferredProxy,
                progressBase: progressStart,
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
                return managedURL.path
            case .success(false):
                lastError = "下载的 Winetricks 脚本校验失败，请检查网络连接或代理设置。"
                return nil
            case .failure(let err):
                throw err
            }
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
        mapProgress: (Double) -> Double
    ) async -> Bool {
        let dlStart = mapProgress(Double(completedSteps) / Double(max(1, orderedTotal)))
        guard let resolvedWinetricksPath = await resolveManagedWinetricksScript(
            verbs: verbs,
            supportDir: supportDir,
            operationID: operationID,
            progressStart: dlStart
        ) else {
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

}
