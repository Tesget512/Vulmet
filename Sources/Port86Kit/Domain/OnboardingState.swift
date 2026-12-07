public enum OnboardingState: Equatable, Sendable {
    case loading
    case needsEngine
    case needsContainer
    case ready
    case failed(String)

    public static func derive(
        loading: Bool,
        engineCount: Int,
        containerCount: Int,
        failure: String? = nil
    ) -> OnboardingState {
        if let failure, !failure.isEmpty {
            return .failed(failure)
        }
        if loading {
            return .loading
        }
        if engineCount <= 0 {
            return .needsEngine
        }
        if containerCount <= 0 {
            return .needsContainer
        }
        return .ready
    }

    public static func deriveForColdStart(
        loading: Bool,
        engineCount: Int,
        containerCount: Int,
        hasCachedSnapshot: Bool,
        libraryItemCount: Int,
        hasLocalContainersOnDisk: Bool,
        failure: String? = nil
    ) -> OnboardingState {
        if hasCachedSnapshot || libraryItemCount > 0 || containerCount > 0 || hasLocalContainersOnDisk {
            return .ready
        }
        return derive(
            loading: loading,
            engineCount: engineCount,
            containerCount: containerCount,
            failure: failure
        )
    }
}
