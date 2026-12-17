import Foundation

public struct DoctorGraphicsBadge: Equatable, Sendable {
    public let ok: Bool
    public let zhLabel: String
    public let enLabel: String
    public let zhSubtitle: String
    public let enSubtitle: String

    public init(
        ok: Bool,
        zhLabel: String,
        enLabel: String,
        zhSubtitle: String,
        enSubtitle: String
    ) {
        self.ok = ok
        self.zhLabel = zhLabel
        self.enLabel = enLabel
        self.zhSubtitle = zhSubtitle
        self.enSubtitle = enSubtitle
    }
}

public struct DoctorCapabilityRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let ok: Bool
    public let isOptional: Bool
    public let zhStatus: String
    public let enStatus: String
    public let zhDetail: String
    public let enDetail: String
    public let copyCommand: String?

    public init(
        id: String,
        name: String,
        ok: Bool,
        isOptional: Bool,
        zhStatus: String,
        enStatus: String,
        zhDetail: String,
        enDetail: String,
        copyCommand: String?
    ) {
        self.id = id
        self.name = name
        self.ok = ok
        self.isOptional = isOptional
        self.zhStatus = zhStatus
        self.enStatus = enStatus
        self.zhDetail = zhDetail
        self.enDetail = enDetail
        self.copyCommand = copyCommand
    }
}

public struct GeneralGraphicsStackSummary: Equatable, Sendable {
    public let accelVKReady: Bool
    public let zhAccelVKStatus: String
    public let enAccelVKStatus: String
    public let zhAccelVKVersionBadge: String?
    public let enAccelVKVersionBadge: String?
    public let d3dMetalInstalled: Bool
    public let zhD3DMetalStatus: String
    public let enD3DMetalStatus: String

    public init(
        accelVKReady: Bool,
        zhAccelVKStatus: String,
        enAccelVKStatus: String,
        zhAccelVKVersionBadge: String?,
        enAccelVKVersionBadge: String?,
        d3dMetalInstalled: Bool,
        zhD3DMetalStatus: String,
        enD3DMetalStatus: String
    ) {
        self.accelVKReady = accelVKReady
        self.zhAccelVKStatus = zhAccelVKStatus
        self.enAccelVKStatus = enAccelVKStatus
        self.zhAccelVKVersionBadge = zhAccelVKVersionBadge
        self.enAccelVKVersionBadge = enAccelVKVersionBadge
        self.d3dMetalInstalled = d3dMetalInstalled
        self.zhD3DMetalStatus = zhD3DMetalStatus
        self.enD3DMetalStatus = enD3DMetalStatus
    }
}

/// Pure-Swift state presentation rules for `DoctorView` so status badges never contradict
/// the actual installed graphics layers or host runtime capabilities.
public enum DoctorPresentation {
    public static func graphicsBadge(
        hardwareD3D12Ready: Bool,
        d3dMetalInstalled: Bool,
        accelVKInstalled: Bool,
        dxvkInstalled: Bool,
        dxmtInstalled: Bool,
        toolVersion: String,
        airconvVersion: Int,
        nvidiaNVKReady: Bool = false
    ) -> DoctorGraphicsBadge {
        if d3dMetalInstalled && hardwareD3D12Ready {
            return DoctorGraphicsBadge(
                ok: true,
                zhLabel: "D3D12 Metal 3 就绪",
                enLabel: "D3D12 Metal 3 Ready",
                zhSubtitle: "工具 \(toolVersion) · AIRCONV v\(airconvVersion)",
                enSubtitle: "Tool \(toolVersion) · AIRCONV v\(airconvVersion)"
            )
        }
        if accelVKInstalled {
            return DoctorGraphicsBadge(
                ok: true,
                zhLabel: "AccelVK (RADV) 就绪",
                enLabel: "AccelVK (RADV) Ready",
                zhSubtitle: "工具 \(toolVersion) · AccelVK / Vulkan",
                enSubtitle: "Tool \(toolVersion) · AccelVK / Vulkan"
            )
        }
        if nvidiaNVKReady {
            return DoctorGraphicsBadge(
                ok: true,
                zhLabel: "NVIDIA NVK (Beta) 就绪",
                enLabel: "NVIDIA NVK (Beta) Ready",
                zhSubtitle: "工具 \(toolVersion) · NVIDIA NVK / Vulkan",
                enSubtitle: "Tool \(toolVersion) · NVIDIA NVK / Vulkan"
            )
        }
        let optionalLayers: [String] = [
            dxvkInstalled ? "DXVK" : nil,
            dxmtInstalled ? "DXMT" : nil,
        ].compactMap { $0 }
        if !optionalLayers.isEmpty {
            let joined = optionalLayers.joined(separator: " + ")
            return DoctorGraphicsBadge(
                ok: true,
                zhLabel: "\(joined) 就绪",
                enLabel: "\(joined) Ready",
                zhSubtitle: "工具 \(toolVersion) · 已安装可选图形层 \(joined)",
                enSubtitle: "Tool \(toolVersion) · Installed layer(s): \(joined)"
            )
        }
        return DoctorGraphicsBadge(
            ok: false,
            zhLabel: "仅内置 WineD3D（可在图形转译层下载 AccelVK / D3DMetal-x86）",
            enLabel: "Built-in WineD3D Only (Download AccelVK / D3DMetal-x86 in Graphics Layers)",
            zhSubtitle: "工具 \(toolVersion) · 未安装可选图形转译层",
            enSubtitle: "Tool \(toolVersion) · No optional graphics translation layer installed"
        )
    }

    /// Builds the DoctorView runtime & host-tool capability rows accurately reflecting
    /// Vulmet's native runtime installer (`vcrun2022`), auto-managed Winetricks, and optional `cabextract`.
    public static func capabilityRows(
        winetricksPath: String?,
        cabextractPath: String?,
        cabextractInstallHint: String = "brew install cabextract"
    ) -> [DoctorCapabilityRow] {
        let nativeRow = DoctorCapabilityRow(
            id: "native-runtimes",
            name: "核心运行库直装",
            ok: true,
            isOptional: false,
            zhStatus: "内置就绪",
            enStatus: "Built-in",
            zhDetail: "vcrun2022 (x64/x86) 由 Vulmet 原生直连下载与安装，无需 7z 或 winetricks",
            enDetail: "vcrun2022 (x64/x86) is natively downloaded & installed by Vulmet without 7z or winetricks",
            copyCommand: nil
        )

        let wtDetailZh = (winetricksPath?.isEmpty == false)
            ? "已由 Vulmet 自动托管（\(winetricksPath!)）"
            : "由 Vulmet 自动托管（首次安装长尾组件时自动下载至 Tools/winetricks）"
        let wtDetailEn = (winetricksPath?.isEmpty == false)
            ? "Auto-managed by Vulmet (\(winetricksPath!))"
            : "Auto-managed by Vulmet (downloaded automatically to Tools/winetricks on first long-tail verb)"
        let winetricksRow = DoctorCapabilityRow(
            id: "managed-winetricks",
            name: "winetricks",
            ok: true,
            isOptional: false,
            zhStatus: winetricksPath != nil ? "托管就绪" : "自动托管",
            enStatus: winetricksPath != nil ? "Managed" : "Auto-managed",
            zhDetail: wtDetailZh,
            enDetail: wtDetailEn,
            copyCommand: nil
        )

        let hasCab = cabextractPath?.isEmpty == false
        let cabRow = DoctorCapabilityRow(
            id: "optional-cabextract",
            name: "cabextract",
            ok: hasCab,
            isOptional: true,
            zhStatus: hasCab ? "就绪" : "可选",
            enStatus: hasCab ? "Ready" : "Optional",
            zhDetail: hasCab
                ? cabextractPath!
                : "可选：仅在通过 winetricks 解包旧版 CAB 组件（如 corefonts / d3dx）时需要，可运行：\(cabextractInstallHint)",
            enDetail: hasCab
                ? cabextractPath!
                : "Optional: only needed when unpacking legacy CAB verbs via winetricks (e.g. corefonts / d3dx): \(cabextractInstallHint)",
            copyCommand: hasCab ? nil : cabextractInstallHint
        )

        return [nativeRow, winetricksRow, cabRow]
    }

    /// Formats a Wine engine version string without introducing double prefixes such as `vwine-11.23`.
    public static func formatEngineVersion(_ rawVersion: String) -> String {
        let trimmed = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("wine-") || lower.hasPrefix("wine ") || lower.hasPrefix("winecx") {
            return trimmed
        }
        if (trimmed.first == "v" || trimmed.first == "V"),
           let second = trimmed.dropFirst().first,
           second.isASCII && second.isNumber {
            return trimmed
        }
        if let first = trimmed.first, first.isASCII && first.isNumber {
            return "v\(trimmed)"
        }
        return trimmed
    }

    /// Formats a graphics layer version badge, replacing raw local-import archive/folder stems
    /// (e.g. `AccelVK-macos-x86_64`) that lack a semantic version with a localized label.
    public static func formatLayerVersionBadge(_ rawVersion: String?, zhLocale: Bool) -> String? {
        guard let rawVersion else { return nil }
        let trimmed = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let hasSemanticVersion = trimmed.range(
            of: #"(?i)(?:^|[^a-z0-9])v?\d+\.\d+"#,
            options: .regularExpression
        ) != nil
        if hasSemanticVersion {
            return trimmed
        }

        let hasPlatformToken = trimmed.range(
            of: #"(?i)(?:^|[^a-z0-9])(macos|macosx|osx|darwin|x86_64|x86-64|amd64|x64|arm64|aarch64|universal)(?:$|[^a-z0-9])"#,
            options: .regularExpression
        ) != nil
        if hasPlatformToken {
            return zhLocale ? "本地导入" : "Local Import"
        }

        return trimmed
    }

    /// Builds the unified graphics stack summary for `GeneralSettingsView`, separating AccelVK
    /// readiness from optional D3DMetal-x86 status so installed stacks are never misreported.
    public static func graphicsStackSummary(
        accelVKInstalled: Bool,
        accelVKStackComplete: Bool,
        accelVKVersion: String?,
        d3dMetalInstalled: Bool,
        d3dMetalVersion: String?,
        airconvVersion: Int?
    ) -> GeneralGraphicsStackSummary {
        let zhAccelVKStatus: String
        let enAccelVKStatus: String
        if accelVKStackComplete {
            zhAccelVKStatus = "AccelVK (RADV) 已就绪"
            enAccelVKStatus = "AccelVK (RADV) Ready"
        } else if accelVKInstalled {
            zhAccelVKStatus = "AccelVK (RADV) 未完整安装"
            enAccelVKStatus = "AccelVK (RADV) Incomplete"
        } else {
            zhAccelVKStatus = "未安装"
            enAccelVKStatus = "Not Installed"
        }

        let zhAccelVKBadge = (accelVKInstalled || accelVKStackComplete)
            ? formatLayerVersionBadge(accelVKVersion, zhLocale: true)
            : nil
        let enAccelVKBadge = (accelVKInstalled || accelVKStackComplete)
            ? formatLayerVersionBadge(accelVKVersion, zhLocale: false)
            : nil

        let zhD3DMetalStatus: String
        let enD3DMetalStatus: String
        if d3dMetalInstalled {
            let zhVer = formatLayerVersionBadge(d3dMetalVersion, zhLocale: true)
            let enVer = formatLayerVersionBadge(d3dMetalVersion, zhLocale: false)
            zhD3DMetalStatus = formatD3DMetalStatusLine(versionBadge: zhVer, airconvVersion: airconvVersion)
            enD3DMetalStatus = formatD3DMetalStatusLine(versionBadge: enVer, airconvVersion: airconvVersion)
        } else {
            zhD3DMetalStatus = "D3DMetal-x86：未安装（可选）"
            enD3DMetalStatus = "D3DMetal-x86: Not Installed (Optional)"
        }

        return GeneralGraphicsStackSummary(
            accelVKReady: accelVKStackComplete,
            zhAccelVKStatus: zhAccelVKStatus,
            enAccelVKStatus: enAccelVKStatus,
            zhAccelVKVersionBadge: zhAccelVKBadge,
            enAccelVKVersionBadge: enAccelVKBadge,
            d3dMetalInstalled: d3dMetalInstalled,
            zhD3DMetalStatus: zhD3DMetalStatus,
            enD3DMetalStatus: enD3DMetalStatus
        )
    }

    private static func formatD3DMetalStatusLine(
        versionBadge: String?,
        airconvVersion: Int?
    ) -> String {
        if let versionBadge, !versionBadge.isEmpty {
            if versionBadge.localizedCaseInsensitiveContains("airconv") {
                return "D3DMetal-x86 · \(versionBadge)"
            }
            if let airconvVersion {
                return "D3DMetal-x86 \(versionBadge) · AIRCONV v\(airconvVersion)"
            }
            return "D3DMetal-x86 · \(versionBadge)"
        }
        if let airconvVersion {
            return "D3DMetal-x86 · AIRCONV v\(airconvVersion)"
        }
        return "D3DMetal-x86"
    }
}
