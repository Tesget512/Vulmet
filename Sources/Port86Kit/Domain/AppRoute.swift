import Foundation

public enum AppRoute: String, CaseIterable, Identifiable, Sendable {
    case library
    case containers
    case settings

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .library: "square.grid.2x2"
        case .containers: "shippingbox"
        case .settings: "gearshape"
        }
    }
}

public enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case general
    case engines
    case layers
    case cache
    case diagnostics

    public var id: String { rawValue }
}

/// Tracks the active route and the set of lazily-mounted routes that stay alive across switches.
public struct RouteMountState<Route: Hashable & Sendable>: Equatable, Sendable {
    public private(set) var activeRoute: Route
    public private(set) var mountedRoutes: Set<Route>

    public init(initialRoute: Route) {
        self.activeRoute = initialRoute
        self.mountedRoutes = [initialRoute]
    }

    /// Switches the active route and mounts it on first visit.
    /// - Returns: `true` if `route` was mounted for the first time (cold visit), `false` if already mounted (warm visit).
    @discardableResult
    public mutating func select(_ route: Route) -> Bool {
        activeRoute = route
        return mountedRoutes.insert(route).inserted
    }

    public func isMounted(_ route: Route) -> Bool {
        mountedRoutes.contains(route)
    }

    public func isActive(_ route: Route) -> Bool {
        activeRoute == route
    }

    public var mountedCount: Int {
        mountedRoutes.count
    }

    public mutating func evictInactiveRoutes() {
        mountedRoutes = [activeRoute]
    }
}

public enum LibraryViewMode: String, CaseIterable, Identifiable, Sendable {
    case grid
    case list

    public var id: String { rawValue }
}
