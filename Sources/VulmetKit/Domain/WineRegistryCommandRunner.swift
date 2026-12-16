import Darwin
import Foundation

public enum WineRegistryValueType: String, Equatable, Sendable {
    case sz = "REG_SZ"
    case dword = "REG_DWORD"
    case expandSZ = "REG_EXPAND_SZ"
    case binary = "REG_BINARY"
    case multiSZ = "REG_MULTI_SZ"
}

public struct WineRegistryEngineConfig: Equatable, Sendable {
    public let wineBinaryPath: String
    public let wineserverPath: String?
    public let wineRoot: String?
    public let frameworksDir: String?

    public init(
        wineBinaryPath: String,
        wineserverPath: String? = nil,
        wineRoot: String? = nil,
        frameworksDir: String? = nil
    ) {
        self.wineBinaryPath = wineBinaryPath
        self.wineserverPath = wineserverPath
        self.wineRoot = wineRoot
        self.frameworksDir = frameworksDir
    }

    /// Resolves and validates a Wine engine configuration suitable for executing runtime registry commands.
    /// Rejects non-executable paths and anything inside `/Applications/CrossOver.app`.
    public static func resolve(
        wineBinaryPath: String?,
        wineserverPath: String? = nil,
        wineRoot: String? = nil,
        frameworksDir: String? = nil
    ) -> WineRegistryEngineConfig? {
        guard let rawWine = wineBinaryPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawWine.isEmpty else {
            return nil
        }
        let wineURL = URL(fileURLWithPath: rawWine).standardizedFileURL
        guard !wineURL.path.contains("/Applications/CrossOver.app") else {
            return nil
        }
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: wineURL.path) else {
            return nil
        }

        let binDir = wineURL.deletingLastPathComponent()
        let derivedRoot: String? = {
            if let rawRoot = wineRoot?.trimmingCharacters(in: .whitespacesAndNewlines), !rawRoot.isEmpty {
                let rootPath = URL(fileURLWithPath: rawRoot, isDirectory: true).standardizedFileURL.path
                return rootPath.contains("/Applications/CrossOver.app") ? nil : rootPath
            }
            if binDir.lastPathComponent.lowercased() == "bin" {
                return binDir.deletingLastPathComponent().standardizedFileURL.path
            }
            return nil
        }()

        let resolvedWineserver: String? = {
            var candidates: [String] = []
            if let rawWS = wineserverPath?.trimmingCharacters(in: .whitespacesAndNewlines), !rawWS.isEmpty {
                candidates.append(URL(fileURLWithPath: rawWS).standardizedFileURL.path)
            }
            candidates.append(binDir.appendingPathComponent("wineserver").standardizedFileURL.path)
            if let derivedRoot {
                candidates.append(
                    URL(fileURLWithPath: derivedRoot, isDirectory: true)
                        .appendingPathComponent("bin/wineserver")
                        .standardizedFileURL.path
                )
            }
            for candidate in candidates {
                if !candidate.contains("/Applications/CrossOver.app"),
                   fm.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
            return nil
        }()

        let cleanedFW: String? = {
            guard let rawFW = frameworksDir?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawFW.isEmpty else {
                return nil
            }
            let fwPath = URL(fileURLWithPath: rawFW, isDirectory: true).standardizedFileURL.path
            return fwPath.contains("/Applications/CrossOver.app") ? nil : fwPath
        }()

        return WineRegistryEngineConfig(
            wineBinaryPath: wineURL.path,
            wineserverPath: resolvedWineserver,
            wineRoot: derivedRoot,
            frameworksDir: cleanedFW
        )
    }
}

public struct WineRegistryCommandPlan: Equatable, Sendable {
    public static let desktopKey = #"HKCU\Control Panel\Desktop"#
    public static let hardwareFontsKey = #"HKLM\System\CurrentControlSet\Hardware Profiles\Current\Software\Fonts"#
    public static let macDriverKey = #"HKCU\Software\Wine\Mac Driver"#
    public static let dllOverridesKey = #"HKCU\Software\Wine\DllOverrides"#
    public static let valveSteamKey = #"HKCU\Software\Valve\Steam"#
    public static let steamWebHelperAppDefaultsKey = #"HKCU\Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides"#
    public static let internetSettingsKey = #"HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings"#
    public static let internetSettingsConnectionsUserKey = #"HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Connections"#
    public static let winHttpConnectionsMachineKey = #"HKLM\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Connections"#
    public static let winHttpConnectionsWow64Key = #"HKLM\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Internet Settings\Connections"#
    public static let displayClass0000Key = #"HKLM\System\CurrentControlSet\Control\Class\{4D36E968-E325-11CE-BFC1-08002BE10318}\0000"#
    public static let hardwareDeviceMapVideoKey = #"HKLM\HARDWARE\DEVICEMAP\VIDEO"#
    public static let atiTechnologiesCBTKey = #"HKLM\Software\ATI Technologies\CBT"#
    public static let wineDbgKey = #"HKCU\Software\Wine\WineDbg"#

    public let wineInvocations: [[String]]
    public let flushWithWineserver: Bool
    /// When `true`, `reg delete` invocations that exit non-zero solely because the target key or value
    /// does not exist are treated as benign no-ops instead of failing the plan.
    public let ignoreMissingDeleteErrors: Bool

    public init(
        wineInvocations: [[String]],
        flushWithWineserver: Bool = true,
        ignoreMissingDeleteErrors: Bool = false
    ) {
        self.wineInvocations = wineInvocations
        self.flushWithWineserver = flushWithWineserver
        self.ignoreMissingDeleteErrors = ignoreMissingDeleteErrors
    }

    public static func appDefaultMacDriverKey(executableName: String) -> String {
        #"HKCU\Software\Wine\AppDefaults\\#(executableName)\Mac Driver"#
    }

    /// Builds a registry plan synchronizing per-executable `AppDefaults\<exe>\Mac Driver\RetinaMode`
    /// (and optional `explorer.exe` Retina coordination) without touching global `Mac Driver\RetinaMode`.
    public static func appDefaultRetinaModePlan(
        executableNames: [String],
        mode: AppHiDPIMode,
        ensureExplorerRetina: Bool? = nil,
        flushWithWineserver: Bool = true
    ) -> WineRegistryCommandPlan {
        var invocations: [[String]] = []
        var seen = Set<String>()
        for rawName in executableNames {
            guard let exe = ContainerDisplayPolicy.sanitizeAppDefaultExecutableName(rawName) else {
                continue
            }
            let low = exe.lowercased()
            guard seen.insert(low).inserted else { continue }
            let key = appDefaultMacDriverKey(executableName: exe)
            if let val = mode.registryRetinaValue {
                invocations.append(regAddArguments(key: key, valueName: "RetinaMode", type: .sz, data: val))
            } else {
                invocations.append(regDeleteArguments(key: key, valueName: "RetinaMode"))
            }
        }
        if let ensureExplorerRetina {
            let explorerKey = appDefaultMacDriverKey(executableName: ContainerDisplayPolicy.explorerExecutableName)
            if ensureExplorerRetina {
                invocations.append(regAddArguments(key: explorerKey, valueName: "RetinaMode", type: .sz, data: "Y"))
            } else {
                invocations.append(regDeleteArguments(key: explorerKey, valueName: "RetinaMode"))
            }
        }
        return WineRegistryCommandPlan(
            wineInvocations: invocations,
            flushWithWineserver: flushWithWineserver,
            ignoreMissingDeleteErrors: true
        )
    }

    public static func regAddArguments(
        key: String,
        valueName: String,
        type: WineRegistryValueType,
        data: String
    ) -> [String] {
        ["reg", "add", key, "/v", valueName, "/t", type.rawValue, "/d", data, "/f"]
    }

    public static func regDeleteArguments(
        key: String,
        valueName: String
    ) -> [String] {
        ["reg", "delete", key, "/v", valueName, "/f"]
    }

    public static func gamepadPlan(mode: GamepadInputMode) -> WineRegistryCommandPlan {
        WineRegistryCommandPlan(
            wineInvocations: GamepadConfig.regAddCommands(for: mode),
            flushWithWineserver: true
        )
    }

    public static func winverPlan(version: String) throws -> (spec: WinverSpec, plan: WineRegistryCommandPlan) {
        let ver = version.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let spec = WineRegistryEditor.winverSpecs[ver] else {
            throw WineRegistryError.unsupportedWindowsVersion(version)
        }
        return (
            spec: spec,
            plan: WineRegistryCommandPlan(
                wineInvocations: [["winecfg", "-v", spec.id]],
                flushWithWineserver: true
            )
        )
    }

    public static func dpiPlan(dpi: Int) -> WineRegistryCommandPlan {
        let clampedDPI = max(72, min(384, dpi))
        let dpiString = "\(clampedDPI)"
        return WineRegistryCommandPlan(
            wineInvocations: [
                regAddArguments(key: desktopKey, valueName: "LogPixels", type: .dword, data: dpiString),
                regAddArguments(key: hardwareFontsKey, valueName: "LogPixels", type: .dword, data: dpiString),
            ],
            flushWithWineserver: true
        )
    }

    public static func retinaModePlan(enabled: Bool, dpi: Int) -> WineRegistryCommandPlan {
        let retinaValue = enabled ? "Y" : "N"
        var invocations: [[String]] = [
            regAddArguments(key: macDriverKey, valueName: "RetinaMode", type: .sz, data: retinaValue),
        ]
        invocations.append(contentsOf: dpiPlan(dpi: dpi).wineInvocations)
        return WineRegistryCommandPlan(wineInvocations: invocations, flushWithWineserver: true)
    }

    /// Updates ONLY `HKCU\Software\Wine\Mac Driver\RetinaMode` (`"Y"` / `"N"`) without mutating `LogPixels`.
    public static func retinaModeOnlyPlan(enabled: Bool) -> WineRegistryCommandPlan {
        WineRegistryCommandPlan(
            wineInvocations: [
                regAddArguments(key: macDriverKey, valueName: "RetinaMode", type: .sz, data: enabled ? "Y" : "N"),
            ],
            flushWithWineserver: true
        )
    }

    public static func dllOverridesPlan(
        specifications: String,
        key: String = dllOverridesKey
    ) throws -> (parsed: [(name: String, mode: String)], plan: WineRegistryCommandPlan) {
        let parsed = try WineRegistryEditor.parseDLLOverrideSpecs(specifications)
        let plan = dllOverridesPlan(
            overrides: parsed.map { (dll: $0.name, mode: $0.mode) },
            key: key
        )
        return (parsed: parsed, plan: plan)
    }

    public static func dllOverridesPlan(
        overrides: [(dll: String, mode: String)],
        key: String = dllOverridesKey
    ) -> WineRegistryCommandPlan {
        let invocations = overrides.map { item in
            regAddArguments(key: key, valueName: item.dll, type: .sz, data: item.mode)
        }
        return WineRegistryCommandPlan(wineInvocations: invocations, flushWithWineserver: true)
    }

    public static func gpuAccelWebViewsPlan(disableGPUAccel: Bool) -> WineRegistryCommandPlan {
        let data = disableGPUAccel ? "0" : "1"
        return WineRegistryCommandPlan(
            wineInvocations: [
                regAddArguments(
                    key: valveSteamKey,
                    valueName: "GPUAccelWebViews",
                    type: .dword,
                    data: data
                ),
                regAddArguments(
                    key: valveSteamKey,
                    valueName: "GPUAccelWebViewsV3",
                    type: .dword,
                    data: data
                ),
            ],
            flushWithWineserver: true
        )
    }

    public static func steamWebViewPolicyPlan(
        policy: SteamWebViewPolicy,
        clearStaleBuiltinStems: [String] = [],
        flushWithWineserver: Bool = true
    ) -> WineRegistryCommandPlan {
        var invocations: [[String]] = policy.registryDwordPairs.map { pair in
            regAddArguments(
                key: valveSteamKey,
                valueName: pair.name,
                type: .dword,
                data: String(pair.value)
            )
        }
        for stem in clearStaleBuiltinStems {
            invocations.append(regDeleteArguments(key: steamWebHelperAppDefaultsKey, valueName: stem))
        }
        return WineRegistryCommandPlan(
            wineInvocations: invocations,
            flushWithWineserver: flushWithWineserver
        )
    }

    public static func clearSteamWebHelperAppDefaultOverridesPlan(stems: [String]) -> WineRegistryCommandPlan {
        WineRegistryCommandPlan(
            wineInvocations: stems.map { stem in
                regDeleteArguments(key: steamWebHelperAppDefaultsKey, valueName: stem)
            },
            flushWithWineserver: true
        )
    }

    public static func internetSettingsProxyPlan(
        proxy: SystemProxyConfiguration
    ) -> WineRegistryCommandPlan {
        let defaultConnHex = SystemProxyConfiguration.regAddHexString(from: proxy.defaultConnectionSettingsBinaryData())
        let winHttpHex = SystemProxyConfiguration.regAddHexString(from: proxy.winHttpSettingsBinaryData())
        if proxy.isEnabled {
            var invocations: [[String]] = [
                regAddArguments(key: internetSettingsKey, valueName: "ProxyEnable", type: .dword, data: "1"),
                regAddArguments(
                    key: internetSettingsKey,
                    valueName: "ProxyOverride",
                    type: .sz,
                    data: proxy.windowsProxyOverrideValue()
                ),
            ]
            if let server = proxy.windowsProxyServerValue(), !server.isEmpty {
                invocations.append(
                    regAddArguments(key: internetSettingsKey, valueName: "ProxyServer", type: .sz, data: server)
                )
            }
            invocations.append(regAddArguments(
                key: internetSettingsConnectionsUserKey,
                valueName: "DefaultConnectionSettings",
                type: .binary,
                data: defaultConnHex
            ))
            invocations.append(regAddArguments(
                key: winHttpConnectionsMachineKey,
                valueName: "WinHttpSettings",
                type: .binary,
                data: winHttpHex
            ))
            invocations.append(regAddArguments(
                key: winHttpConnectionsWow64Key,
                valueName: "WinHttpSettings",
                type: .binary,
                data: winHttpHex
            ))
            return WineRegistryCommandPlan(wineInvocations: invocations, flushWithWineserver: true)
        }
        return WineRegistryCommandPlan(
            wineInvocations: [
                regAddArguments(key: internetSettingsKey, valueName: "ProxyEnable", type: .dword, data: "0"),
                regAddArguments(key: internetSettingsKey, valueName: "ProxyServer", type: .sz, data: ""),
                regAddArguments(
                    key: internetSettingsConnectionsUserKey,
                    valueName: "DefaultConnectionSettings",
                    type: .binary,
                    data: defaultConnHex
                ),
                regAddArguments(
                    key: winHttpConnectionsMachineKey,
                    valueName: "WinHttpSettings",
                    type: .binary,
                    data: winHttpHex
                ),
                regAddArguments(
                    key: winHttpConnectionsWow64Key,
                    valueName: "WinHttpSettings",
                    type: .binary,
                    data: winHttpHex
                ),
            ],
            flushWithWineserver: true
        )
    }

    public static func displayDriverMetadataPlan(
        entries: [(key: String, valueName: String, data: String)],
        flushWithWineserver: Bool = true
    ) -> WineRegistryCommandPlan {
        let invocations = entries.map { entry in
            regAddArguments(key: entry.key, valueName: entry.valueName, type: .sz, data: entry.data)
        }
        return WineRegistryCommandPlan(wineInvocations: invocations, flushWithWineserver: flushWithWineserver)
    }

    public static func displayDriverMetadataTypedPlan(
        entries: [(key: String, valueName: String, type: WineRegistryValueType, data: String)],
        flushWithWineserver: Bool = true
    ) -> WineRegistryCommandPlan {
        let invocations = entries.map { entry in
            regAddArguments(key: entry.key, valueName: entry.valueName, type: entry.type, data: entry.data)
        }
        return WineRegistryCommandPlan(wineInvocations: invocations, flushWithWineserver: flushWithWineserver)
    }

    public static func wineDbgCrashDialogPlan(showCrashDialog: Bool) -> WineRegistryCommandPlan {
        WineRegistryCommandPlan(
            wineInvocations: [
                regAddArguments(
                    key: wineDbgKey,
                    valueName: "ShowCrashDialog",
                    type: .dword,
                    data: showCrashDialog ? "1" : "0"
                )
            ],
            flushWithWineserver: true
        )
    }
}

public struct WineRegistryCommandExecutionResult: Equatable, Sendable {
    public let succeeded: Bool
    public let executedCommands: Int
    public let flushedWineserver: Bool
    public let lastExitCode: Int32
    public let stderr: String
    public let skippedWineserverFlushBecauseOnline: Bool

    public init(
        succeeded: Bool,
        executedCommands: Int,
        flushedWineserver: Bool,
        lastExitCode: Int32,
        stderr: String,
        skippedWineserverFlushBecauseOnline: Bool = false
    ) {
        self.succeeded = succeeded
        self.executedCommands = executedCommands
        self.flushedWineserver = flushedWineserver
        self.lastExitCode = lastExitCode
        self.stderr = stderr
        self.skippedWineserverFlushBecauseOnline = skippedWineserverFlushBecauseOnline
    }
}

public struct ColdStartDisplayReadinessResult: Equatable, Sendable {
    public let ready: Bool
    public let attempts: Int
    public let elapsedMilliseconds: Int
    public let wineserverOnline: Bool
    public let driverDescPresent: Bool

    public init(
        ready: Bool,
        attempts: Int,
        elapsedMilliseconds: Int,
        wineserverOnline: Bool,
        driverDescPresent: Bool
    ) {
        self.ready = ready
        self.attempts = attempts
        self.elapsedMilliseconds = elapsedMilliseconds
        self.wineserverOnline = wineserverOnline
        self.driverDescPresent = driverDescPresent
    }
}

/// Executes official Wine runtime registry commands (`wine reg add`, `winecfg -v`) in a clean,
/// MoltenVK-free and AccelVK-ICD-free environment followed by `wineserver -w`.
public enum WineRegistryCommandRunner {
    private final class PrefixLockRegistry: @unchecked Sendable {
        static let shared = PrefixLockRegistry()
        private let tableLock = NSLock()
        private var locks: [String: NSRecursiveLock] = [:]

        func lock(for prefixPath: String) -> NSRecursiveLock {
            let key = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
            tableLock.lock()
            defer { tableLock.unlock() }
            if let existing = locks[key] {
                return existing
            }
            let created = NSRecursiveLock()
            locks[key] = created
            return created
        }
    }

    /// Serializes registry mutations targeting the same normalized Wine prefix path.
    /// Uses a per-prefix `NSRecursiveLock` so re-entrant helpers on the same thread never deadlock
    /// while concurrent writers to the same prefix execute strictly in order.
    @discardableResult
    public static func withPrefixLock<T>(
        prefixPath: String,
        _ body: () throws -> T
    ) rethrows -> T {
        let lock = PrefixLockRegistry.shared.lock(for: prefixPath)
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// Returns `true` when the prefix currently has any running Wine process or `wineserver`.
    public static func isPrefixOnline(_ prefixPath: String) -> Bool {
        !ContainerProcessMonitor.runningProcesses(forPrefix: prefixPath).isEmpty
    }

    private static func hasActiveNonWineserverProcesses(in prefixPath: String) -> Bool {
        ContainerProcessMonitor.runningProcesses(forPrefix: prefixPath).contains { proc in
            !proc.isWineService && proc.windowsExecutableName.lowercased() != "wineserver"
        }
    }

    private static let strippedGraphicsEnvKeys: [String] = [
        "VK_ICD_FILENAMES",
        "VK_DRIVER_FILES",
        "VK_ADD_LAYER_PATH",
        "VK_INSTANCE_LAYERS",
        "VK_LAYER_MESA_OVERLAY_CONFIG",
        "MANGOHUD",
        "MANGOHUD_CONFIG",
        "MANGOHUD_CONFIGFILE",
        "MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS",
        "ACCELVK_WSI_STATS",
        "ACCELVK_INFO_LOG",
        "DXVK_HUD",
        "DXVK_FRAME_RATE",
        "DXMT_HUD",
        "MTL_HUD_ENABLED",
        "WINEDLLPATH",
        "VKD3D_SHADER_CACHE_PATH",
        "VKD3D_CONFIG",
        "MESA_SHADER_CACHE_DIR",
        "MESA_SHADER_CACHE_MAX_SIZE",
        "DRIRC_CONFIGDIR",
        "WINEMSYNC",
        "WINEESYNC",
    ]

    /// Constructs a minimal, headless, MoltenVK-free and AccelVK-ICD-free environment
    /// suitable for running `wine reg add`, `wine winecfg -v`, and `wineserver -w`.
    public static func buildCleanEnvironment(
        prefixPath: String,
        wineRoot: String? = nil,
        frameworksDir: String? = nil,
        baseEnv: [String: String] = ProcessInfo.processInfo.environment,
        inheritedSyncEnv: [String: String]? = nil
    ) -> [String: String] {
        var env = baseEnv
        for key in strippedGraphicsEnvKeys {
            env.removeValue(forKey: key)
        }
        if let inheritedSyncEnv {
            if let msync = inheritedSyncEnv["WINEMSYNC"], !msync.isEmpty {
                env["WINEMSYNC"] = msync
            }
            if let esync = inheritedSyncEnv["WINEESYNC"], !esync.isEmpty {
                env["WINEESYNC"] = esync
            }
        }

        env["WINEPREFIX"] = prefixPath
        env["WINEARCH"] = env["WINEARCH"] ?? "win64"
        env["WINEDLLOVERRIDES"] = "mscoree,mshtml="
        env["DISPLAY"] = ""
        env["WINEDEBUG"] = "-all"
        env["WINE_D3D_CONFIG"] = "renderer=gl"

        var dyldParts: [String] = []
        let appendUnique: (String?) -> Void = { raw in
            guard let raw else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !dyldParts.contains(trimmed) else { return }
            dyldParts.append(trimmed)
        }

        if let wineRoot = wineRoot?.trimmingCharacters(in: .whitespacesAndNewlines), !wineRoot.isEmpty {
            let rootURL = URL(fileURLWithPath: wineRoot, isDirectory: true)
            appendUnique(rootURL.appendingPathComponent("lib64/wine/x86_64-unix").path)
            appendUnique(rootURL.appendingPathComponent("lib64").path)
            appendUnique(rootURL.appendingPathComponent("lib/wine/x86_64-unix").path)
            appendUnique(rootURL.appendingPathComponent("lib").path)
        }

        if let frameworksDir = frameworksDir?.trimmingCharacters(in: .whitespacesAndNewlines),
           !frameworksDir.isEmpty {
            appendUnique(frameworksDir)
        }

        if let existingDYLD = env["DYLD_FALLBACK_LIBRARY_PATH"], !existingDYLD.isEmpty {
            for segment in existingDYLD.split(separator: ":").map(String.init) {
                if segment.localizedCaseInsensitiveContains("moltenvk")
                    || segment.localizedCaseInsensitiveContains("accelvk") {
                    continue
                }
                appendUnique(segment)
            }
        }

        if !dyldParts.isEmpty {
            appendUnique("/usr/lib")
            env["DYLD_FALLBACK_LIBRARY_PATH"] = dyldParts.joined(separator: ":")
        } else {
            env.removeValue(forKey: "DYLD_FALLBACK_LIBRARY_PATH")
        }

        return env
    }

    public static func execute(
        plan: WineRegistryCommandPlan,
        prefixPath: String,
        engine: WineRegistryEngineConfig,
        baseEnv: [String: String] = ProcessInfo.processInfo.environment,
        timeoutSeconds: TimeInterval = 30,
        flushTimeoutSeconds: TimeInterval? = nil,
        isPrefixOnline: ((String) -> Bool)? = nil
    ) -> WineRegistryCommandExecutionResult {
        let validatedRoot: URL
        do {
            validatedRoot = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        } catch {
            return WineRegistryCommandExecutionResult(
                succeeded: false,
                executedCommands: 0,
                flushedWineserver: false,
                lastExitCode: -1,
                stderr: error.localizedDescription
            )
        }

        guard !engine.wineBinaryPath.contains("/Applications/CrossOver.app"),
              FileManager.default.isExecutableFile(atPath: engine.wineBinaryPath) else {
            return WineRegistryCommandExecutionResult(
                succeeded: false,
                executedCommands: 0,
                flushedWineserver: false,
                lastExitCode: -1,
                stderr: "Wine binary is not executable or points to a protected path."
            )
        }

        guard !plan.wineInvocations.isEmpty else {
            return WineRegistryCommandExecutionResult(
                succeeded: true,
                executedCommands: 0,
                flushedWineserver: false,
                lastExitCode: 0,
                stderr: ""
            )
        }

        return withPrefixLock(prefixPath: validatedRoot.path) {
            let onlineChecker = isPrefixOnline ?? Self.isPrefixOnline
            let wasOnlineBefore = onlineChecker(validatedRoot.path)
            let liveSyncEnv: [String: String]? = (wasOnlineBefore && isPrefixOnline == nil)
                ? ContainerProcessMonitor.liveWineserverSyncEnvironment(forPrefix: validatedRoot.path)
                : nil

            let env = buildCleanEnvironment(
                prefixPath: validatedRoot.path,
                wineRoot: engine.wineRoot,
                frameworksDir: engine.frameworksDir,
                baseEnv: baseEnv,
                inheritedSyncEnv: liveSyncEnv
            )

            var executed = 0
            for args in plan.wineInvocations {
                let res = runProcessSync(
                    executable: engine.wineBinaryPath,
                    arguments: args,
                    environment: env,
                    currentDirectory: validatedRoot.path,
                    timeoutSeconds: timeoutSeconds
                )
                executed += 1
                if res.exitCode != 0 {
                    let isBenignMissingDelete: Bool = {
                        guard plan.ignoreMissingDeleteErrors,
                              args.count >= 2,
                              args[0].caseInsensitiveCompare("reg") == .orderedSame,
                              args[1].caseInsensitiveCompare("delete") == .orderedSame else {
                            return false
                        }
                        let lowErr = res.stderr.lowercased()
                        return res.exitCode == 1 && (
                            lowErr.contains("unable to find") ||
                            lowErr.contains("not found") ||
                            lowErr.contains("cannot find") ||
                            lowErr.contains("does not exist") ||
                            lowErr.isEmpty
                        )
                    }()
                    if isBenignMissingDelete {
                        continue
                    }
                    return WineRegistryCommandExecutionResult(
                        succeeded: false,
                        executedCommands: executed,
                        flushedWineserver: false,
                        lastExitCode: res.exitCode,
                        stderr: res.stderr
                    )
                }
            }

            var flushed = false
            var skippedFlushBecauseOnline = false
            var flushWarning = ""

            if plan.flushWithWineserver,
               let wineserver = engine.wineserverPath,
               !wineserver.contains("/Applications/CrossOver.app"),
               FileManager.default.isExecutableFile(atPath: wineserver) {
                let onlineAfter: Bool
                if wasOnlineBefore {
                    onlineAfter = true
                } else if let customChecker = isPrefixOnline {
                    onlineAfter = customChecker(validatedRoot.path)
                } else {
                    // Avoid treating the transient `wineserver` spawned by `wine reg add` itself as
                    // an active user session, while still skipping `-w` if a real app/Steam booted.
                    onlineAfter = hasActiveNonWineserverProcesses(in: validatedRoot.path)
                }

                if onlineAfter {
                    // Live `wineserver` already applied the `reg add` / `winecfg` update in memory.
                    // Never block on `wineserver -w` while the prefix is online.
                    skippedFlushBecauseOnline = true
                } else {
                    let effectiveFlushTimeout = flushTimeoutSeconds ?? min(timeoutSeconds, 10.0)
                    let wsRes = runProcessSync(
                        executable: wineserver,
                        arguments: ["-w"],
                        environment: env,
                        currentDirectory: validatedRoot.path,
                        timeoutSeconds: effectiveFlushTimeout
                    )
                    if wsRes.exitCode == 0 {
                        flushed = true
                    } else {
                        // All registry commands already exited 0. A `wineserver -w` timeout or
                        // non-zero wait status only means wineserver stayed alive; never report
                        // command failure or trigger a stale direct `.reg` disk overwrite.
                        flushWarning = wsRes.stderr
                    }
                    // If this cold registry helper spawned a transient wineserver without MSync
                    // and no real app booted in the meantime, ensure that idle wineserver exits
                    // immediately so a subsequent WINEMSYNC=1 game launch does not collide with it.
                    if isPrefixOnline == nil,
                       Self.isPrefixOnline(validatedRoot.path),
                       !hasActiveNonWineserverProcesses(in: validatedRoot.path) {
                        _ = runProcessSync(
                            executable: wineserver,
                            arguments: ["-k"],
                            environment: env,
                            currentDirectory: validatedRoot.path,
                            timeoutSeconds: 3.0
                        )
                    }
                }
            }

            return WineRegistryCommandExecutionResult(
                succeeded: true,
                executedCommands: executed,
                flushedWineserver: flushed,
                lastExitCode: 0,
                stderr: flushWarning,
                skippedWineserverFlushBecauseOnline: skippedFlushBecauseOnline
            )
        }
    }

    private final class PipeDrainState: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var closed = false
        private let group: DispatchGroup
        private let keepData: Bool

        init(group: DispatchGroup, keepData: Bool) {
            self.group = group
            self.keepData = keepData
        }

        func handleReadable(_ handle: FileHandle) {
            lock.lock()
            guard !closed else {
                lock.unlock()
                return
            }
            let chunk = (try? handle.read(upToCount: 65536)) ?? Data()
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                closed = true
                lock.unlock()
                group.leave()
                return
            }
            if keepData {
                data.append(chunk)
            }
            lock.unlock()
        }

        func closeAndDrain(_ handle: FileHandle) {
            lock.lock()
            let shouldLeave = !closed
            closed = true
            handle.readabilityHandler = nil
            try? handle.close()
            lock.unlock()
            if shouldLeave {
                group.leave()
            }
        }

        func snapshotData() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    /// Generic deterministic readiness poller with bounded deadline and injectable clock/sleep for tests.
    public static func waitForCondition(
        timeoutSeconds: TimeInterval,
        pollIntervalSeconds: TimeInterval = 0.15,
        now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: (TimeInterval) -> Void = { interval in
            guard interval > 0 else { return }
            Thread.sleep(forTimeInterval: interval)
        },
        probe: () -> Bool
    ) -> (satisfied: Bool, attempts: Int, elapsedMilliseconds: Int) {
        let start = now()
        let deadline = start + max(0, timeoutSeconds)
        let interval = max(0.01, pollIntervalSeconds)
        var attempts = 0
        while true {
            attempts += 1
            if probe() {
                let elapsedMs = max(0, Int(((now() - start) * 1000.0).rounded()))
                return (true, attempts, elapsedMs)
            }
            let current = now()
            if current >= deadline {
                let elapsedMs = max(0, Int(((current - start) * 1000.0).rounded()))
                return (false, attempts, elapsedMs)
            }
            let remaining = deadline - current
            sleep(min(interval, remaining))
        }
    }

    /// Queries a single Windows registry value from the live `wineserver` via `wine reg query`.
    /// Returns the trimmed stdout text when the value exists (`exitCode == 0`), or `nil` otherwise.
    public static func queryLiveRegistryValue(
        key: String,
        valueName: String,
        prefixPath: String,
        engine: WineRegistryEngineConfig,
        syncEnvironment: [String: String]? = nil,
        timeoutSeconds: TimeInterval = 4.0
    ) -> String? {
        let effectiveSyncEnv = syncEnvironment
            ?? ContainerProcessMonitor.liveWineserverSyncEnvironment(forPrefix: prefixPath)
        let cleanEnv = buildCleanEnvironment(
            prefixPath: prefixPath,
            wineRoot: engine.wineRoot,
            frameworksDir: engine.frameworksDir,
            inheritedSyncEnv: effectiveSyncEnv
        )
        let res = runProcessCapturingOutputSync(
            executable: engine.wineBinaryPath,
            arguments: ["reg", "query", key, "/v", valueName],
            environment: cleanEnv,
            currentDirectory: prefixPath,
            timeoutSeconds: timeoutSeconds
        )
        guard res.exitCode == 0 else { return nil }
        let trimmed = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Deterministically warms a cold `wineserver` (`wineserver -p20`), triggers `win32u.so` /
    /// `winemac.drv` one-time cold display initialization via `rundll32.exe user32.dll,LockWorkStation`
    /// under the isolated launch graphics environment before the target app starts, and polls until
    /// `wineserver` is online and `Control\Class\{4D36E968-...}\0000\DriverDesc` is queryable.
    public static func warmUpColdPrefixAndWaitForDisplayReady(
        prefixPath: String,
        engine: WineRegistryEngineConfig,
        launchEnvironment: [String: String]? = nil,
        wineserverPersistSeconds: Int = 20,
        timeoutSeconds: TimeInterval = 6.0,
        pollIntervalSeconds: TimeInterval = 0.15
    ) -> ColdStartDisplayReadinessResult {
        var bootEnv = launchEnvironment ?? buildCleanEnvironment(
            prefixPath: prefixPath,
            wineRoot: engine.wineRoot,
            frameworksDir: engine.frameworksDir
        )
        bootEnv["WINEPREFIX"] = prefixPath
        bootEnv["WINEDEBUG"] = "-all"

        if let ws = engine.wineserverPath {
            // `wineserver -p<N>` daemonizes a background child; attach `/dev/null` instead of pipes
            // so the daemon never inherits pipe write FDs and cannot block pipe drain / EOF.
            let wsProc = Process()
            wsProc.executableURL = URL(fileURLWithPath: ws)
            wsProc.arguments = ["-p\(max(5, wineserverPersistSeconds))"]
            wsProc.environment = bootEnv
            if FileManager.default.fileExists(atPath: prefixPath) {
                wsProc.currentDirectoryURL = URL(fileURLWithPath: prefixPath, isDirectory: true)
            }
            wsProc.standardInput = FileHandle.nullDevice
            wsProc.standardOutput = FileHandle.nullDevice
            wsProc.standardError = FileHandle.nullDevice
            let wsDone = DispatchSemaphore(value: 0)
            wsProc.terminationHandler = { _ in wsDone.signal() }
            if (try? wsProc.run()) != nil {
                _ = wsDone.wait(timeout: .now() + 4.0)
            }
        }

        _ = runProcessSync(
            executable: engine.wineBinaryPath,
            arguments: ["rundll32.exe", "user32.dll,LockWorkStation"],
            environment: bootEnv,
            currentDirectory: prefixPath,
            timeoutSeconds: 10.0
        )

        var lastWineserverOnline = false
        var lastDriverDescPresent = false
        let waitOutcome = waitForCondition(
            timeoutSeconds: timeoutSeconds,
            pollIntervalSeconds: pollIntervalSeconds
        ) {
            lastWineserverOnline = isPrefixOnline(prefixPath)
            guard lastWineserverOnline else {
                lastDriverDescPresent = false
                return false
            }
            let queried = queryLiveRegistryValue(
                key: WineRegistryCommandPlan.displayClass0000Key,
                valueName: "DriverDesc",
                prefixPath: prefixPath,
                engine: engine,
                syncEnvironment: bootEnv,
                timeoutSeconds: 3.0
            )
            lastDriverDescPresent = (queried != nil)
            return lastDriverDescPresent
        }

        return ColdStartDisplayReadinessResult(
            ready: waitOutcome.satisfied,
            attempts: waitOutcome.attempts,
            elapsedMilliseconds: waitOutcome.elapsedMilliseconds,
            wineserverOnline: lastWineserverOnline,
            driverDescPresent: lastDriverDescPresent
        )
    }

    /// Deterministically checks whether the live `wineserver` display class registry still holds
    /// `ProviderName` (returning immediately once confirmed, or invoking `resync` if `win32u.so`
    /// recreated the key after launch). Replaces blind post-launch `Task.sleep(3s/7s)` waits.
    @discardableResult
    public static func ensureLiveDisplayMetadataPresent(
        prefixPath: String,
        engine: WineRegistryEngineConfig,
        timeoutSeconds: TimeInterval = 5.0,
        pollIntervalSeconds: TimeInterval = 0.25,
        isPrefixActive: () -> Bool = { true },
        resync: () -> Void
    ) -> (verified: Bool, didResync: Bool, attempts: Int) {
        var didResync = false
        let outcome = waitForCondition(
            timeoutSeconds: timeoutSeconds,
            pollIntervalSeconds: pollIntervalSeconds
        ) {
            guard isPrefixActive() else {
                return true
            }
            guard isPrefixOnline(prefixPath) else {
                return false
            }
            if queryLiveRegistryValue(
                key: WineRegistryCommandPlan.displayClass0000Key,
                valueName: "ProviderName",
                prefixPath: prefixPath,
                engine: engine,
                timeoutSeconds: 2.5
            ) != nil {
                return true
            }
            resync()
            didResync = true
            return queryLiveRegistryValue(
                key: WineRegistryCommandPlan.displayClass0000Key,
                valueName: "ProviderName",
                prefixPath: prefixPath,
                engine: engine,
                timeoutSeconds: 2.5
            ) != nil
        }
        return (outcome.satisfied, didResync, outcome.attempts)
    }

    private static func runProcessSync(
        executable: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: String?,
        timeoutSeconds: TimeInterval
    ) -> (exitCode: Int32, stderr: String) {
        let res = runProcessCapturingOutputSync(
            executable: executable,
            arguments: arguments,
            environment: environment,
            currentDirectory: currentDirectory,
            timeoutSeconds: timeoutSeconds,
            captureStdout: false
        )
        return (res.exitCode, res.stderr)
    }

    private static func runProcessCapturingOutputSync(
        executable: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: String?,
        timeoutSeconds: TimeInterval,
        captureStdout: Bool = true
    ) -> (exitCode: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        if let currentDirectory, !currentDirectory.isEmpty,
           FileManager.default.fileExists(atPath: currentDirectory) {
            process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory, isDirectory: true)
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            finished.signal()
        }

        do {
            try process.run()
        } catch {
            try? outPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForWriting.close()
            return (-1, "", error.localizedDescription)
        }

        try? outPipe.fileHandleForWriting.close()
        try? errPipe.fileHandleForWriting.close()

        let outReadHandle = outPipe.fileHandleForReading
        let errReadHandle = errPipe.fileHandleForReading
        let readGroup = DispatchGroup()
        let outState = PipeDrainState(group: readGroup, keepData: captureStdout)
        let errState = PipeDrainState(group: readGroup, keepData: true)

        readGroup.enter()
        outReadHandle.readabilityHandler = { handle in
            outState.handleReadable(handle)
        }
        readGroup.enter()
        errReadHandle.readabilityHandler = { handle in
            errState.handleReadable(handle)
        }

        let effectiveTimeout = max(0.25, timeoutSeconds)
        let waitResult = finished.wait(timeout: .now() + effectiveTimeout)
        if waitResult == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 1.0)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 1.0)
            }
            outState.closeAndDrain(outReadHandle)
            errState.closeAndDrain(errReadHandle)
            return (-2, "", "Process timed out after \(Int(ceil(effectiveTimeout)))s")
        }

        let drainGrace: TimeInterval = process.terminationStatus == 0 ? 0.5 : 2.0
        _ = readGroup.wait(timeout: .now() + drainGrace)
        outState.closeAndDrain(outReadHandle)
        errState.closeAndDrain(errReadHandle)

        let stdoutText = captureStdout
            ? String(decoding: outState.snapshotData(), as: UTF8.self)
            : ""
        let stderrText = String(decoding: errState.snapshotData(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, stdoutText, stderrText)
    }
}
