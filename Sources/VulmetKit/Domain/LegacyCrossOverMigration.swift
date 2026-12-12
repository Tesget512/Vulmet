import Foundation

/// Pure-Swift helpers that preserve user data when upgrading from older Vulmet builds
/// that supported commercial CrossOver.app bottles or read-only CrossOver.app engines.
public struct LegacyLibraryItemMigrationResult: Equatable, Sendable {
    public let legacyCrossOverBottleName: String?
    public let sanitizedWineRoot: String
    public let sanitizedContainerID: String
    public let didSanitize: Bool

    public init(
        legacyCrossOverBottleName: String?,
        sanitizedWineRoot: String,
        sanitizedContainerID: String,
        didSanitize: Bool
    ) {
        self.legacyCrossOverBottleName = legacyCrossOverBottleName
        self.sanitizedWineRoot = sanitizedWineRoot
        self.sanitizedContainerID = sanitizedContainerID
        self.didSanitize = didSanitize
    }
}

public enum LegacyCrossOverMigration {
    public static let legacyCrossOverRunnerModeRaw = "CrossOver Bottle"
    public static let legacyCrossOverContainerPrefix = "crossover:"

    /// Returns true if `path` points inside commercial CrossOver.app or CrossOver Bottles.
    public static func isProtectedCrossOverPath(_ path: String?) -> Bool {
        guard let raw = path?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        if WineEngineCatalog.isCrossOverBundlePath(raw) {
            return true
        }
        let normalized = URL(fileURLWithPath: raw).standardizedFileURL.path.lowercased()
        return normalized.contains("/library/application support/crossover/bottles")
    }

    /// Normalizes a decoded `library.json` item without ever throwing on removed CrossOver enum cases.
    ///
    /// - Legacy `"CrossOver Bottle"` entries (or `"crossover:<name>"` container IDs without a standalone
    ///   `winePrefix`) are preserved with `legacyCrossOverBottleName` so the user can rebind them to a
    ///   standalone Wine container or remove them manually.
    /// - Any `wineRoot` pointing inside `CrossOver.app` is cleared to `""` (inherit container/global engine).
    public static func migrateLibraryItemFields(
        rawRunnerMode: String?,
        selectedBottle: String?,
        persistedLegacyBottleName: String?,
        containerID: String,
        winePrefix: String,
        wineRoot: String
    ) -> LegacyLibraryItemMigrationResult {
        let trimmedPrefix = winePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBottle = selectedBottle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedPersistedLegacy = persistedLegacyBottleName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedMode = rawRunnerMode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedContainerID = containerID.trimmingCharacters(in: .whitespacesAndNewlines)

        var didSanitize = false
        var sanitizedWineRoot = wineRoot
        if isProtectedCrossOverPath(wineRoot) {
            sanitizedWineRoot = ""
            didSanitize = true
        }

        let hasLegacyRunnerMode = trimmedMode.caseInsensitiveCompare(legacyCrossOverRunnerModeRaw) == .orderedSame
            || trimmedMode.lowercased() == "crossover"
        let hasLegacyContainerPrefix = trimmedContainerID.lowercased().hasPrefix(legacyCrossOverContainerPrefix)

        let isLegacyCrossOverItem: Bool
        if !trimmedPrefix.isEmpty && !isProtectedCrossOverPath(trimmedPrefix) {
            // Item already bound to a valid standalone Wine prefix.
            isLegacyCrossOverItem = false
        } else {
            isLegacyCrossOverItem = !trimmedPersistedLegacy.isEmpty
                || hasLegacyRunnerMode
                || hasLegacyContainerPrefix
                || !trimmedBottle.isEmpty
                || isProtectedCrossOverPath(trimmedPrefix)
        }

        let resolvedLegacyBottleName: String?
        if isLegacyCrossOverItem {
            if !trimmedPersistedLegacy.isEmpty {
                resolvedLegacyBottleName = trimmedPersistedLegacy
            } else if !trimmedBottle.isEmpty {
                resolvedLegacyBottleName = trimmedBottle
            } else if hasLegacyContainerPrefix {
                let suffix = String(trimmedContainerID.dropFirst(legacyCrossOverContainerPrefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                resolvedLegacyBottleName = suffix.isEmpty ? "CrossOver" : suffix
            } else {
                resolvedLegacyBottleName = "CrossOver"
            }
            if trimmedPersistedLegacy.isEmpty || hasLegacyRunnerMode || hasLegacyContainerPrefix {
                didSanitize = true
            }
        } else {
            resolvedLegacyBottleName = nil
        }

        var sanitizedContainerID = trimmedContainerID
        if !trimmedPrefix.isEmpty && !isProtectedCrossOverPath(trimmedPrefix) {
            if sanitizedContainerID.isEmpty || hasLegacyContainerPrefix {
                sanitizedContainerID = ContainerID.wine(trimmedPrefix).rawValue
                didSanitize = true
            }
        } else if hasLegacyContainerPrefix {
            sanitizedContainerID = ""
            didSanitize = true
        }

        return LegacyLibraryItemMigrationResult(
            legacyCrossOverBottleName: resolvedLegacyBottleName,
            sanitizedWineRoot: sanitizedWineRoot,
            sanitizedContainerID: sanitizedContainerID,
            didSanitize: didSanitize
        )
    }
}
