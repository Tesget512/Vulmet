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
        keepFiles: [String] = managedCJKKeepFiles
    ) throws -> FontCleanupResult {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let fm = FileManager.default
        let fontsDir = root.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        let keepLower = Set(keepFiles.map { $0.lowercased() })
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
        try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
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

    // MARK: - CJK / Galgame-CN Configuration

    @discardableResult
    public static func applyCJKFontConfiguration(
        prefixPath: String,
        mode: String,
        panCJKFontSource: URL?,
        fontSources: CJKFontSourceSet? = nil,
        wineRoot: String? = nil,
        smooth: String? = nil,
        dpi: Int? = nil
    ) throws -> FontApplyResult {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let normalizedMode = try normalizeFontMode(mode)
        let fm = FileManager.default
        let fontsDir = root.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        try fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)
        _ = cleanupLegacyMacOSSymlinks(in: fontsDir)

        let isStandardMultiStyle = normalizedMode == "noto"
        let isLXGWSingle = normalizedMode == "lxgw"
        let isGalgameCN = normalizedMode == "galgame-cn"
        let panCJKActive = isStandardMultiStyle || isLXGWSingle || isGalgameCN

        var ttfPatched = false
        var installedAssets: [CJKFontRole: ManagedCJKFontAsset] = [:]
        var installedWeights: [CJKFontRole: [(weight: ManagedCJKFontWeight, installedFilename: String)]] = [:]
        var installedPrimaryFilenames: [CJKFontRole: String] = [:]
        var degradedRoles: [String] = []

        func installManagedAsset(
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
                        if fm.fileExists(atPath: destTTF.path) || (try? fm.destinationOfSymbolicLink(atPath: destTTF.path)) != nil {
                            try? fm.removeItem(at: destTTF)
                        }
                        if fm.fileExists(atPath: destTTC.path) || (try? fm.destinationOfSymbolicLink(atPath: destTTC.path)) != nil {
                            try? fm.removeItem(at: destTTC)
                        }
                        try ttcData.write(to: destTTC, options: .atomic)
                        roleInstalledWeights.append((weight, weight.ttcFilename))
                        if weight.isPrimary {
                            primaryPresent = true
                            installedPrimaryFilenames[asset.role] = weight.ttcFilename
                        }
                    } else {
                        if fm.fileExists(atPath: destTTC.path) || (try? fm.destinationOfSymbolicLink(atPath: destTTC.path)) != nil {
                            try? fm.removeItem(at: destTTC)
                        }
                        let destIsSymlink = (try? fm.destinationOfSymbolicLink(atPath: destTTF.path)) != nil
                        if destIsSymlink {
                            try? fm.removeItem(at: destTTF)
                        }
                        try patchedTTF.write(to: destTTF, options: .atomic)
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
                    let patchRes = try patchPanCJKTTFForWine(at: destTTF)
                    if patchRes.patched {
                        ttfPatched = true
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
            removeManagedFiles(for: [.lxgwSingle], removeRawTTF: true)
            let sansSource = fontSources?.sans ?? panCJKFontSource
            let serifSource = fontSources?.serif
            let monoSource = fontSources?.mono

            let serifOK = try installManagedAsset(
                FontCatalog.serifAsset,
                source: serifSource,
                additionalSources: fontSources?.additionalWeights[.serif] ?? [],
                aliases: FontCatalog.standardSerifAliases
            )
            if !serifOK { degradedRoles.append(CJKFontRole.serif.rawValue) }
            let monoOK = try installManagedAsset(
                FontCatalog.monoAsset,
                source: monoSource,
                additionalSources: fontSources?.additionalWeights[.mono] ?? [],
                aliases: FontCatalog.standardMonoAndKRAliases
            )
            if !monoOK { degradedRoles.append(CJKFontRole.mono.rawValue) }

            var sansAliases = FontCatalog.standardSansAliases
            if !serifOK { sansAliases += FontCatalog.standardSerifAliases }
            if !monoOK { sansAliases += FontCatalog.standardMonoAndKRAliases }
            _ = try installManagedAsset(
                FontCatalog.sansAsset,
                source: sansSource,
                additionalSources: fontSources?.additionalWeights[.sans] ?? [],
                aliases: sansAliases
            )
        } else if isLXGWSingle {
            removeManagedFiles(for: [.sans, .serif, .mono], removeRawTTF: true)
            let lxgwSource = fontSources?.lxgwSingle ?? panCJKFontSource
            _ = try installManagedAsset(
                FontCatalog.lxgwSingleAsset,
                source: lxgwSource,
                additionalSources: fontSources?.additionalWeights[.lxgwSingle] ?? [],
                aliases: FontCatalog.lxgwSingleAliases
            )
        } else if isGalgameCN {
            removeManagedFiles(for: [.serif, .lxgwSingle], removeRawTTF: true)
            let sansSource = fontSources?.sans ?? panCJKFontSource
            let monoSource = fontSources?.mono
            var monoOK = false
            if let monoSource {
                let krOnlyAliases = Array(FontCatalog.standardMonoAndKRAliases.dropFirst())
                monoOK = try installManagedAsset(
                    FontCatalog.monoAsset,
                    source: monoSource,
                    additionalSources: fontSources?.additionalWeights[.mono] ?? [],
                    aliases: krOnlyAliases
                )
            } else {
                removeManagedFiles(for: [.mono], removeRawTTF: true)
            }
            var galgameSansAliases = FontCatalog.galgameCNSansAliases
            if !monoOK {
                galgameSansAliases += Array(FontCatalog.standardMonoAndKRAliases.dropFirst())
            }
            _ = try installManagedAsset(
                FontCatalog.sansAsset,
                source: sansSource,
                additionalSources: fontSources?.additionalWeights[.sans] ?? [],
                aliases: galgameSansAliases
            )
        } else {
            // reset / windows-native: remove generated .ttc alias collections so native or
            // manually imported Windows fonts are never shadowed by Vulmet CJK aliases.
            removeManagedFiles(for: [.sans, .serif, .mono, .lxgwSingle], removeRawTTF: false)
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

        // Update system.reg
        try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
        let sysRegURL = root.appendingPathComponent("system.reg")
        let sysSnapshot = try WineRegistryEditor.readRegistryFileWithEncoding(at: sysRegURL)
        var sysText = (sysSnapshot.existedOnDisk && sysSnapshot.originalByteCount == 0 && sysSnapshot.text.isEmpty)
            ? WineRegistryEditor.defaultRegistryHeader
            : sysSnapshot.text

        var fontRegUpdates: [(key: String, value: String)] = baseSystemFontEntries(wineRoot: wineRoot).map { entry in
            (
                key: "\"\(WineRegistryEditor.escapeRegString(entry.regName))\"",
                value: "\"\(WineRegistryEditor.escapeRegString(entry.ntPath))\""
            )
        }
        var fontRegRemovals: Set<String> = [
            "\"Noto Sans CJK SC (OpenType)\"",
            "\"Noto Sans CJK SC Regular (OpenType)\"",
            "\"Noto Sans CJK SC Bold (OpenType)\"",
        ]
        // Legacy compatibility: strip any orphan `Port86*` font registry keys from pre-Vulmet
        // prefixes whenever font configuration is reapplied or reset.
        for (regName, _) in WineRegistryEditor.readSectionValues(in: sysText, section: systemRegFontsSection)
            where regName.lowercased().hasPrefix("port86") {
            fontRegRemovals.insert("\"\(WineRegistryEditor.escapeRegString(regName))\"")
        }
        if panCJKActive && panCJKInstalled {
            for asset in FontCatalog.managedCJKAssets {
                if let entries = installedWeights[asset.role] {
                    for entry in entries {
                        fontRegUpdates.append((
                            key: "\"\(WineRegistryEditor.escapeRegString(entry.weight.registryDisplayName))\"",
                            value: "\"\(WineRegistryEditor.escapeRegString(entry.installedFilename))\""
                        ))
                    }
                } else {
                    for weight in asset.weightEntries {
                        fontRegRemovals.insert("\"\(WineRegistryEditor.escapeRegString(weight.registryDisplayName))\"")
                    }
                }
            }
        } else if !panCJKActive {
            for weight in FontCatalog.allManagedCJKWeights {
                fontRegRemovals.insert("\"\(WineRegistryEditor.escapeRegString(weight.registryDisplayName))\"")
            }
            fontRegRemovals.insert("\"LXGW Neo Xi Hei Plus (TrueType)\"")
        }
        sysText = WineRegistryEditor.applySectionMutations(
            in: sysText,
            section: systemRegFontsSection,
            updates: fontRegUpdates,
            removals: fontRegRemovals
        )

        // FontSubstitutes
        if panCJKActive {
            let subUpdates = cjkFontSubstitutes(
                sansFamily: effectiveSansFamily,
                serifFamily: effectiveSerifFamily,
                monoFamily: effectiveMonoFamily
            ).map { pair in
                (
                    key: "\"\(WineRegistryEditor.escapeRegString(pair.key))\"",
                    value: "\"\(WineRegistryEditor.escapeRegString(pair.value))\""
                )
            }
            // Explicitly remove real UI/Latin fonts from FontSubstitutes so Wine honors their
            // FontLink\SystemLink entries (healing prefixes that previously substituted Tahoma/Arial).
            let uiSubRemovals = Set(systemLinkOnlyUIFonts.map { "\"\(WineRegistryEditor.escapeRegString($0))\"" })
            sysText = WineRegistryEditor.applySectionMutations(
                in: sysText,
                section: fontSubstitutesSection,
                updates: subUpdates,
                removals: uiSubRemovals
            )
        } else {
            var subRemovals = Set<String>()
            for name in dialogFontKeys + systemLinkOnlyUIFonts + managedFontSubstitutes {
                subRemovals.insert("\"\(WineRegistryEditor.escapeRegString(name))\"")
            }
            for name in shiftJISToGB2312Keys {
                subRemovals.insert("\"\(WineRegistryEditor.escapeRegString(name)),128\"")
            }
            sysText = WineRegistryEditor.applySectionMutations(
                in: sysText,
                section: fontSubstitutesSection,
                updates: [],
                removals: subRemovals
            )
        }

        // FontLink\SystemLink: use locale-independent filename-only entry (`str(7):"file.ttf\0"`)
        // so Wine matches the Pan-CJK font regardless of whether LANG=zh_CN registers its localized
        // Chinese name or LANG=en_US registers its English name.
        if panCJKActive && panCJKInstalled {
            func buildMultiSz(_ filenames: [String]) -> String {
                var unique: [String] = []
                var seen = Set<String>()
                for file in filenames where !file.isEmpty {
                    if seen.insert(file.lowercased()).inserted {
                        unique.append(WineRegistryEditor.escapeRegString(file))
                    }
                }
                return "str(7):\"\(unique.joined(separator: "\\0"))\\0\""
            }
            let serifTargetSet = Set(standardSerifReplacementKeys.map { $0.lowercased() })
            let monoTargetSet = Set(standardMonoAndKRReplacementKeys.map { $0.lowercased() })

            let sansChain = buildMultiSz([sansFilename, monoFilename])
            let serifChain = buildMultiSz([serifFilename, sansFilename, monoFilename])
            let monoChain = buildMultiSz([monoFilename, sansFilename])

            let linkUpdates = fontLinkTargets.map { target in
                let low = target.lowercased()
                let chain: String
                if isLXGWSingle {
                    chain = buildMultiSz([sansFilename])
                } else if isGalgameCN {
                    chain = sansChain
                } else if serifTargetSet.contains(low) {
                    chain = serifChain
                } else if monoTargetSet.contains(low) {
                    chain = monoChain
                } else {
                    chain = sansChain
                }
                return (
                    key: "\"\(WineRegistryEditor.escapeRegString(target))\"",
                    value: chain
                )
            }
            sysText = WineRegistryEditor.applySectionMutations(
                in: sysText,
                section: systemLinkSection,
                updates: linkUpdates
            )
        } else {
            let linkRemovals = Set(fontLinkTargets.map { "\"\(WineRegistryEditor.escapeRegString($0))\"" })
            sysText = WineRegistryEditor.applySectionMutations(
                in: sysText,
                section: systemLinkSection,
                updates: [],
                removals: linkRemovals
            )
        }
        try WineRegistryEditor.writeRegistryFile(sysText, to: sysRegURL, encoding: sysSnapshot.encoding)

        // Update user.reg (Unified Pan-CJK DirectWrite/GDI Replacements)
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
        if panCJKActive {
            let serifSet = Set(standardSerifReplacementKeys.map { $0.lowercased() })
            let monoSet = Set(standardMonoAndKRReplacementKeys.map { $0.lowercased() })
            let replacementUpdates = panCJKReplacementKeys.map { name in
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
                return (
                    key: "\"\(WineRegistryEditor.escapeRegString(name))\"",
                    value: "\"\(WineRegistryEditor.escapeRegString(targetFamily))\""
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
            try applyFontSmoothing(prefixPath: root.path, mode: smooth)
        }
        if let dpi {
            try WineRegistryEditor.applyDPI(prefixPath: root.path, dpi: dpi)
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
