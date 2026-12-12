import Combine
import VulmetKit
import SwiftUI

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
    ///
    /// Backed by a stable non-replaying `PassthroughSubject`, so SwiftUI `body` re-evaluations
    /// never re-trigger `action` with the current value.
    func onRouteActiveChange(perform action: @escaping (Bool) -> Void) -> some View {
        modifier(RouteActiveObserverModifier(action: action))
    }
}

private struct RouteActiveObserverModifier: ViewModifier {
    @Environment(\.routeActivity) private var routeActivity
    let action: (Bool) -> Void

    func body(content: Content) -> some View {
        let publisher = routeActivity?.transitions ?? RouteActivityController.inertTransitions
        content.onReceive(publisher, perform: action)
    }
}
