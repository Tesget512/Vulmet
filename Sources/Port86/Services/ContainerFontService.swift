import Foundation
import Port86Kit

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
                let cachedURL = WineFontManager.cachedFontURL(for: asset, supportDir: port86SupportDir)
                let expectedCacheWeights: [(weight: ManagedCJKFontWeight, url: URL)] = asset.weightEntries.map { weight in
                    (weight, WineFontManager.cachedFontURL(for: weight, supportDir: port86SupportDir))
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
                    panCJKFontSource: resolvedURLs[primaryAsset.role],
                    fontSources: fontSources,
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
            try await downloadFileWithProxyFallback(
                url: asset.downloadURL,
                to: cachedURL,
                expectedHint: asset.expectedDownloadBytes,
                preferredProxy: preferredProxy,
                progressBase: progressBase,
                progressSpan: progressSpan,
                label: asset.filename,
                operationID: operationID
            )
            return
        }

        let tempZip = cacheDir.appendingPathComponent(".\(asset.filename).\(UUID().uuidString.prefix(8)).zip")
        let tempExtractDir = cacheDir.appendingPathComponent(".\(asset.filename).extract.\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempZip)
            try? FileManager.default.removeItem(at: tempExtractDir)
        }

        try await downloadFileWithProxyFallback(
            url: asset.downloadURL,
            to: tempZip,
            expectedHint: asset.expectedDownloadBytes,
            preferredProxy: preferredProxy,
            progressBase: progressBase,
            progressSpan: progressSpan * 0.85,
            label: "\(asset.filename) (.zip)",
            operationID: operationID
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
                    domain: "Port86Fonts",
                    code: Int(proc.exitCode),
                    userInfo: [NSLocalizedDescriptionKey: "解压 \(asset.filename) 失败（exit \(proc.exitCode)）"]
                )
            }
            for entry in archiveEntries {
                let extracted = tempExtractDir.appendingPathComponent(URL(fileURLWithPath: entry.entryName).lastPathComponent)
                guard fm.fileExists(atPath: extracted.path) else {
                    throw NSError(
                        domain: "Port86Fonts",
                        code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "压缩包中未找到 \(entry.entryName)"]
                    )
                }
                if case .invalid(let reason) = FontCatalog.validateStaticTrueTypeFile(at: extracted) {
                    throw NSError(
                        domain: "Port86Fonts",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: reason]
                    )
                }
                let destURL = cacheDir.appendingPathComponent(entry.weight.filename)
                if fm.fileExists(atPath: destURL.path) {
                    try fm.removeItem(at: destURL)
                }
                try fm.moveItem(at: extracted, to: destURL)
            }
        }.value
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
}
