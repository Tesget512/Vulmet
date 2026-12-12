import Foundation

public enum DefaultEngineConfigError: LocalizedError, Equatable {
    case protectedCrossOverBundle
    case invalidWineRoot(String)

    public var errorDescription: String? {
        switch self {
        case .protectedCrossOverBundle:
            return "CrossOver commercial bundle cannot be set as a standalone Wine engine."
        case .invalidWineRoot(let path):
            return "Invalid standalone Wine engine directory: \(path)"
        }
    }
}

/// Pure-Swift persistence for the default standalone Wine engine root.
/// Reads and atomically writes `supportDir/config.json` (preserving unrelated keys)
/// while staying schema-compatible with legacy `default-engine.json`.
public enum DefaultEngineConfigStore {
    public static let configFileName = "config.json"
    public static let legacyFileName = "default-engine.json"
    public static let wineRootKey = "wine_root"
    public static let updatedAtKey = "updated_at"

    public static func configURL(supportDir: URL) -> URL {
        supportDir.appendingPathComponent(configFileName)
    }

    public static func legacyURL(supportDir: URL) -> URL {
        supportDir.appendingPathComponent(legacyFileName)
    }

    public static func readDefaultWineRoot(supportDir: URL) -> String? {
        if let fromConfig = readWineRoot(from: configURL(supportDir: supportDir)) {
            return fromConfig
        }
        return readWineRoot(from: legacyURL(supportDir: supportDir))
    }

    @discardableResult
    public static func writeDefaultWineRoot(
        _ wineRoot: String?,
        supportDir: URL,
        validateExecutable: Bool = true
    ) throws -> String? {
        let fm = FileManager.default
        try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)

        let trimmed = wineRoot?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalizedRoot: String?

        if trimmed.isEmpty {
            normalizedRoot = nil
        } else {
            let stdURL = URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL
            let stdPath = stdURL.path
            if WineEngineCatalog.isCrossOverBundlePath(stdPath) {
                throw DefaultEngineConfigError.protectedCrossOverBundle
            }
            if validateExecutable && !hasValidWineBinary(in: stdURL) {
                throw DefaultEngineConfigError.invalidWineRoot(stdPath)
            }
            normalizedRoot = stdPath
        }

        let now = Int(Date().timeIntervalSince1970)

        // Preserve existing unrelated fields in config.json.
        let cfgURL = configURL(supportDir: supportDir)
        var cfgDict: [String: Any] = [:]
        if let existingData = try? Data(contentsOf: cfgURL),
           let existingObj = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] {
            cfgDict = existingObj
        }
        if let normalizedRoot {
            cfgDict[wineRootKey] = normalizedRoot
        } else {
            cfgDict.removeValue(forKey: wineRootKey)
        }
        cfgDict[updatedAtKey] = now
        let cfgData = try JSONSerialization.data(withJSONObject: cfgDict, options: [.prettyPrinted, .sortedKeys])
        var cfgPayload = cfgData
        cfgPayload.append(0x0A)
        try cfgPayload.write(to: cfgURL, options: .atomic)

        // Keep legacy default-engine.json synchronized for backward compatibility.
        let legURL = legacyURL(supportDir: supportDir)
        if let normalizedRoot {
            let legDict: [String: Any] = [
                wineRootKey: normalizedRoot,
                updatedAtKey: now,
            ]
            let legData = try JSONSerialization.data(withJSONObject: legDict, options: [.prettyPrinted, .sortedKeys])
            var legPayload = legData
            legPayload.append(0x0A)
            try legPayload.write(to: legURL, options: .atomic)
        } else if fm.fileExists(atPath: legURL.path) {
            try? fm.removeItem(at: legURL)
        }

        return normalizedRoot
    }

    public static func hasValidWineBinary(in wineRoot: URL) -> Bool {
        let fm = FileManager.default
        for candidate in ["bin/wine", "bin/wine64", "bin/wineloader"] {
            if fm.isExecutableFile(atPath: wineRoot.appendingPathComponent(candidate).path) {
                return true
            }
        }
        return false
    }

    private static func readWineRoot(from fileURL: URL) -> String? {
        guard let data = try? Data(contentsOf: fileURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj[wineRootKey] as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let stdPath = URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL.path
        guard !WineEngineCatalog.isCrossOverBundlePath(stdPath) else {
            return nil
        }
        return stdPath
    }
}
