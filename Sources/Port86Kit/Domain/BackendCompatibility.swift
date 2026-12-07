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

        if containerKind == .crossover {
            return BackendResolution(
                requested: requested,
                effective: .wine,
                allowed: [.wine],
                warning: requested == .wine
                    ? nil
                    : "CrossOver containers keep their bottle backend."
            )
        }

        var allowed: [GraphicsBackendKind] = []
        if installedLayers.contains(GraphicsBackendKind.accelvk.rawValue) {
            allowed.append(.accelvk)
        }
        if d3dMetalAvailable || installedLayers.contains(GraphicsBackendKind.d3dmetal.rawValue) {
            allowed.append(.d3dmetal)
        }
        allowed.append(.wine)
        if installedLayers.contains(GraphicsBackendKind.dxvk.rawValue) {
            allowed.append(.dxvk)
        }
        if installedLayers.contains(GraphicsBackendKind.dxmt.rawValue) {
            allowed.append(.dxmt)
        }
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
        } else {
            fallback = .wine
        }
        return BackendResolution(
            requested: requested,
            effective: fallback,
            allowed: allowed,
            warning: "The selected translation layer is not installed for this Wine container."
        )
    }
}
