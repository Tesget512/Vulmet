import Darwin
import Foundation

public enum WineRegistryValueType: String, Equatable, Sendable {
    case sz = "REG_SZ"
    case dword = "REG_DWORD"
    case expandSZ = "REG_EXPAND_SZ"
    case binary = "REG_BINARY"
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
    public static let internetSettingsKey = #"HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings"#
    public static let internetSettingsConnectionsUserKey = #"HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Connections"#
    public static let winHttpConnectionsMachineKey = #"HKLM\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Connections"#
    public static let winHttpConnectionsWow64Key = #"HKLM\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Internet Settings\Connections"#
    public static let steamExeDllOverridesKey = #"HKCU\Software\Wine\AppDefaults\steam.exe\DllOverrides"#
    public static let displayClass0000Key = #"HKLM\System\CurrentControlSet\Control\Class\{4D36E968-E325-11CE-BFC1-08002BE10318}\0000"#
    public static let atiTechnologiesCBTKey = #"HKLM\Software\ATI Technologies\CBT"#
    public static let wineDbgKey = #"HKCU\Software\Wine\WineDbg"#

    public let wineInvocations: [[String]]
    public let flushWithWineserver: Bool

    public init(wineInvocations: [[String]], flushWithWineserver: Bool = true) {
        self.wineInvocations = wineInvocations
        self.flushWithWineserver = flushWithWineserver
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
            // Isolate steam.exe from WinHTTP proxy auto-detection so steamclient.dll's CDN
            // downloader connects directly (avoiding 0/Invalid proxy drops on IPv6 & raw-IP
            // CDN redirects) while keeping steamwebhelper.exe, Steam games, and all non-Steam
            // apps on full WinINet + DefaultConnectionSettings + WinHTTP proxy takeover.
            invocations.append(regAddArguments(
                key: steamExeDllOverridesKey,
                valueName: "winhttp",
                type: .sz,
                data: ""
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

    public init(
        succeeded: Bool,
        executedCommands: Int,
        flushedWineserver: Bool,
        lastExitCode: Int32,
        stderr: String
    ) {
        self.succeeded = succeeded
        self.executedCommands = executedCommands
        self.flushedWineserver = flushedWineserver
        self.lastExitCode = lastExitCode
        self.stderr = stderr
    }
}

/// Executes official Wine runtime registry commands (`wine reg add`, `winecfg -v`) in a clean,
/// MoltenVK-free and AccelVK-ICD-free environment followed by `wineserver -w`.
public enum WineRegistryCommandRunner {
    private static let strippedGraphicsEnvKeys: [String] = [
        "VK_ICD_FILENAMES",
        "VK_DRIVER_FILES",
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
        baseEnv: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = baseEnv
        for key in strippedGraphicsEnvKeys {
            env.removeValue(forKey: key)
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
        timeoutSeconds: TimeInterval = 30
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

        let env = buildCleanEnvironment(
            prefixPath: validatedRoot.path,
            wineRoot: engine.wineRoot,
            frameworksDir: engine.frameworksDir,
            baseEnv: baseEnv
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
        if plan.flushWithWineserver,
           let wineserver = engine.wineserverPath,
           !wineserver.contains("/Applications/CrossOver.app"),
           FileManager.default.isExecutableFile(atPath: wineserver) {
            let wsRes = runProcessSync(
                executable: wineserver,
                arguments: ["-w"],
                environment: env,
                currentDirectory: validatedRoot.path,
                timeoutSeconds: timeoutSeconds
            )
            if wsRes.exitCode != 0 {
                return WineRegistryCommandExecutionResult(
                    succeeded: false,
                    executedCommands: executed,
                    flushedWineserver: false,
                    lastExitCode: wsRes.exitCode,
                    stderr: wsRes.stderr
                )
            }
            flushed = true
        }

        return WineRegistryCommandExecutionResult(
            succeeded: true,
            executedCommands: executed,
            flushedWineserver: flushed,
            lastExitCode: 0,
            stderr: ""
        )
    }

    private static func runProcessSync(
        executable: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: String?,
        timeoutSeconds: TimeInterval
    ) -> (exitCode: Int32, stderr: String) {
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

        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let errBox = DataBox()
        let readGroup = DispatchGroup()

        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            _ = outPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        let waitResult = finished.wait(timeout: .now() + max(1.0, timeoutSeconds))
        if waitResult == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 2.0)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 1.0)
            }
            _ = readGroup.wait(timeout: .now() + 1.0)
            return (-2, "Process timed out after \(Int(timeoutSeconds))s")
        }

        _ = readGroup.wait(timeout: .now() + 2.0)
        let stderrText = String(data: errBox.data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (process.terminationStatus, stderrText)
    }
}
