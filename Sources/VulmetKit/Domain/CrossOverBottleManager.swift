import CryptoKit
import Foundation

public struct CrossOverBottleEnvOptions: Equatable, Sendable {
    public var hud: Bool
    public var extendedHud: Bool
    public var metalfx: Bool
    public var metalfxSpatial: Bool
    public var metalfxSpatialFactor: Double
    public var msync: Bool
    public var esync: Bool
    public var dxrEnabled: Bool
    public var gpuErrors: Bool
    public var debugMetal: Bool
    public var nativeVcruntime: Bool
    public var cacheDir: String
    public var logDir: String

    public init(
        hud: Bool = false,
        extendedHud: Bool = true,
        metalfx: Bool = false,
        metalfxSpatial: Bool = false,
        metalfxSpatialFactor: Double = 2.0,
        msync: Bool = false,
        esync: Bool = false,
        dxrEnabled: Bool = false,
        gpuErrors: Bool = false,
        debugMetal: Bool = false,
        nativeVcruntime: Bool = false,
        cacheDir: String = "",
        logDir: String = ""
    ) {
        self.hud = hud
        self.extendedHud = extendedHud
        self.metalfx = metalfx
        self.metalfxSpatial = metalfxSpatial
        self.metalfxSpatialFactor = metalfxSpatialFactor
        self.msync = msync
        self.esync = esync
        self.dxrEnabled = dxrEnabled
        self.gpuErrors = gpuErrors
        self.debugMetal = debugMetal
        self.nativeVcruntime = nativeVcruntime
        self.cacheDir = cacheDir
        self.logDir = logDir
    }
}

public struct CrossOverBottleInspection: Equatable, Sendable {
    public let bottleName: String
    public let bottlePath: String
    public let installed: Bool
    public let cxRoot: String?
    public let cxGraphicsBackend: String?
    public let backupPresent: Bool
    public let checksumOK: Bool?
    public let mismatches: [String]
    public let nativeVcruntimeDllsPresent: Bool
    public let options: CrossOverBottleEnvOptions
    public let env: [String: String]
}

public struct CrossOverLaunchCommand: Equatable, Sendable {
    public let executable: String
    public let arguments: [String]
    public let environment: [String: String]
}

public enum CrossOverBottleError: LocalizedError, Equatable {
    case protectedApplicationPath(String)
    case bottleNotFound(String)
    case crossoverAppNotFound(String)
    case invalidRuntimeDirectory(String)
    case backupNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .protectedApplicationPath(let path):
            return "Refusing to modify protected CrossOver application path: \(path)"
        case .bottleNotFound(let path):
            return "CrossOver bottle or cxbottle.conf not found: \(path)"
        case .crossoverAppNotFound(let path):
            return "CrossOver.app not found at: \(path)"
        case .invalidRuntimeDirectory(let path):
            return "D3DMetal-x86 runtime is not installed or invalid: \(path)"
        case .backupNotFound(let path):
            return "No cxbottle.conf backup found in bottle: \(path)"
        }
    }
}

/// Pure-Swift CrossOver bottle `cxbottle.conf` manager, isolated per-bottle `CX_ROOT` overlay builder,
/// backup/restore handler, and direct `bin/wine --bottle` launch command builder.
/// Strictly read-only with respect to `/Applications/CrossOver.app`.
public enum CrossOverBottleManager {
    public static let defaultCrossOverAppPath = "/Applications/CrossOver.app"
    public static let backupFilename = "cxbottle.conf.vulmet.bak"
    // Legacy compatibility: read-only backup filenames from Port86 and GPTK-x86 so previously
    // patched CrossOver bottles can always be detected and cleanly restored.
    public static let legacyBackupFilenames = [
        "cxbottle.conf.port86.bak",
        "cxbottle.conf.before-gptk-x86",
    ]
    public static let legacyBackupFilename = "cxbottle.conf.before-gptk-x86"
    public static let overlayManifestFilename = "vulmet-overlay-manifest.json"
    // Legacy compatibility: read-only overlay manifest filenames from Port86 and GPTK-x86.
    public static let legacyOverlayManifestFilenames = [
        "port86-overlay-manifest.json",
        "gptk-x86-overlay-manifest.json",
    ]
    public static let legacyOverlayManifestFilename = "gptk-x86-overlay-manifest.json"
    public static let vcruntimeOverrideDLLs = ["msvcp140", "msvcp140_2", "vcruntime140", "vcruntime140_1"]

    public static func defaultSharedRoot(crossoverAppPath: String = defaultCrossOverAppPath) -> URL {
        URL(fileURLWithPath: crossoverAppPath, isDirectory: true)
            .appendingPathComponent("Contents/SharedSupport/CrossOver", isDirectory: true)
    }

    public static func assertNotProtectedApp(_ url: URL) throws {
        let std = url.standardizedFileURL.path
        if std == "/Applications/CrossOver.app" || std.hasPrefix("/Applications/CrossOver.app/") {
            throw CrossOverBottleError.protectedApplicationPath(std)
        }
    }

    // MARK: - cxbottle.conf Parser & Atomic Updater

    private static func escapeCX(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func unescapeCX(_ value: String) -> String {
        var result = ""
        var escaped = false
        for ch in value {
            if escaped {
                result.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                result.append(ch)
            }
        }
        if escaped { result.append("\\") }
        return result
    }

    private static func parseKVLine(_ rawLine: String) -> (key: String, value: String)? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("\"") else { return nil }
        let chars = Array(trimmed)
        func readQuoted(from start: Int) -> (String, Int)? {
            guard start < chars.count, chars[start] == "\"" else { return nil }
            var idx = start + 1
            var buf = ""
            while idx < chars.count {
                let ch = chars[idx]
                if ch == "\\" && idx + 1 < chars.count {
                    buf.append(ch)
                    buf.append(chars[idx + 1])
                    idx += 2
                    continue
                }
                if ch == "\"" {
                    return (unescapeCX(buf), idx + 1)
                }
                buf.append(ch)
                idx += 1
            }
            return nil
        }
        guard let (key, afterKey) = readQuoted(from: 0) else { return nil }
        var idx = afterKey
        while idx < chars.count && chars[idx].isWhitespace { idx += 1 }
        guard idx < chars.count && chars[idx] == "=" else { return nil }
        idx += 1
        while idx < chars.count && chars[idx].isWhitespace { idx += 1 }
        guard let (val, _) = readQuoted(from: idx) else { return nil }
        return (key, val)
    }

    public static func readEnvironmentVariables(from confText: String) -> [String: String] {
        var env: [String: String] = [:]
        var inEnv = false
        for raw in confText.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                let sec = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                inEnv = (sec == "EnvironmentVariables")
                continue
            }
            if inEnv, let kv = parseKVLine(raw) {
                env[kv.key] = kv.value
            }
        }
        return env
    }

    public static func updateEnvironmentVariables(
        in confText: String,
        updates: [String: String],
        removals: Set<String> = []
    ) -> String {
        let lines = confText.components(separatedBy: "\n")
        var out: [String] = []
        var inEnv = false
        var sawEnv = false
        var pending = updates

        func flushPending() {
            guard !pending.isEmpty else { return }
            var trailingBlanks: [String] = []
            while let last = out.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
                trailingBlanks.append(out.removeLast())
            }
            for key in pending.keys.sorted() {
                if let val = pending[key] {
                    out.append("\"\(escapeCX(key))\" = \"\(escapeCX(val))\"")
                }
            }
            pending.removeAll()
            out.append(contentsOf: trailingBlanks.reversed())
        }

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                if inEnv {
                    flushPending()
                }
                let sec = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                inEnv = (sec == "EnvironmentVariables")
                if inEnv { sawEnv = true }
                out.append(raw)
                continue
            }
            if inEnv, let kv = parseKVLine(raw) {
                if let replacement = pending.removeValue(forKey: kv.key) {
                    out.append("\"\(escapeCX(kv.key))\" = \"\(escapeCX(replacement))\"")
                    continue
                }
                if removals.contains(kv.key) {
                    continue
                }
            }
            out.append(raw)
        }

        if inEnv {
            flushPending()
        } else if !sawEnv && !pending.isEmpty {
            if let last = out.last, !last.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append("")
            }
            out.append("[EnvironmentVariables]")
            for key in pending.keys.sorted() {
                if let val = pending[key] {
                    out.append("\"\(escapeCX(key))\" = \"\(escapeCX(val))\"")
                }
            }
        }

        var joined = out.joined(separator: "\n")
        if !joined.hasSuffix("\n") {
            joined.append("\n")
        }
        return joined
    }

    // MARK: - Option <-> Env Mapping

    public static func buildOptionEnvChanges(
        from opts: CrossOverBottleEnvOptions
    ) -> (updates: [String: String], removals: Set<String>) {
        var setMap: [String: String] = [:]
        var delSet = Set<String>()

        if opts.hud { setMap["MTL_HUD_ENABLED"] = "1" } else { delSet.insert("MTL_HUD_ENABLED") }
        if opts.extendedHud { delSet.insert("MULLION_HUD_EXTENDED") } else { setMap["MULLION_HUD_EXTENDED"] = "0" }
        if opts.metalfx {
            setMap["MULLION_ENABLE_NVEXT"] = "1"
        } else {
            delSet.insert("MULLION_ENABLE_NVEXT")
            delSet.insert("D3DM_ENABLE_METALFX")
        }
        if opts.metalfxSpatial {
            let clamped = max(1.0, min(4.0, opts.metalfxSpatialFactor))
            setMap["MULLION_METALFX_SPATIAL_SWAPCHAIN"] = "1"
            setMap["MULLION_CONFIG"] = String(format: "metalSpatialUpscaleFactor=%.2f", clamped)
        } else {
            delSet.insert("MULLION_METALFX_SPATIAL_SWAPCHAIN")
            delSet.insert("MULLION_CONFIG")
        }
        if opts.msync { setMap["WINEMSYNC"] = "1" } else { delSet.insert("WINEMSYNC") }
        if opts.esync { setMap["WINEESYNC"] = "1" } else { delSet.insert("WINEESYNC") }
        if opts.dxrEnabled {
            delSet.insert("MULLION_D3D12_RAYTRACING")
            delSet.insert("D3DM_SUPPORT_DXR")
        } else {
            setMap["MULLION_D3D12_RAYTRACING"] = "0"
        }
        if opts.gpuErrors { setMap["MULLION_D3D12_GPU_ERRORS"] = "1" } else { delSet.insert("MULLION_D3D12_GPU_ERRORS") }
        if opts.debugMetal { setMap["MTL_DEBUG_LAYER"] = "1" } else { delSet.insert("MTL_DEBUG_LAYER") }

        let cacheDir = opts.cacheDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cacheDir.isEmpty {
            setMap["MULLION_SHADER_CACHE_PATH"] = cacheDir
        } else {
            delSet.insert("MULLION_SHADER_CACHE_PATH")
        }
        let logDir = opts.logDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !logDir.isEmpty {
            setMap["MULLION_LOG_PATH"] = logDir
        } else {
            delSet.insert("MULLION_LOG_PATH")
        }
        return (setMap, delSet)
    }

    public static func extractOptions(from env: [String: String], userReg: String = "") -> CrossOverBottleEnvOptions {
        var factor = 2.0
        if let cfg = env["MULLION_CONFIG"],
           let range = cfg.range(of: "metalSpatialUpscaleFactor=") {
            let tail = cfg[range.upperBound...].split(whereSeparator: { !$0.isNumber && $0 != "." }).first
            if let tail, let parsed = Double(tail) {
                factor = parsed
            }
        }
        let overrides = WineRegistryEditor.readSectionValues(in: userReg, section: "[Software\\\\Wine\\\\DllOverrides]")
        let lowerOverrides = Dictionary(uniqueKeysWithValues: overrides.map { ($0.key.lowercased(), $0.value.lowercased()) })
        let nativeVC = vcruntimeOverrideDLLs.allSatisfy { (lowerOverrides[$0] ?? "").contains("native") }

        return CrossOverBottleEnvOptions(
            hud: env["MTL_HUD_ENABLED"] == "1",
            extendedHud: env["MULLION_HUD_EXTENDED"] != "0",
            metalfx: env["MULLION_ENABLE_NVEXT"] == "1" || env["D3DM_ENABLE_METALFX"] == "1",
            metalfxSpatial: env["MULLION_METALFX_SPATIAL_SWAPCHAIN"] == "1",
            metalfxSpatialFactor: factor,
            msync: env["WINEMSYNC"] == "1",
            esync: env["WINEESYNC"] == "1",
            dxrEnabled: !(env["MULLION_D3D12_RAYTRACING"] == "0" || env["D3DM_SUPPORT_DXR"] == "0"),
            gpuErrors: env["MULLION_D3D12_GPU_ERRORS"] == "1",
            debugMetal: env["MTL_DEBUG_LAYER"] == "1",
            nativeVcruntime: nativeVC,
            cacheDir: env["MULLION_SHADER_CACHE_PATH"] ?? "",
            logDir: env["MULLION_LOG_PATH"] ?? ""
        )
    }

    // MARK: - Bottle Inspection, Overlay Apply & Restore

    public static func inspectBottle(at bottleURL: URL) -> CrossOverBottleInspection? {
        let fm = FileManager.default
        let confURL = bottleURL.appendingPathComponent("cxbottle.conf")
        guard fm.fileExists(atPath: confURL.path) else { return nil }
        let confText = (try? String(contentsOf: confURL, encoding: .utf8)) ?? ""
        let env = readEnvironmentVariables(from: confText)
        let cxRoot = env["CX_ROOT"]
        let backend = env["CX_GRAPHICS_BACKEND"]
        let backupPresent = ([backupFilename] + legacyBackupFilenames).contains { name in
            fm.fileExists(atPath: bottleURL.appendingPathComponent(name).path)
        }

        var manifestExists = false
        var checksumOK: Bool? = nil
        var mismatches: [String] = []
        if let cxRoot, !cxRoot.isEmpty {
            let rootURL = URL(fileURLWithPath: cxRoot, isDirectory: true)
            let manifestURL = ([overlayManifestFilename] + legacyOverlayManifestFilenames)
                .map { rootURL.appendingPathComponent($0) }
                .first(where: { fm.fileExists(atPath: $0.path) })
            if let manifestURL {
                manifestExists = true
                if let data = try? Data(contentsOf: manifestURL),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let recorded = obj["checksums"] as? [String: String] {
                    checksumOK = true
                    for (relKey, expectedHash) in recorded.sorted(by: { $0.key < $1.key }) {
                        let target = rootURL.appendingPathComponent("lib/vkd3d-proton").appendingPathComponent(relKey)
                        if !fm.fileExists(atPath: target.path) {
                            checksumOK = false
                            mismatches.append("lib/vkd3d-proton/\(relKey)")
                        } else if let actualData = try? Data(contentsOf: target) {
                            let digest = SHA256.hash(data: actualData).map { String(format: "%02x", $0) }.joined()
                            if digest != expectedHash {
                                checksumOK = false
                                mismatches.append("lib/vkd3d-proton/\(relKey)")
                            }
                        }
                    }
                }
            }
        }

        let userReg = WineRegistryEditor.readRegistryFileIfExists(at: bottleURL.appendingPathComponent("user.reg"))
        let options = extractOptions(from: env, userReg: userReg)
        let installed = manifestExists && backend == "dxvk"
        let sys32 = bottleURL.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let nativeVCFiles = ["msvcp140_2.dll", "vcruntime140_1.dll"].allSatisfy { name in
            guard let data = try? Data(contentsOf: sys32.appendingPathComponent(name)) else { return false }
            return data.range(of: Data("Wine builtin DLL".utf8)) == nil
                && data.range(of: Data("Wine placeholder DLL".utf8)) == nil
        }

        return CrossOverBottleInspection(
            bottleName: bottleURL.lastPathComponent,
            bottlePath: bottleURL.standardizedFileURL.path,
            installed: installed,
            cxRoot: cxRoot,
            cxGraphicsBackend: backend,
            backupPresent: backupPresent,
            checksumOK: checksumOK,
            mismatches: mismatches,
            nativeVcruntimeDllsPresent: nativeVCFiles,
            options: options,
            env: env
        )
    }

    /// Deploys an isolated per-bottle `CX_ROOT` overlay with D3DMetal-x86 and updates `cxbottle.conf`.
    /// Never writes inside `/Applications/CrossOver.app`.
    @discardableResult
    public static func applyOverlayAndOptions(
        bottleURL: URL,
        options: CrossOverBottleEnvOptions,
        runtimeDir: URL?,
        supportDir: URL,
        crossoverAppPath: String = defaultCrossOverAppPath
    ) throws -> CrossOverBottleInspection {
        let fm = FileManager.default
        let stdBottle = bottleURL.standardizedFileURL
        try assertNotProtectedApp(stdBottle)
        let confURL = stdBottle.appendingPathComponent("cxbottle.conf")
        guard fm.fileExists(atPath: confURL.path) else {
            throw CrossOverBottleError.bottleNotFound(stdBottle.path)
        }

        let (optUpdates, optRemovals) = buildOptionEnvChanges(from: options)
        var envUpdates = optUpdates
        var envRemovals = optRemovals

        // Backup cxbottle.conf once before any Vulmet mutation (preserve any historical backup untouched).
        let backupURL = stdBottle.appendingPathComponent(backupFilename)
        let hasExistingBackup = ([backupFilename] + legacyBackupFilenames).contains { name in
            fm.fileExists(atPath: stdBottle.appendingPathComponent(name).path)
        }
        if !hasExistingBackup {
            try fm.copyItem(at: confURL, to: backupURL)
        }

        if let runtimeDir {
            let winSrc = runtimeDir.appendingPathComponent("x86_64-windows", isDirectory: true)
            let unixSrc = runtimeDir.appendingPathComponent("x86_64-unix", isDirectory: true)
            guard fm.fileExists(atPath: winSrc.appendingPathComponent("d3d12.dll").path),
                  fm.fileExists(atPath: unixSrc.appendingPathComponent("winemetal.so").path) else {
                throw CrossOverBottleError.invalidRuntimeDirectory(runtimeDir.path)
            }

            let cxRootSrc = defaultSharedRoot(crossoverAppPath: crossoverAppPath)
            guard fm.fileExists(atPath: cxRootSrc.appendingPathComponent("lib").path) else {
                throw CrossOverBottleError.crossoverAppNotFound(crossoverAppPath)
            }

            let slug = safeBottleSlug(stdBottle.lastPathComponent)
            let overlayURL = supportDir
                .appendingPathComponent("CrossOverOverlays/\(slug)/cxroot", isDirectory: true)
                .standardizedFileURL
            try assertNotProtectedApp(overlayURL)

            if fm.fileExists(atPath: overlayURL.path) {
                try fm.removeItem(at: overlayURL)
            }
            try fm.createDirectory(at: overlayURL, withIntermediateDirectories: true)

            // Symlink top-level CrossOver entries read-only except lib/
            let topEntries = try fm.contentsOfDirectory(at: cxRootSrc, includingPropertiesForKeys: nil)
            for entry in topEntries where entry.lastPathComponent != "lib" {
                try fm.createSymbolicLink(
                    atPath: overlayURL.appendingPathComponent(entry.lastPathComponent).path,
                    withDestinationPath: entry.path
                )
            }

            let overlayLib = overlayURL.appendingPathComponent("lib", isDirectory: true)
            try fm.createDirectory(at: overlayLib, withIntermediateDirectories: true)
            let libEntries = try fm.contentsOfDirectory(at: cxRootSrc.appendingPathComponent("lib"), includingPropertiesForKeys: nil)
            let replacedLibDirs: Set<String> = ["dxvk", "vkd3d-proton", "dxmt"]
            for entry in libEntries where !replacedLibDirs.contains(entry.lastPathComponent) {
                try fm.createSymbolicLink(
                    atPath: overlayLib.appendingPathComponent(entry.lastPathComponent).path,
                    withDestinationPath: entry.path
                )
            }

            // Copy D3DMetal-x86 into lib/vkd3d-proton and lib/dxmt
            var checksums: [String: String] = [:]
            for targetSub in ["vkd3d-proton", "dxmt"] {
                let dstWin = overlayLib.appendingPathComponent("\(targetSub)/x86_64-windows", isDirectory: true)
                let dstUnix = overlayLib.appendingPathComponent("\(targetSub)/x86_64-unix", isDirectory: true)
                try fm.createDirectory(at: dstWin, withIntermediateDirectories: true)
                try fm.createDirectory(at: dstUnix, withIntermediateDirectories: true)
                for file in try fm.contentsOfDirectory(at: winSrc, includingPropertiesForKeys: nil) {
                    let dst = dstWin.appendingPathComponent(file.lastPathComponent)
                    try fm.copyItem(at: file, to: dst)
                    if targetSub == "vkd3d-proton", let data = try? Data(contentsOf: dst) {
                        checksums["x86_64-windows/\(file.lastPathComponent)"] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    }
                }
                for file in try fm.contentsOfDirectory(at: unixSrc, includingPropertiesForKeys: nil) {
                    let dst = dstUnix.appendingPathComponent(file.lastPathComponent)
                    try fm.copyItem(at: file, to: dst)
                    if targetSub == "vkd3d-proton", let data = try? Data(contentsOf: dst) {
                        checksums["x86_64-unix/\(file.lastPathComponent)"] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    }
                }
            }

            // Preserve 32-bit DXVK and 64-bit d3d9.dll only so D3D10/11/12/DXGI resolve to D3DMetal-x86.
            let dxvkOverlay = overlayLib.appendingPathComponent("dxvk", isDirectory: true)
            try fm.createDirectory(at: dxvkOverlay, withIntermediateDirectories: true)
            let srcI386 = cxRootSrc.appendingPathComponent("lib/dxvk/i386-windows")
            if fm.fileExists(atPath: srcI386.path) {
                try fm.createSymbolicLink(
                    atPath: dxvkOverlay.appendingPathComponent("i386-windows").path,
                    withDestinationPath: srcI386.path
                )
            }
            let dxvkX64 = dxvkOverlay.appendingPathComponent("x86_64-windows", isDirectory: true)
            try fm.createDirectory(at: dxvkX64, withIntermediateDirectories: true)
            let srcD3D9 = cxRootSrc.appendingPathComponent("lib/dxvk/x86_64-windows/d3d9.dll")
            if fm.fileExists(atPath: srcD3D9.path) {
                try fm.createSymbolicLink(
                    atPath: dxvkX64.appendingPathComponent("d3d9.dll").path,
                    withDestinationPath: srcD3D9.path
                )
            }

            let manifest: [String: Any] = [
                "tool_version": "Vulmet Native",
                "installed_at": ISO8601DateFormatter().string(from: Date()),
                "bottle": stdBottle.path,
                "crossover_app": crossoverAppPath,
                "runtime_dir": runtimeDir.standardizedFileURL.path,
                "backend_mode": "dxvk+vkd3d-proton-overlay",
                "checksums": checksums,
            ]
            let manifestData = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            try manifestData.write(to: overlayURL.appendingPathComponent(overlayManifestFilename), options: .atomic)

            envUpdates["CX_GRAPHICS_BACKEND"] = "dxvk"
            envUpdates["CX_ROOT"] = overlayURL.path
            envRemovals.remove("CX_GRAPHICS_BACKEND")
            envRemovals.remove("CX_ROOT")
        }

        let originalText = try String(contentsOf: confURL, encoding: .utf8)
        let updatedText = updateEnvironmentVariables(in: originalText, updates: envUpdates, removals: envRemovals)
        try updatedText.write(to: confURL, atomically: true, encoding: .utf8)

        // Update user.reg VC++ DllOverrides cleanly in pure Swift.
        let userRegURL = stdBottle.appendingPathComponent("user.reg")
        try WineRegistryCommandRunner.withPrefixLock(prefixPath: stdBottle.path) {
            try WineRegistryEditor.updateRegistryFile(at: userRegURL, createIfMissing: false) { userText in
                if options.nativeVcruntime {
                    return WineRegistryEditor.applySectionMutations(
                        in: userText,
                        section: "[Software\\\\Wine\\\\DllOverrides]",
                        updates: vcruntimeOverrideDLLs.map { ("\"\(WineRegistryEditor.escapeRegString($0))\"", "\"native,builtin\"") }
                    )
                } else {
                    return WineRegistryEditor.applySectionMutations(
                        in: userText,
                        section: "[Software\\\\Wine\\\\DllOverrides]",
                        updates: [],
                        removals: Set(vcruntimeOverrideDLLs.map { "\"\(WineRegistryEditor.escapeRegString($0))\"" })
                    )
                }
            }
        }

        guard let inspected = inspectBottle(at: stdBottle) else {
            throw CrossOverBottleError.bottleNotFound(stdBottle.path)
        }
        return inspected
    }

    /// Restores `cxbottle.conf` from backup and deletes the isolated overlay directory if marked.
    public static func restoreBottle(at bottleURL: URL) throws -> (restoredConf: String, removedOverlay: String?) {
        let fm = FileManager.default
        let stdBottle = bottleURL.standardizedFileURL
        try assertNotProtectedApp(stdBottle)
        let confURL = stdBottle.appendingPathComponent("cxbottle.conf")
        let backupURL = ([backupFilename] + legacyBackupFilenames)
            .map { stdBottle.appendingPathComponent($0) }
            .first(where: { fm.fileExists(atPath: $0.path) })

        guard let backupURL else {
            throw CrossOverBottleError.backupNotFound(stdBottle.path)
        }

        let currentConf = (try? String(contentsOf: confURL, encoding: .utf8)) ?? ""
        let currentEnv = readEnvironmentVariables(from: currentConf)
        let overlayStr = currentEnv["CX_ROOT"] ?? ""

        if fm.fileExists(atPath: confURL.path) {
            try fm.removeItem(at: confURL)
        }
        try fm.copyItem(at: backupURL, to: confURL)
        try fm.removeItem(at: backupURL)

        var removedOverlay: String? = nil
        if !overlayStr.isEmpty {
            let overlayURL = URL(fileURLWithPath: overlayStr, isDirectory: true).standardizedFileURL
            try assertNotProtectedApp(overlayURL)
            let hasMarker = ([overlayManifestFilename] + legacyOverlayManifestFilenames).contains { name in
                fm.fileExists(atPath: overlayURL.appendingPathComponent(name).path)
            }
            if hasMarker {
                try? fm.removeItem(at: overlayURL)
                removedOverlay = overlayURL.path
            }
        }

        return (confURL.path, removedOverlay)
    }

    public static func safeBottleSlug(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let str = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return str.isEmpty ? "bottle" : str
    }

    // MARK: - Direct CrossOver Wine Launch Command Builder

    public static func buildLaunchCommand(
        bottleName: String,
        bottlePath: String?,
        cxRoot: String?,
        exePath: String,
        arguments: [String] = [],
        virtualDesktopResolution: String? = nil,
        locale: String = "",
        hudEnabled: Bool = false,
        customEnv: [String: String] = [:],
        baseEnv: [String: String] = ProcessInfo.processInfo.environment,
        systemProxy: SystemProxyConfiguration? = nil
    ) -> CrossOverLaunchCommand {
        let effectiveCXRoot = (cxRoot?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? cxRoot!.trimmingCharacters(in: .whitespacesAndNewlines)
            : defaultSharedRoot().path
        let wineBinary = URL(fileURLWithPath: effectiveCXRoot, isDirectory: true)
            .appendingPathComponent("bin/wine")
            .path

        var wineArgs: [String] = ["--bottle", bottleName]
        if let vres = virtualDesktopResolution?.trimmingCharacters(in: .whitespacesAndNewlines), !vres.isEmpty {
            wineArgs += ["explorer", "/desktop=Vulmet,\(vres)"]
        }
        wineArgs.append(exePath)
        wineArgs.append(contentsOf: arguments)

        var env = baseEnv
        SteamCompat.stripInheritedProxyEnvironment(from: &env)
        if let systemProxy, systemProxy.isEnabled {
            systemProxy.applyProxyEnvironment(to: &env)
        } else {
            env.removeValue(forKey: "NO_PROXY")
            env.removeValue(forKey: "no_proxy")
        }
        env["CX_BOTTLE"] = bottleName
        if let bottlePath, !bottlePath.isEmpty {
            env["WINEPREFIX"] = bottlePath
            let parent = URL(fileURLWithPath: bottlePath).deletingLastPathComponent().standardizedFileURL.path
            let defaultBottlesDir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/CrossOver/Bottles", isDirectory: true)
                .standardizedFileURL.path
            if parent != defaultBottlesDir {
                env["CX_BOTTLE_PATH"] = parent
            }
        }
        let trimmedLocale = locale.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLocale.isEmpty {
            env["LC_ALL"] = trimmedLocale
            env["LANG"] = trimmedLocale
        }
        if hudEnabled {
            env["MTL_HUD_ENABLED"] = "1"
        }
        let proxyKeySet = Set(SteamCompat.proxyEnvironmentKeys)
        for (k, v) in customEnv where !k.isEmpty {
            if proxyKeySet.contains(k) && v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                env.removeValue(forKey: k)
            } else {
                env[k] = v
            }
        }
        let hasActiveProxy = SteamCompat.proxyEnvironmentKeys.contains { key in
            guard let val = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            return !val.isEmpty
        }
        if hasActiveProxy {
            SteamCompat.ensureLoopbackNoProxy(
                in: &env,
                extraExceptions: systemProxy?.exceptionsList ?? []
            )
        } else if customEnv["NO_PROXY"] == nil && customEnv["no_proxy"] == nil {
            env.removeValue(forKey: "NO_PROXY")
            env.removeValue(forKey: "no_proxy")
        }

        return CrossOverLaunchCommand(
            executable: wineBinary,
            arguments: wineArgs,
            environment: env
        )
    }
}
