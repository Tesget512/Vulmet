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

public enum LibraryViewMode: String, CaseIterable, Identifiable, Sendable {
    case grid
    case list

    public var id: String { rawValue }
}
