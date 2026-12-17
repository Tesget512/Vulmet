public struct BackendResolution: Equatable, Sendable {
    public let requested: GraphicsBackendKind
    public let effective: GraphicsBackendKind
    public let allowed: [GraphicsBackendKind]
    public let warning: String?

    public init(
        requested: GraphicsBackendKind,
        effective: GraphicsBackendKind,
        allowed: [GraphicsBackendKind],
        warning: String?
    ) {
        self.requested = requested
        self.effective = effective
        self.allowed = allowed
        self.warning = warning
    }
}

public enum BackendCompatibility {
    public static func resolve(
        containerKind: ContainerRecord.Kind,
        requested rawRequested: String,
        installedLayers: Set<String>
    ) -> BackendResolution {
        resolve(
            containerKind: containerKind,
            requested: rawRequested,
            installedLayers: installedLayers,
            d3dMetalAvailable: true
        )
    }

    public static func resolve(
        containerKind: ContainerRecord.Kind,
        requested rawRequested: String,
        installedLayers: Set<String>,
        d3dMetalAvailable: Bool
    ) -> BackendResolution {
        let requested = GraphicsBackendKind(rawValue: rawRequested) ?? .d3dmetal

        var allowed: [GraphicsBackendKind] = []
        if installedLayers.contains(GraphicsBackendKind.accelvk.rawValue) {
            allowed.append(.accelvk)
        }
        if installedLayers.contains(GraphicsBackendKind.nvidiaNVK.rawValue) {
            allowed.append(.nvidiaNVK)
        }
        if d3dMetalAvailable || installedLayers.contains(GraphicsBackendKind.d3dmetal.rawValue) {
            allowed.append(.d3dmetal)
        }
        allowed.append(.wine)
        // Legacy `.dxvk` (DXVK-macOS) and `.dxmt` are excluded from active selection because
        // pure-PE DLLs cannot be isolated via WINEDLLPATH on x86_64 macOS Wine; saved entries
        // decode tolerantly and fall back automatically to an active backend below.
        if allowed.contains(requested) {
            return BackendResolution(
                requested: requested,
                effective: requested,
                allowed: allowed,
                warning: nil
            )
        }
        let fallback: GraphicsBackendKind
        if allowed.contains(.d3dmetal) {
            fallback = .d3dmetal
        } else if allowed.contains(.accelvk) {
            fallback = .accelvk
        } else if allowed.contains(.nvidiaNVK) {
            fallback = .nvidiaNVK
        } else {
            fallback = .wine
        }
        let warning: String
        if requested == .dxvk || requested == .dxmt {
            warning = "Legacy \(requested.rawValue.uppercased()) backend is retired for direct Wine launches; falling back to \(fallback.rawValue)."
        } else {
            warning = "The selected translation layer is not installed for this Wine container."
        }
        return BackendResolution(
            requested: requested,
            effective: fallback,
            allowed: allowed,
            warning: warning
        )
    }
}
