import Foundation
import VulmetKit

/// Store the backend independently so switching away from MangoHud preserves the editor.
@MainActor
final class PerformanceHUDManager: ObservableObject {
    @Published var backend: HUDBackend {
        didSet {
            if backend == .mesa && globalMode == .off { globalMode = .compact }
            persist()
        }
    }
    @Published var globalMode: HUDDisplayMode { didSet { persist() } }
    @Published var corner: HUDCorner { didSet { persist() } }
    @Published var mango: MangoHUDConfiguration { didSet { persist() } }

    init() {
        let settings = HUDGlobalSettingsStore.load()
        backend = settings.backend
        globalMode = settings.mode
        corner = settings.corner
        mango = settings.mango
    }

    private var settings: HUDLaunchSettings {
        HUDLaunchSettings(backend: backend, mode: globalMode, corner: corner, mango: mango)
    }

    private func persist() {
        HUDGlobalSettingsStore.save(settings)
    }

    func effectiveSettings(for override: HUDOverride) -> HUDLaunchSettings {
        settings.resolved(for: override)
    }

    func cycleMode() {
        switch backend {
        case .off: backend = .mangohud
        case .mangohud: backend = .mesa
        case .mesa: backend = .off
        }
    }

    func cycleCorner() {
        if backend == .mangohud {
            let positions = MangoHUDPosition.allCases
            if let index = positions.firstIndex(of: mango.position) {
                mango.position = positions[(index + 1) % positions.count]
            }
        } else {
            corner = corner.nextCorner
        }
    }
}
