import Foundation
import VulmetKit

/// Lightweight Vulkan HUD preferences manager backed by official upstream Mesa
/// `VK_LAYER_MESA_overlay` (configured at launch via `VK_INSTANCE_LAYERS` and
/// `VK_LAYER_MESA_OVERLAY_CONFIG` with zero runtime overhead when `.off`).
@MainActor
final class PerformanceHUDManager: ObservableObject {
    @Published var globalMode: HUDDisplayMode {
        didSet {
            HUDGlobalSettingsStore.save(mode: globalMode, corner: corner)
        }
    }

    @Published var corner: HUDCorner {
        didSet {
            HUDGlobalSettingsStore.save(mode: globalMode, corner: corner)
        }
    }

    init() {
        self.globalMode = HUDGlobalSettingsStore.loadMode()
        self.corner = HUDGlobalSettingsStore.loadCorner()
    }

    func effectiveMode(for override: HUDOverride) -> HUDDisplayMode {
        override.resolved(global: globalMode)
    }

    func cycleMode() {
        globalMode = globalMode.nextMode
    }

    func cycleCorner() {
        corner = corner.nextCorner
    }
}
