import Foundation
import VulmetKit

@MainActor
extension BackendService {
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

    /// Resolves the container's effective `WineRegistryEngineConfig` (preferring explicit root,
    /// then container's `last_booted_wine_root` / `pinned` / summary engine, then global default)
    /// so font registry mutations route cleanly through `WineRegistryCommandRunner` when the
    /// container has an active `wineserver`.
    private func resolveFontRegistryEngineConfig(
        prefixPath: String,
        explicitWineRoot: String?
    ) -> WineRegistryEngineConfig? {
        let normPrefix = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
        let meta = WineFontManager.readPrefixMetadata(root: URL(fileURLWithPath: normPrefix, isDirectory: true))
        let slot = ContainerEngineSlotConfig.parse(metadata: meta)
        let summary = prefixSummary(forPath: normPrefix)

        var candidateRoots: [String] = []
        let appendCandidate: (String?) -> Void = { raw in
            let norm = ContainerEnginePolicy.normalizeWineRoot(raw)
            guard !norm.isEmpty,
                  !LegacyCrossOverMigration.isProtectedCrossOverPath(norm),
                  !candidateRoots.contains(norm) else {
                return
            }
            candidateRoots.append(norm)
        }
        appendCandidate(explicitWineRoot)
        appendCandidate(slot.lastBootedWineRoot)
        appendCandidate(summary?.lastBootedWineRoot)
        appendCandidate(slot.pinnedWineRoot)
        appendCandidate(summary?.wineRoot)
        if let summary {
            appendCandidate(resolveEffectiveEngine(for: summary).resolution.wineRoot)
        }
        appendCandidate(preferredWineRoot)

        for root in candidateRoots {
            if let engine = resolveWineEngine(forRoot: root) {
                let wineserverPath = URL(fileURLWithPath: engine.wineRoot, isDirectory: true)
                    .appendingPathComponent("bin/wineserver").path
                if let cfg = WineRegistryEngineConfig.resolve(
                    wineBinaryPath: engine.runner,
                    wineserverPath: wineserverPath,
                    wineRoot: engine.wineRoot,
                    frameworksDir: engine.frameworksDir
                ) {
                    return cfg
                }
            }
        }
        if let fallback = resolveWineEngine(forRoot: "") {
            let wineserverPath = URL(fileURLWithPath: fallback.wineRoot, isDirectory: true)
                .appendingPathComponent("bin/wineserver").path
            return WineRegistryEngineConfig.resolve(
                wineBinaryPath: fallback.runner,
                wineserverPath: wineserverPath,
                wineRoot: fallback.wineRoot,
                frameworksDir: fallback.frameworksDir
            )
        }
        return nil
    }

    func applyCJKFonts(
        prefixPath: String?,
        wineRoot: String?,
        mode: String = "noto",
        smooth: String? = nil,
        dpi: Int? = nil,
        parentOperationID: UUID? = nil,
        progressRange: ClosedRange<Double> = 0.0...1.0
    ) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            lastError = "A Wine container is required."
            return false
        }
        let normalized = (try? WineFontManager.normalizeFontMode(mode)) ?? mode.lowercased()
        let ownsOperation = parentOperationID == nil
        let opTitle: String
        switch normalized {
        case "noto":
            opTitle = "应用全能标准 CJK 字库"
        case "lxgw":
            opTitle = "应用霞鹜新晰黑（轻量单字库）"
        case "galgame-cn":
            opTitle = "应用 Galgame-CN 统一黑体"
        default:
            opTitle = "恢复 Windows 原生字体"
        }
        let operationID = parentOperationID ?? operations.start(
            kind: .fontSetup,
            title: opTitle,
            phase: "准备中文字体配置…",
            detail: normalized,
            cancellable: true
        )
        let mapProgress: (Double) -> Double = { local in
            progressRange.lowerBound + min(1.0, max(0.0, local)) * (progressRange.upperBound - progressRange.lowerBound)
        }

        let requiredRoles: [(asset: ManagedCJKFontAsset, required: Bool)]
        switch normalized {
        case "noto":
            requiredRoles = [
                (FontCatalog.sansAsset, true),
                (FontCatalog.serifAsset, false),
                (FontCatalog.monoAsset, false),
            ]
        case "lxgw":
            requiredRoles = [
                (FontCatalog.lxgwSingleAsset, true),
            ]
        case "galgame-cn":
            requiredRoles = [
                (FontCatalog.sansAsset, true),
                (FontCatalog.monoAsset, false),
            ]
        default:
            requiredRoles = []
        }

        var resolvedURLs: [CJKFontRole: URL] = [:]
        var resolvedAdditionalWeights: [CJKFontRole: [URL]] = [:]
        var primaryDownloadError: String? = nil
        let needsPanCJK = !requiredRoles.isEmpty
        let preferredProxy = needsPanCJK ? await resolvePreferredProxyAsync() : nil

        if !requiredRoles.isEmpty {
            let spanPerAsset = 0.70 / Double(requiredRoles.count)
            for (idx, item) in requiredRoles.enumerated() {
                if cancelledOperationIDs.contains(operationID) {
                    if ownsOperation { cancelledOperationIDs.remove(operationID) }
                    return false
                }
                let asset = item.asset
                let baseProgress = 0.10 + Double(idx) * spanPerAsset
                let cachedURL = WineFontManager.cachedFontURL(for: asset, supportDir: vulmetSupportDir)
                let expectedCacheWeights: [(weight: ManagedCJKFontWeight, url: URL)] = asset.weightEntries.map { weight in
                    (weight, WineFontManager.cachedFontURL(for: weight, supportDir: vulmetSupportDir))
                }
                let prefixFontURL = URL(fileURLWithPath: targetRoot, isDirectory: true)
                    .appendingPathComponent("drive_c/windows/Fonts/\(asset.filename)")

                // Always check Cache/Fonts FIRST (never prefer prefixFontURL over Cache/Fonts) so
                // re-applying fonts overwrites previously-corrupted prefix TTFs from clean cached files,
                // and verify all configured multi-weight entries exist in the cache.
                let cacheSnapshot = await Task.detached(priority: .userInitiated) { () -> (allValid: Bool, primaryURL: URL?, additionalURLs: [URL]) in
                    var primaryURL: URL? = nil
                    var additionalURLs: [URL] = []
                    var allValid = true
                    for entry in expectedCacheWeights {
                        if FontCatalog.validateStaticTrueTypeFile(at: entry.url).isValid {
                            if entry.weight.isPrimary {
                                primaryURL = entry.url
                            } else {
                                additionalURLs.append(entry.url)
                            }
                        } else {
                            allValid = false
                        }
                    }
                    return (allValid, primaryURL, additionalURLs)
                }.value

                if cacheSnapshot.allValid, let primary = cacheSnapshot.primaryURL {
                    resolvedURLs[asset.role] = primary
                    if !cacheSnapshot.additionalURLs.isEmpty {
                        resolvedAdditionalWeights[asset.role] = cacheSnapshot.additionalURLs
                    }
                    continue
                }

                operations.update(
                    id: operationID,
                    phase: "下载开源字体：\(asset.zhRoleTitle)…",
                    progress: mapProgress(baseProgress)
                )
                do {
                    try await ensureCachedStaticTTF(
                        asset: asset,
                        cachedURL: cachedURL,
                        preferredProxy: preferredProxy,
                        progressBase: mapProgress(baseProgress),
                        progressSpan: mapProgress(baseProgress + spanPerAsset) - mapProgress(baseProgress),
                        operationID: operationID
                    )
                    let postDownload = await Task.detached(priority: .userInitiated) { () -> (primaryURL: URL?, additionalURLs: [URL]) in
                        var primaryURL: URL? = nil
                        var additionalURLs: [URL] = []
                        for entry in expectedCacheWeights {
                            if FontCatalog.validateStaticTrueTypeFile(at: entry.url).isValid {
                                if entry.weight.isPrimary {
                                    primaryURL = entry.url
                                } else {
                                    additionalURLs.append(entry.url)
                                }
                            }
                        }
                        return (primaryURL, additionalURLs)
                    }.value
                    if let primary = postDownload.primaryURL {
                        resolvedURLs[asset.role] = primary
                        if !postDownload.additionalURLs.isEmpty {
                            resolvedAdditionalWeights[asset.role] = postDownload.additionalURLs
                        }
                    } else {
                        let reason = "\(asset.filename) 静态 TrueType (00 01 00 00) 魔数校验失败"
                        if item.required { primaryDownloadError = reason }
                        appendConsole("[fonts] Warning: \(reason)")
                    }
                } catch {
                    if cancelledOperationIDs.contains(operationID) {
                        if ownsOperation { cancelledOperationIDs.remove(operationID) }
                        return false
                    }
                    if let cachedPrimary = cacheSnapshot.primaryURL {
                        resolvedURLs[asset.role] = cachedPrimary
                        if !cacheSnapshot.additionalURLs.isEmpty {
                            resolvedAdditionalWeights[asset.role] = cacheSnapshot.additionalURLs
                        }
                        appendConsole("[fonts] Warning: could not fetch full weights for \(asset.filename), using cached font(s): \(error.localizedDescription)")
                    } else {
                        let prefixValid = await Task.detached(priority: .userInitiated) {
                            FontCatalog.validateStaticTrueTypeFile(at: prefixFontURL).isValid
                        }.value
                        if prefixValid {
                            resolvedURLs[asset.role] = prefixFontURL
                            appendConsole("[fonts] Warning: could not fetch \(asset.filename), reusing existing container font while offline: \(error.localizedDescription)")
                        } else {
                            if item.required {
                                primaryDownloadError = error.localizedDescription
                            }
                            appendConsole("[fonts] Warning: could not fetch \(asset.filename) (\(item.required ? "required" : "optional fallback")): \(error.localizedDescription)")
                        }
                    }
                }
            }
        }

        if cancelledOperationIDs.contains(operationID) {
            if ownsOperation {
                cancelledOperationIDs.remove(operationID)
            }
            return false
        }

        let primaryAsset: ManagedCJKFontAsset = normalized == "lxgw" ? FontCatalog.lxgwSingleAsset : FontCatalog.sansAsset
        if needsPanCJK && resolvedURLs[primaryAsset.role] == nil {
            let detailSuffix = primaryDownloadError.map { "（\($0)）" } ?? ""
            let errMsg = "未能获取开源静态 TrueType 主力字体 \(primaryAsset.filename)\(detailSuffix)。请检查网络或代理设置后重试，或在容器字体设置中手动导入字体。"
            lastError = errMsg
            appendConsole("[fonts] Error: \(errMsg)")
            operations.appendLog(id: operationID, text: "[fonts] Error: \(errMsg)")
            if ownsOperation {
                operations.fail(id: operationID, error: errMsg)
            }
            return false
        }

        let fontSources = CJKFontSourceSet(
            sans: resolvedURLs[.sans],
            serif: resolvedURLs[.serif],
            mono: resolvedURLs[.mono],
            lxgwSingle: resolvedURLs[.lxgwSingle],
            additionalWeights: resolvedAdditionalWeights
        )

        operations.update(id: operationID, phase: "生成原生别名字库、修正比例度量与注册表…", progress: mapProgress(0.85))
        let effectiveWineRoot = wineRoot ?? preferredWineRoot
        let registryEngine = resolveFontRegistryEngineConfig(prefixPath: targetRoot, explicitWineRoot: wineRoot)
        let result: Result<FontApplyResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let res = try WineFontManager.applyCJKFontConfiguration(
                    prefixPath: targetRoot,
                    mode: mode,
                    panCJKFontSource: resolvedURLs[primaryAsset.role],
                    fontSources: fontSources,
                    wineRoot: effectiveWineRoot.isEmpty ? nil : effectiveWineRoot,
                    smooth: smooth,
                    dpi: dpi,
                    wineEngine: registryEngine
                )
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let applied):
            if needsPanCJK && !applied.panCJKFontInstalled {
                let errMsg = "开源 CJK 主力字体 \(primaryAsset.filename) 未能写入容器 Fonts 目录，请检查容器目录权限后重试。"
                lastError = errMsg
                appendConsole("[fonts] Error: \(errMsg)")
                operations.appendLog(id: operationID, text: "[fonts] Error: \(errMsg)")
                if ownsOperation {
                    operations.fail(id: operationID, error: errMsg)
                }
                return false
            }
            let degradedSuffix = applied.degradedRoles.isEmpty
                ? ""
                : " degraded=[\(applied.degradedRoles.joined(separator: ","))]"
            let msg = "[fonts] Applied mode=\(applied.normalizedMode) installed=[\(applied.installedManagedFiles.joined(separator: ","))] ttfPatched=\(applied.ttfPatched)\(degradedSuffix) totalFonts=\(applied.fonts.count)"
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

    /// Downloads a verified SIL OFL static `.ttf` asset (or extracts all configured weight `.ttf` entries
    /// from a single standard `.zip` using `/usr/bin/unzip` — never `7z`) into `Cache/Fonts/` and verifies
    /// SFNT magic `00 01 00 00` on every extracted font.
    private func ensureCachedStaticTTF(
        asset: ManagedCJKFontAsset,
        cachedURL: URL,
        preferredProxy: (url: String, host: String, port: Int)?,
        progressBase: Double,
        progressSpan: Double,
        operationID: UUID
    ) async throws {
        let cacheDir = cachedURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let archiveEntries: [(weight: ManagedCJKFontWeight, entryName: String)] = asset.weightEntries.compactMap { weight in
            guard let entryName = weight.archiveEntryName, !entryName.isEmpty else { return nil }
            return (weight, entryName)
        }
        guard !archiveEntries.isEmpty else {
            _ = try await downloadFileWithProxyFallback(
                url: asset.downloadURL,
                to: cachedURL,
                expectedHint: asset.expectedDownloadBytes,
                preferredProxy: preferredProxy,
                progressBase: progressBase,
                progressSpan: progressSpan,
                label: asset.filename,
                operationID: operationID,
                expectedSha256: asset.sha256,
                postDownloadValidator: { stagedURL in
                    if case .invalid(let reason) = FontCatalog.validateStaticTrueTypeFile(
                        at: stagedURL,
                        expectedFilename: asset.filename
                    ) {
                        throw NSError(
                            domain: "VulmetFonts",
                            code: 3,
                            userInfo: [NSLocalizedDescriptionKey: reason]
                        )
                    }
                }
            )
            return
        }

        let tempZip = cacheDir.appendingPathComponent(".\(asset.filename).\(UUID().uuidString.prefix(8)).zip")
        let tempExtractDir = cacheDir.appendingPathComponent(".\(asset.filename).extract.\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempZip)
            try? FileManager.default.removeItem(at: tempExtractDir)
        }

        _ = try await downloadFileWithProxyFallback(
            url: asset.downloadURL,
            to: tempZip,
            expectedHint: asset.expectedDownloadBytes,
            preferredProxy: preferredProxy,
            progressBase: progressBase,
            progressSpan: progressSpan * 0.85,
            label: "\(asset.filename) (.zip)",
            operationID: operationID,
            expectedSha256: asset.sha256
        )

        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            try fm.createDirectory(at: tempExtractDir, withIntermediateDirectories: true)
            let proc = Self.runProcessWithTimeoutSync(
                executable: "/usr/bin/unzip",
                arguments: ["-o", "-j", tempZip.path] + archiveEntries.map(\.entryName) + ["-d", tempExtractDir.path],
                environment: ProcessInfo.processInfo.environment,
                timeoutSeconds: 60.0
            )
            guard proc.exitCode == 0 else {
                throw NSError(
                    domain: "VulmetFonts",
                    code: Int(proc.exitCode),
                    userInfo: [NSLocalizedDescriptionKey: "解压 \(asset.filename) 失败（exit \(proc.exitCode)）"]
                )
            }
            for entry in archiveEntries {
                let extracted = tempExtractDir.appendingPathComponent(URL(fileURLWithPath: entry.entryName).lastPathComponent)
                guard fm.fileExists(atPath: extracted.path) else {
                    throw NSError(
                        domain: "VulmetFonts",
                        code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "压缩包中未找到 \(entry.entryName)"]
                    )
                }
                if case .invalid(let reason) = FontCatalog.validateStaticTrueTypeFile(
                    at: extracted,
                    expectedFilename: entry.weight.filename
                ) {
                    throw NSError(
                        domain: "VulmetFonts",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: reason]
                    )
                }
                let destURL = cacheDir.appendingPathComponent(entry.weight.filename)
                try DownloadSourceResolver.atomicReplaceFile(at: destURL, with: extracted)
            }
        }.value
    }

    func applyFontSmooth(
        prefixPath: String?,
        wineRoot: String?,
        mode: String
    ) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            lastError = "A Wine container is required."
            return false
        }
        let registryEngine = resolveFontRegistryEngineConfig(prefixPath: targetRoot, explicitWineRoot: wineRoot)
        let operationID = operations.start(
            kind: .fontSetup,
            title: "配置字体平滑",
            phase: "写入 user.reg FontSmoothing (\(mode))…",
            detail: targetRoot,
            cancellable: false
        )
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                try WineFontManager.applyFontSmoothing(
                    prefixPath: targetRoot,
                    mode: mode,
                    wineEngine: registryEngine
                )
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
        lastError = nil
        let registryEngine = resolveFontRegistryEngineConfig(prefixPath: prefixPath, explicitWineRoot: wineRoot)
        let operationID = operations.start(
            kind: .fontSetup,
            title: "清理冲突字库",
            phase: "扫描并清理冲突字体文件…",
            detail: prefixPath,
            cancellable: false
        )
        let result: Result<FontCleanupResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try WineFontManager.cleanConflictingFonts(
                    prefixPath: prefixPath,
                    wineEngine: registryEngine
                ))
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
        directoryURL: URL,
        smooth: String? = nil
    ) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            lastError = "A Wine container is required."
            return false
        }
        let registryEngine = resolveFontRegistryEngineConfig(prefixPath: targetRoot, explicitWineRoot: wineRoot)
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
                    smooth: smooth,
                    wineEngine: registryEngine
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

    func refreshPrefixFonts(prefixPath: String?) async {
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            selectedPrefixFonts = []
            return
        }
        let fonts = await Task.detached(priority: .utility) {
            WineFontManager.listPrefixFonts(prefixPath: targetRoot)
        }.value
        selectedPrefixFonts = fonts.map(Self.mapManagedFontItem)
    }

    func addCustomFonts(prefixPath: String?, urls: [URL]) async -> Bool {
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
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            lastError = "A Wine container is required."
            return false
        }
        let registryEngine = resolveFontRegistryEngineConfig(prefixPath: targetRoot, explicitWineRoot: nil)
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
                return .success(try WineFontManager.addCustomFonts(
                    prefixPath: targetRoot,
                    urls: urlsToCopy,
                    wineEngine: registryEngine
                ))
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

    func removeCustomFont(prefixPath: String?, filename: String) async -> Bool {
        lastError = nil
        guard let targetRoot = resolveContainerRoot(prefixPath: prefixPath) else {
            lastError = "A Wine container is required."
            return false
        }
        let registryEngine = resolveFontRegistryEngineConfig(prefixPath: targetRoot, explicitWineRoot: nil)
        let operationID = operations.start(
            kind: .fontSetup,
            title: "移除自定义字体",
            phase: "移除 \(filename)…",
            detail: targetRoot,
            cancellable: false
        )
        let result: Result<[ManagedPrefixFontItem], Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try WineFontManager.removeCustomFont(
                    prefixPath: targetRoot,
                    filename: filename,
                    wineEngine: registryEngine
                ))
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
}
