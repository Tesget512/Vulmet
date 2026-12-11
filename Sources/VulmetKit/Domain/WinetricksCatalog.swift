import Foundation

public enum WinetricksCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case cpp
    case directX
    case media
    case dotnet
    case fonts

    public var id: String { rawValue }

    public var zhTitle: String {
        switch self {
        case .cpp: return "C++ 运行库"
        case .directX: return "DirectX 与图形"
        case .media: return "音视频与解码"
        case .dotnet: return ".NET 运行时"
        case .fonts: return "字体与文字"
        }
    }

    public var enTitle: String {
        switch self {
        case .cpp: return "C++ Runtimes"
        case .directX: return "DirectX & Graphics"
        case .media: return "Media & Codecs"
        case .dotnet: return ".NET Runtimes"
        case .fonts: return "Fonts & Text"
        }
    }

    public var symbolName: String {
        switch self {
        case .cpp: return "cpu"
        case .directX: return "cube.transparent"
        case .media: return "film"
        case .dotnet: return "square.stack.3d.up"
        case .fonts: return "textformat"
        }
    }
}

public struct WinetricksVerbItem: Identifiable, Hashable, Codable, Sendable {
    public let verb: String
    public let title: String
    public let zhSummary: String
    public let enSummary: String
    public let category: WinetricksCategory
    public let recommended: Bool

    public var id: String { verb }

    public init(
        verb: String,
        title: String,
        zhSummary: String,
        enSummary: String,
        category: WinetricksCategory,
        recommended: Bool = false
    ) {
        self.verb = verb
        self.title = title
        self.zhSummary = zhSummary
        self.enSummary = enSummary
        self.category = category
        self.recommended = recommended
    }
}

public struct WinetricksScenePreset: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let zhTitle: String
    public let enTitle: String
    public let zhSummary: String
    public let enSummary: String
    public let verbs: [String]

    public init(
        id: String,
        zhTitle: String,
        enTitle: String,
        zhSummary: String,
        enSummary: String,
        verbs: [String]
    ) {
        self.id = id
        self.zhTitle = zhTitle
        self.enTitle = enTitle
        self.zhSummary = zhSummary
        self.enSummary = enSummary
        self.verbs = verbs
    }
}

public enum WinetricksCatalog {
    /// Default preset when creating a new Wine container: pure offline `wineboot --init`
    /// with zero automatic `winetricks` or `web.archive.org` requests.
    public static let defaultContainerCreationPresetID = "none"

    /// Verbs excluded from all default one-click presets (only available as explicit opt-in components).
    public static let excludedFromDefaultPresets: Set<String> = ["riched20", "corefonts"]

    public static let items: [WinetricksVerbItem] = [
        // C++ Runtimes
        WinetricksVerbItem(verb: "vcrun2022", title: "VC++ 2015–2022", zhSummary: "统一覆盖 VC++ 2015/2017/2019/2022，微软官方静默直装", enSummary: "Covers VC++ 2015/2017/2019/2022 via official Microsoft silent installer", category: .cpp, recommended: true),
        WinetricksVerbItem(verb: "vcrun2013", title: "VC++ 2013", zhSummary: "2013–2016 年间 3D 游戏常用", enSummary: "Common for 2013–2016 PC games", category: .cpp),
        WinetricksVerbItem(verb: "vcrun2012", title: "VC++ 2012", zhSummary: "经典 DX11 引擎依赖", enSummary: "Classic DX11 game engine dependency", category: .cpp),
        WinetricksVerbItem(verb: "vcrun2010", title: "VC++ 2010", zhSummary: "老游戏与工具软件依赖", enSummary: "Older games and desktop utilities", category: .cpp),
        WinetricksVerbItem(verb: "vcrun2008", title: "VC++ 2008", zhSummary: "早期 Windows 应用兼容", enSummary: "Early Windows software compatibility", category: .cpp),

        // DirectX & Graphics
        WinetricksVerbItem(verb: "d3dcompiler_47", title: "D3DCompiler 47", zhSummary: "现代 DX11/DX12/UE 着色器编译器", enSummary: "Modern DX11/DX12/UE shader compiler", category: .directX, recommended: true),
        WinetricksVerbItem(verb: "d3dcompiler_43", title: "D3DCompiler 43", zhSummary: "经典 DX11/DX10 着色器编译器", enSummary: "Classic DX11/DX10 shader compiler", category: .directX, recommended: true),
        WinetricksVerbItem(verb: "d3dx11_43", title: "D3DX11_43", zhSummary: "Direct3D 11 辅助扩展库", enSummary: "Direct3D 11 utility extensions", category: .directX, recommended: true),
        WinetricksVerbItem(verb: "d3dx9", title: "DirectX 9 (d3dx9)", zhSummary: "经典 DX9 辅助 DLL 完整集", enSummary: "Classic DirectX 9 helper DLLs", category: .directX),
        WinetricksVerbItem(verb: "xinput", title: "XInput 手柄库", zhSummary: "Xbox/标准手柄输入兼容库", enSummary: "Standard gamepad controller runtime", category: .directX),
        WinetricksVerbItem(verb: "xact", title: "XACT 音频库", zhSummary: "传统 DirectX 音频引擎依赖", enSummary: "Legacy DirectX audio engine runtime", category: .directX),

        // Media & Codecs
        WinetricksVerbItem(verb: "faudio", title: "FAudio (旧版兼容)", zhSummary: "仅旧版 Wine 使用；Wine 10/11 已内置 FAudio，覆盖安装会导致 XAudio2_9 与 32 位无声", enSummary: "Legacy Wine only; Wine 10/11 already bundles FAudio and overriding breaks XAudio2_9 & 32-bit audio", category: .media, recommended: false),
        WinetricksVerbItem(verb: "mf", title: "Media Foundation", zhSummary: "现代游戏过场 MP4/WMV 视频解码", enSummary: "Modern cutscene MP4/WMV video playback", category: .media),
        WinetricksVerbItem(verb: "quartz", title: "DirectShow (quartz)", zhSummary: "日系游戏与老软件视频播放", enSummary: "DirectShow playback for older games/VNs", category: .media),
        WinetricksVerbItem(verb: "lavfilters", title: "LAV Filters", zhSummary: "通用开源 DirectShow 音视频分离与解码器", enSummary: "Open-source DirectShow audio/video splitter & decoders", category: .media, recommended: true),

        // .NET Runtimes
        WinetricksVerbItem(verb: "dotnet48", title: ".NET Framework 4.8", zhSummary: "传统 WPF/WinForms 工具与启动器", enSummary: "Classic WPF/WinForms tools and launchers", category: .dotnet),
        WinetricksVerbItem(verb: "dotnetdesktop6", title: ".NET 6 Desktop", zhSummary: "现代 .NET 6 桌面应用（微软官方静默直装）", enSummary: "Modern .NET 6 desktop apps (native Microsoft silent installer)", category: .dotnet),
        WinetricksVerbItem(verb: "dotnetdesktop8", title: ".NET 8 Desktop", zhSummary: "最新 .NET 8 桌面应用与模组管理器（微软官方静默直装）", enSummary: "Latest .NET 8 apps and mod managers (native Microsoft silent installer)", category: .dotnet, recommended: true),

        // Fonts & Text
        WinetricksVerbItem(verb: "corefonts", title: "Core Fonts", zhSummary: "可选西文字体（需经 Winetricks 外部源按需安装）", enSummary: "Optional Latin fonts (on-demand via Winetricks)", category: .fonts, recommended: false),
        WinetricksVerbItem(verb: "riched20", title: "RichEdit 2.0", zhSummary: "可选传统富文本控件（按需经 Winetricks 安装）", enSummary: "Optional legacy rich text control (on-demand via Winetricks)", category: .fonts, recommended: false),
        WinetricksVerbItem(verb: "gdiplus", title: "GDI+", zhSummary: "传统 2D 矢量与图片渲染组件", enSummary: "Legacy 2D graphics and image rendering", category: .fonts),
        WinetricksVerbItem(verb: "cjkfonts", title: "CJK Fonts (全套)", zhSummary: "通过 Winetricks 补齐中日韩全语种字库", enSummary: "Install full CJK fonts via Winetricks", category: .fonts),
    ]

    public static let presets: [WinetricksScenePreset] = [
        WinetricksScenePreset(
            id: "standard",
            zhTitle: "标准基础运行库",
            enTitle: "Standard Base",
            zhSummary: "VC++ 2015–2022 + D3DCompiler 47/43 + D3DX11_43（全原生静默安装，零 Winetricks）",
            enSummary: "VC++ 2015–2022 + D3DCompiler 47/43 + D3DX11_43 (100% native silent install, zero winetricks)",
            verbs: ["vcrun2022", "d3dcompiler_47", "d3dcompiler_43", "d3dx11_43"]
        ),
        WinetricksScenePreset(
            id: "game",
            zhTitle: "3D 游戏预设",
            enTitle: "3D Gaming",
            zhSummary: "VC++ 2015–2022 + D3DCompiler 47/43 + DirectX 9 + XInput 手柄（全原生静默安装）",
            enSummary: "VC++ 2015–2022 + D3DCompiler 47/43 + DirectX 9 + XInput (100% native silent install)",
            verbs: ["vcrun2022", "d3dcompiler_47", "d3dcompiler_43", "d3dx9", "xinput"]
        ),
        WinetricksScenePreset(
            id: "galgame",
            zhTitle: "日系 / 视觉小说",
            enTitle: "VN & JRPG",
            zhSummary: "VC++ 2015–2022 + D3DCompiler 47 + DirectX 9 + LAV 解码器（字库由字体卡片原生管理）",
            enSummary: "VC++ 2015–2022 + D3DCompiler 47 + DirectX 9 + LAV Filters (fonts managed natively)",
            verbs: ["vcrun2022", "d3dcompiler_47", "d3dx9", "lavfilters"]
        ),
        WinetricksScenePreset(
            id: "app",
            zhTitle: "办公与桌面软件",
            enTitle: "Desktop Apps",
            zhSummary: "VC++ 2015–2022 + D3DCompiler 47（全原生静默安装，零 Winetricks）",
            enSummary: "VC++ 2015–2022 + D3DCompiler 47 (100% native silent install, zero winetricks)",
            verbs: ["vcrun2022", "d3dcompiler_47"]
        ),
        WinetricksScenePreset(
            id: "media",
            zhTitle: "音视频与过场动画",
            enTitle: "Media & Cutscenes",
            zhSummary: "VC++ 2015–2022 + D3DCompiler 47 + LAV 解码器 + XACT（音频由 Wine 内置 FAudio/CoreAudio 提供）",
            enSummary: "VC++ 2015–2022 + D3DCompiler 47 + LAV Filters + XACT (audio via Wine built-in FAudio/CoreAudio)",
            verbs: ["vcrun2022", "d3dcompiler_47", "lavfilters", "xact"]
        ),
    ]

    /// Categories shown in the container quick-install native runtimes card (zero Winetricks calls).
    public static let quickNativeCategories: [WinetricksCategory] = [
        .cpp, .directX, .media, .dotnet,
    ]

    /// Curated native-only runtime items shown on the container quick card.
    public static var quickNativeItems: [WinetricksVerbItem] {
        items.filter { NativeRuntimeInstaller.supportsNativeInstall(verb: $0.verb) }
    }

    public static func quickNativeItems(in category: WinetricksCategory) -> [WinetricksVerbItem] {
        quickNativeItems.filter { $0.category == category }
    }

    public static func items(in category: WinetricksCategory) -> [WinetricksVerbItem] {
        items.filter { $0.category == category }
    }

    public static func installedSet(from applied: [String]) -> Set<String> {
        Set(applied.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
    }
}
