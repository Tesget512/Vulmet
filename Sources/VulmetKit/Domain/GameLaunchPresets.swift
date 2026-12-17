import Foundation

public enum GameLaunchPresetKind: String, CaseIterable, Identifiable, Equatable, Sendable {
    case japaneseVN
    case unityBepInEx
    case dx11dx12AAA
    case electronCEF

    public var id: String { rawValue }

    public var titleZH: String {
        switch self {
        case .japaneseVN: return "日系视觉小说 / Galgame"
        case .unityBepInEx: return "Unity + BepInEx Mod"
        case .dx11dx12AAA: return "DX11/12 3A 游戏"
        case .electronCEF: return "Electron / CEF 应用"
        }
    }

    public var titleEN: String {
        switch self {
        case .japaneseVN: return "Japanese Visual Novel / Galgame"
        case .unityBepInEx: return "Unity + BepInEx Mod"
        case .dx11dx12AAA: return "DX11/12 AAA Game"
        case .electronCEF: return "Electron / CEF App"
        }
    }

    public var summaryZH: String {
        switch self {
        case .japaneseVN:
            return "ja_JP.UTF-8 区域、优先 Wine 原生渲染并保留容器 CJK 字体方案"
        case .unityBepInEx:
            return "自动补齐 winhttp=n,b 覆写，并按引擎能力启用 msync / esync"
        case .dx11dx12AAA:
            return "优先 AccelVK (RADV) 或 D3DMetal-x86、启用同步优化与着色器缓存"
        case .electronCEF:
            return "启用 Chromium 兼容模式、防黑屏参数与缩放友好配置"
        }
    }

    public var summaryEN: String {
        switch self {
        case .japaneseVN:
            return "ja_JP.UTF-8 locale, WineD3D rendering, preserving CJK font configuration"
        case .unityBepInEx:
            return "Adds winhttp=n,b DLL override and enables msync/esync per engine support"
        case .dx11dx12AAA:
            return "Selects AccelVK (RADV) or D3DMetal-x86, sync acceleration, and shader cache"
        case .electronCEF:
            return "Applies Chromium compatibility mode, anti-black-screen flags, and clean scaling"
        }
    }
}

public struct GameLaunchPresetContext: Equatable, Sendable {
    public let hasAMDRDNA: Bool
    public let accelVKInstalled: Bool
    public let hasNVIDIAGPU: Bool
    public let nvidiaNVKReady: Bool
    public let engineSupportsMsync: Bool

    public init(
        hasAMDRDNA: Bool = false,
        accelVKInstalled: Bool = false,
        hasNVIDIAGPU: Bool = false,
        nvidiaNVKReady: Bool = false,
        engineSupportsMsync: Bool = true
    ) {
        self.hasAMDRDNA = hasAMDRDNA
        self.accelVKInstalled = accelVKInstalled
        self.hasNVIDIAGPU = hasNVIDIAGPU
        self.nvidiaNVKReady = nvidiaNVKReady
        self.engineSupportsMsync = engineSupportsMsync
    }
}

public struct GameLaunchPresetPatch: Equatable, Sendable {
    public let kind: GameLaunchPresetKind
    public let locale: String?
    public let graphicsBackend: GraphicsBackendKind?
    public let syncMode: WineSyncMode?
    public let msync: Bool?
    public let esync: Bool?
    public let noCache: Bool?
    public let chromiumCompatMode: ChromiumCompatMode?
    public let mergedDLLOverrides: [String: String]
    public let appendArguments: [String]
    public let mergedEnv: [String: String]

    public init(
        kind: GameLaunchPresetKind,
        locale: String? = nil,
        graphicsBackend: GraphicsBackendKind? = nil,
        syncMode: WineSyncMode? = nil,
        msync: Bool? = nil,
        esync: Bool? = nil,
        noCache: Bool? = nil,
        chromiumCompatMode: ChromiumCompatMode? = nil,
        mergedDLLOverrides: [String: String] = [:],
        appendArguments: [String] = [],
        mergedEnv: [String: String] = [:]
    ) {
        self.kind = kind
        self.locale = locale
        self.graphicsBackend = graphicsBackend
        self.syncMode = syncMode
        self.msync = msync
        self.esync = esync
        self.noCache = noCache
        self.chromiumCompatMode = chromiumCompatMode
        self.mergedDLLOverrides = mergedDLLOverrides
        self.appendArguments = appendArguments
        self.mergedEnv = mergedEnv
    }
}

public enum GameLaunchPresets {
    public static func buildPatch(
        for kind: GameLaunchPresetKind,
        context: GameLaunchPresetContext = GameLaunchPresetContext()
    ) -> GameLaunchPresetPatch {
        switch kind {
        case .japaneseVN:
            return GameLaunchPresetPatch(
                kind: .japaneseVN,
                locale: "ja_JP.UTF-8",
                graphicsBackend: .wine,
                syncMode: .auto,
                msync: false,
                esync: false,
                chromiumCompatMode: .off
            )

        case .unityBepInEx:
            let useMsync = context.engineSupportsMsync
            return GameLaunchPresetPatch(
                kind: .unityBepInEx,
                syncMode: useMsync ? .msync : .esync,
                msync: useMsync,
                esync: !useMsync,
                mergedDLLOverrides: ["winhttp": "n,b"]
            )

        case .dx11dx12AAA:
            let preferredBackend: GraphicsBackendKind
            if context.hasAMDRDNA && context.accelVKInstalled {
                preferredBackend = .accelvk
            } else if context.hasNVIDIAGPU && context.nvidiaNVKReady {
                preferredBackend = .nvidiaNVK
            } else {
                preferredBackend = .d3dmetal
            }
            let useMsync = context.engineSupportsMsync
            return GameLaunchPresetPatch(
                kind: .dx11dx12AAA,
                graphicsBackend: preferredBackend,
                syncMode: useMsync ? .msync : .esync,
                msync: useMsync,
                esync: !useMsync,
                noCache: false,
                chromiumCompatMode: .off
            )

        case .electronCEF:
            return GameLaunchPresetPatch(
                kind: .electronCEF,
                graphicsBackend: nil,
                syncMode: .auto,
                msync: false,
                esync: false,
                chromiumCompatMode: .off,
                appendArguments: ["--no-sandbox", "--high-dpi-support=1"],
                mergedEnv: ["ELECTRON_NO_ATTACH_CONSOLE": "1"]
            )
        }
    }

    public static func mergeArguments(existing: String, append: [String]) -> String {
        guard !append.isEmpty else { return existing }
        let trimmed = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        var tokens = trimmed.isEmpty ? [] : trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        let existingLower = Set(tokens.map { $0.lowercased() })
        for arg in append where !existingLower.contains(arg.lowercased()) {
            tokens.append(arg)
        }
        return tokens.joined(separator: " ")
    }
}

public enum CommunityCompatLinks {
    private static func normalizedNumericAppID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber) else { return nil }
        return trimmed
    }

    private static func encodeQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#/%")
        return value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    public static func protonDBURL(title: String, steamAppID: String? = nil) -> URL? {
        if let appID = normalizedNumericAppID(steamAppID) {
            return URL(string: "https://www.protondb.com/app/\(appID)")
        }
        let encoded = encodeQueryValue(title)
        guard !encoded.isEmpty else {
            return URL(string: "https://www.protondb.com/")
        }
        return URL(string: "https://www.protondb.com/search?q=\(encoded)")
    }

    public static func pcGamingWikiURL(title: String, steamAppID: String? = nil) -> URL? {
        if let appID = normalizedNumericAppID(steamAppID) {
            return URL(string: "https://www.pcgamingwiki.com/api/appid.php?appid=\(appID)")
        }
        let encoded = encodeQueryValue(title)
        guard !encoded.isEmpty else {
            return URL(string: "https://www.pcgamingwiki.com/")
        }
        return URL(string: "https://www.pcgamingwiki.com/w/index.php?search=\(encoded)")
    }
}
