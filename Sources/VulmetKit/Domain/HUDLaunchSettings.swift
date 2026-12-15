import Foundation

/// One snapshot shared by direct launches, shortcuts, environment previews and CLI.
/// Old compact/detailed overrides explicitly select Mesa, even on a MangoHud global default.
public struct HUDLaunchSettings: Equatable, Sendable {
    public var backend: HUDBackend
    public var mode: HUDDisplayMode
    public var corner: HUDCorner
    public var mango: MangoHUDConfiguration

    public init(backend: HUDBackend, mode: HUDDisplayMode = .compact, corner: HUDCorner = .topLeft,
                mango: MangoHUDConfiguration = .init()) {
        self.backend = backend
        self.mode = mode
        self.corner = corner
        self.mango = mango
    }

    public func resolved(for override: HUDOverride) -> Self {
        switch override {
        case .inherit: return self
        case .off: return Self(backend: .off, mode: .off)
        case .compact, .detailed:
            return Self(backend: .mesa, mode: override.resolved(global: mode), corner: corner)
        case .mangoMinimal: return selecting(.minimal)
        case .mangoHorizontal: return selecting(.horizontal)
        case .mangoDetailed: return selecting(.detailed)
        case .mangoCustom: return selecting(.custom)
        }
    }

    public func selecting(_ preset: MangoHUDPreset) -> Self {
        let config = preset == .custom ? mango : MangoHUDConfiguration(preset: preset)
        return Self(backend: .mangohud, mango: config)
    }
}

extension HUDGlobalSettingsStore {
    public static func load(from defaults: UserDefaults = .standard) -> HUDLaunchSettings {
        let mode = loadMode(from: defaults)
        let backend = defaults.string(forKey: VulmetDefaults.Keys.hudBackend).flatMap(HUDBackend.init)
            ?? (mode == .off ? .off : .mesa)
        var config = MangoHUDConfiguration()
        if let data = defaults.data(forKey: VulmetDefaults.Keys.mangoHUD) {
            do { config = try JSONDecoder().decode(MangoHUDConfiguration.self, from: data) }
            catch { NSLog("Invalid MangoHud preferences; using defaults: %@", error.localizedDescription) }
        }
        return HUDLaunchSettings(backend: backend, mode: mode, corner: loadCorner(from: defaults), mango: config)
    }

    public static func save(_ settings: HUDLaunchSettings, to defaults: UserDefaults = .standard) {
        save(mode: settings.mode, corner: settings.corner, to: defaults)
        defaults.set(settings.backend.rawValue, forKey: VulmetDefaults.Keys.hudBackend)
        do {
            defaults.set(try JSONEncoder().encode(settings.mango), forKey: VulmetDefaults.Keys.mangoHUD)
        } catch {
            NSLog("Cannot save MangoHud preferences: %@", error.localizedDescription)
        }
    }
}

/// A loader list is ordered: retain the caller's search order and add each
/// provider once. Never round-trip paths with spaces through shell quoting.
public enum HUDLayerEnvironment {
    public static let listKeys: Set<String> = ["VK_ADD_LAYER_PATH", "VK_INSTANCE_LAYERS"]

    public static func merge(_ values: String?...) -> String? {
        var seen = Set<Substring>()
        let parts = values.compactMap { $0 }.flatMap { $0.split(separator: ":") }
            .filter { seen.insert($0).inserted }
        return parts.isEmpty ? nil : parts.joined(separator: ":")
    }

    static func apply(_ settings: HUDLaunchSettings, accelVKDir: String?, to env: inout [String: String],
                      component: MangoHUDComponent = .init()) {
        switch settings.backend {
        case .off: return
        case .mesa:
            MesaOverlayHUDBuilder.applyEnvironment(
                mode: settings.mode == .off ? .compact : settings.mode, corner: settings.corner,
                accelVKDir: accelVKDir, to: &env, userEnv: env
            )
        case .mangohud:
            let status = component.status()
            guard let directory = status.directory else {
                // Requesting a nonexistent explicit layer can abort vkCreateInstance.
                NSLog("No valid MangoHud component; launching without managed HUD")
                return
            }
            if status.invalidOverride { NSLog("Invalid MangoHud override; using bundled component") }
            env["VK_ADD_LAYER_PATH"] = merge(env["VK_ADD_LAYER_PATH"],
                MesaOverlayHUDBuilder.resolveLayerManifestDirectory(accelVKDir: accelVKDir), directory)
            env["VK_INSTANCE_LAYERS"] = merge(env["VK_INSTANCE_LAYERS"], MangoHUDComponent.layerName)
            env["MANGOHUD"] = "1"
            // A generated inline config would mask the user's explicit config file.
            if env["MANGOHUD_CONFIG", default: ""].isEmpty {
                env["MANGOHUD_CONFIG"] = env["MANGOHUD_CONFIGFILE", default: ""].isEmpty
                    ? settings.mango.configString : nil
            }
        }
    }
}

extension VulmetLaunchOptions {
    /// Explicit flags win over the library record. A plain `exec` can also use
    /// the GUI's persisted custom design without copying environment strings.
    public func resolvedHUD(global: HUDLaunchSettings, record: VulmetLibraryRecord?) -> HUDLaunchSettings {
        var result: HUDLaunchSettings
        if let hudMode {
            result = HUDLaunchSettings(backend: hudMode == .off ? .off : .mesa, mode: hudMode, corner: global.corner)
        } else if let hudPreset {
            result = global.selecting(hudPreset)
        } else if let hudBackend {
            result = global
            result.backend = hudBackend
        } else {
            result = global.resolved(for: record?.hudOverride ?? (record?.options.hud == true ? .compact : .inherit))
        }
        if let hudCorner {
            result.corner = hudCorner
            if let position = MangoHUDPosition(rawValue: hudCorner.mesaOverlayPosition) {
                result.mango.position = position
            }
        }
        return result
    }
}
