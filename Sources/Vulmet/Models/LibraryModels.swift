import AppKit
import Foundation
import VulmetKit

extension AppHiDPIMode {
    @MainActor
    func title(_ l10n: L10n) -> String {
        l10n.t(labelZH, labelEN)
    }

    @MainActor
    func shortTitle(_ l10n: L10n) -> String {
        l10n.t(shortLabelZH, shortLabelEN)
    }

    @MainActor
    func description(_ l10n: L10n) -> String {
        l10n.t(descriptionZH, descriptionEN)
    }
}

extension ContainerDisplayPreset {
    @MainActor
    func title(_ l10n: L10n) -> String {
        l10n.t(labelZH, labelEN)
    }

    @MainActor
    func detail(_ l10n: L10n) -> String {
        l10n.t(detailZH, detailEN)
    }
}

extension HostDisplayMetrics {
    @MainActor
    static func currentMainScreen() -> HostDisplayMetrics {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let screen else {
            return HostDisplayMetrics(logicalWidth: 1920, logicalHeight: 1080, backingScaleFactor: 1.0)
        }
        return HostDisplayMetrics(
            logicalWidth: max(1, Int(screen.frame.size.width.rounded())),
            logicalHeight: max(1, Int(screen.frame.size.height.rounded())),
            backingScaleFactor: Double(max(1.0, screen.backingScaleFactor))
        )
    }
}

enum PatcherTab: String, CaseIterable, Identifiable {
    case library = "Home"
    case containers = "Containers"
    case settings = "Settings"
    case cache = "Shader Cache"
    case doctor = "Hardware Doctor"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .library: return "house.fill"
        case .containers: return "shippingbox.fill"
        case .settings: return "gearshape.fill"
        case .cache: return "internaldrive.fill"
        case .doctor: return "stethoscope"
        }
    }

    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .library: return l10n.t("主页", "Home")
        case .containers: return l10n.t("容器", "Containers")
        case .settings: return l10n.t("设置", "Settings")
        case .cache: return l10n.t("着色器缓存", "Shader Cache")
        case .doctor: return l10n.t("硬件诊断", "Hardware Doctor")
        }
    }
}

struct AppLocaleOption: Identifiable, Hashable {
    let code: String
    let labelZh: String
    let labelEn: String
    var id: String { code }

    static let all: [AppLocaleOption] = [
        AppLocaleOption(code: "zh_CN.UTF-8", labelZh: "简体中文 (zh_CN.UTF-8)", labelEn: "Chinese Simplified (zh_CN.UTF-8)"),
        AppLocaleOption(code: "ja_JP.UTF-8", labelZh: "日语 (ja_JP.UTF-8)", labelEn: "Japanese (ja_JP.UTF-8)"),
        AppLocaleOption(code: "zh_TW.UTF-8", labelZh: "繁体中文 (zh_TW.UTF-8)", labelEn: "Chinese Traditional (zh_TW.UTF-8)"),
        AppLocaleOption(code: "en_US.UTF-8", labelZh: "英语 (en_US.UTF-8)", labelEn: "English (en_US.UTF-8)"),
    ]
}

struct MissingDllSuggestion: Identifiable, Equatable {
    let dllName: String
    let verb: String
    let reason: String
    var id: String { "\(dllName)->\(verb)" }
}

enum AppCategory: String, Codable, CaseIterable, Identifiable {
    case app
    case game

    var id: String { rawValue }

    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .app: return l10n.t("日常软件", "App")
        case .game: return l10n.t("游戏", "Game")
        }
    }
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all
    case app
    case game

    var id: String { rawValue }

    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .all: return l10n.t("全部", "All")
        case .app: return l10n.t("日常软件", "Apps")
        case .game: return l10n.t("游戏", "Games")
        }
    }
}


enum LibraryItemIssue: Equatable {
    case missingPrefix
    case legacyCrossOverUnsupported(bottleName: String)
    case missingExecutable

    @MainActor
    func badgeText(_ l10n: L10n) -> String {
        switch self {
        case .missingPrefix: return l10n.t("容器已缺失", "Prefix Missing")
        case .legacyCrossOverUnsupported: return l10n.t("需重绑容器", "Needs Wine Container")
        case .missingExecutable: return l10n.t(".exe 已失效", ".exe Missing")
        }
    }
}

struct LibraryItem: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var title: String
    var provider: ProductProvider = .manual
    var productID: String = ""
    var productKind: ProductKind = .game
    var containerID: String = ""
    var category: AppCategory = .game
    var exePath: String
    var workingDir: String = ""
    var arguments: String = ""
    var iconPath: String = ""
    /// Populated only for entries migrated from older versions that targeted a commercial CrossOver Bottle.
    /// Cleared once the user rebinds the item to a standalone Wine container.
    var legacyCrossOverBottleName: String? = nil
    var wineRoot: String = ""
    var winePrefix: String = ""
    var graphicsBackend: GraphicsBackend = .d3dmetal
    var chromiumCompatMode: ChromiumCompatMode = .off
    var hudOverride: HUDOverride = .inherit
    var hiDPIMode: AppHiDPIMode = .followContainer
    var steamAntiFlicker: Bool = true
    var steamUIScaleOverride: SteamUIScaleMode? = nil
    var networkProxyMode: NetworkProxyMode? = nil
    var locale: String = "zh_CN.UTF-8"
    var dllOverrides: [String: String] = [:]
    var virtualDesktopEnabled: Bool = false
    var virtualDesktopResolution: String = "1280x720"
    var gamepadMode: GamepadInputMode? = nil
    var sdlGameControllerConfig: String = ""
    var customEnv: [String: String] = [:]
    var options: WineLaunchOptions = WineLaunchOptions()
    var noCache: Bool = false
    var profile: Bool = false
    var dxvkHud: String = ""
    var dxvkFrameRate: Int = 0
    var dxvkDisableMetalArgBuffers: Bool = true
    var dxmtHud: Bool = false
    var preLaunchCommand: String = ""
    var linkedSourceFolder: String? = nil
    var createdAt: Date = Date()
    var lastLaunchedAt: Date? = nil
    var isFavorite: Bool = false
    var totalPlayTimeSeconds: Double = 0
    var customCoverPath: String = ""
    var steamAppID: String = ""
    var fsr4Config: FSR4Config? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, category, exePath, workingDir, arguments, iconPath
        case provider, productID, productKind, containerID
        case runnerMode, selectedBottle, legacyCrossOverBottleName
        case wineRoot, winePrefix, graphicsBackend
        case chromiumCompatMode, hudOverride, hiDPIMode, steamAntiFlicker, steamUIScaleOverride
        case networkProxyMode
        case locale, useChineseLocale, dllOverrides, virtualDesktopEnabled, virtualDesktopResolution
        case gamepadMode, sdlGameControllerConfig
        case customEnv, options, noCache, profile
        case dxvkHud, dxvkFrameRate, dxvkDisableMetalArgBuffers, dxmtHud, preLaunchCommand
        case linkedSourceFolder, createdAt, lastLaunchedAt
        case isFavorite, totalPlayTimeSeconds, customCoverPath, steamAppID, fsr4Config
    }

    init(
        id: UUID = UUID(),
        title: String,
        provider: ProductProvider = .manual,
        productID: String = "",
        productKind: ProductKind = .game,
        containerID: String = "",
        category: AppCategory = .game,
        exePath: String,
        workingDir: String = "",
        arguments: String = "",
        iconPath: String = "",
        legacyCrossOverBottleName: String? = nil,
        wineRoot: String = "",
        winePrefix: String = "",
        graphicsBackend: GraphicsBackend = .d3dmetal,
        chromiumCompatMode: ChromiumCompatMode = .off,
        hudOverride: HUDOverride = .inherit,
        hiDPIMode: AppHiDPIMode = .followContainer,
        steamAntiFlicker: Bool = true,
        steamUIScaleOverride: SteamUIScaleMode? = nil,
        networkProxyMode: NetworkProxyMode? = nil,
        locale: String = "zh_CN.UTF-8",
        dllOverrides: [String: String] = [:],
        virtualDesktopEnabled: Bool = false,
        virtualDesktopResolution: String = "1280x720",
        gamepadMode: GamepadInputMode? = nil,
        sdlGameControllerConfig: String = "",
        customEnv: [String: String] = [:],
        options: WineLaunchOptions = WineLaunchOptions(),
        noCache: Bool = false,
        profile: Bool = false,
        dxvkHud: String = "",
        dxvkFrameRate: Int = 0,
        dxvkDisableMetalArgBuffers: Bool = true,
        dxmtHud: Bool = false,
        preLaunchCommand: String = "",
        linkedSourceFolder: String? = nil,
        createdAt: Date = Date(),
        lastLaunchedAt: Date? = nil,
        isFavorite: Bool = false,
        totalPlayTimeSeconds: Double = 0,
        customCoverPath: String = "",
        steamAppID: String = "",
        fsr4Config: FSR4Config? = nil
    ) {
        self.id = id
        self.title = title
        self.provider = provider
        self.productID = productID
        self.productKind = productKind
        self.containerID = containerID
        self.category = category
        self.exePath = exePath
        self.workingDir = workingDir
        self.arguments = arguments
        self.iconPath = iconPath
        self.legacyCrossOverBottleName = legacyCrossOverBottleName
        self.wineRoot = wineRoot
        self.winePrefix = winePrefix
        self.graphicsBackend = graphicsBackend
        self.chromiumCompatMode = chromiumCompatMode
        self.hudOverride = hudOverride
        self.hiDPIMode = hiDPIMode
        self.steamAntiFlicker = steamAntiFlicker
        self.steamUIScaleOverride = steamUIScaleOverride
        self.networkProxyMode = networkProxyMode
        self.locale = locale
        self.dllOverrides = dllOverrides
        self.virtualDesktopEnabled = virtualDesktopEnabled
        self.virtualDesktopResolution = virtualDesktopResolution
        self.gamepadMode = gamepadMode
        self.sdlGameControllerConfig = sdlGameControllerConfig
        self.customEnv = customEnv
        self.options = options
        self.noCache = noCache
        self.profile = profile
        self.dxvkHud = dxvkHud
        self.dxvkFrameRate = dxvkFrameRate
        self.dxvkDisableMetalArgBuffers = dxvkDisableMetalArgBuffers
        self.dxmtHud = dxmtHud
        self.preLaunchCommand = preLaunchCommand
        self.linkedSourceFolder = linkedSourceFolder
        self.createdAt = createdAt
        self.lastLaunchedAt = lastLaunchedAt
        self.isFavorite = isFavorite
        self.totalPlayTimeSeconds = totalPlayTimeSeconds
        self.customCoverPath = customCoverPath
        self.steamAppID = steamAppID
        self.fsr4Config = fsr4Config
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decode(String.self, forKey: .title)
        provider = try c.decodeIfPresent(ProductProvider.self, forKey: .provider) ?? .manual
        productID = try c.decodeIfPresent(String.self, forKey: .productID) ?? ""
        productKind = try c.decodeIfPresent(ProductKind.self, forKey: .productKind) ?? .game
        let rawContainerID = try c.decodeIfPresent(String.self, forKey: .containerID) ?? ""
        category = try c.decodeIfPresent(AppCategory.self, forKey: .category) ?? .game
        exePath = try c.decode(String.self, forKey: .exePath)
        workingDir = try c.decodeIfPresent(String.self, forKey: .workingDir) ?? ""
        arguments = try c.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        iconPath = try c.decodeIfPresent(String.self, forKey: .iconPath) ?? ""
        let rawRunnerMode = try c.decodeIfPresent(String.self, forKey: .runnerMode)
        let rawSelectedBottle = try c.decodeIfPresent(String.self, forKey: .selectedBottle)
        let rawLegacyBottle = try c.decodeIfPresent(String.self, forKey: .legacyCrossOverBottleName)
        let rawWineRoot = try c.decodeIfPresent(String.self, forKey: .wineRoot) ?? ""
        let rawWinePrefix = try c.decodeIfPresent(String.self, forKey: .winePrefix) ?? ""
        let migrated = LegacyCrossOverMigration.migrateLibraryItemFields(
            rawRunnerMode: rawRunnerMode,
            selectedBottle: rawSelectedBottle,
            persistedLegacyBottleName: rawLegacyBottle,
            containerID: rawContainerID,
            winePrefix: rawWinePrefix,
            wineRoot: rawWineRoot
        )
        legacyCrossOverBottleName = migrated.legacyCrossOverBottleName
        wineRoot = migrated.sanitizedWineRoot
        winePrefix = LegacyCrossOverMigration.isProtectedCrossOverPath(rawWinePrefix) ? "" : rawWinePrefix
        containerID = migrated.sanitizedContainerID
        graphicsBackend = try c.decodeIfPresent(GraphicsBackend.self, forKey: .graphicsBackend) ?? .d3dmetal
        chromiumCompatMode = try c.decodeIfPresent(ChromiumCompatMode.self, forKey: .chromiumCompatMode) ?? .off
        hudOverride = try c.decodeIfPresent(HUDOverride.self, forKey: .hudOverride) ?? .inherit
        hiDPIMode = try c.decodeIfPresent(AppHiDPIMode.self, forKey: .hiDPIMode) ?? .followContainer
        steamAntiFlicker = try c.decodeIfPresent(Bool.self, forKey: .steamAntiFlicker) ?? true
        steamUIScaleOverride = try c.decodeIfPresent(SteamUIScaleMode.self, forKey: .steamUIScaleOverride)
        networkProxyMode = try c.decodeIfPresent(NetworkProxyMode.self, forKey: .networkProxyMode)
        if let loc = try c.decodeIfPresent(String.self, forKey: .locale) {
            locale = loc
        } else {
            let legacyZh = try c.decodeIfPresent(Bool.self, forKey: .useChineseLocale) ?? true
            locale = legacyZh ? "zh_CN.UTF-8" : "en_US.UTF-8"
        }
        dllOverrides = try c.decodeIfPresent([String: String].self, forKey: .dllOverrides) ?? [:]
        virtualDesktopEnabled = try c.decodeIfPresent(Bool.self, forKey: .virtualDesktopEnabled) ?? false
        virtualDesktopResolution = try c.decodeIfPresent(String.self, forKey: .virtualDesktopResolution) ?? "1280x720"
        gamepadMode = try c.decodeIfPresent(GamepadInputMode.self, forKey: .gamepadMode)
        sdlGameControllerConfig = try c.decodeIfPresent(String.self, forKey: .sdlGameControllerConfig) ?? ""
        customEnv = try c.decodeIfPresent([String: String].self, forKey: .customEnv) ?? [:]
        options = try c.decodeIfPresent(WineLaunchOptions.self, forKey: .options) ?? WineLaunchOptions()
        noCache = try c.decodeIfPresent(Bool.self, forKey: .noCache) ?? false
        profile = try c.decodeIfPresent(Bool.self, forKey: .profile) ?? false
        dxvkHud = try c.decodeIfPresent(String.self, forKey: .dxvkHud) ?? ""
        dxvkFrameRate = try c.decodeIfPresent(Int.self, forKey: .dxvkFrameRate) ?? 0
        dxvkDisableMetalArgBuffers = try c.decodeIfPresent(Bool.self, forKey: .dxvkDisableMetalArgBuffers) ?? true
        dxmtHud = try c.decodeIfPresent(Bool.self, forKey: .dxmtHud) ?? false
        preLaunchCommand = try c.decodeIfPresent(String.self, forKey: .preLaunchCommand) ?? ""
        linkedSourceFolder = try c.decodeIfPresent(String.self, forKey: .linkedSourceFolder)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        lastLaunchedAt = try c.decodeIfPresent(Date.self, forKey: .lastLaunchedAt)
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        totalPlayTimeSeconds = max(0, try c.decodeIfPresent(Double.self, forKey: .totalPlayTimeSeconds) ?? 0)
        customCoverPath = try c.decodeIfPresent(String.self, forKey: .customCoverPath) ?? ""
        steamAppID = try c.decodeIfPresent(String.self, forKey: .steamAppID) ?? ""
        fsr4Config = try c.decodeIfPresent(FSR4Config.self, forKey: .fsr4Config)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(provider, forKey: .provider)
        try c.encode(productID, forKey: .productID)
        try c.encode(productKind, forKey: .productKind)
        try c.encode(containerID, forKey: .containerID)
        try c.encode(category, forKey: .category)
        try c.encode(exePath, forKey: .exePath)
        try c.encode(workingDir, forKey: .workingDir)
        try c.encode(arguments, forKey: .arguments)
        try c.encode(iconPath, forKey: .iconPath)
        try c.encodeIfPresent(legacyCrossOverBottleName, forKey: .legacyCrossOverBottleName)
        try c.encode(wineRoot, forKey: .wineRoot)
        try c.encode(winePrefix, forKey: .winePrefix)
        try c.encode(graphicsBackend, forKey: .graphicsBackend)
        try c.encode(chromiumCompatMode, forKey: .chromiumCompatMode)
        try c.encode(hudOverride, forKey: .hudOverride)
        try c.encode(hiDPIMode, forKey: .hiDPIMode)
        try c.encode(steamAntiFlicker, forKey: .steamAntiFlicker)
        try c.encodeIfPresent(steamUIScaleOverride, forKey: .steamUIScaleOverride)
        try c.encode(locale, forKey: .locale)
        try c.encode(dllOverrides, forKey: .dllOverrides)
        try c.encode(virtualDesktopEnabled, forKey: .virtualDesktopEnabled)
        try c.encode(virtualDesktopResolution, forKey: .virtualDesktopResolution)
        try c.encodeIfPresent(gamepadMode, forKey: .gamepadMode)
        try c.encode(sdlGameControllerConfig, forKey: .sdlGameControllerConfig)
        try c.encode(customEnv, forKey: .customEnv)
        try c.encode(options, forKey: .options)
        try c.encode(noCache, forKey: .noCache)
        try c.encode(profile, forKey: .profile)
        try c.encode(dxvkHud, forKey: .dxvkHud)
        try c.encode(dxvkFrameRate, forKey: .dxvkFrameRate)
        try c.encode(dxvkDisableMetalArgBuffers, forKey: .dxvkDisableMetalArgBuffers)
        try c.encode(dxmtHud, forKey: .dxmtHud)
        try c.encode(preLaunchCommand, forKey: .preLaunchCommand)
        try c.encodeIfPresent(linkedSourceFolder, forKey: .linkedSourceFolder)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(lastLaunchedAt, forKey: .lastLaunchedAt)
        try c.encode(isFavorite, forKey: .isFavorite)
        try c.encode(totalPlayTimeSeconds, forKey: .totalPlayTimeSeconds)
        try c.encode(customCoverPath, forKey: .customCoverPath)
        try c.encode(steamAppID, forKey: .steamAppID)
        try c.encodeIfPresent(fsr4Config, forKey: .fsr4Config)
    }

    var resolvedProductID: String {
        productID.isEmpty ? ProductID.manual(path: exePath) : productID
    }

    var resolvedSteamAppID: String {
        SteamArtworkResolver.extractSteamAppID(
            explicitSteamAppID: steamAppID,
            productID: resolvedProductID,
            customEnv: customEnv,
            arguments: arguments
        ) ?? ""
    }

    var isLegacyCrossOverItem: Bool {
        legacyCrossOverBottleName != nil
    }

    var resolvedContainerID: ContainerID {
        if !containerID.isEmpty {
            return ContainerID(rawValue: containerID)
        }
        return .wine(winePrefix)
    }

    var isSteamProduct: Bool {
        provider == .steam
    }

    var isManagedSteamClient: Bool {
        ProductID.isManagedSteamClient(
            provider: provider,
            productKind: productKind,
            productID: resolvedProductID
        )
    }

    /// True for any Steam client entry in Home, whether created via Vulmet's managed Steam
    /// installer or manually installed by the user inside any Wine container.
    var isSteamClient: Bool {
        isManagedSteamClient || (!isSteamGame && SteamCompat.isSteamExecutable(exePath))
    }

    var isSteamGame: Bool {
        ProductID.isSyncedSteamGame(
            provider: provider,
            productKind: productKind,
            productID: resolvedProductID,
            steamAppID: resolvedSteamAppID
        )
    }
}

extension LibraryItem: LibrarySortableItem {
    var sortableTitle: String { title }
    var sortableIsFavorite: Bool { isFavorite }
    var sortableLastLaunchedAt: Date? { lastLaunchedAt }
    var sortableTotalPlayTimeSeconds: Double { totalPlayTimeSeconds }
    var sortableCreatedAt: Date { createdAt }
}


extension ChromiumCompatMode {
    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .off:
            return l10n.t("默认（硬件加速）", "Default (Hardware Accelerated)")
        case .disableDirectComposition:
            return l10n.t("禁用 DirectComposition", "Disable DirectComposition")
        case .softwareFallback:
            return l10n.t("软件渲染兜底（可选）", "Software Rendering Fallback (Optional)")
        }
    }

    @MainActor
    func shortTitle(_ l10n: L10n) -> String {
        switch self {
        case .off:
            return l10n.t("默认", "Default")
        case .disableDirectComposition:
            return l10n.t("禁用 DirectComposition", "Disable DirectComposition")
        case .softwareFallback:
            return l10n.t("软件渲染兜底", "Software Fallback")
        }
    }

    @MainActor
    func description(_ l10n: L10n) -> String {
        switch self {
        case .off:
            return l10n.t(
                "检测到 Electron / Chromium 时默认仅注入 Wine 必需的 --no-sandbox（硬件加速后端自动附带 --disable-gpu-sandbox），保持当前容器图形后端与 GPU 合成。",
                "For detected Electron / Chromium apps, injects only --no-sandbox (plus --disable-gpu-sandbox on GPU backends) while preserving the container graphics backend and GPU compositing."
            )
        case .disableDirectComposition:
            return l10n.t(
                "注入 --no-sandbox --disable-direct-composition --disable-gpu-vsync（硬件加速后端附带 --disable-gpu-sandbox），保持 GPU 加速同时规避切页脏矩形黑块与残影。",
                "Injects --no-sandbox --disable-direct-composition --disable-gpu-vsync (plus --disable-gpu-sandbox on GPU backends) to keep GPU acceleration while avoiding partial-present artifacts."
            )
        case .softwareFallback:
            return l10n.t(
                "仅在硬件加速异常时手动开启：注入 --no-sandbox --disable-gpu --disable-gpu-compositing 强制软件渲染（绝不注入 --in-process-gpu）。",
                "Optional fallback when GPU rendering misbehaves: injects --no-sandbox --disable-gpu --disable-gpu-compositing without --in-process-gpu."
            )
        }
    }
}

struct AppRunSession: Identifiable, Equatable {
    let id: UUID
    var title: String
    var isRunning: Bool
    var startedAt: Date
    var endedAt: Date?
    var exitCode: Int32?
    var log: String
}


struct ScannedExecutable: Codable, Identifiable, Equatable, Hashable {
    let name: String
    let path: String
    let relativePath: String
    let depth: Int
    let size: UInt64
    let score: Int
    let reasons: [String]
    let windowsPath: String?
    let windowsWorkdir: String?

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case name
        case path
        case relativePath = "relative_path"
        case depth
        case size
        case score
        case reasons
        case windowsPath = "windows_path"
        case windowsWorkdir = "windows_workdir"
    }
}

struct ScanExeResponse: Codable {
    let ok: Bool
    let folder: String
    let candidates: [ScannedExecutable]
    let recommended: ScannedExecutable?
    let autoSelect: Bool

    enum CodingKeys: String, CodingKey {
        case ok
        case folder
        case candidates
        case recommended
        case autoSelect = "auto_select"
    }
}

struct LinkFolderResponse: Codable {
    let ok: Bool
    let sourcePath: String
    let linkPath: String
    let windowsDir: String?
    let candidates: [ScannedExecutable]
    let recommended: ScannedExecutable?
    let autoSelect: Bool

    enum CodingKeys: String, CodingKey {
        case ok
        case sourcePath = "source_path"
        case linkPath = "link_path"
        case windowsDir = "windows_dir"
        case candidates
        case recommended
        case autoSelect = "auto_select"
    }
}

struct DiscoveredShortcut: Codable, Identifiable, Equatable {
    let lnkPath: String
    let title: String
    let name: String
    let targetWinPath: String
    let targetHostPath: String?
    let workingDir: String
    let arguments: String
    let iconLocation: String

    var id: String { "\(lnkPath)|\(targetWinPath)|\(arguments)" }

    enum CodingKeys: String, CodingKey {
        case lnkPath = "lnk_path"
        case title
        case name
        case targetWinPath = "target_win_path"
        case targetHostPath = "target_host_path"
        case workingDir = "working_dir"
        case arguments
        case iconLocation = "icon_location"
    }
}

struct ScanShortcutsResponse: Codable {
    let ok: Bool
    let root: String
    let shortcuts: [DiscoveredShortcut]
}

struct InstallAppResponse: Codable {
    let ok: Bool
    let installerExitCode: Int
    let root: String
    let newLnkCount: Int
    let isFallback: Bool
    let discoveredApps: [DiscoveredShortcut]

    enum CodingKeys: String, CodingKey {
        case ok
        case installerExitCode = "installer_exit_code"
        case root
        case newLnkCount = "new_lnk_count"
        case isFallback = "is_fallback"
        case discoveredApps = "discovered_apps"
    }

    init(
        ok: Bool,
        installerExitCode: Int,
        root: String,
        newLnkCount: Int,
        isFallback: Bool = false,
        discoveredApps: [DiscoveredShortcut]
    ) {
        self.ok = ok
        self.installerExitCode = installerExitCode
        self.root = root
        self.newLnkCount = newLnkCount
        self.isFallback = isFallback
        self.discoveredApps = discoveredApps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        installerExitCode = try c.decodeIfPresent(Int.self, forKey: .installerExitCode) ?? 0
        root = try c.decodeIfPresent(String.self, forKey: .root) ?? ""
        newLnkCount = try c.decodeIfPresent(Int.self, forKey: .newLnkCount) ?? 0
        isFallback = try c.decodeIfPresent(Bool.self, forKey: .isFallback) ?? false
        discoveredApps = try c.decodeIfPresent([DiscoveredShortcut].self, forKey: .discoveredApps) ?? []
    }
}

