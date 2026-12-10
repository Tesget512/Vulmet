import AppKit
import Foundation
import Port86Kit

// MARK: - Pure Swift Native Discovery, Prefix & Steam Services

struct NativeWineEngineMeta: Codable {
    let id: String?
    let displayName: String?
    let flavor: String?
    let version: String?
    let wineSubdir: String?
    let frameworksSubdir: String?
    let license: String?
    let sha256: String?

    enum CodingKeys: String, CodingKey {
        case id, flavor, version, license, sha256
        case displayName = "display_name"
        case wineSubdir = "wine_subdir"
        case frameworksSubdir = "frameworks_subdir"
    }
}

struct NativeDefaultEngineFile: Codable {
    let wineRoot: String?

    enum CodingKeys: String, CodingKey {
        case wineRoot = "wine_root"
    }
}

struct PrefixAccelVKMarker: Codable {
    let accelvkVersion: String?
    let vkd3dVersion: String?
    let dxvkVersion: String?
    let deployedAt: Int?

    enum CodingKeys: String, CodingKey {
        case accelvkVersion = "accelvk_version"
        case vkd3dVersion = "vkd3d_version"
        case dxvkVersion = "dxvk_version"
        case deployedAt = "deployed_at"
    }
}

@MainActor
extension BackendService {
    nonisolated static func readSavedDefaultWineRoot(supportDir: URL) -> String? {
        DefaultEngineConfigStore.readDefaultWineRoot(supportDir: supportDir)
    }

    nonisolated static func scanWineEnginesNative(supportDir: URL) -> [WineEngineInfo] {
        let fm = FileManager.default
        let savedDefault = readSavedDefaultWineRoot(supportDir: supportDir)
        var results: [WineEngineInfo] = []
        var seenRoots = Set<String>()

        func findWineBinary(in wineRoot: URL) -> String? {
            for candidate in ["bin/wine", "bin/wine64", "bin/wineloader"] {
                let full = wineRoot.appendingPathComponent(candidate).path
                if fm.isExecutableFile(atPath: full) {
                    return full
                }
            }
            return nil
        }

        func registerEngine(
            name: String,
            appPath: String?,
            wineRoot: URL,
            version: String,
            source: String,
            explicitFlavor: String?,
            frameworksDir: String?,
            license: String?,
            sha256: String?,
            engineId: String?,
            isReadOnly: Bool = false
        ) {
            let stdRoot = wineRoot.standardizedFileURL.path
            guard seenRoots.insert(stdRoot).inserted else { return }
            guard let runner = findWineBinary(in: wineRoot) else { return }
            let hasWineserver = fm.isExecutableFile(atPath: wineRoot.appendingPathComponent("bin/wineserver").path)
            let hasUnix = fm.fileExists(atPath: wineRoot.appendingPathComponent("lib/wine/x86_64-unix").path)
                || fm.fileExists(atPath: wineRoot.appendingPathComponent("lib64/wine/x86_64-unix").path)
            let flavor = WineEngineCatalog.classifyFlavor(
                explicit: explicitFlavor,
                name: name,
                wineRoot: stdRoot,
                appPath: appPath
            )
            let resolvedReadOnly = isReadOnly
                || flavor == .crossoverReadOnly
                || source == WineEngineCatalog.crossOverReadOnlySource
                || WineEngineCatalog.isCrossOverBundlePath(stdRoot)
            let isDef = savedDefault == stdRoot
            let caps = WineEngineCapabilities.detect(
                name: name,
                version: version,
                wineRoot: stdRoot,
                frameworksDir: frameworksDir,
                appPath: appPath,
                explicitFlavor: explicitFlavor ?? flavor.rawValue
            )
            results.append(WineEngineInfo(
                name: name,
                appPath: appPath,
                wineRoot: stdRoot,
                runner: runner,
                version: version,
                hasWineserver: hasWineserver,
                hasUnixLibs: hasUnix,
                source: source,
                flavor: flavor.rawValue,
                recommended: flavor == .winecx,
                isDefault: isDef,
                frameworksDir: frameworksDir,
                license: license,
                sha256: sha256,
                engineId: engineId,
                isReadOnly: resolvedReadOnly,
                capabilities: caps
            ))
        }

        // 1. Vulmet managed Engines directory
        let enginesDir = supportDir.appendingPathComponent("Engines", isDirectory: true)
        if let entries = try? fm.contentsOfDirectory(
            at: enginesDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let newMetaFile = entry.appendingPathComponent("vulmet-engine.json")
                let legacyMetaFile = entry.appendingPathComponent("port86-engine.json")
                let metaFile = fm.fileExists(atPath: newMetaFile.path) ? newMetaFile : legacyMetaFile
                if let data = try? Data(contentsOf: metaFile),
                   let meta = try? JSONDecoder().decode(NativeWineEngineMeta.self, from: data) {
                    let wineSub = meta.wineSubdir ?? "engine"
                    let wineRoot = entry.appendingPathComponent(wineSub, isDirectory: true)
                    let fwDir: String? = meta.frameworksSubdir.map {
                        entry.appendingPathComponent($0, isDirectory: true).path
                    }
                    let resolvedFW = fwDir.flatMap { fm.fileExists(atPath: $0) ? $0 : nil }
                    registerEngine(
                        name: meta.displayName ?? entry.lastPathComponent,
                        appPath: nil,
                        wineRoot: wineRoot,
                        version: meta.version ?? entry.lastPathComponent,
                        source: "vulmet",
                        explicitFlavor: meta.flavor,
                        frameworksDir: resolvedFW,
                        license: meta.license,
                        sha256: meta.sha256,
                        engineId: meta.id
                    )
                    continue
                }

                // Fallback heuristic inside Engines/<dir>
                let candidates: [(URL, String?)] = [
                    (entry.appendingPathComponent("engine", isDirectory: true), entry.appendingPathComponent("frameworks", isDirectory: true).path),
                    (entry.appendingPathComponent("Contents/Resources/wine", isDirectory: true), nil),
                    (entry.appendingPathComponent("wswine.bundle", isDirectory: true), nil),
                    (entry, nil),
                ]
                var registeredFromEntry = false
                for (candRoot, fwCand) in candidates {
                    if findWineBinary(in: candRoot) != nil {
                        let fw = fwCand.flatMap { fm.fileExists(atPath: $0) ? $0 : nil }
                        registerEngine(
                            name: entry.lastPathComponent,
                            appPath: entry.pathExtension.lowercased() == "app" ? entry.path : nil,
                            wineRoot: candRoot,
                            version: entry.lastPathComponent,
                            source: "vulmet",
                            explicitFlavor: nil,
                            frameworksDir: fw,
                            license: nil,
                            sha256: nil,
                            engineId: entry.lastPathComponent
                        )
                        registeredFromEntry = true
                        break
                    }
                }
                // Nested *.app bundle extracted from Gcenx tarballs (e.g. Engines/<tag>/Wine Staging.app/Contents/Resources/wine)
                if !registeredFromEntry,
                   let subItems = try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for sub in subItems.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
                    where sub.pathExtension.lowercased() == "app" {
                        let nestedWineRoot = sub.appendingPathComponent("Contents/Resources/wine", isDirectory: true)
                        if findWineBinary(in: nestedWineRoot) != nil {
                            let appBaseName = sub.deletingPathExtension().lastPathComponent
                            registerEngine(
                                name: "\(appBaseName) (\(entry.lastPathComponent))",
                                appPath: sub.path,
                                wineRoot: nestedWineRoot,
                                version: entry.lastPathComponent,
                                source: "vulmet",
                                explicitFlavor: nil,
                                frameworksDir: nil,
                                license: "LGPL-2.1+",
                                sha256: nil,
                                engineId: entry.lastPathComponent
                            )
                            break
                        }
                    }
                }
            }
        }

        // 2. Installed Wine .app bundles in /Applications and ~/Applications
        let appDirs = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]
        for dir in appDirs {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                continue
            }
            for app in items where app.pathExtension.lowercased() == "app" && app.lastPathComponent.lowercased().contains("wine") {
                let wineRoot = app.appendingPathComponent("Contents/Resources/wine", isDirectory: true)
                if findWineBinary(in: wineRoot) != nil {
                    registerEngine(
                        name: app.deletingPathExtension().lastPathComponent,
                        appPath: app.path,
                        wineRoot: wineRoot,
                        version: app.deletingPathExtension().lastPathComponent,
                        source: "applications",
                        explicitFlavor: nil,
                        frameworksDir: nil,
                        license: nil,
                        sha256: nil,
                        engineId: nil,
                        isReadOnly: true
                    )
                }
            }
        }

        // 3. Local read-only CrossOver.app engine (untouched app bundle; AccelVK uses CoW isolation)
        let crossOverCandidates = [
            WineEngineCatalog.defaultCrossOverAppPath,
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/CrossOver.app").path,
        ]
        for cxAppPath in crossOverCandidates {
            if let detected = WineEngineCatalog.detectReadOnlyCrossOverEngine(atAppPath: cxAppPath) {
                registerEngine(
                    name: detected.name,
                    appPath: detected.appPath,
                    wineRoot: URL(fileURLWithPath: detected.wineRoot, isDirectory: true),
                    version: detected.version,
                    source: detected.source,
                    explicitFlavor: detected.flavor.rawValue,
                    frameworksDir: nil,
                    license: "Commercial (Read-Only)",
                    sha256: nil,
                    engineId: "crossover-readonly-\(detected.version)",
                    isReadOnly: true
                )
            }
        }

        // 4. Deterministic peer ordering: WineCX -> Gcenx -> Read-Only CrossOver -> Imported/Custom
        func flavorRank(_ flavor: WineEngineFlavor) -> Int {
            switch flavor {
            case .winecx: return 0
            case .gcenx: return 1
            case .crossoverReadOnly: return 2
            case .custom: return 3
            }
        }
        results.sort { lhs, rhs in
            let lr = flavorRank(lhs.engineFlavor)
            let rr = flavorRank(rhs.engineFlavor)
            if lr != rr { return lr < rr }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        // 5. Ensure preferred default is marked if none explicitly matches saved default
        if !results.isEmpty && !results.contains(where: \.isDefault) {
            let tuples = results.map { (wineRoot: $0.wineRoot, flavor: $0.engineFlavor, isDefault: $0.isDefault) }
            if let chosen = WineEngineCatalog.selectPreferredWineRoot(engines: tuples, savedDefault: savedDefault) {
                results = results.map { eng in
                    WineEngineInfo(
                        name: eng.name,
                        appPath: eng.appPath,
                        wineRoot: eng.wineRoot,
                        runner: eng.runner,
                        version: eng.version,
                        hasWineserver: eng.hasWineserver,
                        hasUnixLibs: eng.hasUnixLibs,
                        source: eng.source,
                        flavor: eng.flavor,
                        recommended: eng.recommended,
                        isDefault: eng.wineRoot == chosen,
                        frameworksDir: eng.frameworksDir,
                        license: eng.license,
                        sha256: eng.sha256,
                        engineId: eng.engineId,
                        isReadOnly: eng.isReadOnly,
                        capabilities: eng.capabilities
                    )
                }
            }
        }

        return results
    }

    nonisolated static func scanCrossOverInfoNative() -> (CrossOverInfo, String, [BottleInfo]) {
        let fm = FileManager.default
        let cxApp = "/Applications/CrossOver.app"
        let cxInstalled = fm.fileExists(atPath: cxApp)
        var cxVersion: String? = nil
        if cxInstalled {
            let plist = URL(fileURLWithPath: cxApp).appendingPathComponent("Contents/Info.plist")
            if let data = try? Data(contentsOf: plist),
               let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                cxVersion = dict["CFBundleShortVersionString"] as? String
            }
        }
        let cxInfo = CrossOverInfo(installed: cxInstalled, path: cxInstalled ? cxApp : nil, version: cxVersion)
        let bottlesDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CrossOver/Bottles", isDirectory: true)
        var bottles: [BottleInfo] = []
        if let entries = try? fm.contentsOfDirectory(
            at: bottlesDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard let inspected = CrossOverBottleManager.inspectBottle(at: entry) else { continue }
                var opts = BottleOptions()
                opts.hud = inspected.options.hud
                opts.extendedHud = inspected.options.extendedHud
                opts.metalfx = inspected.options.metalfx
                opts.metalfxSpatial = inspected.options.metalfxSpatial
                opts.metalfxSpatialFactor = inspected.options.metalfxSpatialFactor
                opts.msync = inspected.options.msync
                opts.esync = inspected.options.esync
                opts.dxrEnabled = inspected.options.dxrEnabled
                opts.gpuErrors = inspected.options.gpuErrors
                opts.debugMetal = inspected.options.debugMetal
                opts.nativeVcruntime = inspected.options.nativeVcruntime
                opts.cacheDir = inspected.options.cacheDir
                opts.logDir = inspected.options.logDir
                bottles.append(BottleInfo(
                    bottle: inspected.bottleName,
                    bottlePath: inspected.bottlePath,
                    installed: inspected.installed,
                    cxRoot: inspected.cxRoot,
                    cxGraphicsBackend: inspected.cxGraphicsBackend,
                    backupPresent: inspected.backupPresent,
                    checksumOk: inspected.checksumOK,
                    mismatches: inspected.mismatches,
                    nativeVcruntimeDllsPresent: inspected.nativeVcruntimeDllsPresent,
                    options: opts,
                    env: inspected.env
                ))
            }
        }
        return (cxInfo, bottlesDir.path, bottles)
    }

    nonisolated static func scanPrefixesNative(
        supportDir: URL,
        extraPrefixes: [String]
    ) -> (prefixesDir: String, prefixes: [PrefixSummary]) {
        let fm = FileManager.default
        let prefixesRoot = supportDir.appendingPathComponent("Prefixes", isDirectory: true)
        var candidateDirs: [URL] = []
        var seenPaths = Set<String>()

        if let entries = try? fm.contentsOfDirectory(
            at: prefixesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: entry.path, isDirectory: &isDir), isDir.boolValue {
                    let std = entry.standardizedFileURL.path
                    if seenPaths.insert(std).inserted {
                        candidateDirs.append(entry)
                    }
                }
            }
        }

        for raw in extraPrefixes {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let url = URL(fileURLWithPath: trimmed, isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                let std = url.standardizedFileURL.path
                if seenPaths.insert(std).inserted {
                    candidateDirs.append(url)
                }
            }
        }

        let summaries = candidateDirs.map { inspectSinglePrefixNative($0) }
        return (prefixesRoot.path, summaries)
    }

    nonisolated static func inspectSinglePrefixNative(_ dir: URL) -> PrefixSummary {
        let fm = FileManager.default
        let path = dir.standardizedFileURL.path
        let driveC = dir.appendingPathComponent("drive_c", isDirectory: true)
        let userRegURL = dir.appendingPathComponent("user.reg")
        let systemRegURL = dir.appendingPathComponent("system.reg")
        let initialized = fm.fileExists(atPath: driveC.path) && fm.fileExists(atPath: systemRegURL.path)

        let userReg = (try? String(contentsOf: userRegURL, encoding: .utf8)) ?? ""
        let systemReg = (try? String(contentsOf: systemRegURL, encoding: .utf8)) ?? ""
        let meta = WineFontManager.readPrefixMetadata(root: dir)

        let dpi = parseRegLogPixels(userReg) ?? 96
        let retinaMode = ContainerDisplayPolicy.resolveConfiguredRetinaMode(
            metadata: meta,
            userReg: userReg
        )
        let fontSmooth = parseRegFontSmooth(userReg)
        let winver = WineRegistryEditor.parseWinver(userReg: userReg, systemReg: systemReg)

        // Inspect Fonts directory
        let fontsDir = driveC.appendingPathComponent("windows/Fonts", isDirectory: true)
        let fontFiles = ((try? fm.contentsOfDirectory(atPath: fontsDir.path)) ?? []).sorted()
        let cjkFiles = fontFiles.filter { name in
            let low = name.lowercased()
            return low.contains("lxgw") || low.contains("noto") || low.contains("wenquanyi") || low.contains("sourcehan")
        }
        let customFonts = fontFiles.filter { !cjkFiles.contains($0) && !$0.hasPrefix(".") }
        let fontMode: String
        if let metaMode = meta["font_mode"] as? String, !metaMode.isEmpty {
            fontMode = metaMode
        } else if userReg.contains("Source Han Sans CN") {
            fontMode = userReg.contains("Source Han Serif CN") ? "noto" : "galgame-cn"
        } else if userReg.contains("LXGW Neo XiHei") {
            fontMode = "lxgw"
        } else if userReg.contains("[Software\\\\Wine\\\\Fonts\\\\Replacements]") {
            fontMode = "galgame-cn"
        } else if !cjkFiles.isEmpty {
            fontMode = "noto"
        } else {
            fontMode = "reset"
        }

        // Inspect dosdevices
        let dosDir = dir.appendingPathComponent("dosdevices", isDirectory: true)
        var drives: [PrefixDriveItem] = []
        var zEnabled = false
        if let entries = try? fm.contentsOfDirectory(atPath: dosDir.path) {
            for name in entries.sorted() where name.count == 2 && name.hasSuffix(":") {
                let letter = String(name.prefix(1)).uppercased()
                if letter == "Z" { zEnabled = true }
                let full = dosDir.appendingPathComponent(name)
                let target = (try? fm.destinationOfSymbolicLink(atPath: full.path)) ?? full.path
                let resolved = full.resolvingSymlinksInPath().path
                drives.append(PrefixDriveItem(
                    letter: letter,
                    linkName: name,
                    target: target,
                    resolved: resolved,
                    isSymlink: (try? fm.destinationOfSymbolicLink(atPath: full.path)) != nil,
                    exists: fm.fileExists(atPath: resolved),
                    protected: letter == "C" || letter == "Z"
                ))
            }
        }

        // Inspect AccelVK deployment state
        let sys32 = driveC.appendingPathComponent("windows/system32", isDirectory: true)
        let newMarkerURL = dir.appendingPathComponent(".vulmet-accelvk.json")
        let legacyMarkerURL = dir.appendingPathComponent(".port86-accelvk.json")
        let markerURL = fm.fileExists(atPath: newMarkerURL.path) ? newMarkerURL : legacyMarkerURL
        var accelvkVersion: String? = nil
        var accelvkDeployed = false
        if let data = try? Data(contentsOf: markerURL),
           let marker = try? JSONDecoder().decode(PrefixAccelVKMarker.self, from: data) {
            accelvkVersion = marker.accelvkVersion ?? marker.vkd3dVersion
            accelvkDeployed = fm.fileExists(atPath: sys32.appendingPathComponent("d3d12.dll").path)
                && fm.fileExists(atPath: sys32.appendingPathComponent("dxgi.dll").path)
        }

        let recordedVerbs = (meta["winetricks_applied"] as? [String]) ?? []
        let installedVerbs = WinetricksRunner.readInstalledVerbs(prefixPath: path, recorded: recordedVerbs)
        let recordedPresets = (meta["presets_applied"] as? [String]) ?? []
        let slotConfig = ContainerEngineSlotConfig.parse(metadata: meta)

        return PrefixSummary(
            name: dir.lastPathComponent,
            path: path,
            exists: true,
            initialized: initialized,
            cjkFontsPresent: !cjkFiles.isEmpty,
            cjkFontsFiles: cjkFiles,
            fontMode: fontMode,
            fontSmooth: fontSmooth,
            retinaMode: retinaMode,
            winver: winver,
            zDriveEnabled: zEnabled,
            drives: drives,
            customFonts: customFonts,
            dpi: dpi,
            wineRoot: slotConfig.pinnedWineRoot,
            followGlobalEngine: slotConfig.followGlobalEngine,
            lastBootedWineRoot: slotConfig.lastBootedWineRoot,
            winetricksApplied: installedVerbs,
            presetsApplied: recordedPresets,
            accelvkDeployed: accelvkDeployed,
            accelvkVersion: accelvkVersion
        )
    }

    nonisolated static func parseRegLogPixels(_ reg: String) -> Int? {
        let lines = reg.components(separatedBy: .newlines)
        var inDesktop = false
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("[") {
                inDesktop = line.localizedCaseInsensitiveContains("Control Panel\\\\Desktop")
                continue
            }
            if inDesktop, line.localizedCaseInsensitiveContains("\"LogPixels\"=dword:") {
                if let idx = line.range(of: "dword:", options: .caseInsensitive)?.upperBound {
                    let hex = String(line[idx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if let val = Int(hex, radix: 16), val >= 48 && val <= 480 {
                        return val
                    }
                }
            }
        }
        return nil
    }

    nonisolated static func parseRegRetinaMode(_ reg: String) -> Bool {
        let lines = reg.components(separatedBy: .newlines)
        var inMacDriver = false
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("[") {
                inMacDriver = line.localizedCaseInsensitiveContains("Software\\\\Wine\\\\Mac Driver")
                continue
            }
            if inMacDriver, line.localizedCaseInsensitiveContains("\"RetinaMode\"=") {
                return line.localizedCaseInsensitiveContains("\"Y\"")
            }
        }
        return false
    }

    nonisolated static func parseRegFontSmooth(_ reg: String) -> String {
        WineFontManager.parseFontSmoothing(userReg: reg)
    }

    nonisolated static func parseRegWinver(_ reg: String) -> String {
        WineRegistryEditor.parseWinver(userReg: "", systemReg: reg)
    }

    nonisolated static func buildDoctorResponseNative(
        supportDir: URL,
        resolvedRuntimePath: String,
        layers: [GraphicsLayerStatus],
        engines: [WineEngineInfo]
    ) -> DoctorResponse {
        let probe = HardwareProbe.probeSystem()
        let (cxInfo, _, _) = scanCrossOverInfoNative()
        let cache = scanShaderCacheNative(supportDir: supportDir)

        let gpus: [GPUInfo] = probe.gpus.map { g in
            var advisories: [String] = []
            if g.isAMDRDNA {
                advisories.append("Detected AMD RDNA (AMDRadeonX6000) discrete GPU — AccelVK (RADV Vulkan 1.4) is recommended for DX10/11/12.")
            }
            if !g.apple7 {
                advisories.append("Non-Apple GPU: MTLResidencySet disabled (batched per-encoder useResources/useHeaps used by D3DMetal-x86).")
            }
            if !g.hasUnifiedMemory {
                advisories.append("Discrete VRAM architecture (non-UMA): placement heaps and MSAA/DS textures require Private storage mode.")
            }
            return GPUInfo(
                name: g.name,
                vendorIdHex: g.vendorIDHex,
                deviceIdHex: g.deviceIDHex,
                registryId: g.registryID,
                isDefault: g.isDefault ? 1 : 0,
                hasUnifiedMemory: g.hasUnifiedMemory,
                recommendedMaxWorkingSetSize: g.recommendedMaxWorkingSetSize,
                currentAllocatedSize: g.currentAllocatedSize,
                maxBufferLength: g.maxBufferLength,
                families: GPUFamilies(
                    apple7: g.apple7,
                    apple8: g.apple8,
                    apple9: g.apple9,
                    common3: g.common3,
                    mac2: g.mac2,
                    metal3: g.metal3,
                    metal4: g.metal4
                ),
                features: GPUFeatures(
                    argumentBuffersTier: g.argumentBuffersTier,
                    readWriteTextureTier: g.readWriteTextureTier,
                    supportsResidencySet: g.supportsResidencySet,
                    supportsPlacementSparse: g.supportsPlacementSparse,
                    supportsRaytracing: g.supportsRaytracing,
                    supportsRaytracingFromRender: g.supportsRaytracingFromRender,
                    supportsDynamicLibraries: g.supportsDynamicLibraries,
                    supportsFunctionPointers: g.supportsFunctionPointers,
                    supportsBarycentricCoordinates: g.supportsBarycentricCoordinates,
                    supportsVrs1x: false,
                    residencyNote: g.apple7 ? "MTLResidencySet" : "Batched useResources/useHeaps",
                    placementSparseNote: g.apple9 ? "Supported" : "Unavailable on non-Apple9",
                    counterSampling: CounterSamplingInfo(
                        atBlitBoundary: g.atBlitBoundary,
                        atDispatchBoundary: g.atDispatchBoundary,
                        atDrawBoundary: g.atDrawBoundary,
                        atStageBoundary: g.atStageBoundary
                    )
                ),
                metalfx: MetalFXSupport(spatialScaler: g.spatialScaler, temporalScaler: g.temporalScaler),
                binaryArchive: BinaryArchiveInfo(supported: g.binaryArchiveSupported, error: g.binaryArchiveError),
                d3d12Summary: D3D12Summary(
                    ready: g.metal3 || g.mac2 || g.apple7,
                    metalPath: g.isAMDRDNA ? "AccelVK (RADV) / Metal 3" : "Metal 3",
                    memoryModel: g.hasUnifiedMemory ? "UMA" : "Discrete (L1/L0)",
                    residencyStrategy: g.apple7 ? "MTLResidencySet" : "Per-Encoder Batched Fallback",
                    dxrTier: g.supportsRaytracing ? "Tier 1.1" : "Not Supported",
                    advisories: advisories
                )
            )
        }

        let hardware = HardwareInfo(
            d3d12Ready: probe.d3d12Ready,
            host: HostInfo(
                arch: probe.host.arch,
                cpuBrand: probe.host.cpuBrand,
                osVersion: probe.host.osVersion,
                osVersionString: probe.host.osVersionString,
                procTranslated: probe.host.procTranslated
            ),
            gpus: gpus
        )

        let rtOK = !resolvedRuntimePath.isEmpty
        let runtime = RuntimeSummary(
            ok: rtOK,
            runtimeDir: rtOK ? resolvedRuntimePath : nil,
            error: rtOK ? nil : "D3DMetal-x86 not installed (optional — can be downloaded in Graphics Layers).",
            missing: nil,
            badArch: nil
        )

        let wtCheck = WinetricksRunner.inspectHostTools(supportDir: supportDir)
        let hostTools = DoctorHostTools(
            cabextract: DoctorHostToolStatus(
                name: "cabextract",
                found: wtCheck.hasCabextract,
                path: wtCheck.cabextractPath,
                installHint: wtCheck.cabextractInstallHint
            ),
            sevenzip: DoctorHostToolStatus(
                name: "7z",
                found: true,
                path: "Vulmet Native (not required for core runtimes)",
                installHint: ""
            ),
            winetricks: DoctorHostToolStatus(
                name: "winetricks",
                found: true,
                path: wtCheck.winetricksPath,
                installHint: ""
            )
        )

        return DoctorResponse(
            toolVersion: "Vulmet Native",
            airconvVersion: 137,
            hardware: hardware,
            runtime: runtime,
            crossover: cxInfo,
            wineEngines: engines,
            hostTools: hostTools,
            graphicsLayers: layers,
            shaderCache: DoctorShaderCacheSummary(
                root: cache.cacheRoot,
                exeCount: cache.totalEntryCount,
                totalBytes: cache.totalBytes
            )
        )
    }

    nonisolated static func makeShaderCacheScanConfig(
        supportDir: URL,
        extraPrefixPaths: [String] = []
    ) -> ShaderCacheScanConfig {
        let fm = FileManager.default
        let prefixesRoot = supportDir.appendingPathComponent("Prefixes", isDirectory: true)
        let registryURL = ExternalPrefixRegistry.defaultRegistryURL(supportDir: supportDir)
        let externalPaths = ExternalPrefixRegistry.load(from: registryURL)

        var prefixURLs: [URL] = []
        var seen = Set<String>()
        if let entries = try? fm.contentsOfDirectory(
            at: prefixesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: entry.path, isDirectory: &isDir), isDir.boolValue {
                    let std = entry.standardizedFileURL
                    if seen.insert(std.path).inserted {
                        prefixURLs.append(std)
                    }
                }
            }
        }
        for raw in extraPrefixPaths + externalPaths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let url = URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir),
               isDir.boolValue,
               seen.insert(url.path).inserted {
                prefixURLs.append(url)
            }
        }
        return ShaderCacheScanConfig(prefixRoots: prefixURLs)
    }

    nonisolated static func scanShaderCacheNative(
        supportDir: URL = Port86Paths.supportDirectory(),
        extraPrefixPaths: [String] = []
    ) -> CacheStatusResponse {
        let config = makeShaderCacheScanConfig(supportDir: supportDir, extraPrefixPaths: extraPrefixPaths)
        let inventory = ShaderCacheManager.scanInventory(config: config)
        return CacheStatusResponse(
            cacheRoot: ShaderCacheManager.defaultMesaCacheRoot().path,
            exists: inventory.categories.contains(where: \.exists),
            categories: inventory.categories,
            totalBytes: inventory.totalBytes,
            totalEntryCount: inventory.totalEntryCount,
            totalFileCount: inventory.totalFileCount
        )
    }

    nonisolated static func scanSteamStatusNative(steamPrefixURL: URL) -> SteamStatus {
        guard let steamRoot = SteamIsolationManager.findSteamRoot(in: steamPrefixURL.path) else {
            return SteamStatus(
                installed: false,
                steamRoot: nil,
                updatesPaused: false,
                patchedHelpers: 0,
                proxyInstalled: false,
                games: 0
            )
        }
        let fm = FileManager.default
        let cefDirs = SteamIsolationManager.findCEF64Directories(steamRoot: steamRoot)
        let dxvkIsolated = SteamIsolationManager.isDXVKIsolated(prefixPath: steamPrefixURL.path)
        let helperPatchedCount = cefDirs.filter { dir in
            fm.fileExists(atPath: dir.appendingPathComponent("port86-helper.json").path)
                || fm.fileExists(atPath: dir.appendingPathComponent("steamwebhelper.exe.port86.bak").path)
        }.count
        let effectivePatched = dxvkIsolated ? max(1, cefDirs.count) : helperPatchedCount
        let updatesPaused = SteamIsolationManager.readSteamCfgPaused(steamRoot: steamRoot)
        let games = scanSteamGamesNative(steamRoot: steamRoot).apps.count
        return SteamStatus(
            installed: true,
            steamRoot: steamRoot.path,
            updatesPaused: updatesPaused,
            patchedHelpers: effectivePatched,
            proxyInstalled: dxvkIsolated || helperPatchedCount > 0,
            games: games
        )
    }

    nonisolated static func scanSteamGamesNative(steamRoot: URL) -> SteamScanResponse {
        let fm = FileManager.default
        let steamApps = steamRoot.appendingPathComponent("steamapps", isDirectory: true)
        var apps: [SteamGame] = []
        var skipped: [SteamSkippedGame] = []
        if let files = try? fm.contentsOfDirectory(at: steamApps, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where file.lastPathComponent.hasPrefix("appmanifest_") && file.pathExtension == "acf" {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                let appid = extractVDFValue(key: "appid", from: text) ?? ""
                let name = extractVDFValue(key: "name", from: text) ?? ""
                let installdir = extractVDFValue(key: "installdir", from: text) ?? ""
                let stateStr = extractVDFValue(key: "StateFlags", from: text) ?? "4"
                guard !appid.isEmpty, !name.isEmpty else { continue }
                if SteamLibraryMerger.isNonGameTool(appID: appid, name: name, installDir: installdir) {
                    skipped.append(SteamSkippedGame(
                        appid: appid,
                        reason: "non-game-tool",
                        manifestPath: file.path
                    ))
                    continue
                }
                let installPath = steamApps.appendingPathComponent("common/\(installdir)").path
                let flags = Int(stateStr) ?? 4
                apps.append(SteamGame(
                    appid: appid,
                    name: name,
                    installdir: installdir,
                    libraryPath: steamRoot.path,
                    installPath: installPath,
                    stateFlags: flags,
                    installed: (flags & 4) != 0,
                    manifestPath: file.path
                ))
            }
        }
        let lib = SteamLibraryRecord(path: steamRoot.path, apps: apps.map(\.appid))
        return SteamScanResponse(
            ok: true,
            apps: apps,
            libraries: [lib],
            skipped: skipped
        )
    }

    private nonisolated static func extractVDFValue(key: String, from text: String) -> String? {
        let needle = "\"\(key)\""
        for rawLine in text.components(separatedBy: .newlines) {
            guard let range = rawLine.range(of: needle, options: .caseInsensitive) else { continue }
            let rest = rawLine[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("\"") {
                let inner = rest.dropFirst()
                if let end = inner.firstIndex(of: "\"") {
                    return String(inner[..<end])
                }
            }
        }
        return nil
    }

    // MARK: - Native Prefix Lifecycle (Create / Stop / Retina+DPI / Delete)

    func createPrefixNative(
        name: String,
        wineRoot: String,
        dpi: Int,
        retinaMode: Bool
    ) async -> PrefixSummary? {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            lastError = "Prefix name is required."
            return nil
        }
        let validation = validateStandaloneEngineForWinebootInit(requestedRoot: wineRoot)
        guard let engine = validation.engine else {
            lastError = validation.preflight.errorMessageZH ?? WineEngineReadiness.missingEngineReasonZH
            return nil
        }

        let safeFolder = cleanName.replacingOccurrences(of: "/", with: "_")
        let targetURL = defaultPrefixesRoot.appendingPathComponent(safeFolder, isDirectory: true)
        let operationID = operations.start(
            kind: .containerInit,
            title: "创建容器 \(cleanName)",
            phase: "初始化 Wine 容器 (wineboot)…",
            detail: targetURL.path,
            cancellable: true
        )
        lastError = nil
        let supportDirForDetached = port86SupportDir

        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            _ = supportDirForDetached
            do {
                try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
                // Headless wineboot --init registers wine.inf (including winevulkan.dll) and requires base frameworks.
                let wineEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
                    backend: .wine,
                    wineRoot: engine.wineRoot,
                    frameworksDir: engine.frameworksDir,
                    prefixPath: targetURL.path,
                    baseEnv: ProcessInfo.processInfo.environment
                ))
                let res = Self.runProcessSync(
                    executable: engine.runner,
                    arguments: ["wineboot", "--init"],
                    environment: wineEnv,
                    currentDirectory: targetURL.path
                )
                if res.exitCode != 0 && !FileManager.default.fileExists(atPath: targetURL.appendingPathComponent("system.reg").path) {
                    throw NSError(domain: "VulmetPrefix", code: Int(res.exitCode), userInfo: [
                        NSLocalizedDescriptionKey: res.stderr.isEmpty ? "wineboot --init failed (exit \(res.exitCode))" : res.stderr
                    ])
                }
                // Wait briefly for wineserver to flush user.reg/system.reg
                let wineserver = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path
                if FileManager.default.isExecutableFile(atPath: wineserver) {
                    _ = Self.runProcessSync(executable: wineserver, arguments: ["-w"], environment: wineEnv, currentDirectory: nil)
                }
                // Apply initial RetinaMode + LogPixels ONLY for newly created prefix
                try Self.applyRetinaAndDPISync(
                    prefixPath: targetURL.path,
                    engine: engine,
                    retinaEnabled: retinaMode,
                    dpi: dpi
                )
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success:
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            selectedPrefixPath = targetURL.path
            return prefixes.first(where: { $0.path == targetURL.path })
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return nil
        }
    }

    func stopPrefixNative(prefixPath: String, wineRoot: String? = nil) async -> Bool {
        let engine = resolveWineEngine(forRoot: wineRoot ?? "")
        guard let engine else { return false }
        let wineserver = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path
        guard FileManager.default.isExecutableFile(atPath: wineserver) else { return false }
        let supportDir = port86SupportDir
        let res = await Task.detached(priority: .userInitiated) {
            let env = Self.prepareMoltenVKFreeWineEnvironmentSync(
                engine: engine,
                prefixPath: prefixPath,
                supportDir: supportDir,
                baseEnv: ProcessInfo.processInfo.environment
            )
            return Self.runProcessSync(executable: wineserver, arguments: ["-k"], environment: env, currentDirectory: nil)
        }.value
        return res.exitCode == 0 || res.exitCode == 1
    }

    func applyRetinaAndDPINative(
        prefixPath: String,
        wineRoot: String?,
        retinaEnabled: Bool,
        dpi: Int
    ) async -> Bool {
        let operationID = operations.start(
            kind: .containerConfig,
            title: retinaEnabled ? "开启 Retina 高清模式" : "关闭 Retina 高清模式",
            phase: "写入注册表 RetinaMode 与 LogPixels…",
            detail: "DPI \(dpi)",
            cancellable: false
        )
        let engine = resolveWineEngine(forRoot: wineRoot ?? "")
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                try Self.applyRetinaAndDPISync(
                    prefixPath: prefixPath,
                    engine: engine,
                    retinaEnabled: retinaEnabled,
                    dpi: dpi
                )
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success:
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }

    nonisolated static func applyRetinaAndDPISync(
        prefixPath: String,
        engine: WineEngineInfo?,
        retinaEnabled: Bool,
        dpi: Int
    ) throws {
        _ = engine
        try WineRegistryEditor.applyRetinaMode(
            prefixPath: prefixPath,
            enabled: retinaEnabled,
            dpi: dpi
        )
    }

    nonisolated static func upsertRegValue(in text: String, section: String, key: String, value: String) -> String {
        WineRegistryEditor.upsertRegValue(in: text, section: section, key: key, value: value)
    }

    /// Builds a `.wine` launch environment that strictly enforces a MoltenVK-free shadow
    /// `frameworks` directory and builtin D3D/Vulkan overrides so `win32u.so` never loads MoltenVK.
    nonisolated static func prepareMoltenVKFreeWineEnvironmentSync(
        engine: WineEngineInfo,
        prefixPath: String,
        supportDir: URL,
        locale: String = "zh_CN.UTF-8",
        userDLLOverrides: [String: String] = [:],
        userEnv: [String: String] = [:],
        baseEnv: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        let cleanFW = resolveMoltenVKFreeFrameworksDirSync(
            sourceFrameworksDir: engine.frameworksDir,
            supportDir: supportDir
        )
        return WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: engine.wineRoot,
            frameworksDir: cleanFW,
            prefixPath: prefixPath,
            locale: locale,
            userDLLOverrides: userDLLOverrides,
            userEnv: userEnv,
            baseEnv: baseEnv
        ))
    }

    nonisolated static func resolveMoltenVKFreeFrameworksDirSync(
        sourceFrameworksDir: String?,
        supportDir: URL
    ) -> String? {
        guard let fwDir = sourceFrameworksDir, !fwDir.isEmpty else { return nil }
        let cacheBase = supportDir.appendingPathComponent("RuntimeCache", isDirectory: true)
        if let clean = try? IsolatedAccelVKRuntimeBuilder.prepareMoltenVKFreeFrameworks(
            sourceFrameworksDir: fwDir,
            cacheBaseDir: cacheBase
        ) {
            return clean
        }
        return fwDir
    }

    func resolveContainerRoot(prefixPath: String?, crossoverBottle: String?) -> String? {
        if let crossoverBottle, !crossoverBottle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let bottleName = crossoverBottle.trimmingCharacters(in: .whitespacesAndNewlines)
            if let match = bottlesResponse?.bottles.first(where: { $0.bottle == bottleName }) {
                return match.bottlePath
            }
            let fallback = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/CrossOver/Bottles/\(bottleName)", isDirectory: true)
            if FileManager.default.fileExists(atPath: fallback.path) {
                return fallback.path
            }
            return nil
        }
        if let prefixPath {
            let trimmed = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL.path
            }
        }
        return nil
    }

    nonisolated static func runProcessSync(
        executable: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: String?
    ) -> ProcessResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = environment
        if let currentDirectory, !currentDirectory.isEmpty {
            proc.currentDirectoryURL = URL(fileURLWithPath: currentDirectory)
        }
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
        proc.waitUntilExit()
        group.wait()
        return ProcessResult(
            exitCode: proc.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }

    func prefixSummary(forPath rawPath: String) -> PrefixSummary? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let std = URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL.path
        return prefixes.first(where: {
            URL(fileURLWithPath: $0.path, isDirectory: true).standardizedFileURL.path == std
        })
    }

    /// Single source of truth for resolving a container slot's effective Wine engine.
    func resolveEffectiveEngine(for prefix: PrefixSummary) -> (resolution: EngineResolution, engine: WineEngineInfo?) {
        let resolution = ContainerEnginePolicy.resolveEffectiveWineRoot(
            itemWineRoot: nil,
            containerWineRoot: prefix.wineRoot,
            containerFollowsGlobal: prefix.followGlobalEngine,
            globalDefaultWineRoot: preferredWineRoot
        )
        return (resolution, resolveWineEngine(forRoot: resolution.wineRoot))
    }

    /// Single source of truth for resolving a LibraryItem's effective Wine engine
    /// across the three-tier inheritance chain (Item Override -> Container Slot -> Global Default).
    func resolveEffectiveEngine(for item: LibraryItem) -> (resolution: EngineResolution, engine: WineEngineInfo?) {
        let prefix = prefixSummary(forPath: item.winePrefix)
        let containerWineRoot: String?
        let containerFollowsGlobal: Bool
        if let prefix {
            containerWineRoot = prefix.wineRoot
            containerFollowsGlobal = prefix.followGlobalEngine
        } else if !item.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let meta = WineFontManager.readPrefixMetadata(root: URL(fileURLWithPath: item.winePrefix, isDirectory: true))
            let slot = ContainerEngineSlotConfig.parse(metadata: meta)
            containerWineRoot = slot.pinnedWineRoot
            containerFollowsGlobal = slot.followGlobalEngine
        } else {
            containerWineRoot = nil
            containerFollowsGlobal = true
        }
        let resolution = ContainerEnginePolicy.resolveEffectiveWineRoot(
            itemWineRoot: item.wineRoot,
            containerWineRoot: containerWineRoot,
            containerFollowsGlobal: containerFollowsGlobal,
            globalDefaultWineRoot: preferredWineRoot
        )
        return (resolution, resolveWineEngine(forRoot: resolution.wineRoot))
    }

    func engineDisplayName(forWineRoot rawRoot: String) -> String {
        let norm = ContainerEnginePolicy.normalizeWineRoot(rawRoot)
        if !norm.isEmpty,
           let match = detectedWineEngines.first(where: {
               ContainerEnginePolicy.normalizeWineRoot($0.wineRoot) == norm
           }) {
            return match.name
        }
        if !norm.isEmpty {
            let url = URL(fileURLWithPath: norm)
            if url.lastPathComponent == "engine" || url.lastPathComponent == "Wine" {
                let parent = url.deletingLastPathComponent()
                if parent.lastPathComponent == "Libraries" {
                    return parent.deletingLastPathComponent().lastPathComponent
                }
                return parent.lastPathComponent
            }
            return url.lastPathComponent
        }
        return preferredWineEngine?.name ?? ""
    }

    func resolveWineEngine(forRoot requestedRoot: String) -> WineEngineInfo? {
        let trimmed = requestedRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed != "auto" {
            let std = URL(fileURLWithPath: trimmed).standardizedFileURL.path
            if let exact = detectedWineEngines.first(where: { $0.wineRoot == std }) {
                return exact
            }
            // If user passed an explicit valid wineRoot not yet in detectedWineEngines, wrap it directly.
            let fm = FileManager.default
            for bin in ["bin/wine", "bin/wine64", "bin/wineloader"] {
                let full = URL(fileURLWithPath: std).appendingPathComponent(bin).path
                if fm.isExecutableFile(atPath: full) {
                    let parentFW = URL(fileURLWithPath: std).deletingLastPathComponent().appendingPathComponent("frameworks").path
                    let isCrossOver = WineEngineCatalog.isCrossOverBundlePath(std)
                    let inferredFlavor = WineEngineCatalog.classifyFlavor(
                        explicit: nil,
                        name: URL(fileURLWithPath: std).lastPathComponent,
                        wineRoot: std,
                        appPath: nil
                    )
                    let fwPath = fm.fileExists(atPath: parentFW) ? parentFW : nil
                    let caps = WineEngineCapabilities.detect(
                        name: isCrossOver ? "CrossOver" : URL(fileURLWithPath: std).lastPathComponent,
                        version: isCrossOver ? "Local" : "custom",
                        wineRoot: std,
                        frameworksDir: fwPath,
                        explicitFlavor: inferredFlavor.rawValue
                    )
                    return WineEngineInfo(
                        name: isCrossOver ? "CrossOver" : URL(fileURLWithPath: std).lastPathComponent,
                        appPath: nil,
                        wineRoot: std,
                        runner: full,
                        version: isCrossOver ? "Local" : "custom",
                        hasWineserver: fm.isExecutableFile(atPath: URL(fileURLWithPath: std).appendingPathComponent("bin/wineserver").path),
                        hasUnixLibs: true,
                        source: isCrossOver ? WineEngineCatalog.crossOverReadOnlySource : "custom",
                        flavor: inferredFlavor.rawValue,
                        recommended: inferredFlavor == .winecx,
                        isDefault: false,
                        frameworksDir: fwPath,
                        isReadOnly: isCrossOver || std.hasPrefix("/Applications/"),
                        capabilities: caps
                    )
                }
            }
        }
        return preferredWineEngine
    }
}
