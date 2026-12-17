import Foundation

public enum ProductProvider: String, Codable, CaseIterable, Equatable, Sendable {
    case manual
    case steam
}

public enum ProductKind: String, Codable, CaseIterable, Equatable, Sendable {
    case application
    case game
    case launcher
}

public enum ProductID {
    public static var steamClient: String { "steam:client" }

    public static func steamGame(_ appID: String) -> String {
        "steam:\(appID)"
    }

    public static func manual(path: String) -> String {
        "manual:\(path)"
    }

    /// Strict classification: returns `true` only for the Steam Client launcher itself,
    /// never for synced Steam games whose `exePath` points to `steam.exe`.
    public static func isManagedSteamClient(
        provider: ProductProvider,
        productKind: ProductKind,
        productID: String
    ) -> Bool {
        provider == .steam && (productKind == .launcher || productID == steamClient)
    }

    /// Strict classification: returns `true` for a synced Steam game (not the Steam client launcher).
    public static func isSyncedSteamGame(
        provider: ProductProvider,
        productKind: ProductKind,
        productID: String,
        steamAppID: String
    ) -> Bool {
        guard provider == .steam,
              productKind == .game,
              productID != steamClient else {
            return false
        }
        let trimmed = steamAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.allSatisfy(\.isNumber)
    }
}

public struct ContainerID: RawRepresentable, Codable, Hashable, Identifiable, Sendable {
    public let rawValue: String
    public var id: String { rawValue }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static func wine(_ path: String) -> ContainerID {
        ContainerID(rawValue: "wine:\(path)")
    }
}

public enum GraphicsBackendKind: String, Codable, CaseIterable, Sendable {
    case accelvk
    case nvidiaNVK = "nvidia-nvk"
    case d3dmetal
    case dxvk
    case dxmt
    case wine

    /// True for Metal-presented fallback backends eligible for macOS's native Metal HUD (`MTL_HUD_ENABLED=1`).
    /// Strictly false for native Mesa Vulkan backends (`accelvk` uses MangoHud/Mesa Overlay; `nvidiaNVK` uses `WINE_NVK_HUD`).
    public var supportsMetalHUD: Bool {
        switch self {
        case .d3dmetal, .dxmt, .dxvk, .wine:
            return true
        case .accelvk, .nvidiaNVK:
            return false
        }
    }
}

public struct ContainerRecord: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case wine
    }

    public let id: ContainerID
    public let name: String
    public let path: String
    public let kind: Kind
    public let ready: Bool
    public let backend: GraphicsBackendKind

    public init(
        id: ContainerID,
        name: String,
        path: String,
        kind: Kind,
        ready: Bool,
        backend: GraphicsBackendKind
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.kind = kind
        self.ready = ready
        self.backend = backend
    }
}
