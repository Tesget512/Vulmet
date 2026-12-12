import Combine
import SwiftUI

/// Explicit route visibility/activity controller injected by `AppKitRouteDeck` into each mounted
/// route so views hidden via `NSView.isHidden` still receive reliable activation/deactivation
/// notifications (since AppKit `isHidden` toggles do not fire SwiftUI `.onAppear`/`.onDisappear`).
@MainActor
final class RouteActivityController: ObservableObject {
    @Published private(set) var isActive: Bool

    init(isActive: Bool = true) {
        self.isActive = isActive
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
    }
}

private struct RouteActivityEnvironmentKey: EnvironmentKey {
    static let defaultValue: RouteActivityController? = nil
}

extension EnvironmentValues {
    var routeActivity: RouteActivityController? {
        get { self[RouteActivityEnvironmentKey.self] }
        set { self[RouteActivityEnvironmentKey.self] = newValue }
    }
}

extension View {
    /// Invokes `action` whenever the enclosing `AppKitRouteDeck` route transitions between
    /// active (visible) and inactive (hidden).
    func onRouteActiveChange(perform action: @escaping (Bool) -> Void) -> some View {
        modifier(RouteActiveObserverModifier(action: action))
    }
}

private struct RouteActiveObserverModifier: ViewModifier {
    @Environment(\.routeActivity) private var routeActivity
    let action: (Bool) -> Void

    func body(content: Content) -> some View {
        content.onReceive(
            (routeActivity?.$isActive.eraseToAnyPublisher() ?? Empty<Bool, Never>().eraseToAnyPublisher())
                .removeDuplicates()
        ) { isActive in
            action(isActive)
        }
    }
}
