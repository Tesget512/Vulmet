import Combine
import Foundation

/// Explicit route visibility/activity controller injected by `AppKitRouteDeck` into each mounted
/// route so views hidden via `NSView.isHidden` receive reliable activation/deactivation events
/// without replaying the current value on every SwiftUI `body` re-evaluation.
@MainActor
public final class RouteActivityController {
    /// Shared inert publisher used when a view is not hosted inside an `AppKitRouteDeck`.
    public static let inertTransitions = PassthroughSubject<Bool, Never>()

    /// Current active state of this route.
    public private(set) var isActive: Bool

    /// Stable, non-replaying transition publisher. Emits only when `isActive` genuinely changes.
    public let transitions = PassthroughSubject<Bool, Never>()

    public init(isActive: Bool = true) {
        self.isActive = isActive
    }

    /// Transitions `isActive` to `active` and emits on `transitions` iff the state changed.
    @discardableResult
    public func setActive(_ active: Bool) -> Bool {
        guard isActive != active else { return false }
        isActive = active
        transitions.send(active)
        return true
    }
}
