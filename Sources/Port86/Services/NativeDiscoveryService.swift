import AppKit
import Foundation
import Port86Kit

// MARK: - Pure Swift Native Discovery, Prefix & Steam Services (Zero gptk-x86 Dependency)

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
        let file = supportDir.appendingPathComponent("default-engine.json")
        guard let data = try? Data(contentsOf: file),
              let parsed = try? JSONDecoder().decode(NativeDefaultEngineFile.self, from: data),
              let root = parsed.wineRoot?.trimmingCharacters(in: .whitespacesAndNewlines),
              !root.isEmpty else {
            return nil
        }
        return root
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
            engineId: String?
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
            let isDef = savedDefault == stdRoot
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
                engineId: engineId
            ))
        }

        // 1. Port86 managed Engines directory
        let enginesDir = supportDir.appendingPathComponent("Engines", isDirectory: true)
        if let entries = try? fm.contentsOfDirectory(
            at: enginesDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let metaFile = entry.appendingPathComponent("port86-engine.json")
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
                        source: "port86",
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
                for (candRoot, fwCand) in candidates {
                    if findWineBinary(in: candRoot) != nil {
                        let fw = fwCand.flatMap { fm.fileExists(atPath: $0) ? $0 : nil }
                        registerEngine(
                            name: entry.lastPathComponent,
                            appPath: entry.pathExtension.lowercased() == "app" ? entry.path : nil,
                            wineRoot: candRoot,
                            version: entry.lastPathComponent,
                            source: "port86",
                            explicitFlavor: nil,
                            frameworksDir: fw,
                            license: nil,
                            sha256: nil,
                            engineId: entry.lastPathComponent
                        )
                        break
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
                        engineId: nil
                    )
                }
            }
        }

        // 3. Ensure preferred default is marked if none explicitly matches saved default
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
                        engineId: eng.engineId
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
                let conf = entry.appendingPathComponent("cxbottle.conf")
                guard fm.fileExists(atPath: conf.path) else { continue }
                let confText = (try? String(contentsOf: conf, encoding: .utf8)) ?? ""
                let hasOverlay = confText.contains("CX_ROOT") && confText.contains("Port86")
                bottles.append(BottleInfo(
                    bottle: entry.lastPathComponent,
                    bottlePath: entry.path,
                    installed: hasOverlay,
                    cxRoot: nil,
                    cxGraphicsBackend: nil,
                    backupPresent: fm.fileExists(atPath: entry.appendingPathComponent("cxbottle.conf.port86.bak").path),
                    checksumOk: nil,
                    mismatches: [],
                    nativeVcruntimeDllsPresent: nil,
                    options: BottleOptions(),
                    env: [:]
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

        let dpi = parseRegLogPixels(userReg) ?? 96
        let retinaMode = parseRegRetinaMode(userReg)
        let fontSmooth = parseRegFontSmooth(userReg)
        let winver = parseRegWinver(systemReg)

        // Inspect Fonts directory
        let fontsDir = driveC.appendingPathComponent("windows/Fonts", isDirectory: true)
        let fontFiles = ((try? fm.contentsOfDirectory(atPath: fontsDir.path)) ?? []).sorted()
        let cjkFiles = fontFiles.filter { name in
            let low = name.lowercased()
            return low.contains("lxgw") || low.contains("noto") || low.contains("wenquanyi") || low.contains("sourcehan")
        }
        let customFonts = fontFiles.filter { !cjkFiles.contains($0) && !$0.hasPrefix(".") }
        let fontMode: String
        if userReg.contains("LXGW Neo XiHei") || !cjkFiles.isEmpty {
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
        let markerURL = dir.appendingPathComponent(".port86-accelvk.json")
        var accelvkVersion: String? = nil
        var accelvkDeployed = false
        if let data = try? Data(contentsOf: markerURL),
           let marker = try? JSONDecoder().decode(PrefixAccelVKMarker.self, from: data) {
            accelvkVersion = marker.accelvkVersion ?? marker.vkd3dVersion
            accelvkDeployed = fm.fileExists(atPath: sys32.appendingPathComponent("d3d12.dll").path)
                && fm.fileExists(atPath: sys32.appendingPathComponent("dxgi.dll").path)
        }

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
            wineRoot: nil,
            winetricksApplied: [],
            presetsApplied: [],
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
        if reg.contains("\"FontSmoothingType\"=dword:00000002") {
            return "rgb"
        }
        if reg.contains("\"FontSmoothingType\"=dword:00000001") {
            return "gray"
        }
        return "rgb"
    }

    nonisolated static func parseRegWinver(_ reg: String) -> String {
        if reg.contains("\"CurrentBuildNumber\"=\"22000\"") || reg.contains("Windows 11") {
            return "win11"
        }
        if reg.contains("\"CurrentVersion\"=\"6.3\"") { return "win81" }
        if reg.contains("\"CurrentVersion\"=\"6.1\"") { return "win7" }
        if reg.contains("\"CurrentVersion\"=\"5.1\"") { return "winxp" }
        return "win10"
    }

    nonisolated static func buildDoctorResponseNative(
        supportDir: URL,
        resolvedRuntimePath: String,
        layers: [GraphicsLayerStatus],
        engines: [WineEngineInfo]
    ) -> DoctorResponse {
        let probe = HardwareProbe.probeSystem()
        let (cxInfo, _, _) = scanCrossOverInfoNative()
        let cache = scanShaderCacheNative()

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

        func checkTool(_ name: String, candidates: [String], hint: String) -> DoctorHostToolStatus {
            let fm = FileManager.default
            let foundPath = candidates.first(where: { fm.isExecutableFile(atPath: $0) })
            return DoctorHostToolStatus(name: name, found: foundPath != nil, path: foundPath, installHint: hint)
        }

        let hostTools = DoctorHostTools(
            cabextract: checkTool("cabextract", candidates: ["/opt/homebrew/bin/cabextract", "/usr/local/bin/cabextract"], hint: "brew install cabextract"),
            sevenzip: checkTool("7z", candidates: ["/opt/homebrew/bin/7z", "/usr/local/bin/7z", "/usr/local/bin/7zz"], hint: "brew install sevenzip"),
            winetricks: checkTool("winetricks", candidates: ["/opt/homebrew/bin/winetricks", "/usr/local/bin/winetricks"], hint: "brew install winetricks")
        )

        return DoctorResponse(
            toolVersion: "Port86 Native",
            airconvVersion: 137,
            hardware: hardware,
            runtime: runtime,
            crossover: cxInfo,
            wineEngines: engines,
            hostTools: hostTools,
            graphicsLayers: layers,
            shaderCache: DoctorShaderCacheSummary(
                root: cache.cacheRoot,
                exeCount: cache.entries.count,
                totalBytes: cache.totalBytes
            )
        )
    }

    nonisolated static func scanShaderCacheNative() -> CacheStatusResponse {
        let fm = FileManager.default
        let cacheRoot = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Port86/shaders", isDirectory: true)
        let exists = fm.fileExists(atPath: cacheRoot.path)
        var entries: [CacheEntry] = []
        var totalBytes: UInt64 = 0

        if exists, let children = try? fm.contentsOfDirectory(
            at: cacheRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue else { continue }
                var dbs: [CacheFileItem] = []
                var libs: [CacheFileItem] = []
                var entryBytes: UInt64 = 0
                if let enumerator = fm.enumerator(at: child, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
                    for case let file as URL in enumerator {
                        let vals = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                        guard vals?.isRegularFile == true else { continue }
                        let sz = UInt64(max(0, vals?.fileSize ?? 0))
                        entryBytes += sz
                        let ext = file.pathExtension.lowercased()
                        if ext == "metallib" {
                            libs.append(CacheFileItem(name: file.lastPathComponent, size: sz))
                        } else if ext == "db" || ext == "cache" || ext == "dxvk-cache" {
                            dbs.append(CacheFileItem(name: file.lastPathComponent, size: sz))
                        }
                    }
                }
                totalBytes += entryBytes
                entries.append(CacheEntry(
                    name: child.lastPathComponent,
                    path: child.path,
                    dbFiles: dbs,
                    metallibs: libs,
                    staleFiles: [],
                    gpuarchiverDirs: [],
                    comAppleMetalBytes: 0,
                    totalBytes: entryBytes
                ))
            }
        }

        return CacheStatusResponse(
            cacheRoot: cacheRoot.path,
            exists: exists,
            airconvVersion: 137,
            entries: entries,
            totalBytes: totalBytes
        )
    }

    nonisolated static func scanSteamStatusNative(steamPrefixURL: URL) -> SteamStatus {
        let fm = FileManager.default
        let steamRoot = steamPrefixURL.appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
        let steamExe = steamRoot.appendingPathComponent("steam.exe")
        let installed = fm.fileExists(atPath: steamExe.path)
        let webHelperPatched = fm.fileExists(atPath: steamRoot.appendingPathComponent("bin/cef/cef.win7x64/steamwebhelper.exe.port86.bak").path)
        let steamCfg = steamRoot.appendingPathComponent("steam.cfg")
        let updatesPaused = (try? String(contentsOf: steamCfg, encoding: .utf8))?.contains("BootStrapperInhibitAll") ?? false
        let games = installed ? scanSteamGamesNative(steamRoot: steamRoot).apps.count : 0
        return SteamStatus(
            installed: installed,
            steamRoot: installed ? steamRoot.path : nil,
            updatesPaused: updatesPaused,
            patchedHelpers: webHelperPatched ? 1 : 0,
            proxyInstalled: webHelperPatched,
            games: games
        )
    }

    nonisolated static func scanSteamGamesNative(steamRoot: URL) -> SteamScanResponse {
        let fm = FileManager.default
        let steamApps = steamRoot.appendingPathComponent("steamapps", isDirectory: true)
        var apps: [SteamGame] = []
        if let files = try? fm.contentsOfDirectory(at: steamApps, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where file.lastPathComponent.hasPrefix("appmanifest_") && file.pathExtension == "acf" {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                let appid = extractVDFValue(key: "appid", from: text) ?? ""
                let name = extractVDFValue(key: "name", from: text) ?? ""
                let installdir = extractVDFValue(key: "installdir", from: text) ?? ""
                let stateStr = extractVDFValue(key: "StateFlags", from: text) ?? "4"
                guard !appid.isEmpty, !name.isEmpty else { continue }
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
            skipped: []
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
        let resolvedEngine = resolveWineEngine(forRoot: wineRoot)
        guard let engine = resolvedEngine else {
            lastError = "未检测到已安装的 Wine 引擎，请先下载或导入 Wine 引擎。"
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

        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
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
                    throw NSError(domain: "Port86Prefix", code: Int(res.exitCode), userInfo: [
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
        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: engine.wineRoot,
            frameworksDir: engine.frameworksDir,
            prefixPath: prefixPath,
            baseEnv: ProcessInfo.processInfo.environment
        ))
        let res = await Task.detached(priority: .userInitiated) {
            Self.runProcessSync(executable: wineserver, arguments: ["-k"], environment: env, currentDirectory: nil)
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
        let clampedDPI = max(72, min(384, dpi))
        let retinaValue = retinaEnabled ? "Y" : "N"

        if let engine {
            let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
                backend: .wine,
                wineRoot: engine.wineRoot,
                frameworksDir: engine.frameworksDir,
                prefixPath: prefixPath,
                baseEnv: ProcessInfo.processInfo.environment
            ))
            _ = runProcessSync(
                executable: engine.runner,
                arguments: ["reg", "add", "HKCU\\Software\\Wine\\Mac Driver", "/v", "RetinaMode", "/t", "REG_SZ", "/d", retinaValue, "/f"],
                environment: env,
                currentDirectory: nil
            )
            _ = runProcessSync(
                executable: engine.runner,
                arguments: ["reg", "add", "HKCU\\Control Panel\\Desktop", "/v", "LogPixels", "/t", "REG_DWORD", "/d", "\(clampedDPI)", "/f"],
                environment: env,
                currentDirectory: nil
            )
            _ = runProcessSync(
                executable: engine.runner,
                arguments: ["reg", "add", "HKLM\\System\\CurrentControlSet\\Hardware Profiles\\Current\\Software\\Fonts", "/v", "LogPixels", "/t", "REG_DWORD", "/d", "\(clampedDPI)", "/f"],
                environment: env,
                currentDirectory: nil
            )
            let wineserver = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path
            if FileManager.default.isExecutableFile(atPath: wineserver) {
                _ = runProcessSync(executable: wineserver, arguments: ["-w"], environment: env, currentDirectory: nil)
            }
            return
        }

        // Fallback direct user.reg patch if no engine binary is available
        let userRegURL = URL(fileURLWithPath: prefixPath).appendingPathComponent("user.reg")
        var text = (try? String(contentsOf: userRegURL, encoding: .utf8)) ?? "WINE REGISTRY Version 2\n"
        let hexDPI = String(format: "%08x", clampedDPI)
        text = upsertRegValue(in: text, section: "[Software\\\\Wine\\\\Mac Driver]", key: "\"RetinaMode\"", value: "\"\(retinaValue)\"")
        text = upsertRegValue(in: text, section: "[Control Panel\\\\Desktop]", key: "\"LogPixels\"", value: "dword:\(hexDPI)")
        try text.write(to: userRegURL, atomically: true, encoding: .utf8)
    }

    nonisolated static func upsertRegValue(in text: String, section: String, key: String, value: String) -> String {
        var lines = text.components(separatedBy: "\n")
        var sectionIdx: Int? = nil
        var nextSectionIdx = lines.count
        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                if sectionIdx != nil {
                    nextSectionIdx = idx
                    break
                }
                if trimmed.lowercased().hasPrefix(section.lowercased().dropLast()) {
                    sectionIdx = idx
                }
            }
        }
        let entry = "\(key)=\(value)"
        if let sIdx = sectionIdx {
            for i in (sIdx + 1)..<nextSectionIdx {
                if lines[i].trimmingCharacters(in: .whitespaces).lowercased().hasPrefix(key.lowercased() + "=") {
                    lines[i] = entry
                    return lines.joined(separator: "\n")
                }
            }
            lines.insert(entry, at: sIdx + 1)
            return lines.joined(separator: "\n")
        }
        lines.append("")
        lines.append("\(section) \(Int(Date().timeIntervalSince1970))")
        lines.append(entry)
        return lines.joined(separator: "\n")
    }

    nonisolated static func runProcessSync(
        executable: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: String?
    ) -> CLIResult {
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
        proc.waitUntilExit()
        group.wait()
        return CLIResult(
            exitCode: proc.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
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
                    return WineEngineInfo(
                        name: URL(fileURLWithPath: std).lastPathComponent,
                        appPath: nil,
                        wineRoot: std,
                        runner: full,
                        version: "custom",
                        hasWineserver: fm.isExecutableFile(atPath: URL(fileURLWithPath: std).appendingPathComponent("bin/wineserver").path),
                        hasUnixLibs: true,
                        source: "custom",
                        flavor: "custom",
                        recommended: false,
                        isDefault: false,
                        frameworksDir: fm.fileExists(atPath: parentFW) ? parentFW : nil
                    )
                }
            }
        }
        return preferredWineEngine
    }
}
