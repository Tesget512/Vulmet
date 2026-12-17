import Darwin
import Foundation
import VulmetKit

private enum CLIExitCode: Int32 {
    case ok = 0
    case error = 1
    case usage = 2
    case circuitBreaker = 3
}

private struct RuntimePrepareOutput: Codable {
    let wineRoot: String
    let frameworksDir: String?
    let wineBinary: String
    let cacheDir: String
    let accelvkDir: String
    let radeonLibSha256: String?
    let radeonLibSize: UInt64?
    let overlayWineRoot: String?
    let fsr4Status: FSR4StackStatus?
    let fsr4Warning: String?
}

private struct PrefixProcessInfo: Codable {
    let pid: Int32
    let name: String
    let command: String
    let isSteamProcess: Bool
    let isWineService: Bool
}

private struct PrefixPSOutput: Codable {
    let prefixPath: String
    let processes: [PrefixProcessInfo]
    let residualCount: Int
    let residualStatus: String
}

private struct PrefixKillOutput: Codable {
    let prefixPath: String
    let wineserverExitCode: Int32
    let terminatedPIDs: [Int32]
    let residualCount: Int
    let residualStatus: String
}

private struct PrefixSyncGPUOutput: Codable {
    let prefixPath: String
    let supplementedKeys: [String]
}

private struct LaunchSessionSummary: Codable {
    let mode: String
    let title: String?
    let prefixPath: String
    let exePath: String
    let arguments: [String]
    let wineBinary: String
    let accelvkDir: String?
    let pid: Int32
    let detached: Bool
    let exitCode: Int32?
    let timedOut: Bool
    let circuitBreakerTripped: Bool
    let recoveryCountBefore: Int
    let recoveryCountAfter: Int
    let gpuRestartBefore: Int
    let gpuRestartAfter: Int
    let stdoutLog: String?
    let stderrLog: String?
    let frameProfLog: String?
    let telemetryCSV: String?
    let wsiDumpDir: String?
    let wsiDumpTrigger: String?
    let virtualGamepadMode: String?
    let gamepadStateFile: String?
}

@main
struct VulmetCLI {
    static func main() async {
        let exitCode = await run(args: Array(CommandLine.arguments.dropFirst()))
        Foundation.exit(exitCode.rawValue)
    }

    private static func printJSON<T: Encodable>(_ value: T) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(value)
        if let s = String(data: data, encoding: .utf8) {
            print(s)
        }
    }

    private static func resolveAccelVKDir(explicit: String?, supportDir: URL) throws -> String {
        if let explicit, !explicit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: explicit, isDirectory: true).standardizedFileURL.path
        }
        let layers = VulmetWorkspaceInspector.discoverLayers(supportDir: supportDir)
        guard let accelvk = layers.first(where: { $0.kind == ManagedLayerKind.accelvk.rawValue }) else {
            throw NSError(domain: "VulmetCLI", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "No active AccelVK layer found in \(supportDir.path)/Layers/AccelVK"
            ])
        }
        return accelvk.path
    }

    private static func buildRuntimeOverlay(
        sourceRuntime: IsolatedAccelVKRuntimeResult,
        dllOverlayDir: String?,
        explicitOverlayDLLs: [String: URL] = [:],
        outputDir: String
    ) throws -> String {
        let fm = FileManager.default
        let dstRoot = URL(fileURLWithPath: outputDir, isDirectory: true).standardizedFileURL
        let srcRoot = URL(fileURLWithPath: sourceRuntime.wineRoot, isDirectory: true).standardizedFileURL

        var overlayDLLs: [String: URL] = explicitOverlayDLLs
        if let dllOverlayDir {
            let overlaySrc = URL(fileURLWithPath: dllOverlayDir, isDirectory: true).standardizedFileURL
            let overlayWin64 = fm.fileExists(atPath: overlaySrc.appendingPathComponent("x86_64-windows").path)
                ? overlaySrc.appendingPathComponent("x86_64-windows", isDirectory: true)
                : overlaySrc
            if let entries = try? fm.contentsOfDirectory(at: overlayWin64, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for e in entries where e.pathExtension.lowercased() == "dll" {
                    overlayDLLs[e.lastPathComponent.lowercased()] = e
                }
            }
        }

        if fm.fileExists(atPath: dstRoot.path) {
            try fm.removeItem(at: dstRoot)
        }
        try fm.createDirectory(at: dstRoot.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dstRoot.appendingPathComponent("lib/wine/x86_64-windows"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dstRoot.appendingPathComponent("lib/wine/x86_64-unix"), withIntermediateDirectories: true)

        for item in (try? fm.contentsOfDirectory(at: srcRoot, includingPropertiesForKeys: nil)) ?? [] {
            let name = item.lastPathComponent
            if name != "bin" && name != "lib" {
                try fm.createSymbolicLink(at: dstRoot.appendingPathComponent(name), withDestinationURL: item)
            }
        }
        for item in (try? fm.contentsOfDirectory(at: srcRoot.appendingPathComponent("bin"), includingPropertiesForKeys: nil)) ?? [] {
            let dst = dstRoot.appendingPathComponent("bin").appendingPathComponent(item.lastPathComponent)
            if item.lastPathComponent == "wine" {
                try fm.createSymbolicLink(atPath: dst.path, withDestinationPath: "../lib/wine/x86_64-unix/wine")
            } else {
                try fm.createSymbolicLink(at: dst, withDestinationURL: item)
            }
        }
        for item in (try? fm.contentsOfDirectory(at: srcRoot.appendingPathComponent("lib"), includingPropertiesForKeys: nil)) ?? [] {
            if item.lastPathComponent != "wine" {
                try fm.createSymbolicLink(at: dstRoot.appendingPathComponent("lib").appendingPathComponent(item.lastPathComponent), withDestinationURL: item)
            }
        }
        for item in (try? fm.contentsOfDirectory(at: srcRoot.appendingPathComponent("lib/wine"), includingPropertiesForKeys: nil)) ?? [] {
            let name = item.lastPathComponent
            if name != "x86_64-windows" && name != "x86_64-unix" {
                try fm.createSymbolicLink(at: dstRoot.appendingPathComponent("lib/wine").appendingPathComponent(name), withDestinationURL: item)
            }
        }
        for item in (try? fm.contentsOfDirectory(at: srcRoot.appendingPathComponent("lib/wine/x86_64-unix"), includingPropertiesForKeys: nil)) ?? [] {
            let name = item.lastPathComponent
            let dst = dstRoot.appendingPathComponent("lib/wine/x86_64-unix").appendingPathComponent(name)
            if name == "wine" || name == "ntdll.so" {
                try fm.copyItem(at: item, to: dst)
            } else {
                try fm.createSymbolicLink(at: dst, withDestinationURL: item)
            }
        }
        for item in (try? fm.contentsOfDirectory(at: srcRoot.appendingPathComponent("lib/wine/x86_64-windows"), includingPropertiesForKeys: nil)) ?? [] {
            let dst = dstRoot.appendingPathComponent("lib/wine/x86_64-windows").appendingPathComponent(item.lastPathComponent)
            if let overrideURL = overlayDLLs[item.lastPathComponent.lowercased()] {
                try fm.createSymbolicLink(at: dst, withDestinationURL: overrideURL)
            } else {
                try fm.createSymbolicLink(at: dst, withDestinationURL: item)
            }
        }
        for (lowerName, url) in overlayDLLs {
            let existing = dstRoot.appendingPathComponent("lib/wine/x86_64-windows").appendingPathComponent(url.lastPathComponent)
            if !fm.fileExists(atPath: existing.path) {
                let target = dstRoot.appendingPathComponent("lib/wine/x86_64-windows").appendingPathComponent(lowerName)
                if !fm.fileExists(atPath: target.path) {
                    try fm.createSymbolicLink(at: existing, withDestinationURL: url)
                }
            }
        }
        return dstRoot.path
    }

    private static func parseDLLOverrideModes(_ raw: String?) -> [String: String] {
        guard let raw, !raw.isEmpty else { return [:] }
        var modes: [String: String] = [:]
        for entry in raw.split(separator: ";") {
            let fields = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let names = fields.first else { continue }
            let mode = fields.count > 1 ? String(fields[1]) : "n"
            for name in names.split(separator: ",") {
                let key = WineLaunchEnvironment.normalizeDLLOverrideKey(String(name))
                if !key.isEmpty {
                    modes[key] = mode
                }
            }
        }
        return modes
    }

    private static func splitShellArgs(_ raw: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaping = false
        for ch in raw {
            if escaping {
                current.append(ch)
                escaping = false
                continue
            }
            if ch == "\\" && !inSingle {
                escaping = true
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                continue
            }
            if ch.isWhitespace && !inSingle && !inDouble {
                if !current.isEmpty {
                    result.append(current)
                    current.removeAll()
                }
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    private static func shellSingleQuote(_ value: String) -> String {
        if value.isEmpty { return "''" }
        return "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    private struct ResolvedLaunchSpec {
        let title: String?
        let prefixPath: String
        let exePath: String
        let workingDir: String?
        let wineArguments: [String]
        let baseWineRoot: String
        let baseRunner: String
        let baseFrameworksDir: String?
        let effectiveWineRoot: String
        let effectiveWineBinary: String
        let effectiveFrameworksDir: String?
        let accelvkDir: String
        let overlayDir: String?
        let virtualGamepadMode: String?
        let gamepadStateFile: String?
        let environment: [String: String]
        let resolvedProfile: AutomationProfileConfig
    }

    private static func resolveLaunchSpec(
        opts: VulmetLaunchOptions,
        isExec: Bool,
        supportDir: URL,
        initializeGamepadState: Bool = false
    ) throws -> ResolvedLaunchSpec {
        let fm = FileManager.default
        let cachesDir = VulmetPaths.cachesDirectory()
        let vkd3dCache = cachesDir.appendingPathComponent("vkd3d-proton", isDirectory: true)
        let mesaCache = cachesDir.appendingPathComponent("mesa-shader-cache", isDirectory: true)

        var record: VulmetLibraryRecord? = nil
        var prefixInput: String? = opts.prefix
        var exePath: String? = opts.exe
        var cwdInput: String? = opts.workingDir
        var baseArgs: [String] = []
        var steamAppID = opts.steamAppID
        var userEnv: [String: String] = [:]
        var userDLLOverrides: [String: String] = [:]
        var locale = "zh_CN.UTF-8"
        var msync = false
        var esync = false
        var syncMode: WineSyncMode = .auto
        var emulateTiled = false
        var dxvkDisableMetalArgBuffers = true
        var dxvkHud = ""
        var dxvkFrameRate = 0
        var dxmtHud = false
        var chromiumCompatMode = "off"
        var steamAntiFlicker = true

        if !isExec, let target = opts.target {
            let records = try VulmetLibraryIndex.load(supportDir: supportDir)
            if let matched = VulmetLibraryIndex.resolve(query: target, in: records) {
                record = matched
                if prefixInput == nil { prefixInput = matched.winePrefix }
                if exePath == nil { exePath = matched.exePath }
                if cwdInput == nil && !matched.workingDir.isEmpty { cwdInput = matched.workingDir }
                baseArgs = splitShellArgs(matched.arguments)
                if steamAppID == nil && !matched.steamAppID.isEmpty { steamAppID = matched.steamAppID }
                userEnv = matched.customEnv
                userDLLOverrides = matched.dllOverrides
                locale = matched.locale.isEmpty ? "zh_CN.UTF-8" : matched.locale
                msync = matched.options.msync
                esync = matched.options.esync
                syncMode = WineSyncMode(rawValue: matched.options.syncMode) ?? .auto
                emulateTiled = matched.options.emulateTiledResources
                dxvkDisableMetalArgBuffers = matched.dxvkDisableMetalArgBuffers
                dxvkHud = matched.dxvkHud
                dxvkFrameRate = matched.dxvkFrameRate
                dxmtHud = matched.dxmtHud
                chromiumCompatMode = matched.chromiumCompatMode
                steamAntiFlicker = matched.steamAntiFlicker
            } else if let directPrefix = VulmetWorkspaceInspector.resolvePrefixPath(target, supportDir: supportDir) {
                prefixInput = directPrefix
                if exePath == nil {
                    exePath = "cmd.exe"
                }
            } else {
                throw NSError(domain: "VulmetCLI", code: 11, userInfo: [
                    NSLocalizedDescriptionKey: "No library item or prefix matched '\(target)'"
                ])
            }
        }

        guard let rawPrefix = prefixInput,
              let resolvedPrefix = VulmetWorkspaceInspector.resolvePrefixPath(rawPrefix, supportDir: supportDir) else {
            throw NSError(domain: "VulmetCLI", code: 12, userInfo: [
                NSLocalizedDescriptionKey: "Container prefix not found: \(prefixInput ?? "<nil>")"
            ])
        }
        guard let resolvedExe = exePath?.trimmingCharacters(in: .whitespacesAndNewlines), !resolvedExe.isEmpty else {
            throw NSError(domain: "VulmetCLI", code: 13, userInfo: [
                NSLocalizedDescriptionKey: "Executable path is missing (specify --exe or target library item)"
            ])
        }
        var explicitDLLOverrideModes = Self.parseDLLOverrideModes(userEnv["WINEDLLOVERRIDES"])
        for (key, mode) in Self.parseDLLOverrideModes(opts.profile.extraEnv["WINEDLLOVERRIDES"]) {
            explicitDLLOverrideModes[key] = mode
        }
        for (key, mode) in explicitDLLOverrideModes {
            userDLLOverrides[key] = mode
        }
        guard let engine = VulmetWorkspaceInspector.resolveDefaultEngine(supportDir: supportDir) else {
            throw NSError(domain: "VulmetCLI", code: 14, userInfo: [
                NSLocalizedDescriptionKey: "No Wine engine found in \(supportDir.path)/Engines"
            ])
        }

        let containerBackend = ContainerNVKPolicy.readPreferredBackend(prefixPath: resolvedPrefix)
        let explicitBackend = opts.backend.flatMap { GraphicsBackendKind(rawValue: $0.lowercased()) }
        let recordBackend = record.flatMap { GraphicsBackendKind(rawValue: $0.graphicsBackend.lowercased()) }
        let resolvedBackend: GraphicsBackendKind
        if let explicitBackend {
            resolvedBackend = explicitBackend
        } else if opts.nvkDir != nil {
            resolvedBackend = .nvidiaNVK
        } else if let recordBackend {
            resolvedBackend = recordBackend
        } else if let containerBackend {
            resolvedBackend = containerBackend
        } else {
            let hwReport = HardwareProbe.probeSystem()
            let layers = VulmetWorkspaceInspector.discoverLayers(supportDir: supportDir)
            let hasAccelVK = layers.contains(where: { $0.kind == ManagedLayerKind.accelvk.rawValue })
            let managedNVKRoot = supportDir
                .appendingPathComponent("Layers", isDirectory: true)
                .appendingPathComponent(NVIDIANVKPaths.managedLayerFolderName, isDirectory: true)
            let nvkInspect = NVIDIANVKProviderInspector.inspect(
                managedLayerRoot: managedNVKRoot,
                driverDetection: hwReport.nvidia
            )
            let preferredVendor = HardwareProbe.preferredDiscreteGPUVendor(
                gpus: hwReport.gpus,
                rdna: hwReport.rdna,
                nvidia: hwReport.nvidia
            )
            let picked = LayerCatalog.defaultGraphicsBackend(
                hasAMDRDNA: hwReport.rdna.isAMDRDNA,
                accelVKInstalled: hasAccelVK,
                d3dMetalAvailable: false,
                isElectron: false,
                hasNVIDIAGPU: hwReport.nvidia.hasNVIDIAGPU,
                nvidiaNVKReady: nvkInspect.isUsableForLaunch,
                preferredDiscreteVendor: preferredVendor
            )
            resolvedBackend = (picked == .nvidiaNVK) ? .nvidiaNVK : .accelvk
        }

        var accelvkDir: String? = nil
        var nvkInspection: NVIDIANVKProviderInspection? = nil
        let iso: IsolatedAccelVKRuntimeResult
        if resolvedBackend == .nvidiaNVK {
            let driverDetection = HardwareProbe.detectNVIDIADriverViaIOKit()
            let inspected: NVIDIANVKProviderInspection
            if let explicitNVK = opts.nvkDir?.trimmingCharacters(in: .whitespacesAndNewlines), !explicitNVK.isEmpty {
                inspected = NVIDIANVKProviderInspector.inspectDirectory(
                    at: URL(fileURLWithPath: explicitNVK, isDirectory: true),
                    source: .custom,
                    driverDetection: driverDetection
                )
            } else {
                let managedNVKRoot = supportDir
                    .appendingPathComponent("Layers", isDirectory: true)
                    .appendingPathComponent(NVIDIANVKPaths.managedLayerFolderName, isDirectory: true)
                inspected = NVIDIANVKProviderInspector.inspect(
                    managedLayerRoot: managedNVKRoot,
                    driverDetection: driverDetection
                )
            }
            guard inspected.isDiskProviderValid, let nvkRoot = inspected.rootPath else {
                throw NSError(domain: "VulmetCLI", code: 15, userInfo: [
                    NSLocalizedDescriptionKey: "NVIDIA NVK provider not found or incomplete (expected /Library/GPUBundles/nvmtl/wine or --nvk-dir)."
                ])
            }
            nvkInspection = inspected
            iso = try IsolatedAccelVKRuntimeBuilder.prepareForNVK(
                sourceWineRoot: engine.wineRoot,
                sourceRunner: engine.runner,
                sourceFrameworksDir: engine.frameworksDir,
                nvkProviderDir: nvkRoot,
                cacheBaseDir: supportDir.appendingPathComponent("RuntimeCache", isDirectory: true)
            )
        } else {
            let resolvedAccel = try resolveAccelVKDir(explicit: opts.accelvkDir, supportDir: supportDir)
            accelvkDir = resolvedAccel
            iso = try IsolatedAccelVKRuntimeBuilder.prepare(
                sourceWineRoot: engine.wineRoot,
                sourceRunner: engine.runner,
                sourceFrameworksDir: engine.frameworksDir,
                accelVKDir: resolvedAccel,
                cacheBaseDir: supportDir.appendingPathComponent("RuntimeCache", isDirectory: true)
            )
        }

        var effectiveWineRoot = iso.wineRoot
        var effectiveWineBin = iso.wineBinary
        let effectiveFrameworks = iso.frameworksDir
        var overlayOutPath: String? = nil

        var explicitOverlayDLLs: [String: URL] = [:]
        var resolvedGamepadMode: String? = nil
        var resolvedGamepadStatePath: String? = nil
        if let vgMode = opts.virtualGamepadMode, vgMode != .off {
            guard let vgDir = VirtualGamepadRuntime.resolveDLLDirectory(
                explicit: opts.virtualGamepadDir,
                supportDir: supportDir
            ) else {
                throw VirtualGamepadError.runtimeMissing(
                    "Run scripts/virtual-gamepad/build-virtual-gamepad.sh --install-tools or pass --virtual-gamepad-dir <dir>."
                )
            }
            for dllName in vgMode.requiredDLLNames {
                let dllURL = vgDir.appendingPathComponent(dllName)
                guard fm.fileExists(atPath: dllURL.path) else {
                    throw VirtualGamepadError.runtimeMissing(
                        "Missing \(dllName) in \(vgDir.path). Rebuild with scripts/virtual-gamepad/build-virtual-gamepad.sh."
                    )
                }
                explicitOverlayDLLs[dllName.lowercased()] = dllURL
            }
            let statePath = opts.virtualGamepadStatePath
                ?? opts.logDir.map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("gamepad_state.bin").path }
                ?? VirtualGamepadStateStore.defaultStatePath
            if initializeGamepadState {
                try VirtualGamepadStateStore.reset(at: statePath)
            }
            resolvedGamepadMode = vgMode.rawValue
            resolvedGamepadStatePath = statePath
            userEnv["VULMET_GAMEPAD_STATE_FILE"] = statePath
            if let tracePath = opts.virtualGamepadTracePath?.trimmingCharacters(in: .whitespacesAndNewlines),
               !tracePath.isEmpty {
                userEnv["VULMET_GAMEPAD_TRACE_FILE"] = tracePath
            }
            let explicitEnvOverrideKeys = Set(explicitDLLOverrideModes.keys)
            for (k, v) in vgMode.dllOverrides where !explicitEnvOverrideKeys.contains(k) {
                userDLLOverrides[k] = v
            }
        }

        if opts.dllOverlayDir != nil || !explicitOverlayDLLs.isEmpty {
            let baseOverlayDir: URL
            if let logDir = opts.logDir {
                baseOverlayDir = URL(fileURLWithPath: logDir, isDirectory: true).appendingPathComponent("wine_rt", isDirectory: true)
            } else {
                baseOverlayDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                    .appendingPathComponent("vulmet-wine-overlay-\(UUID().uuidString.prefix(8))", isDirectory: true)
            }
            overlayOutPath = try buildRuntimeOverlay(
                sourceRuntime: iso,
                dllOverlayDir: opts.dllOverlayDir,
                explicitOverlayDLLs: explicitOverlayDLLs,
                outputDir: baseOverlayDir.path
            )
            effectiveWineRoot = baseOverlayDir.path
            effectiveWineBin = baseOverlayDir.appendingPathComponent("bin/wine").path
            if let dllOverlay = opts.dllOverlayDir {
                let win64Dir = URL(fileURLWithPath: dllOverlay).appendingPathComponent("x86_64-windows")
                let scanDir = fm.fileExists(atPath: win64Dir.path) ? win64Dir : URL(fileURLWithPath: dllOverlay)
                if let entries = try? fm.contentsOfDirectory(at: scanDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for e in entries where e.pathExtension.lowercased() == "dll" {
                        let key = WineLaunchEnvironment.normalizeDLLOverrideKey(e.lastPathComponent)
                        if userDLLOverrides[key] == nil {
                            userDLLOverrides[key] = "b"
                        }
                    }
                }
            }
        }

        var profile = opts.profile
        if let logDir = opts.logDir {
            let logDirURL = URL(fileURLWithPath: logDir, isDirectory: true)
            try fm.createDirectory(at: logDirURL, withIntermediateDirectories: true)
            if profile.frameProfPath == nil {
                profile.frameProfPath = logDirURL.appendingPathComponent("frame_prof.log").path
            }
            if profile.wsiDumpDir == nil {
                profile.wsiDumpDir = logDirURL.appendingPathComponent("wsi_dump").path
            }
            if profile.wsiDumpTrigger == nil {
                profile.wsiDumpTrigger = logDirURL.appendingPathComponent("dump.trigger").path
            }
            if profile.wsiDumpCount == nil {
                profile.wsiDumpCount = 500
            }
            if profile.wsiDumpStride == nil {
                profile.wsiDumpStride = 1
            }
        }
        if let dumpDir = profile.wsiDumpDir {
            try fm.createDirectory(at: URL(fileURLWithPath: dumpDir, isDirectory: true), withIntermediateDirectories: true)
        }
        for (k, v) in profile.toEnvironment() {
            userEnv[k] = HUDLayerEnvironment.listKeys.contains(k) ? HUDLayerEnvironment.merge(userEnv[k], v) : v
        }
        if let appID = steamAppID, !appID.isEmpty {
            userEnv["SteamAppId"] = appID
            userEnv["SteamGameId"] = appID
            userEnv["VULMET_STEAM_APPID"] = appID
        }

        let workDir = WineLaunchEnvironment.resolveLaunchWorkingDirectory(
            workingDir: cwdInput,
            exePath: resolvedExe,
            prefixPath: resolvedPrefix
        )
        let isElectron = ChromiumCompatibility.isElectronOrChromiumApp(
            exePath: resolvedExe,
            mode: ChromiumCompatMode(rawValue: chromiumCompatMode) ?? .off,
            prefixPath: resolvedPrefix
        )
        let isSteamExe = SteamCompat.isSteamExecutable(resolvedExe)

        // Capability-driven FSR 4 injection (auto / native / optiscaler / off)
        let globalFSR4 = FSR4GlobalConfigStore.load()
        let mergedFSR4Config: FSR4Config?
        if let cliCfg = opts.fsr4 {
            let base = record?.fsr4Config ?? globalFSR4
            mergedFSR4Config = cliCfg.merged(over: base)
        } else {
            mergedFSR4Config = record?.fsr4Config
        }
        var fsr4ExtraWineDLLPaths: [String] = []
        if resolvedBackend == .accelvk, let accelvkDir, !isSteamExe, let fsr4Cfg = mergedFSR4Config, fsr4Cfg.mode != .off {
            if let probe = try? VulkanFSR4CapabilityProbe.probe(accelVKDir: accelvkDir, allowIGPU: fsr4Cfg.allowIGPU),
               probe.tier.isSupported {
                let scanRoot = workDir ?? URL(fileURLWithPath: resolvedExe).deletingLastPathComponent().path
                let upscalerProfile = GameUpscalerScanner.scan(gameDir: scanRoot, exePath: resolvedExe)
                let effMode = GameUpscalerScanner.resolveEffectiveMode(
                    config: fsr4Cfg,
                    gameProfile: upscalerProfile,
                    probe: probe
                )
                if effMode != .disabled {
                    if let shimPath = FSR4RuntimeManager.resolvedShimDLLPath(supportDir: supportDir) {
                        let sys32Shim = URL(fileURLWithPath: resolvedPrefix)
                            .appendingPathComponent("drive_c/windows/system32/amdxc64.dll")
                        try? fm.removeItem(at: sys32Shim)
                        try? fm.copyItem(atPath: shimPath, toPath: sys32Shim.path)
                    }
                    let provPath = fsr4Cfg.customAmdxcffx64Path
                        ?? FSR4RuntimeManager.resolvedAmdxcffx64Path(supportDir: supportDir)
                    let provSupports412 = (fsr4Cfg.customAmdxcffx64Path != nil)
                        || FSR4RuntimeManager.resolvedAmdxcffx64SupportsRDNA2_412(supportDir: supportDir)
                    let ffx412Dir = FSR4RuntimeManager.resolvedFFX412Dir(supportDir: supportDir)
                    let inj = FSR4EnvironmentBuilder.build(
                        config: fsr4Cfg,
                        probe: probe,
                        effectiveMode: effMode,
                        providerAmdxcffx64Path: provPath,
                        providerAmdxcffx64SupportsRDNA2_412: provSupports412,
                        ffx412Dir: ffx412Dir
                    )
                    for (k, v) in inj.env where userEnv[k] == nil {
                        userEnv[k] = v
                    }
                    for (k, v) in inj.dllOverrides where userDLLOverrides[k] == nil {
                        userDLLOverrides[k] = v
                    }
                    fsr4ExtraWineDLLPaths.append(contentsOf: inj.additionalWineDLLPaths)
                }
            }
        }

        // A standalone CLI has a different defaults domain from the GUI executable.
        let preferences = UserDefaults.standard
        let global = HUDGlobalSettingsStore.load(from: preferences)
        let hud = opts.resolvedHUD(global: global, record: record)

        let containerEmulateTiled = ContainerAccelVKPolicy.readEmulateTiledResources(prefixPath: resolvedPrefix)
        let amdShimDir = resolvedBackend == .accelvk
            ? AMDCompatibilityShim.resolveLayerRoot(supportDir: supportDir)
            : nil
        let macDrvInputShimPath = MacDrvInputShim.resolveDylibPath(supportDir: supportDir)
        let effectiveMesaCache = resolvedBackend == .nvidiaNVK
            ? ShaderCacheManager.defaultNVKMesaCacheRoot()
            : mesaCache
        let effectiveVKD3DCache = resolvedBackend == .nvidiaNVK
            ? ShaderCacheManager.defaultNVKVKD3DCacheRoot()
            : vkd3dCache
        let effectiveNVKHUD = opts.nvkNativeHUD
            ?? ((record?.options.nvkNativeHUD ?? false) || ContainerNVKPolicy.readNativeHUD(prefixPath: resolvedPrefix))
        let effectiveNVKDLSS = (opts.nvkDLSS
            ?? ((record?.options.nvkDLSSEnabled ?? false) || ContainerNVKPolicy.readDLSSEnabled(prefixPath: resolvedPrefix)))
            && (nvkInspection?.supportsDLSS ?? false)
        let effectiveNVKMacDrvShim = opts.nvkMacDrvInputShim
            ?? ((record?.options.nvkMacDrvInputShimEnabled ?? true) && ContainerNVKPolicy.readMacDrvInputShimEnabled(prefixPath: resolvedPrefix))
        let effectiveMetalHUD = opts.metalHUD
            ?? ((record?.options.hud ?? false) || ContainerMetalHUDPolicy.readMetalHUDEnabled(prefixPath: resolvedPrefix))

        let built = WineLaunchEnvironment.buildWithAdaptation(WineDirectLaunchInput(
            backend: resolvedBackend,
            wineRoot: effectiveWineRoot,
            frameworksDir: effectiveFrameworks,
            prefixPath: resolvedPrefix,
            accelVKDir: accelvkDir,
            vkd3dCacheDir: effectiveVKD3DCache.path,
            mesaShaderCacheDir: effectiveMesaCache.path,
            locale: locale,
            userDLLOverrides: userDLLOverrides,
            userEnv: userEnv,
            baseEnv: ProcessInfo.processInfo.environment,
            hudSettings: resolvedBackend == .accelvk ? hud : nil,
            metalHUDEnabled: resolvedBackend.supportsMetalHUD && effectiveMetalHUD,
            extraWineDLLPaths: fsr4ExtraWineDLLPaths,
            syncMode: syncMode,
            msync: msync,
            esync: esync,
            dxvkDisableMetalArgBuffers: dxvkDisableMetalArgBuffers,
            dxvkHud: dxvkHud,
            dxvkFrameRate: dxvkFrameRate,
            dxmtHud: dxmtHud,
            isElectronOrChromium: isElectron,
            workingDir: workDir,
            emulateTiledResources: emulateTiled || containerEmulateTiled,
            amdShimDir: amdShimDir,
            macDrvInputShimPath: macDrvInputShimPath,
            nvkProviderDir: nvkInspection?.rootPath,
            nvkSupportsD3D12: nvkInspection?.supportsD3D12 ?? false,
            nvkSupportsDLSS: nvkInspection?.supportsDLSS ?? false,
            nvkNativeHUDEnabled: resolvedBackend == .nvidiaNVK && effectiveNVKHUD,
            nvkDLSSEnabled: resolvedBackend == .nvidiaNVK && effectiveNVKDLSS,
            nvkMacDrvInputShimEnabled: effectiveNVKMacDrvShim
        ))
        var finalEnv = built.env
        for (k, v) in profile.toEnvironment() where k != "WINEDLLOVERRIDES" && !HUDLayerEnvironment.listKeys.contains(k) {
            finalEnv[k] = v
        }

        var args: [String]
        if let ov = opts.overrideArgs {
            args = splitShellArgs(ov)
        } else {
            args = baseArgs
        }
        if let ap = opts.appendArgs {
            args.append(contentsOf: splitShellArgs(ap))
        }
        if !opts.passThroughArgs.isEmpty {
            args.append(contentsOf: opts.passThroughArgs)
        }
        if isSteamExe {
            args = SteamCompat.applyWebViewPolicyArgs(
                exePath: resolvedExe,
                args: args,
                policy: SteamWebViewPolicy.resolve(backend: resolvedBackend, antiFlickerEnabled: steamAntiFlicker)
            )
        }
        let wineArgs = WineCommandInvocation.buildWineArguments(
            exePath: resolvedExe,
            appArguments: args
        )

        return ResolvedLaunchSpec(
            title: record?.title,
            prefixPath: resolvedPrefix,
            exePath: resolvedExe,
            workingDir: workDir,
            wineArguments: wineArgs,
            baseWineRoot: engine.wineRoot,
            baseRunner: engine.runner,
            baseFrameworksDir: engine.frameworksDir,
            effectiveWineRoot: effectiveWineRoot,
            effectiveWineBinary: effectiveWineBin,
            effectiveFrameworksDir: effectiveFrameworks,
            accelvkDir: accelvkDir ?? nvkInspection?.rootPath ?? "",
            overlayDir: overlayOutPath,
            virtualGamepadMode: resolvedGamepadMode,
            gamepadStateFile: resolvedGamepadStatePath,
            environment: finalEnv,
            resolvedProfile: profile
        )
    }

    private static func run(args: [String]) async -> CLIExitCode {
        let supportDir = VulmetPaths.supportDirectory()
        do {
            let cmd = try VulmetCLICommand.parse(args)
            switch cmd {
            case let .version(json):
                let status = VulmetWorkspaceInspector.inspect(supportDir: supportDir)
                if json {
                    struct VersionOut: Codable {
                        let appVersion: String
                        let layers: [VulmetLayerSnapshot]
                    }
                    try printJSON(VersionOut(appVersion: status.appVersion, layers: status.layers))
                } else {
                    print("Vulmet \(status.appVersion)")
                    for l in status.layers {
                        print("  layer \(l.kind): \(l.version) (\(l.path))")
                        if let sha = l.radeonLibSha256 {
                            print("    libvulkan_radeon.dylib sha256=\(sha)")
                        }
                    }
                }
                return .ok

            case let .hudStatus(json):
                let status = MangoHUDComponent().status()
                if json {
                    try printJSON(status)
                } else {
                    print("MangoHud: \(status.source)  \(status.directory ?? "-")")
                    if status.invalidOverride { print("Invalid user override ignored") }
                }
                return .ok
            case let .status(json), let .doctor(json):
                let status = VulmetWorkspaceInspector.inspect(supportDir: supportDir)
                if json {
                    try printJSON(status)
                } else {
                    print("Vulmet \(status.appVersion) (RDNA=\(status.rdnaGPUDetected), class=\(status.acceleratorClass ?? "none"))")
                    print("Support: \(status.supportDir)")
                    print("Telemetry: util=\(status.telemetry.deviceUtilizationPct)% vramUsed=\(status.telemetry.vramUsedBytes / (1024 * 1024))MiB recoveryCount=\(status.telemetry.recoveryCount) gpuRestartReports=\(status.telemetry.gpuRestartReportCount)")
                    print("Layers (\(status.layers.count)):")
                    for l in status.layers {
                        print("  - \(l.kind) \(l.version): \(l.path) [radeon_sha=\(l.radeonLibSha256 ?? "-")]")
                    }
                    print("Engines (\(status.engines.count)):")
                    for e in status.engines {
                        print("  - \(e.name) (\(e.flavor)) default=\(e.isDefault) root=\(e.wineRoot)")
                    }
                    print("Prefixes (\(status.prefixes.count)):")
                    for p in status.prefixes {
                        print("  - \(p.name) procs=\(p.runningProcessCount) emulateTiled=\(p.emulateTiledResources) accelvk=\(p.accelvkDeployedVersion ?? "none")")
                    }
                }
                return .ok

            case let .libraryList(json):
                let items = try VulmetLibraryIndex.load(supportDir: supportDir)
                if json {
                    try printJSON(items)
                } else {
                    for it in items {
                        print("\(it.id)\t[\(it.steamAppID.isEmpty ? "-" : it.steamAppID)]\t\(it.title)\t\(it.exePath)")
                    }
                }
                return .ok

            case let .libraryShow(query, json):
                let items = try VulmetLibraryIndex.load(supportDir: supportDir)
                guard let found = VulmetLibraryIndex.resolve(query: query, in: items) else {
                    throw NSError(domain: "VulmetCLI", code: 20, userInfo: [
                        NSLocalizedDescriptionKey: "Library item not found for query '\(query)'"
                    ])
                }
                if json {
                    try printJSON(found)
                } else {
                    try printJSON(found)
                }
                return .ok

            case let .prefixList(json):
                let prefixes = VulmetWorkspaceInspector.discoverPrefixes(supportDir: supportDir)
                if json {
                    try printJSON(prefixes)
                } else {
                    for p in prefixes {
                        print("\(p.name)\tprocs=\(p.runningProcessCount)\temulateTiled=\(p.emulateTiledResources)\t\(p.path)")
                    }
                }
                return .ok

            case let .prefixPS(prefix, json):
                guard let resolved = VulmetWorkspaceInspector.resolvePrefixPath(prefix, supportDir: supportDir) else {
                    throw NSError(domain: "VulmetCLI", code: 21, userInfo: [
                        NSLocalizedDescriptionKey: "Prefix not found: \(prefix)"
                    ])
                }
                let procs = ContainerProcessMonitor.runningProcesses(forPrefix: resolved)
                let out = PrefixPSOutput(
                    prefixPath: resolved,
                    processes: procs.map {
                        PrefixProcessInfo(
                            pid: $0.pid,
                            name: $0.windowsExecutableName,
                            command: $0.fullCommandLine,
                            isSteamProcess: $0.isSteamProcess,
                            isWineService: $0.isWineService
                        )
                    },
                    residualCount: procs.count,
                    residualStatus: procs.isEmpty ? "RESIDUAL_PROCESSES=NONE" : "RESIDUAL_PROCESSES=\(procs.count)"
                )
                if json {
                    try printJSON(out)
                } else {
                    print("Prefix: \(out.prefixPath)")
                    for p in out.processes {
                        print("  PID=\(p.pid)\t\(p.name)\t\(p.command)")
                    }
                    print(out.residualStatus)
                }
                return .ok

            case let .prefixKill(prefix, force, json):
                guard let resolved = VulmetWorkspaceInspector.resolvePrefixPath(prefix, supportDir: supportDir) else {
                    throw NSError(domain: "VulmetCLI", code: 22, userInfo: [
                        NSLocalizedDescriptionKey: "Prefix not found: \(prefix)"
                    ])
                }
                guard let engine = VulmetWorkspaceInspector.resolveDefaultEngine(supportDir: supportDir) else {
                    throw NSError(domain: "VulmetCLI", code: 23, userInfo: [
                        NSLocalizedDescriptionKey: "No Wine engine found to run wineserver -k"
                    ])
                }
                let wsBin = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: wsBin)
                proc.arguments = ["-k"]
                var env = ProcessInfo.processInfo.environment
                env["WINEPREFIX"] = resolved
                proc.environment = env
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try proc.run()
                proc.waitUntilExit()
                try? await Task.sleep(nanoseconds: 1_000_000_000)

                var terminated: [Int32] = []
                if force {
                    let live = ContainerProcessMonitor.runningProcesses(forPrefix: resolved)
                    for p in live {
                        let res = await ContainerProcessMonitor.terminateSingleProcess(
                            pid: p.pid,
                            expectedPrefixPath: resolved,
                            gracePeriodMs: 1200
                        )
                        if res != .alreadyExited {
                            terminated.append(p.pid)
                        }
                    }
                }
                let remaining = ContainerProcessMonitor.runningProcesses(forPrefix: resolved)
                let out = PrefixKillOutput(
                    prefixPath: resolved,
                    wineserverExitCode: proc.terminationStatus,
                    terminatedPIDs: terminated,
                    residualCount: remaining.count,
                    residualStatus: remaining.isEmpty ? "RESIDUAL_PROCESSES=NONE" : "RESIDUAL_PROCESSES=\(remaining.count)"
                )
                if json {
                    try printJSON(out)
                } else {
                    print("wineserver -k exit=\(out.wineserverExitCode) \(out.residualStatus)")
                }
                return remaining.isEmpty ? .ok : .error

            case let .prefixSyncGPU(prefix, json):
                guard let resolved = VulmetWorkspaceInspector.resolvePrefixPath(prefix, supportDir: supportDir) else {
                    throw NSError(domain: "VulmetCLI", code: 24, userInfo: [
                        NSLocalizedDescriptionKey: "Prefix not found: \(prefix)"
                    ])
                }
                guard let engine = VulmetWorkspaceInspector.resolveDefaultEngine(supportDir: supportDir) else {
                    throw NSError(domain: "VulmetCLI", code: 25, userInfo: [
                        NSLocalizedDescriptionKey: "No Wine engine found"
                    ])
                }
                let wsBin = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path
                let keys = try WineRegistryEditor.syncDisplayDriverMetadata(
                    prefixPath: resolved,
                    isAccelVK: true,
                    forceClassResync: true,
                    wineBinaryPath: engine.runner,
                    wineserverPath: wsBin,
                    frameworksDir: engine.frameworksDir
                )
                let out = PrefixSyncGPUOutput(prefixPath: resolved, supplementedKeys: keys)
                if json {
                    try printJSON(out)
                } else {
                    print("Synced Display GPU metadata for \(resolved): \(keys.joined(separator: ", "))")
                }
                return .ok

            case let .runtimePrepare(accelvkDirArg, dllOverlayDir, overlayOutDir, skipFSR4, proxyURL, json):
                guard let engine = VulmetWorkspaceInspector.resolveDefaultEngine(supportDir: supportDir) else {
                    throw NSError(domain: "VulmetCLI", code: 26, userInfo: [
                        NSLocalizedDescriptionKey: "No Wine engine found"
                    ])
                }
                let accelvkDir = try resolveAccelVKDir(explicit: accelvkDirArg, supportDir: supportDir)
                let iso = try IsolatedAccelVKRuntimeBuilder.prepare(
                    sourceWineRoot: engine.wineRoot,
                    sourceRunner: engine.runner,
                    sourceFrameworksDir: engine.frameworksDir,
                    accelVKDir: accelvkDir,
                    cacheBaseDir: supportDir.appendingPathComponent("RuntimeCache", isDirectory: true)
                )
                var overlayWineRoot: String? = nil
                var finalWineRoot = iso.wineRoot
                var finalWineBin = iso.wineBinary
                if let dllOverlayDir {
                    let targetOut = overlayOutDir ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                        .appendingPathComponent("vulmet-wine-overlay-\(UUID().uuidString.prefix(8))", isDirectory: true).path
                    overlayWineRoot = try buildRuntimeOverlay(
                        sourceRuntime: iso,
                        dllOverlayDir: dllOverlayDir,
                        outputDir: targetOut
                    )
                    finalWineRoot = targetOut
                    finalWineBin = URL(fileURLWithPath: targetOut).appendingPathComponent("bin/wine").path
                }
                var fsr4St: FSR4StackStatus? = nil
                var fsr4Warn: String? = nil
                if !skipFSR4 {
                    do {
                        fsr4St = try FSR4RuntimeManager.prepare(
                            supportDir: supportDir,
                            accelVKDir: accelvkDir,
                            proxyURL: proxyURL
                        )
                    } catch {
                        fsr4Warn = error.localizedDescription
                        fsr4St = FSR4RuntimeManager.status(supportDir: supportDir, accelVKDir: accelvkDir)
                    }
                }
                let radeonURL = URL(fileURLWithPath: accelvkDir).appendingPathComponent("libvulkan_radeon.dylib")
                let shaInfo = try? AccelVKPrefixDeployment.computeSHA256AndSize(at: radeonURL)
                let out = RuntimePrepareOutput(
                    wineRoot: finalWineRoot,
                    frameworksDir: iso.frameworksDir,
                    wineBinary: finalWineBin,
                    cacheDir: iso.cacheDir,
                    accelvkDir: accelvkDir,
                    radeonLibSha256: shaInfo?.sha256,
                    radeonLibSize: shaInfo?.size,
                    overlayWineRoot: overlayWineRoot,
                    fsr4Status: fsr4St,
                    fsr4Warning: fsr4Warn
                )
                if json {
                    try printJSON(out)
                } else {
                    print("wineBinary=\(out.wineBinary)")
                    print("wineRoot=\(out.wineRoot)")
                    print("accelvkDir=\(out.accelvkDir) (radeon sha256=\(out.radeonLibSha256 ?? "-"))")
                    if let st = fsr4St {
                        print("fsr4 tier=\(st.probe?.tier.rawValue ?? "unknown") shim=\(st.shimAmdxc64.installed) ffx412=\(st.ffx412Upscaler.installed) optiscaler=\(st.optiScaler.installed) amdxcffx64=\(st.amdxcffx64Provider.installed)")
                    }
                    if let w = fsr4Warn {
                        fputs("vulmet: warning: FSR4 auto-prepare incomplete: \(w)\n", stderr)
                    }
                }
                return .ok

            case let .env(opts, formatJSON):
                let spec = try resolveLaunchSpec(opts: opts, isExec: false, supportDir: supportDir, initializeGamepadState: false)
                if formatJSON {
                    struct EnvOut: Codable {
                        let prefixPath: String
                        let exePath: String
                        let wineBinary: String
                        let workingDir: String?
                        let wineArguments: [String]
                        let environment: [String: String]
                    }
                    try printJSON(EnvOut(
                        prefixPath: spec.prefixPath,
                        exePath: spec.exePath,
                        wineBinary: spec.effectiveWineBinary,
                        workingDir: spec.workingDir,
                        wineArguments: spec.wineArguments,
                        environment: spec.environment
                    ))
                } else {
                    for k in spec.environment.keys.sorted() {
                        print("export \(k)=\(shellSingleQuote(spec.environment[k] ?? ""))")
                    }
                    let cmdLine = ([spec.effectiveWineBinary] + spec.wineArguments).map(shellSingleQuote).joined(separator: " ")
                    print("# command: \(cmdLine)")
                }
                return .ok

            case let .launch(opts, json):
                return try await executeRun(opts: opts, isExec: false, supportDir: supportDir, json: json)

            case let .exec(opts, json):
                return try await executeRun(opts: opts, isExec: true, supportDir: supportDir, json: json)

            case let .telemetry(intervalSec, count, csvPath, circuitBreaker, json):
                let fm = FileManager.default
                var csvWriter: SessionLogTeeWriter? = nil
                if let csvPath {
                    let csvURL = URL(fileURLWithPath: csvPath)
                    let needsHeader = !fm.fileExists(atPath: csvURL.path)
                    let writer = try SessionLogTeeWriter(fileURL: csvURL)
                    if needsHeader {
                        writer.append(IOAcceleratorTelemetrySnapshot.csvHeader + "\n")
                    }
                    csvWriter = writer
                }
                defer { csvWriter?.close() }

                let t0 = Date()
                let baseline = IOAcceleratorTelemetrySampler.sample(elapsedSec: 0)
                var iter = 0
                while count == nil || iter < (count ?? 0) {
                    let elapsed = Date().timeIntervalSince(t0)
                    let snap = IOAcceleratorTelemetrySampler.sample(elapsedSec: elapsed)
                    csvWriter?.append(snap.csvRow() + "\n")
                    if json {
                        let enc = JSONEncoder()
                        enc.outputFormatting = [.sortedKeys]
                        if let data = try? enc.encode(snap), let s = String(data: data, encoding: .utf8) {
                            print(s)
                            fflush(stdout)
                        }
                    } else if csvPath == nil {
                        print(snap.csvRow())
                        fflush(stdout)
                    }
                    if circuitBreaker && snap.circuitBreakerTripped(
                        baselineRecoveryCount: baseline.recoveryCount,
                        baselineRestartCount: baseline.gpuRestartReportCount
                    ) {
                        fputs("CIRCUIT_BREAKER: recoveryCount \(baseline.recoveryCount)->\(snap.recoveryCount) gpuRestart \(baseline.gpuRestartReportCount)->\(snap.gpuRestartReportCount)\n", stderr)
                        return .circuitBreaker
                    }
                    iter += 1
                    if let count, iter >= count { break }
                    try? await Task.sleep(nanoseconds: UInt64(intervalSec * 1_000_000_000))
                }
                return .ok

            case let .capture(dumpDir, triggerFile, outputPNG, is10Bit, timeoutSec, keepRaw, json):
                let res = try WSIDumpCaptureClient.triggerAndCapture(
                    dumpDir: URL(fileURLWithPath: dumpDir, isDirectory: true),
                    triggerFile: URL(fileURLWithPath: triggerFile),
                    outputPNG: URL(fileURLWithPath: outputPNG),
                    is10Bit: is10Bit,
                    timeoutSeconds: timeoutSec,
                    removeRawFiles: !keepRaw
                )
                if json {
                    try printJSON(res)
                } else {
                    print("Captured \(res.width)x\(res.height) (10bit=\(res.is10Bit)) -> \(res.outputPNGPath)")
                }
                return .ok

            case let .cacheInspect(json):
                let report = VulmetCacheMaintenance.inspect()
                if json {
                    try printJSON(report)
                } else {
                    for d in report.directories {
                        print("\(d.path)\texists=\(d.exists)\tfiles=\(d.fileCount)\tbytes=\(d.totalBytes)\tzeroByte=\(d.zeroByteFileCount)")
                    }
                }
                return .ok

            case let .cachePruneCorrupt(sinceEpoch, untilEpoch, dryRun, json):
                let report = VulmetCacheMaintenance.pruneCorrupt(
                    sinceEpoch: sinceEpoch,
                    untilEpoch: untilEpoch,
                    dryRun: dryRun
                )
                if json {
                    try printJSON(report)
                } else {
                    print("dryRun=\(report.dryRun) matched=\(report.matchedFiles.count) deleted=\(report.deletedCount) reclaimedBytes=\(report.reclaimedBytes)")
                    for f in report.matchedFiles.prefix(50) {
                        print("  \(f)")
                    }
                }
                return .ok

            case let .probeFSR4(accelvkDirArg, allowIGPU, json):
                let accelvkDir = try resolveAccelVKDir(explicit: accelvkDirArg, supportDir: supportDir)
                let decision = try VulkanFSR4CapabilityProbe.probe(accelVKDir: accelvkDir, allowIGPU: allowIGPU)
                if json {
                    try printJSON(decision)
                } else {
                    print("GPU: \(decision.capabilities.deviceName) (\(decision.capabilities.driverInfo))")
                    print("Tier: \(decision.tier.rawValue) | Model: \(decision.recommendedModel?.rawValue ?? "none") | MLFG: \(decision.mlfgSupported) | DefaultInject: \(decision.shouldInjectByDefault)")
                    print("Reason: \(decision.reason)")
                }
                return .ok

            case let .fsr4Status(accelvkDirArg, json):
                let accelvkDir = try? resolveAccelVKDir(explicit: accelvkDirArg, supportDir: supportDir)
                let st = FSR4RuntimeManager.status(supportDir: supportDir, accelVKDir: accelvkDir)
                if json {
                    try printJSON(st)
                } else {
                    print("Tier: \(st.probe?.tier.rawValue ?? "unavailable") (\(st.probe?.recommendedModel?.rawValue ?? "-"))")
                    print("amdxc64 shim     : \(st.shimAmdxc64.installed ? "INSTALLED (\(st.shimAmdxc64.version ?? "-"))" : "MISSING")")
                    print("FFX 4.1.2 SDK    : \(st.ffx412Upscaler.installed ? "INSTALLED (\(st.ffx412Upscaler.version ?? "-"))" : "MISSING")")
                    print("amdxcffx64 drv   : \(st.amdxcffx64Provider.installed ? "INSTALLED (\(st.amdxcffx64Provider.version ?? "-"))" : "MISSING")")
                    print("OptiScaler       : \(st.optiScaler.installed ? "INSTALLED (\(st.optiScaler.version ?? "-"))" : "MISSING")")
                }
                return .ok

            case let .fsr4Prepare(accelvkDirArg, proxyURL, customURL, customFile, force, json):
                let accelvkDir = try? resolveAccelVKDir(explicit: accelvkDirArg, supportDir: supportDir)
                let st = try FSR4RuntimeManager.prepare(
                    supportDir: supportDir,
                    accelVKDir: accelvkDir,
                    proxyURL: proxyURL,
                    customAmdxcffxURL: customURL,
                    customAmdxcffxPath: customFile,
                    force: force
                )
                if json {
                    try printJSON(st)
                } else {
                    print("FSR 4 runtime ready: shim=\(st.shimAmdxc64.installed) ffx412=\(st.ffx412Upscaler.installed) amdxcffx64=\(st.amdxcffx64Provider.installed) optiscaler=\(st.optiScaler.installed)")
                }
                return .ok

            case let .fsr4ImportFFX(path, json):
                let st = try FSR4RuntimeManager.importAmdxcffx64(from: path, supportDir: supportDir)
                if json {
                    try printJSON(st)
                } else {
                    print("Imported amdxcffx64.dll (\(st.version ?? "custom")) sha256=\(st.sha256 ?? "-") markers=\(st.markers.joined(separator: ","))")
                }
                return .ok

            case let .fsr4Scan(targetPath, accelvkDirArg, json):
                let fm = FileManager.default
                var isDir: ObjCBool = false
                let url = URL(fileURLWithPath: targetPath).standardizedFileURL
                let exists = fm.fileExists(atPath: url.path, isDirectory: &isDir)
                let gameDir = (exists && !isDir.boolValue) ? url.deletingLastPathComponent().path : url.path
                let exeArg = (exists && !isDir.boolValue) ? url.path : nil
                let profile = GameUpscalerScanner.scan(gameDir: gameDir, exePath: exeArg)
                let accelvkDir = try? resolveAccelVKDir(explicit: accelvkDirArg, supportDir: supportDir)
                let probe = accelvkDir.flatMap { try? VulkanFSR4CapabilityProbe.probe(accelVKDir: $0) }
                let effMode = probe.map { GameUpscalerScanner.resolveEffectiveMode(config: .defaultEnabled, gameProfile: profile, probe: $0) } ?? .disabled
                struct ScanOut: Codable {
                    let profile: GameUpscalerProfile
                    let probe: FSR4ProbeDecision?
                    let recommendedMode: FSR4EffectiveMode
                }
                let out = ScanOut(profile: profile, probe: probe, recommendedMode: effMode)
                if json {
                    try printJSON(out)
                } else {
                    print("GameDir: \(profile.gameRootDir)")
                    print("BinaryDir: \(profile.binaryDir) (UE=\(profile.isUnrealEngineLayout))")
                    print("UpscalerKind: \(profile.kind.rawValue) -> RecommendedMode: \(effMode.rawValue)")
                }
                return .ok

            case let .fsr4Apply(targetPath, cfg, accelvkDirArg, json):
                let accelvkDir = try resolveAccelVKDir(explicit: accelvkDirArg, supportDir: supportDir)
                let probe = try VulkanFSR4CapabilityProbe.probe(accelVKDir: accelvkDir, allowIGPU: cfg.allowIGPU)
                let fm = FileManager.default
                var isDir: ObjCBool = false
                let url = URL(fileURLWithPath: targetPath).standardizedFileURL
                let exists = fm.fileExists(atPath: url.path, isDirectory: &isDir)
                let gameDir = (exists && !isDir.boolValue) ? url.deletingLastPathComponent().path : url.path
                let exeArg = (exists && !isDir.boolValue) ? url.path : nil
                let manifest = try OptiScalerDeploymentManager.apply(
                    gameDir: gameDir,
                    exePath: exeArg,
                    supportDir: supportDir,
                    config: cfg,
                    probe: probe
                )
                if json {
                    try printJSON(manifest)
                } else {
                    print("Applied OptiScaler FSR 4 (\(manifest.effectiveModel), proxy=\(manifest.proxyDLL), watermark=\(manifest.watermarkEnabled)) to \(manifest.binaryDir)")
                }
                return .ok

            case let .fsr4Restore(targetPath, json):
                let fm = FileManager.default
                var isDir: ObjCBool = false
                let url = URL(fileURLWithPath: targetPath).standardizedFileURL
                let exists = fm.fileExists(atPath: url.path, isDirectory: &isDir)
                let gameDir = (exists && !isDir.boolValue) ? url.deletingLastPathComponent().path : url.path
                let exeArg = (exists && !isDir.boolValue) ? url.path : nil
                let report = try OptiScalerDeploymentManager.restore(gameDir: gameDir, exePath: exeArg)
                if json {
                    try printJSON(report)
                } else {
                    print("Restored \(report.binaryDir): wasDeployed=\(report.wasDeployed), removed=\(report.removedFiles.count), restored=\(report.restoredFiles.count), sha256Verified=\(report.sha256Verified)")
                }
                return .ok

            case let .gamepadStatus(statePath, dllDir, json):
                let report = VirtualGamepadRuntime.inspectStatus(
                    statePath: statePath,
                    explicitDir: dllDir,
                    supportDir: supportDir
                )
                if json {
                    try printJSON(report)
                } else {
                    print("installed=\(report.installed) dllDir=\(report.dllDirectory ?? "none")")
                    for d in report.dlls {
                        print("  - \(d.name) (\(d.sizeBytes) B, builtin=\(d.hasWineBuiltinMarker), sha256=\(d.sha256))")
                    }
                    if let st = report.state {
                        let btnStr = report.activeButtons.isEmpty ? "NONE" : report.activeButtons.joined(separator: "+")
                        print("stateFile=\(report.stateFile) seq=\(st.seq) connected=\(st.connected) buttons=\(btnStr) lt=\(st.leftTrigger) rt=\(st.rightTrigger) lx=\(st.thumbLX) ly=\(st.thumbLY) rx=\(st.thumbRX) ry=\(st.thumbRY)")
                    } else {
                        print("stateFile=\(report.stateFile) (not initialized)")
                    }
                }
                return .ok

            case let .gamepadReset(statePath, disconnected, json):
                let st = try VirtualGamepadStateStore.reset(at: statePath, connected: !disconnected)
                if json {
                    try printJSON(st)
                } else {
                    print("gamepad reset: stateFile=\(statePath) seq=\(st.seq) connected=\(st.connected)")
                }
                return .ok

            case let .gamepadPress(tokens, statePath, holdMs, gapMs, json):
                let steps = try VirtualGamepadStep.parseSteps(tokens)
                let st = try VirtualGamepadStateStore.executePressSequence(
                    steps,
                    statePath: statePath,
                    holdMs: holdMs,
                    gapMs: gapMs
                )
                if json {
                    try printJSON(st)
                } else {
                    print("gamepad press done: steps=\(steps.count) seq=\(st.seq) stateFile=\(statePath)")
                }
                return .ok

            case let .gamepadHold(buttons, statePath, lt, rt, lx, ly, rx, ry, json):
                var combinedMask: UInt16 = 0
                for b in buttons {
                    combinedMask |= try VirtualGamepadButton.parseMask(b)
                }
                let st = try VirtualGamepadStateStore.update(at: statePath) { state in
                    if !buttons.isEmpty { state.buttons = combinedMask }
                    if let lt { state.leftTrigger = VirtualGamepadState.clampedTrigger(lt) }
                    if let rt { state.rightTrigger = VirtualGamepadState.clampedTrigger(rt) }
                    if let lx { state.thumbLX = VirtualGamepadState.clampedStick(lx) }
                    if let ly { state.thumbLY = VirtualGamepadState.clampedStick(ly) }
                    if let rx { state.thumbRX = VirtualGamepadState.clampedStick(rx) }
                    if let ry { state.thumbRY = VirtualGamepadState.clampedStick(ry) }
                    state.connected = true
                }
                if json {
                    try printJSON(st)
                } else {
                    let active = VirtualGamepadButton.activeButtonNames(for: st.buttons)
                    let btnLabel = active.isEmpty ? "NONE" : active.joined(separator: "+")
                    print("gamepad hold: seq=\(st.seq) buttons=\(btnLabel) lt=\(st.leftTrigger) rt=\(st.rightTrigger) lx=\(st.thumbLX) ly=\(st.thumbLY) rx=\(st.thumbRX) ry=\(st.thumbRY)")
                }
                return .ok

            case let .gamepadStick(statePath, lx, ly, rx, ry, lt, rt, holdMs, json):
                var st = try VirtualGamepadStateStore.update(at: statePath) { state in
                    if let lx { state.thumbLX = VirtualGamepadState.clampedStick(lx) }
                    if let ly { state.thumbLY = VirtualGamepadState.clampedStick(ly) }
                    if let rx { state.thumbRX = VirtualGamepadState.clampedStick(rx) }
                    if let ry { state.thumbRY = VirtualGamepadState.clampedStick(ry) }
                    if let lt { state.leftTrigger = VirtualGamepadState.clampedTrigger(lt) }
                    if let rt { state.rightTrigger = VirtualGamepadState.clampedTrigger(rt) }
                    state.connected = true
                }
                if let holdMs {
                    try await Task.sleep(nanoseconds: UInt64(max(20, min(10_000, holdMs))) * 1_000_000)
                    st = try VirtualGamepadStateStore.update(at: statePath) { state in
                        if lx != nil { state.thumbLX = 0 }
                        if ly != nil { state.thumbLY = 0 }
                        if rx != nil { state.thumbRX = 0 }
                        if ry != nil { state.thumbRY = 0 }
                        if lt != nil { state.leftTrigger = 0 }
                        if rt != nil { state.rightTrigger = 0 }
                        state.connected = true
                    }
                }
                if json {
                    try printJSON(st)
                } else {
                    print("gamepad stick: seq=\(st.seq) lt=\(st.leftTrigger) rt=\(st.rightTrigger) lx=\(st.thumbLX) ly=\(st.thumbLY) rx=\(st.thumbRX) ry=\(st.thumbRY)")
                }
                return .ok
            }
        } catch VulmetCLICommandError.helpRequested {
            print(VulmetCLICommand.usageText)
            return .ok
        } catch let e as VulmetCLICommandError {
            fputs("vulmet: \(e.localizedDescription)\n", stderr)
            fputs("\(VulmetCLICommand.usageText)\n", stderr)
            return .usage
        } catch {
            fputs("vulmet: error: \(error.localizedDescription)\n", stderr)
            return .error
        }
    }

    private static func ensureCleanSteamHostIfNeeded(spec: ResolvedLaunchSpec) async throws {
        let live = ContainerProcessMonitor.runningProcesses(forPrefix: spec.prefixPath)
        if live.contains(where: { $0.isSteamProcess }) {
            let recorded = SteamHostEnvironmentFingerprint.read(prefixPath: spec.prefixPath)
            guard !SteamHostEnvironmentFingerprint.needsRefresh(
                recordedFingerprint: recorded,
                environment: spec.environment
            ) else {
                throw NSError(
                    domain: "VulmetCLI.SteamHostEnvironment",
                    code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "Wine Steam in this prefix was started with a different or unrecorded graphics/HUD environment. Quit Wine Steam from this container, then retry with --ensure-steam-host so the host inherits the current launch settings."
                    ]
                )
            }
            return
        }
        let steamExe = URL(fileURLWithPath: spec.prefixPath)
            .appendingPathComponent("drive_c/Program Files (x86)/Steam/Steam.exe").path
        guard FileManager.default.fileExists(atPath: steamExe) else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: spec.effectiveWineBinary)
        proc.arguments = [steamExe, "-cef-disable-hevc", "-silent"]
        // Use the resolved game-launch environment so Steam and the game it forwards inherit
        // the same AccelVK, VKD3D, HUD, FSR4, and diagnostic settings.
        proc.environment = spec.environment
        proc.currentDirectoryURL = URL(fileURLWithPath: steamExe).deletingLastPathComponent()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.standardOutput
        proc.standardError = FileHandle.standardError
        try proc.run()
        guard SteamHostEnvironmentFingerprint.record(environment: spec.environment, prefixPath: spec.prefixPath) else {
            throw NSError(
                domain: "VulmetCLI.SteamHostEnvironment",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Could not save the Wine Steam launch environment fingerprint."]
            )
        }

        let deadline = Date().addingTimeInterval(15.0)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let nowProcs = ContainerProcessMonitor.runningProcesses(forPrefix: spec.prefixPath)
            if nowProcs.contains(where: { $0.windowsExecutableName.lowercased().contains("steamwebhelper") }) {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                break
            }
        }
    }

    private static func executeRun(
        opts: VulmetLaunchOptions,
        isExec: Bool,
        supportDir: URL,
        json: Bool
    ) async throws -> CLIExitCode {
        let spec = try resolveLaunchSpec(opts: opts, isExec: isExec, supportDir: supportDir, initializeGamepadState: true)
        let baselineSnap = IOAcceleratorTelemetrySampler.sample(elapsedSec: 0)

        let baseWineserver = URL(fileURLWithPath: spec.baseWineRoot).appendingPathComponent("bin/wineserver").path
        if opts.syncGPURegistry {
            _ = try? WineRegistryEditor.syncDisplayDriverMetadata(
                prefixPath: spec.prefixPath,
                isAccelVK: true,
                forceClassResync: true,
                wineBinaryPath: spec.baseRunner,
                wineserverPath: baseWineserver,
                frameworksDir: spec.baseFrameworksDir
            )
        }

        let liveBefore = ContainerProcessMonitor.runningProcesses(forPrefix: spec.prefixPath)
        if opts.coldWarmup && liveBefore.isEmpty,
           let eng = WineRegistryEngineConfig.resolve(
               wineBinaryPath: spec.effectiveWineBinary,
               wineserverPath: baseWineserver,
               wineRoot: spec.effectiveWineRoot,
               frameworksDir: spec.effectiveFrameworksDir
           ) {
            _ = WineRegistryCommandRunner.warmUpColdPrefixAndWaitForDisplayReady(
                prefixPath: spec.prefixPath,
                engine: eng,
                launchEnvironment: spec.environment
            )
            if opts.syncGPURegistry {
                _ = try? WineRegistryEditor.syncDisplayDriverMetadata(
                    prefixPath: spec.prefixPath,
                    isAccelVK: true,
                    forceClassResync: true,
                    wineBinaryPath: spec.baseRunner,
                    wineserverPath: baseWineserver,
                    frameworksDir: spec.baseFrameworksDir
                )
            }
        }

        let steamAppLaunchRequested = spec.environment["VULMET_STEAM_APPID"]?.isEmpty == false
            || spec.wineArguments.contains(where: { $0.lowercased() == "-applaunch" })
        if opts.ensureSteamHost && steamAppLaunchRequested {
            try await ensureCleanSteamHostIfNeeded(spec: spec)
        }

        let stdoutLogPath: String?
        let stderrLogPath: String?
        if let logDir = opts.logDir {
            let dirURL = URL(fileURLWithPath: logDir, isDirectory: true)
            stdoutLogPath = dirURL.appendingPathComponent("stdout.log").path
            stderrLogPath = dirURL.appendingPathComponent("stderr.log").path
        } else {
            stdoutLogPath = nil
            stderrLogPath = nil
        }

        let telemetryPath: String? = opts.telemetryCSV ?? opts.logDir.map {
            URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("gpu_telemetry.csv").path
        }

        let outTee = try stdoutLogPath.map { try SessionLogTeeWriter(fileURL: URL(fileURLWithPath: $0)) }
        let errTee = try stderrLogPath.map { try SessionLogTeeWriter(fileURL: URL(fileURLWithPath: $0)) }
        let outPipe = outTee != nil ? Pipe() : nil
        let errPipe = errTee != nil ? Pipe() : nil

        if let outPipe, let outTee {
            outPipe.fileHandleForReading.readabilityHandler = { handle in
                let d = handle.availableData
                if d.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    outTee.append(d)
                }
            }
        }
        if let errPipe, let errTee {
            errPipe.fileHandleForReading.readabilityHandler = { handle in
                let d = handle.availableData
                if d.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    errTee.append(d)
                }
            }
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: spec.effectiveWineBinary)
        proc.arguments = spec.wineArguments
        proc.environment = spec.environment
        if let cwd = spec.workingDir {
            proc.currentDirectoryURL = URL(fileURLWithPath: cwd)
        }
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe ?? (opts.detach ? FileHandle.nullDevice : FileHandle.standardOutput)
        proc.standardError = errPipe ?? (opts.detach ? FileHandle.nullDevice : FileHandle.standardError)

        try proc.run()
        try? outPipe?.fileHandleForWriting.close()
        try? errPipe?.fileHandleForWriting.close()

        let pid = proc.processIdentifier
        if opts.detach {
            if let waitSec = opts.waitSwapchainSeconds, let stderrLogPath {
                let deadline = Date().addingTimeInterval(waitSec)
                while Date() < deadline {
                    if let content = try? String(contentsOfFile: stderrLogPath, encoding: .utf8),
                       content.contains("radv-wsi-macos: frame=") {
                        break
                    }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            }
            let summary = LaunchSessionSummary(
                mode: isExec ? "exec" : "launch",
                title: spec.title,
                prefixPath: spec.prefixPath,
                exePath: spec.exePath,
                arguments: spec.wineArguments,
                wineBinary: spec.effectiveWineBinary,
                accelvkDir: spec.accelvkDir,
                pid: pid,
                detached: true,
                exitCode: nil,
                timedOut: false,
                circuitBreakerTripped: false,
                recoveryCountBefore: baselineSnap.recoveryCount,
                recoveryCountAfter: IOAcceleratorTelemetrySampler.sample().recoveryCount,
                gpuRestartBefore: baselineSnap.gpuRestartReportCount,
                gpuRestartAfter: IOAcceleratorTelemetrySampler.countGPURestartReports(),
                stdoutLog: stdoutLogPath,
                stderrLog: stderrLogPath,
                frameProfLog: spec.resolvedProfile.frameProfPath,
                telemetryCSV: telemetryPath,
                wsiDumpDir: spec.resolvedProfile.wsiDumpDir,
                wsiDumpTrigger: spec.resolvedProfile.wsiDumpTrigger,
                virtualGamepadMode: spec.virtualGamepadMode,
                gamepadStateFile: spec.gamepadStateFile
            )
            if json {
                try printJSON(summary)
            } else {
                print("Launched PID=\(pid) exe=\(spec.exePath)")
            }
            return .ok
        }

        var csvWriter: SessionLogTeeWriter? = nil
        if let telemetryPath {
            let url = URL(fileURLWithPath: telemetryPath)
            let w = try SessionLogTeeWriter(fileURL: url)
            w.append(IOAcceleratorTelemetrySnapshot.csvHeader + "\n")
            csvWriter = w
        }

        let t0 = Date()
        var timedOut = false
        var tripped = false
        while proc.isRunning {
            let elapsed = Date().timeIntervalSince(t0)
            if csvWriter != nil || opts.circuitBreaker {
                let snap = IOAcceleratorTelemetrySampler.sample(elapsedSec: elapsed)
                csvWriter?.append(snap.csvRow() + "\n")
                if opts.circuitBreaker && snap.circuitBreakerTripped(
                    baselineRecoveryCount: baselineSnap.recoveryCount,
                    baselineRestartCount: baselineSnap.gpuRestartReportCount
                ) {
                    tripped = true
                    proc.terminate()
                    break
                }
            }
            if let timeout = opts.timeoutSeconds, elapsed >= timeout {
                timedOut = true
                proc.terminate()
                break
            }
            try? await Task.sleep(nanoseconds: UInt64(opts.telemetryIntervalSec * 1_000_000_000))
        }
        proc.waitUntilExit()

        outPipe?.fileHandleForReading.readabilityHandler = nil
        errPipe?.fileHandleForReading.readabilityHandler = nil
        if let remOut = try? outPipe?.fileHandleForReading.readToEnd(), !remOut.isEmpty {
            outTee?.append(remOut)
        }
        if let remErr = try? errPipe?.fileHandleForReading.readToEnd(), !remErr.isEmpty {
            errTee?.append(remErr)
        }
        outTee?.close()
        errTee?.close()
        csvWriter?.close()

        let finalSnap = IOAcceleratorTelemetrySampler.sample(elapsedSec: Date().timeIntervalSince(t0))
        if finalSnap.circuitBreakerTripped(
            baselineRecoveryCount: baselineSnap.recoveryCount,
            baselineRestartCount: baselineSnap.gpuRestartReportCount
        ) {
            tripped = true
        }

        let summary = LaunchSessionSummary(
            mode: isExec ? "exec" : "launch",
            title: spec.title,
            prefixPath: spec.prefixPath,
            exePath: spec.exePath,
            arguments: spec.wineArguments,
            wineBinary: spec.effectiveWineBinary,
            accelvkDir: spec.accelvkDir,
            pid: pid,
            detached: false,
            exitCode: proc.terminationStatus,
            timedOut: timedOut,
            circuitBreakerTripped: tripped,
            recoveryCountBefore: baselineSnap.recoveryCount,
            recoveryCountAfter: finalSnap.recoveryCount,
            gpuRestartBefore: baselineSnap.gpuRestartReportCount,
            gpuRestartAfter: finalSnap.gpuRestartReportCount,
            stdoutLog: stdoutLogPath,
            stderrLog: stderrLogPath,
            frameProfLog: spec.resolvedProfile.frameProfPath,
            telemetryCSV: telemetryPath,
            wsiDumpDir: spec.resolvedProfile.wsiDumpDir,
            wsiDumpTrigger: spec.resolvedProfile.wsiDumpTrigger,
            virtualGamepadMode: spec.virtualGamepadMode,
            gamepadStateFile: spec.gamepadStateFile
        )
        if let logDir = opts.logDir {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(summary) {
                try? data.write(to: URL(fileURLWithPath: logDir, isDirectory: true).appendingPathComponent("session.json"), options: .atomic)
            }
        }
        if json {
            try printJSON(summary)
        } else {
            print("Finished PID=\(pid) exit=\(proc.terminationStatus) recovery=\(baselineSnap.recoveryCount)->\(finalSnap.recoveryCount)")
        }
        if tripped {
            return .circuitBreaker
        }
        return (proc.terminationStatus == 0 && !timedOut) ? .ok : .error
    }
}
