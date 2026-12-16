import Foundation

/// Resolves and configures Vulmet's open-source AMD GPU Services (`amd_ags_x64.dll`) and
/// AMD Display Library (`atiadlxx.dll` / `atiadlxy.dll`) Wine-builtin compatibility shims.
///
/// Dynamically discovers real AMD (`0x1002`) hardware via DXGI and reads Wine's Display Class
/// registry driver version metadata without modifying any game files or Wine prefix `system32`.
public enum AMDCompatibilityShim {
    public static let layerFolderName = "AMDShim"
    public static let disableEnvKey = "VULMET_DISABLE_AMD_SHIM"

    /// Wine builtin DLL overrides appended as AccelVK defaults only when the shim layer is present
    /// and the user has not explicitly configured an override for that DLL.
    public static let defaultDLLOverrides: [(dll: String, mode: String)] = [
        ("amd_ags_x64", "b"),
        ("atiadlxx", "b"),
        ("atiadlxy", "b"),
    ]

    private struct LayerCurrentPointer: Decodable {
        let path: String
    }

    public static func isDisabled(baseEnv: [String: String], userEnv: [String: String]) -> Bool {
        let raw = (userEnv[disableEnvKey] ?? baseEnv[disableEnvKey] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return raw == "1" || raw == "true" || raw == "yes"
    }

    /// Resolves the root directory containing `x86_64-windows/amd_ags_x64.dll`.
    public static func resolveLayerRoot(
        supportDir: URL,
        bundleURL: URL = Bundle.main.bundleURL,
        fileManager: FileManager = .default
    ) -> String? {
        func isValidRoot(_ dir: URL) -> Bool {
            let ags = dir.appendingPathComponent("x86_64-windows/amd_ags_x64.dll").path
            return fileManager.fileExists(atPath: ags)
        }

        let layerRoot = supportDir
            .appendingPathComponent("Layers", isDirectory: true)
            .appendingPathComponent(layerFolderName, isDirectory: true)
        let currentJSON = layerRoot.appendingPathComponent("current.json")
        if let data = try? Data(contentsOf: currentJSON),
           let pointer = try? JSONDecoder().decode(LayerCurrentPointer.self, from: data) {
            let candidate = URL(fileURLWithPath: pointer.path, isDirectory: true)
            if isValidRoot(candidate) {
                return candidate.path
            }
        }

        if let entries = try? fileManager.contentsOfDirectory(
            at: layerRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
                if isValidRoot(entry) {
                    return entry.path
                }
            }
        }

        let bundledCandidates = [
            bundleURL.appendingPathComponent("Contents/Resources/\(layerFolderName)", isDirectory: true),
            URL(fileURLWithPath: "/Applications/Vulmet.app/Contents/Resources/\(layerFolderName)", isDirectory: true),
        ]
        for candidate in bundledCandidates where isValidRoot(candidate) {
            return candidate.path
        }
        return nil
    }

    /// Returns the `WINEDLLPATH` entries required for Wine to resolve builtin `x86_64-windows` shims.
    public static func wineDLLPaths(layerRoot: String) -> [String] {
        let trimmed = layerRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let rootURL = URL(fileURLWithPath: trimmed, isDirectory: true)
        let win64URL = rootURL.appendingPathComponent("x86_64-windows", isDirectory: true)
        return [rootURL.path, win64URL.path]
    }
}

/// Resolves and injects Vulmet's open-source macOS `winemac.drv` input shim
/// (`libvulmet_macdrv_input.dylib`), which recovers relative mouse tracking when macOS pins
/// `CGEventGetLocation` while the cursor is hidden or disassociated.
public enum MacDrvInputShim {
    public static let layerFolderName = "MacDrvInputShim"
    public static let dylibFileName = "libvulmet_macdrv_input.dylib"
    public static let disableEnvKey = "VULMET_DISABLE_MACDRV_INPUT_SHIM"

    private struct LayerCurrentPointer: Decodable {
        let path: String
    }

    public static func isDisabled(baseEnv: [String: String], userEnv: [String: String]) -> Bool {
        let raw = (userEnv[disableEnvKey] ?? baseEnv[disableEnvKey] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return raw == "1" || raw == "true" || raw == "yes"
    }

    /// Resolves the full path to `libvulmet_macdrv_input.dylib`.
    public static func resolveDylibPath(
        supportDir: URL,
        bundleURL: URL = Bundle.main.bundleURL,
        fileManager: FileManager = .default
    ) -> String? {
        func candidateIn(_ dir: URL) -> String? {
            let p = dir.appendingPathComponent(dylibFileName).path
            return fileManager.fileExists(atPath: p) ? p : nil
        }

        let layerRoot = supportDir
            .appendingPathComponent("Layers", isDirectory: true)
            .appendingPathComponent(layerFolderName, isDirectory: true)
        let currentJSON = layerRoot.appendingPathComponent("current.json")
        if let data = try? Data(contentsOf: currentJSON),
           let pointer = try? JSONDecoder().decode(LayerCurrentPointer.self, from: data),
           let hit = candidateIn(URL(fileURLWithPath: pointer.path, isDirectory: true)) {
            return hit
        }

        if let entries = try? fileManager.contentsOfDirectory(
            at: layerRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
                if let hit = candidateIn(entry) {
                    return hit
                }
            }
        }

        let bundledCandidates = [
            bundleURL.appendingPathComponent("Contents/Resources/\(layerFolderName)", isDirectory: true),
            URL(fileURLWithPath: "/Applications/Vulmet.app/Contents/Resources/\(layerFolderName)", isDirectory: true),
        ]
        for candidate in bundledCandidates {
            if let hit = candidateIn(candidate) {
                return hit
            }
        }
        return nil
    }

    /// Merges `dylibPath` into a colon-separated `DYLD_INSERT_LIBRARIES` value without duplicates.
    public static func mergeDYLDInsertLibraries(existing: String?, dylibPath: String) -> String {
        let trimmedTarget = dylibPath.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        if let existing {
            for raw in existing.split(separator: ":") {
                let item = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !item.isEmpty, !parts.contains(item) {
                    parts.append(item)
                }
            }
        }
        if !trimmedTarget.isEmpty, !parts.contains(trimmedTarget) {
            parts.append(trimmedTarget)
        }
        return parts.joined(separator: ":")
    }
}
