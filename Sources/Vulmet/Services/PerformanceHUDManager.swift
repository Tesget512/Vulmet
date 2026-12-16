import Foundation
import VulmetKit

/// Store the backend independently so switching away from MangoHud preserves the editor.
@MainActor
final class PerformanceHUDManager: ObservableObject {
    private var lastActiveBackend: HUDBackend

    @Published var backend: HUDBackend {
        didSet {
            if backend != .off { lastActiveBackend = backend }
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
        lastActiveBackend = settings.backend == .off ? .mangohud : settings.backend
        globalMode = settings.mode
        corner = settings.corner
        mango = settings.mango
        syncManagedConfigFile()
    }

    /// Top-level live visibility toggle in Settings. Turning this off writes `no_display=1`
    /// to Vulmet's managed `MangoHud.conf` so running AccelVK games hide immediately.
    var isOverlayVisible: Bool {
        get { backend != .off }
        set {
            if newValue {
                let target = lastActiveBackend == .off ? .mangohud : lastActiveBackend
                if target == .mangohud && mango.startHidden {
                    mango.startHidden = false
                }
                if backend != target {
                    backend = target
                } else {
                    syncManagedConfigFile()
                }
            } else if backend != .off {
                lastActiveBackend = backend
                backend = .off
            }
        }
    }

    /// Active backend chosen for editing (remains `.mangohud` or `.mesa` while hidden so
    /// the Settings editor and live preview stay accessible when toggling visibility).
    var selectedBackend: HUDBackend {
        get { backend == .off ? lastActiveBackend : backend }
        set {
            let resolved = newValue == .off ? .mangohud : newValue
            lastActiveBackend = resolved
            if backend != .off {
                backend = resolved
            } else {
                syncManagedConfigFile()
            }
        }
    }

    private var settings: HUDLaunchSettings {
        HUDLaunchSettings(
            backend: backend,
            mode: globalMode,
            corner: corner,
            mango: mango,
            useManagedConfigFile: true
        )
    }

    private func persist() {
        HUDGlobalSettingsStore.save(settings)
        syncManagedConfigFile()
    }

    func syncManagedConfigFile() {
        do {
            _ = try HUDLayerEnvironment.writeManagedConfigFile(settings)
        } catch {
            NSLog("Vulmet HUD: failed to sync managed MangoHud.conf: %@", error.localizedDescription)
        }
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
