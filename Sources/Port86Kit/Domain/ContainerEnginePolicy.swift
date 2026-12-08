import Foundation

/// Identifies which tier supplied the resolved Wine engine root.
public enum EngineResolutionSource: String, Codable, Equatable, Sendable {
    case itemOverride
    case containerPinned
    case globalDefault

    public var itemLabelZH: String {
        switch self {
        case .itemOverride: return "单独覆写"
        case .containerPinned: return "跟随容器"
        case .globalDefault: return "跟随全局默认"
        }
    }

    public var itemLabelEN: String {
        switch self {
        case .itemOverride: return "Item Override"
        case .containerPinned: return "Follow Container"
        case .globalDefault: return "Global Default"
        }
    }

    public var containerLabelZH: String {
        switch self {
        case .itemOverride: return "单独覆写"
        case .containerPinned: return "容器固定"
        case .globalDefault: return "跟随全局默认"
        }
    }

    public var containerLabelEN: String {
        switch self {
        case .itemOverride: return "Item Override"
        case .containerPinned: return "Pinned"
        case .globalDefault: return "Follow Global Default"
        }
    }
}

/// Output of resolving the three-tier Wine engine inheritance chain.
public struct EngineResolution: Equatable, Sendable {
    public let wineRoot: String
    public let source: EngineResolutionSource

    public init(wineRoot: String, source: EngineResolutionSource) {
        self.wineRoot = wineRoot
        self.source = source
    }
}

/// Parsed engine configuration stored in a container's `.port86-prefix.json`.
public struct ContainerEngineSlotConfig: Equatable, Sendable {
    public let followGlobalEngine: Bool
    public let pinnedWineRoot: String?
    public let lastBootedWineRoot: String?

    public init(
        followGlobalEngine: Bool,
        pinnedWineRoot: String?,
        lastBootedWineRoot: String?
    ) {
        self.followGlobalEngine = followGlobalEngine
        self.pinnedWineRoot = pinnedWineRoot
        self.lastBootedWineRoot = lastBootedWineRoot
    }

    /// Parses `.port86-prefix.json` fields with backward compatibility for legacy files
    /// that only persisted `wine_root`.
    public static func parse(metadata: [String: Any]) -> ContainerEngineSlotConfig {
        let rawWineRoot = ContainerEnginePolicy.normalizeWineRoot(metadata[ContainerEnginePolicy.wineRootKey] as? String)
        let explicitFollow: Bool?
        if let boolVal = metadata[ContainerEnginePolicy.followGlobalEngineKey] as? Bool {
            explicitFollow = boolVal
        } else if let numVal = metadata[ContainerEnginePolicy.followGlobalEngineKey] as? NSNumber {
            explicitFollow = numVal.boolValue
        } else {
            explicitFollow = nil
        }

        // Legacy containers with only a non-empty `wine_root` are treated as pinned until migrated.
        let followGlobal = explicitFollow ?? rawWineRoot.isEmpty
        let pinnedRoot: String? = rawWineRoot.isEmpty ? nil : rawWineRoot

        let rawLastBooted = ContainerEnginePolicy.normalizeWineRoot(
            metadata[ContainerEnginePolicy.lastBootedWineRootKey] as? String
        )
        let lastBooted: String?
        if !rawLastBooted.isEmpty {
            lastBooted = rawLastBooted
        } else if !rawWineRoot.isEmpty {
            // Preserve the legacy wine_root as the last-booted engine baseline so switching engines
            // later triggers `wineboot -u` cleanly without unnecessary reboots when unchanged.
            lastBooted = rawWineRoot
        } else {
            lastBooted = nil
        }

        return ContainerEngineSlotConfig(
            followGlobalEngine: followGlobal,
            pinnedWineRoot: pinnedRoot,
            lastBootedWineRoot: lastBooted
        )
    }
}

/// Single source of truth for three-tier Wine engine inheritance:
/// 1. Global default engine (`default-engine.json` / `config.json`)
/// 2. Container slot engine (`.port86-prefix.json`: follow global vs pinned)
/// 3. Per-item engine (`LibraryItem.wineRoot`: `""` follows container, non-empty overrides)
public enum ContainerEnginePolicy {
    public static let followGlobalEngineKey = "follow_global_engine"
    public static let wineRootKey = "wine_root"
    public static let lastBootedWineRootKey = "last_booted_wine_root"

    public static func normalizeWineRoot(_ raw: String?) -> String {
        guard let raw else { return "" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "auto" else { return "" }
        return URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL.path
    }

    public static func resolveEffectiveWineRoot(
        itemWineRoot: String?,
        containerWineRoot: String?,
        containerFollowsGlobal: Bool,
        globalDefaultWineRoot: String?
    ) -> EngineResolution {
        let itemRoot = normalizeWineRoot(itemWineRoot)
        if !itemRoot.isEmpty {
            return EngineResolution(wineRoot: itemRoot, source: .itemOverride)
        }

        let containerRoot = normalizeWineRoot(containerWineRoot)
        if !containerFollowsGlobal && !containerRoot.isEmpty {
            return EngineResolution(wineRoot: containerRoot, source: .containerPinned)
        }

        let globalRoot = normalizeWineRoot(globalDefaultWineRoot)
        if !globalRoot.isEmpty {
            return EngineResolution(wineRoot: globalRoot, source: .globalDefault)
        }

        if !containerRoot.isEmpty {
            return EngineResolution(wineRoot: containerRoot, source: .containerPinned)
        }

        return EngineResolution(wineRoot: "", source: .globalDefault)
    }

    /// Returns true when the container previously booted with a different Wine engine path
    /// than the effective engine about to run, requiring a `wineserver -k` + `wineboot -u`
    /// prefix DLL refresh while keeping `drive_c`, installed apps, saves, fonts, and registry intact.
    public static func needsWinebootUpdate(
        lastBootedWineRoot: String?,
        effectiveWineRoot: String
    ) -> Bool {
        let effective = normalizeWineRoot(effectiveWineRoot)
        guard !effective.isEmpty else { return false }
        let lastBooted = normalizeWineRoot(lastBootedWineRoot)
        guard !lastBooted.isEmpty else { return false }
        return lastBooted != effective
    }

    /// Builds `.port86-prefix.json` metadata fields for persisting a container slot's engine policy.
    public static func metadataFields(
        followGlobal: Bool,
        pinnedWineRoot: String?,
        lastBootedWineRoot: String?
    ) -> [String: Any] {
        var fields: [String: Any] = [
            followGlobalEngineKey: followGlobal,
        ]
        if followGlobal {
            fields[wineRootKey] = ""
        } else {
            let normPinned = normalizeWineRoot(pinnedWineRoot)
            fields[wineRootKey] = normPinned
        }
        if let lastBooted = lastBootedWineRoot {
            let normLast = normalizeWineRoot(lastBooted)
            if !normLast.isEmpty {
                fields[lastBootedWineRootKey] = normLast
            }
        }
        return fields
    }
}

/// Plans one-click migration of legacy hardcoded container and library item `wineRoot` entries
/// to the three-tier inheritance model while skipping read-only CrossOver bottles and items.
public enum EngineMigrationPlanner {
    public struct ContainerRecord: Equatable, Sendable {
        public let path: String
        public let name: String
        public let followGlobalEngine: Bool
        public let wineRoot: String?
        public let lastBootedWineRoot: String?
        public let isCrossOver: Bool

        public init(
            path: String,
            name: String,
            followGlobalEngine: Bool,
            wineRoot: String?,
            lastBootedWineRoot: String? = nil,
            isCrossOver: Bool = false
        ) {
            self.path = path
            self.name = name
            self.followGlobalEngine = followGlobalEngine
            self.wineRoot = wineRoot
            self.lastBootedWineRoot = lastBootedWineRoot
            self.isCrossOver = isCrossOver
        }
    }

    public struct ItemRecord: Equatable, Sendable {
        public let id: UUID
        public let title: String
        public let wineRoot: String
        public let winePrefix: String
        public let isCrossOver: Bool

        public init(
            id: UUID,
            title: String,
            wineRoot: String,
            winePrefix: String,
            isCrossOver: Bool = false
        ) {
            self.id = id
            self.title = title
            self.wineRoot = wineRoot
            self.winePrefix = winePrefix
            self.isCrossOver = isCrossOver
        }
    }

    public struct MigrationPlan: Equatable, Sendable {
        public let containersToFollowGlobal: [ContainerRecord]
        public let itemsToInheritContainer: [ItemRecord]

        public init(
            containersToFollowGlobal: [ContainerRecord],
            itemsToInheritContainer: [ItemRecord]
        ) {
            self.containersToFollowGlobal = containersToFollowGlobal
            self.itemsToInheritContainer = itemsToInheritContainer
        }

        public var hasPendingChanges: Bool {
            !containersToFollowGlobal.isEmpty || !itemsToInheritContainer.isEmpty
        }

        public var totalAffectedCount: Int {
            containersToFollowGlobal.count + itemsToInheritContainer.count
        }
    }

    public static func plan(
        containers: [ContainerRecord],
        items: [ItemRecord]
    ) -> MigrationPlan {
        let managedContainers = containers.filter { !$0.isCrossOver && !isCrossOverPath($0.path) }
        let managedPrefixPaths = Set(managedContainers.map { normalizePath($0.path) })

        let containersToMigrate = managedContainers.filter { container in
            !container.followGlobalEngine
        }

        let itemsToMigrate = items.filter { item in
            guard !item.isCrossOver else { return false }
            let trimmedPrefix = item.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPrefix.isEmpty, !isCrossOverPath(trimmedPrefix) else { return false }
            let normPrefix = normalizePath(trimmedPrefix)
            guard managedPrefixPaths.isEmpty || managedPrefixPaths.contains(normPrefix) else { return false }
            let normRoot = ContainerEnginePolicy.normalizeWineRoot(item.wineRoot)
            guard !normRoot.isEmpty else { return false }
            return true
        }

        return MigrationPlan(
            containersToFollowGlobal: containersToMigrate,
            itemsToInheritContainer: itemsToMigrate
        )
    }

    /// Returns hardcoded items belonging to a single container so they can be normalized
    /// to inherit their container slot's engine (`wineRoot = ""`).
    public static func hardcodedItems(
        inContainerPath prefixPath: String,
        items: [ItemRecord]
    ) -> [ItemRecord] {
        let targetPrefix = normalizePath(prefixPath)
        guard !targetPrefix.isEmpty, !isCrossOverPath(targetPrefix) else { return [] }
        return items.filter { item in
            guard !item.isCrossOver else { return false }
            let itemPrefix = normalizePath(item.winePrefix)
            guard itemPrefix == targetPrefix else { return false }
            return !ContainerEnginePolicy.normalizeWineRoot(item.wineRoot).isEmpty
        }
    }

    private static func normalizePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL.path
    }

    private static func isCrossOverPath(_ path: String) -> Bool {
        let normalized = normalizePath(path)
        return normalized.contains("/Applications/CrossOver.app")
            || normalized.contains("/Library/Application Support/CrossOver/Bottles")
    }
}
