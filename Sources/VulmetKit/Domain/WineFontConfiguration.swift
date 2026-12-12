import Foundation

extension WineFontManager {
    // MARK: - Conflict Cleanup

    @discardableResult
    public static func cleanupLegacyMacOSSymlinks(in fontsDir: URL) -> [String] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: fontsDir, includingPropertiesForKeys: nil) else {
            return []
        }
        var removed: [String] = []
        for entry in entries.sorted(by: { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }) {
            guard let rawTarget = try? fm.destinationOfSymbolicLink(atPath: entry.path) else {
                continue
            }
            if legacyMacOSSymlinkNames.contains(entry.lastPathComponent)
                || rawTarget.hasPrefix("/System/Library/Fonts/")
                || rawTarget.hasPrefix("/System/Library/AssetsV2/com_apple_MobileAsset_Font") {
                if (try? fm.removeItem(at: entry)) != nil {
                    removed.append(entry.lastPathComponent)
                }
            }
        }
        return removed
    }

    @discardableResult
    public static func cleanConflictingFonts(
        prefixPath: String,
        keepFiles: [String] = managedCJKKeepFiles,
        wineEngine: WineRegistryEngineConfig? = nil,
        isPrefixOnline: ((String) -> Bool)? = nil
    ) throws -> FontCleanupResult {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let fm = FileManager.default
        let fontsDir = root.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        let keepLower = Set(keepFiles.map { $0.lowercased() })
        return try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            let online = (isPrefixOnline ?? WineRegistryCommandRunner.isPrefixOnline)(root.path)
            if online && wineEngine == nil {
                throw WineFontError.activeWineserverRequiresEngine(root.path)
            }

            var removed: [String] = []
            var kept: [String] = []
            var freedBytes: UInt64 = 0

            if let entries = try? fm.contentsOfDirectory(
                at: fontsDir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
            ) {
                for entry in entries.sorted(by: { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }) {
                    let vals = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
                    if vals?.isDirectory == true { continue }
                    let ext = entry.pathExtension.lowercased()
                    if !conflictingExtensions.contains(ext) {
                        kept.append(entry.lastPathComponent)
                        continue
                    }
                    if keepLower.contains(entry.lastPathComponent.lowercased()) {
                        kept.append(entry.lastPathComponent)
                        continue
                    }
                    if vals?.isSymbolicLink != true {
                        freedBytes += UInt64(max(0, vals?.fileSize ?? 0))
                    }
                    try fm.removeItem(at: entry)
                    removed.append(entry.lastPathComponent)
                }
            }

            let removedLower = Set(removed.map { $0.lowercased() })
            var removedRegEntries: [String] = []
            let sysRegURL = root.appendingPathComponent("system.reg")

            if online, let engine = wineEngine {
                let sysText = WineRegistryEditor.readRegistryFileIfExists(at: sysRegURL)
                let existing = WineRegistryEditor.readSectionValues(in: sysText, section: systemRegFontsSection)
                var seen = Set<String>()
                for (regName, regVal) in existing {
                    let filePart = regVal.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init)?.lowercased() ?? ""
                    if (removedLower.contains(filePart) || regName.lowercased().hasPrefix("port86")),
                       seen.insert(regName.lowercased()).inserted {
                        removedRegEntries.append(regName)
                    }
                }
                for removedFile in removed {
                    let stem = URL(fileURLWithPath: removedFile).deletingPathExtension().lastPathComponent
                    let fallbackName = "\(stem) (TrueType)"
                    if seen.insert(fallbackName.lowercased()).inserted {
                        removedRegEntries.append(fallbackName)
                    }
                }
                if !removedRegEntries.isEmpty {
                    try executeFontRegistryBatchOnline(
                        FontRegistryMutationBatch(fontsRemovals: removedRegEntries),
                        prefixRoot: root,
                        engine: engine,
                        isPrefixOnline: isPrefixOnline
                    )
                }
            } else {
                try WineRegistryEditor.updateRegistryFile(at: sysRegURL, createIfMissing: false) { sysText in
                    let existing = WineRegistryEditor.readSectionValues(in: sysText, section: systemRegFontsSection)
                    var removals = Set<String>()
                    for (regName, regVal) in existing {
                        let filePart = regVal.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init)?.lowercased() ?? ""
                        // Legacy compatibility: also purge any orphan `Port86*` synthetic font registry keys
                        // left over from pre-Vulmet containers when cleaning up fonts.
                        if removedLower.contains(filePart) || regName.lowercased().hasPrefix("port86") {
                            removals.insert("\"\(WineRegistryEditor.escapeRegString(regName))\"")
                            removedRegEntries.append(regName)
                        }
                    }
                    guard !removals.isEmpty else { return sysText }
                    return WineRegistryEditor.applySectionMutations(
                        in: sysText,
                        section: systemRegFontsSection,
                        updates: [],
                        removals: removals
                    )
                }
            }

            return FontCleanupResult(
                removedFiles: removed,
                keptFiles: kept,
                freedBytes: freedBytes,
                removedRegistryEntries: removedRegEntries
            )
        }
    }

    // MARK: - CJK / Galgame-CN Configuration

    @discardableResult
    public static func applyCJKFontConfiguration(
        prefixPath: String,
        mode: String,
        panCJKFontSource: URL?,
        fontSources: CJKFontSourceSet? = nil,
        wineRoot: String? = nil,
        smooth: String? = nil,
        dpi: Int? = nil,
        wineEngine: WineRegistryEngineConfig? = nil,
        isPrefixOnline: ((String) -> Bool)? = nil
    ) throws -> FontApplyResult {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let normalizedMode = try normalizeFontMode(mode)
        return try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            let online = (isPrefixOnline ?? WineRegistryCommandRunner.isPrefixOnline)(root.path)
            let effectiveEngine = resolveOnlineRegistryEngine(explicit: wineEngine, wineRoot: wineRoot)
            if online && effectiveEngine == nil {
                throw WineFontError.activeWineserverRequiresEngine(root.path)
            }

            let fm = FileManager.default
            let fontsDir = root.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
            try fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)

            let stageDir = fontsDir.appendingPathComponent(
                ".vulmet-font-stage-\(UUID().uuidString.prefix(8))",
                isDirectory: true
            )
            defer { try? fm.removeItem(at: stageDir) }

            struct StagedFontCommit {
                let stagedURL: URL
                let destURL: URL
                let obsoletePartnerURL: URL?
            }
            var pendingCommits: [StagedFontCommit] = []
            var pendingRoleRemovals: [(roles: [CJKFontRole], removeRawTTF: Bool)] = []

            func writeToStage(filename: String, data: Data) throws -> URL {
                try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
                let url = stageDir.appendingPathComponent(filename)
                try data.write(to: url, options: .atomic)
                return url
            }

            let isStandardMultiStyle = normalizedMode == "noto"
            let isLXGWSingle = normalizedMode == "lxgw"
            let isGalgameCN = normalizedMode == "galgame-cn"
            let panCJKActive = isStandardMultiStyle || isLXGWSingle || isGalgameCN

            var ttfPatched = false
            var installedAssets: [CJKFontRole: ManagedCJKFontAsset] = [:]
            var installedWeights: [CJKFontRole: [(weight: ManagedCJKFontWeight, installedFilename: String)]] = [:]
            var installedPrimaryFilenames: [CJKFontRole: String] = [:]
            var degradedRoles: [String] = []

            // Phase 1: Validate, patch, pack, and stage all new font files before deleting or
            // replacing any existing files in `drive_c/windows/Fonts` so failure never leaves partial state.
            func stageManagedAsset(
                _ asset: ManagedCJKFontAsset,
                source: URL?,
                additionalSources: [URL] = [],
                aliases: [FontFamilyAlias] = []
            ) throws -> Bool {
                var explicitByFilename: [String: URL] = [:]
                for extra in additionalSources {
                    explicitByFilename[extra.lastPathComponent.lowercased()] = extra
                }

                var roleInstalledWeights: [(weight: ManagedCJKFontWeight, installedFilename: String)] = []
                var primaryPresent = false

                for weight in asset.weightEntries {
                    let destTTF = fontsDir.appendingPathComponent(weight.filename)
                    let destTTC = fontsDir.appendingPathComponent(weight.ttcFilename)
                    let resolvedSource: URL?
                    if weight.isPrimary {
                        resolvedSource = source ?? explicitByFilename[weight.filename.lowercased()]
                    } else if let explicit = explicitByFilename[weight.filename.lowercased()] {
                        resolvedSource = explicit
                    } else if let primarySource = source {
                        let sibling = primarySource
                            .deletingLastPathComponent()
                            .appendingPathComponent(weight.filename)
                        if fm.fileExists(atPath: sibling.path),
                           FontCatalog.validateStaticTrueTypeFile(at: sibling).isValid {
                            resolvedSource = sibling
                        } else {
                            resolvedSource = nil
                        }
                    } else {
                        resolvedSource = nil
                    }

                    if let src = resolvedSource, fm.fileExists(atPath: src.path) {
                        guard FontCatalog.validateStaticTrueTypeFile(at: src).isValid else {
                            throw WineFontError.invalidFontFilename(src.lastPathComponent)
                        }
                        let rawData = try Data(contentsOf: src)
                        let (patchedTTF, patchRes) = patchPanCJKTTFDataForWine(rawData, filename: weight.filename)
                        if patchRes.patched {
                            ttfPatched = true
                        }

                        if !aliases.isEmpty,
                           let ttcData = buildAliasedTTCData(
                               fromPatchedTTF: patchedTTF,
                               aliases: aliases,
                               subfamily: weight.subfamilyName
                           ) {
                            let stagedURL = try writeToStage(filename: weight.ttcFilename, data: ttcData)
                            pendingCommits.append(StagedFontCommit(
                                stagedURL: stagedURL,
                                destURL: destTTC,
                                obsoletePartnerURL: destTTF
                            ))
                            roleInstalledWeights.append((weight, weight.ttcFilename))
                            if weight.isPrimary {
                                primaryPresent = true
                                installedPrimaryFilenames[asset.role] = weight.ttcFilename
                            }
                        } else {
                            let stagedURL = try writeToStage(filename: weight.filename, data: patchedTTF)
                            pendingCommits.append(StagedFontCommit(
                                stagedURL: stagedURL,
                                destURL: destTTF,
                                obsoletePartnerURL: destTTC
                            ))
                            roleInstalledWeights.append((weight, weight.filename))
                            if weight.isPrimary {
                                primaryPresent = true
                                installedPrimaryFilenames[asset.role] = weight.filename
                            }
                        }
                    } else if fm.fileExists(atPath: destTTC.path) && FontCatalog.validateFontFile(at: destTTC).isValid {
                        roleInstalledWeights.append((weight, weight.ttcFilename))
                        if weight.isPrimary {
                            primaryPresent = true
                            installedPrimaryFilenames[asset.role] = weight.ttcFilename
                        }
                    } else if fm.fileExists(atPath: destTTF.path)
                                && (weight.isPrimary || FontCatalog.validateStaticTrueTypeFile(at: destTTF).isValid) {
                        let rawData = try Data(contentsOf: destTTF)
                        let (patchedTTF, patchRes) = patchPanCJKTTFDataForWine(rawData, filename: weight.filename)
                        if patchRes.patched {
                            ttfPatched = true
                            let stagedURL = try writeToStage(filename: weight.filename, data: patchedTTF)
                            pendingCommits.append(StagedFontCommit(
                                stagedURL: stagedURL,
                                destURL: destTTF,
                                obsoletePartnerURL: nil
                            ))
                        }
                        roleInstalledWeights.append((weight, weight.filename))
                        if weight.isPrimary {
                            primaryPresent = true
                            installedPrimaryFilenames[asset.role] = weight.filename
                        }
                    }
                }

                if primaryPresent {
                    installedAssets[asset.role] = asset
                    installedWeights[asset.role] = roleInstalledWeights
                }
                return primaryPresent
            }

            func removeManagedFiles(for roles: [CJKFontRole], removeRawTTF: Bool) {
                for role in roles {
                    let asset = FontCatalog.managedAsset(for: role)
                    for weight in asset.weightEntries {
                        let ttcURL = fontsDir.appendingPathComponent(weight.ttcFilename)
                        if fm.fileExists(atPath: ttcURL.path) || (try? fm.destinationOfSymbolicLink(atPath: ttcURL.path)) != nil {
                            try? fm.removeItem(at: ttcURL)
                        }
                        if removeRawTTF {
                            let ttfURL = fontsDir.appendingPathComponent(weight.filename)
                            if fm.fileExists(atPath: ttfURL.path) || (try? fm.destinationOfSymbolicLink(atPath: ttfURL.path)) != nil {
                                try? fm.removeItem(at: ttfURL)
                            }
                        }
                    }
                }
            }

            if isStandardMultiStyle {
                pendingRoleRemovals.append(([.lxgwSingle], true))
                let sansSource = fontSources?.sans ?? panCJKFontSource
                let serifSource = fontSources?.serif
                let monoSource = fontSources?.mono

                let serifOK = try stageManagedAsset(
                    FontCatalog.serifAsset,
                    source: serifSource,
                    additionalSources: fontSources?.additionalWeights[.serif] ?? [],
                    aliases: FontCatalog.standardSerifAliases
                )
                if !serifOK { degradedRoles.append(CJKFontRole.serif.rawValue) }
                let monoOK = try stageManagedAsset(
                    FontCatalog.monoAsset,
                    source: monoSource,
                    additionalSources: fontSources?.additionalWeights[.mono] ?? [],
                    aliases: FontCatalog.standardMonoAndKRAliases
                )
                if !monoOK { degradedRoles.append(CJKFontRole.mono.rawValue) }

                var sansAliases = FontCatalog.standardSansAliases
                if !serifOK { sansAliases += FontCatalog.standardSerifAliases }
                if !monoOK { sansAliases += FontCatalog.standardMonoAndKRAliases }
                _ = try stageManagedAsset(
                    FontCatalog.sansAsset,
                    source: sansSource,
                    additionalSources: fontSources?.additionalWeights[.sans] ?? [],
                    aliases: sansAliases
                )
            } else if isLXGWSingle {
                pendingRoleRemovals.append(([.sans, .serif, .mono], true))
                let lxgwSource = fontSources?.lxgwSingle ?? panCJKFontSource
                _ = try stageManagedAsset(
                    FontCatalog.lxgwSingleAsset,
                    source: lxgwSource,
                    additionalSources: fontSources?.additionalWeights[.lxgwSingle] ?? [],
                    aliases: FontCatalog.lxgwSingleAliases
                )
            } else if isGalgameCN {
                pendingRoleRemovals.append(([.serif, .lxgwSingle], true))
                let sansSource = fontSources?.sans ?? panCJKFontSource
                let monoSource = fontSources?.mono
                var monoOK = false
                if let monoSource {
                    let krOnlyAliases = Array(FontCatalog.standardMonoAndKRAliases.dropFirst())
                    monoOK = try stageManagedAsset(
                        FontCatalog.monoAsset,
                        source: monoSource,
                        additionalSources: fontSources?.additionalWeights[.mono] ?? [],
                        aliases: krOnlyAliases
                    )
                } else {
                    pendingRoleRemovals.append(([.mono], true))
                }
                var galgameSansAliases = FontCatalog.galgameCNSansAliases
                if !monoOK {
                    galgameSansAliases += Array(FontCatalog.standardMonoAndKRAliases.dropFirst())
                }
                _ = try stageManagedAsset(
                    FontCatalog.sansAsset,
                    source: sansSource,
                    additionalSources: fontSources?.additionalWeights[.sans] ?? [],
                    aliases: galgameSansAliases
                )
            } else {
                // reset / windows-native: remove all Vulmet-managed CJK alias `.ttc` and raw `.ttf`
                // files cleanly so no unregistered orphan managed fonts linger in FreeType's scan.
                pendingRoleRemovals.append(([.sans, .serif, .mono, .lxgwSingle], true))
            }

            // Phase 2: Commit staged font files atomically into `fontsDir`, then clean up
            // legacy macOS symlinks and obsolete managed roles.
            for commit in pendingCommits {
                if (try? fm.destinationOfSymbolicLink(atPath: commit.destURL.path)) != nil {
                    try fm.removeItem(at: commit.destURL)
                    try fm.moveItem(at: commit.stagedURL, to: commit.destURL)
                } else if fm.fileExists(atPath: commit.destURL.path) {
                    _ = try fm.replaceItemAt(commit.destURL, withItemAt: commit.stagedURL)
                } else {
                    try fm.moveItem(at: commit.stagedURL, to: commit.destURL)
                }
                if let partner = commit.obsoletePartnerURL,
                   fm.fileExists(atPath: partner.path) || (try? fm.destinationOfSymbolicLink(atPath: partner.path)) != nil {
                    try? fm.removeItem(at: partner)
                }
            }
            _ = cleanupLegacyMacOSSymlinks(in: fontsDir)
            for removal in pendingRoleRemovals {
                removeManagedFiles(for: removal.roles, removeRawTTF: removal.removeRawTTF)
            }

            let primaryAsset: ManagedCJKFontAsset = isLXGWSingle ? FontCatalog.lxgwSingleAsset : FontCatalog.sansAsset
            let panCJKInstalled = installedAssets[primaryAsset.role] != nil

            let effectiveSansFamily: String
            let effectiveSerifFamily: String
            let effectiveMonoFamily: String
            let sansFilename: String
            let serifFilename: String
            let monoFilename: String

            if isLXGWSingle {
                effectiveSansFamily = FontCatalog.lxgwSingleAsset.familyName
                effectiveSerifFamily = FontCatalog.lxgwSingleAsset.familyName
                effectiveMonoFamily = FontCatalog.lxgwSingleAsset.familyName
                let f = installedPrimaryFilenames[.lxgwSingle] ?? FontCatalog.lxgwSingleAsset.filename
                sansFilename = f
                serifFilename = f
                monoFilename = f
            } else if isGalgameCN {
                effectiveSansFamily = FontCatalog.sansAsset.familyName
                effectiveSerifFamily = FontCatalog.sansAsset.familyName
                effectiveMonoFamily = FontCatalog.sansAsset.familyName
                let sf = installedPrimaryFilenames[.sans] ?? FontCatalog.sansAsset.filename
                sansFilename = sf
                serifFilename = sf
                monoFilename = installedPrimaryFilenames[.mono] ?? sf
            } else {
                effectiveSansFamily = FontCatalog.sansAsset.familyName
                effectiveSerifFamily = installedAssets[.serif]?.familyName ?? effectiveSansFamily
                effectiveMonoFamily = installedAssets[.mono]?.familyName ?? effectiveSansFamily
                sansFilename = installedPrimaryFilenames[.sans] ?? FontCatalog.sansAsset.filename
                serifFilename = installedPrimaryFilenames[.serif] ?? sansFilename
                monoFilename = installedPrimaryFilenames[.mono] ?? sansFilename
            }

            // Build canonical registry mutations shared by online (WineRegistryCommandRunner)
            // and offline (safe direct `.reg` write) paths.
            let sysRegURL = root.appendingPathComponent("system.reg")
            let existingSysTextForScan = WineRegistryEditor.readRegistryFileIfExists(at: sysRegURL)

            var batch = FontRegistryMutationBatch(deleteWineReplacementsSection: true)
            batch.fontsUpdates = baseSystemFontEntries(wineRoot: wineRoot).map { entry in
                .init(name: entry.regName, value: entry.ntPath)
            }
            var fontRemovalSeen = Set<String>()
            func appendFontRemoval(_ name: String) {
                if fontRemovalSeen.insert(name.lowercased()).inserted {
                    batch.fontsRemovals.append(name)
                }
            }
            appendFontRemoval("Noto Sans CJK SC (OpenType)")
            appendFontRemoval("Noto Sans CJK SC Regular (OpenType)")
            appendFontRemoval("Noto Sans CJK SC Bold (OpenType)")
            // Legacy compatibility: strip any orphan `Port86*` font registry keys from pre-Vulmet
            // prefixes whenever font configuration is reapplied or reset.
            for (regName, _) in WineRegistryEditor.readSectionValues(in: existingSysTextForScan, section: systemRegFontsSection)
                where regName.lowercased().hasPrefix("port86") {
                appendFontRemoval(regName)
            }
            if panCJKActive && panCJKInstalled {
                for asset in FontCatalog.managedCJKAssets {
                    if let entries = installedWeights[asset.role] {
                        for entry in entries {
                            batch.fontsUpdates.append(.init(
                                name: entry.weight.registryDisplayName,
                                value: entry.installedFilename
                            ))
                        }
                    } else {
                        for weight in asset.weightEntries {
                            appendFontRemoval(weight.registryDisplayName)
                        }
                    }
                }
            } else if !panCJKActive {
                for weight in FontCatalog.allManagedCJKWeights {
                    appendFontRemoval(weight.registryDisplayName)
                }
                appendFontRemoval("LXGW Neo Xi Hei Plus (TrueType)")
            }

            // FontSubstitutes
            if panCJKActive {
                batch.substitutesUpdates = cjkFontSubstitutes(
                    sansFamily: effectiveSansFamily,
                    serifFamily: effectiveSerifFamily,
                    monoFamily: effectiveMonoFamily
                ).map { .init(name: $0.key, value: $0.value) }
                // Explicitly remove real UI/Latin fonts from FontSubstitutes so Wine honors their
                // FontLink\SystemLink entries (healing prefixes that previously substituted Tahoma/Arial).
                batch.substitutesRemovals = systemLinkOnlyUIFonts
            } else {
                var removals: [String] = []
                removals.append(contentsOf: dialogFontKeys)
                removals.append(contentsOf: systemLinkOnlyUIFonts)
                removals.append(contentsOf: managedFontSubstitutes)
                removals.append(contentsOf: shiftJISToGB2312Keys.map { "\($0),128" })
                batch.substitutesRemovals = removals
            }

            // FontLink\SystemLink
            if panCJKActive && panCJKInstalled {
                func uniqueFilenames(_ filenames: [String]) -> [String] {
                    var unique: [String] = []
                    var seen = Set<String>()
                    for file in filenames where !file.isEmpty {
                        if seen.insert(file.lowercased()).inserted {
                            unique.append(file)
                        }
                    }
                    return unique
                }
                let serifTargetSet = Set(standardSerifReplacementKeys.map { $0.lowercased() })
                let monoTargetSet = Set(standardMonoAndKRReplacementKeys.map { $0.lowercased() })

                let lxgwChain = uniqueFilenames([sansFilename])
                let sansChain = uniqueFilenames([sansFilename, monoFilename])
                let serifChain = uniqueFilenames([serifFilename, sansFilename, monoFilename])
                let monoChain = uniqueFilenames([monoFilename, sansFilename])

                batch.systemLinkUpdates = fontLinkTargets.map { target in
                    let low = target.lowercased()
                    let chain: [String]
                    if isLXGWSingle {
                        chain = lxgwChain
                    } else if isGalgameCN {
                        chain = sansChain
                    } else if serifTargetSet.contains(low) {
                        chain = serifChain
                    } else if monoTargetSet.contains(low) {
                        chain = monoChain
                    } else {
                        chain = sansChain
                    }
                    return .init(name: target, values: chain)
                }
            } else {
                batch.systemLinkRemovals = fontLinkTargets
            }

            // HKCU\Software\Wine\Fonts\Replacements
            if panCJKActive {
                let serifSet = Set(standardSerifReplacementKeys.map { $0.lowercased() })
                let monoSet = Set(standardMonoAndKRReplacementKeys.map { $0.lowercased() })
                batch.wineReplacementsUpdates = panCJKReplacementKeys.map { name in
                    let low = name.lowercased()
                    let targetFamily: String
                    if isStandardMultiStyle {
                        if serifSet.contains(low) {
                            targetFamily = effectiveSerifFamily
                        } else if monoSet.contains(low) {
                            targetFamily = effectiveMonoFamily
                        } else {
                            targetFamily = effectiveSansFamily
                        }
                    } else {
                        targetFamily = effectiveSansFamily
                    }
                    return .init(name: name, value: targetFamily)
                }
            }

            if online, let engine = effectiveEngine {
                try executeFontRegistryBatchOnline(
                    batch,
                    prefixRoot: root,
                    engine: engine,
                    isPrefixOnline: isPrefixOnline
                )
            } else {
                // Safe direct offline `.reg` updates under per-prefix lock.
                let sysSnapshot = try WineRegistryEditor.readRegistryFileWithEncoding(at: sysRegURL)
                var sysText = (sysSnapshot.existedOnDisk && sysSnapshot.originalByteCount == 0 && sysSnapshot.text.isEmpty)
                    ? WineRegistryEditor.defaultRegistryHeader
                    : sysSnapshot.text

                let fontUpdates = batch.fontsUpdates.map {
                    (
                        key: "\"\(WineRegistryEditor.escapeRegString($0.name))\"",
                        value: "\"\(WineRegistryEditor.escapeRegString($0.value))\""
                    )
                }
                let fontRemovals = Set(batch.fontsRemovals.map { "\"\(WineRegistryEditor.escapeRegString($0))\"" })
                sysText = WineRegistryEditor.applySectionMutations(
                    in: sysText,
                    section: systemRegFontsSection,
                    updates: fontUpdates,
                    removals: fontRemovals
                )

                let subUpdates = batch.substitutesUpdates.map {
                    (
                        key: "\"\(WineRegistryEditor.escapeRegString($0.name))\"",
                        value: "\"\(WineRegistryEditor.escapeRegString($0.value))\""
                    )
                }
                let subRemovals = Set(batch.substitutesRemovals.map { "\"\(WineRegistryEditor.escapeRegString($0))\"" })
                sysText = WineRegistryEditor.applySectionMutations(
                    in: sysText,
                    section: fontSubstitutesSection,
                    updates: subUpdates,
                    removals: subRemovals
                )

                if !batch.systemLinkUpdates.isEmpty {
                    let linkUpdates = batch.systemLinkUpdates.map { entry in
                        let escaped = entry.values.map { WineRegistryEditor.escapeRegString($0) }
                        return (
                            key: "\"\(WineRegistryEditor.escapeRegString(entry.name))\"",
                            value: "str(7):\"\(escaped.joined(separator: "\\0"))\\0\""
                        )
                    }
                    sysText = WineRegistryEditor.applySectionMutations(
                        in: sysText,
                        section: systemLinkSection,
                        updates: linkUpdates
                    )
                } else if !batch.systemLinkRemovals.isEmpty {
                    let linkRemovals = Set(batch.systemLinkRemovals.map { "\"\(WineRegistryEditor.escapeRegString($0))\"" })
                    sysText = WineRegistryEditor.applySectionMutations(
                        in: sysText,
                        section: systemLinkSection,
                        updates: [],
                        removals: linkRemovals
                    )
                }
                try WineRegistryEditor.writeRegistryFile(sysText, to: sysRegURL, encoding: sysSnapshot.encoding)

                let userRegURL = root.appendingPathComponent("user.reg")
                let userSnapshot = try WineRegistryEditor.readRegistryFileWithEncoding(at: userRegURL)
                var userText = (userSnapshot.existedOnDisk && userSnapshot.originalByteCount == 0 && userSnapshot.text.isEmpty)
                    ? WineRegistryEditor.defaultRegistryHeader
                    : userSnapshot.text
                while true {
                    let stripped = WineRegistryEditor.removeSection(in: userText, section: wineReplacementsSection)
                    if stripped == userText { break }
                    userText = stripped
                }
                if !batch.wineReplacementsUpdates.isEmpty {
                    let replacementUpdates = batch.wineReplacementsUpdates.map {
                        (
                            key: "\"\(WineRegistryEditor.escapeRegString($0.name))\"",
                            value: "\"\(WineRegistryEditor.escapeRegString($0.value))\""
                        )
                    }
                    userText = WineRegistryEditor.applySectionMutations(
                        in: userText,
                        section: wineReplacementsSection,
                        updates: replacementUpdates
                    )
                }
                try WineRegistryEditor.writeRegistryFile(userText, to: userRegURL, encoding: userSnapshot.encoding)
            }

            if let smooth, !smooth.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try applyFontSmoothing(
                    prefixPath: root.path,
                    mode: smooth,
                    wineEngine: effectiveEngine,
                    isPrefixOnline: isPrefixOnline
                )
            }
            if let dpi {
                try WineRegistryEditor.applyDPI(
                    prefixPath: root.path,
                    dpi: dpi,
                    wineBinaryPath: online ? effectiveEngine?.wineBinaryPath : nil,
                    wineserverPath: online ? effectiveEngine?.wineserverPath : nil,
                    frameworksDir: online ? effectiveEngine?.frameworksDir : nil
                )
            }

            let installedFileList = FontCatalog.managedCJKAssets.flatMap { asset in
                (installedWeights[asset.role] ?? []).map(\.installedFilename)
            }
            var metaFields: [String: Any] = [
                "font_mode": normalizedMode,
                "cjk_fonts_files": panCJKInstalled ? installedFileList : [],
                "cjk_primary_sans": effectiveSansFamily,
                "cjk_primary_serif": effectiveSerifFamily,
                "cjk_primary_mono": effectiveMonoFamily,
            ]
            if let smooth, !smooth.isEmpty {
                metaFields["font_smooth"] = smooth.lowercased()
            }
            updatePrefixMetadata(root: root, fields: metaFields)

            return FontApplyResult(
                normalizedMode: normalizedMode,
                smoothMode: smooth?.lowercased(),
                panCJKFontInstalled: panCJKInstalled,
                ttfPatched: ttfPatched,
                fonts: listPrefixFonts(prefixPath: root.path),
                installedManagedFiles: installedFileList,
                degradedRoles: degradedRoles
            )
        }
    }

    /// Known missing Windows CJK font filenames that Wine's `wine.inf` writes into
    /// `FontLink\SystemLink` during prefix creation or `wineboot -u`.
    private static let staleWindowsFontLinkMarkers: [String] = [
        "MSGOTHIC.TTC",
        "MEIRYO.TTC",
        "MEIRYOB.TTC",
        "YUGOTHM.TTC",
        "YUGOTHB.TTC",
        "YUGOTHL.TTC",
        "MSMINCHO.TTC",
        "SIMSUN.TTC",
        "MINGLIU.TTC",
    ]

    /// Returns `true` when `system.reg`'s `FontLink\SystemLink` section references missing
    /// Windows Japanese/CJK `.TTC` filenames instead of the installed pan-CJK font files.
    public static func hasStaleFontLinks(in systemRegText: String) -> Bool {
        let values = WineRegistryEditor.readSectionValues(in: systemRegText, section: systemLinkSection)
        guard !values.isEmpty else { return false }
        for (_, raw) in values {
            let upper = raw.uppercased()
            if staleWindowsFontLinkMarkers.contains(where: { upper.contains($0) }) {
                return true
            }
        }
        return false
    }

    /// Idempotently repairs stale `FontLink\SystemLink` entries (such as `MSGOTHIC.TTC`,
    /// `MEIRYO.TTC`, `YUGOTHM.TTC` written by `wineboot -u`) in prefixes with installed
    /// managed pan-CJK fonts. Returns the number of healed entries (`0` if already clean).
    @discardableResult
    public static func healStaleFontLinksIfNeeded(
        prefixPath: String,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil,
        isPrefixOnline: ((String) -> Bool)? = nil
    ) throws -> Int {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let meta = readPrefixMetadata(root: root)
        let fontMode = ((meta["font_mode"] as? String) ?? "").lowercased()
        guard fontMode == "noto" || fontMode == "lxgw" || fontMode == "galgame-cn" else {
            return 0
        }
        let fm = FileManager.default
        let fontsDir = root.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        let installedFiles = (meta["cjk_fonts_files"] as? [String]) ?? []
        let primarySans = installedFiles.first(where: {
            $0.lowercased().contains("sans") && fm.fileExists(atPath: fontsDir.appendingPathComponent($0).path)
        }) ?? installedFiles.first(where: {
            fm.fileExists(atPath: fontsDir.appendingPathComponent($0).path)
        })
        guard let sansFilename = primarySans, !sansFilename.isEmpty else {
            return 0
        }
        let serifFilename = installedFiles.first(where: {
            $0.lowercased().contains("serif") && fm.fileExists(atPath: fontsDir.appendingPathComponent($0).path)
        }) ?? sansFilename

        return try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            let sysRegURL = root.appendingPathComponent("system.reg")
            let sysSnapshot = try WineRegistryEditor.readRegistryFileWithEncoding(at: sysRegURL)
            guard hasStaleFontLinks(in: sysSnapshot.text) else {
                return 0
            }

            let serifTargetSet = Set(standardSerifReplacementKeys.map { $0.lowercased() })
            let sansChain = [sansFilename]
            let serifChain = (serifFilename.caseInsensitiveCompare(sansFilename) == .orderedSame)
                ? [sansFilename]
                : [serifFilename, sansFilename]

            var batch = FontRegistryMutationBatch()
            batch.systemLinkUpdates = fontLinkTargets.map { target in
                let low = target.lowercased()
                let chain = (fontMode == "noto" && serifTargetSet.contains(low)) ? serifChain : sansChain
                return .init(name: target, values: chain)
            }

            let online = (isPrefixOnline ?? WineRegistryCommandRunner.isPrefixOnline)(root.path)
            let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            )
            if let engine {
                try executeFontRegistryBatchOnline(
                    batch,
                    prefixRoot: root,
                    engine: engine,
                    flushWithWineserver: !online,
                    isPrefixOnline: isPrefixOnline
                )
                return batch.systemLinkUpdates.count
            }
            if online {
                throw WineFontError.activeWineserverRequiresEngine(root.path)
            }

            let linkUpdates = batch.systemLinkUpdates.map { entry in
                let escaped = entry.values.map { WineRegistryEditor.escapeRegString($0) }
                return (
                    key: "\"\(WineRegistryEditor.escapeRegString(entry.name))\"",
                    value: "str(7):\"\(escaped.joined(separator: "\\0"))\\0\""
                )
            }
            let updated = WineRegistryEditor.applySectionMutations(
                in: sysSnapshot.text,
                section: systemLinkSection,
                updates: linkUpdates
            )
            try WineRegistryEditor.writeRegistryFile(updated, to: sysRegURL, encoding: sysSnapshot.encoding)
            return batch.systemLinkUpdates.count
        }
    }

    // MARK: - Prefix Metadata Helper

    public static let prefixMetadataFileName = ".vulmet-prefix.json"
    // Legacy compatibility: read-only fallback for prefixes created before the Vulmet rename.
    // Safe to remove once all legacy containers have saved `.vulmet-prefix.json`.
    public static let legacyPrefixMetadataFileName = ".port86-prefix.json"

    public static func readPrefixMetadata(root: URL) -> [String: Any] {
        for name in [prefixMetadataFileName, legacyPrefixMetadataFileName] {
            let metaURL = root.appendingPathComponent(name)
            if let data = try? Data(contentsOf: metaURL),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj
            }
        }
        return [:]
    }

    public static func updatePrefixMetadata(root: URL, fields: [String: Any]) {
        let metaURL = root.appendingPathComponent(prefixMetadataFileName)
        var obj = readPrefixMetadata(root: root)
        for (k, v) in fields {
            obj[k] = v
        }
        if let encoded = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
            try? encoded.write(to: metaURL, options: .atomic)
        }
    }
}
