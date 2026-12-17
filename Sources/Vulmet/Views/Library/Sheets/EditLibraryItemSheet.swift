import AppKit
import VulmetKit
import SwiftUI
import UniformTypeIdentifiers

private enum LibraryItemConfigTab: String, CaseIterable, Identifiable {
    case general
    case runner
    case advanced

    var id: String { rawValue }
}

struct EditLibraryItemSheet: View {
    private struct DraftProbeKey: Equatable {
        let exePath: String
        let workingDir: String
        let winePrefix: String
        let effectivePrefix: String
        let linkedSourceFolder: String
        let isManagedSteamClient: Bool
        let hasPrefixSummary: Bool
    }

    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @EnvironmentObject var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    private let originalWinePrefix: String
    @State private var draft: LibraryItem
    @State private var newEnvKey: String = ""
    @State private var newEnvVal: String = ""
    @State private var newDllName: String = ""
    @State private var newDllMode: String = "n,b"
    @State private var selectedTab: LibraryItemConfigTab = .general
    @State private var showDebugOptions = false
    @State private var virtualDesktopPreset: VirtualDesktopPreset = .hd720
    @State private var copiedCommandPreview = false
    @State private var appliedPresetBanner: String?
    @State private var detectedDraftElectronMarkers: [String] = []
    @State private var exePathMissingOnDisk: Bool = false
    @State private var workingDirMissingOnDisk: Bool = false
    @State private var fallbackPrefixEngineSlot: ContainerEngineSlotConfig?
    @State private var hasCompletedInitialProbe: Bool = false
    @State private var iconRefreshToken: Int = 0
    @State private var optiScalerDeployedManifest: OptiScalerDeploymentManifest? = nil
    @State private var fsr4RestoreStatusText: String? = nil
    @State private var displayMetrics: HostDisplayMetrics = HostDisplayMetrics.currentMainScreen()

    init(service: BackendService, store: LibraryStore, item: LibraryItem) {
        self.service = service
        self.store = store
        self.originalWinePrefix = item.winePrefix
        _draft = State(initialValue: item)
        _virtualDesktopPreset = State(
            initialValue: VirtualDesktopPreset.matching(resolution: item.virtualDesktopResolution)
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                LibraryItemIcon(item: draft, size: 32, revision: store.coverRevision &+ iconRefreshToken)
                VStack(alignment: .leading, spacing: 1) {
                    Text(draft.title.isEmpty ? l10n.t("编辑程序配置", "Configure Program") : draft.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(l10n.t("程序配置", "Program Settings"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Menu {
                    ForEach(GameLaunchPresetKind.allCases) { preset in
                        Button {
                            applyPreset(preset)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(l10n.t(preset.titleZH, preset.titleEN))
                                Text(l10n.t(preset.summaryZH, preset.summaryEN))
                            }
                        }
                    }
                } label: {
                    Label(l10n.t("套用场景预设", "Apply Preset"), systemImage: "wand.and.stars")
                }
                .menuStyle(.borderlessButton)
                .controlSize(.small)
                .help(l10n.t("仅填充表单字段，点击「保存」后才落盘", "Fills form fields only; changes are saved when you click Save"))

                Picker("", selection: $selectedTab) {
                    Text(l10n.t("通用", "General")).tag(LibraryItemConfigTab.general)
                    Text(l10n.t("运行器与图形", "Runner & Graphics")).tag(LibraryItemConfigTab.runner)
                    Text(l10n.t("高级", "Advanced")).tag(LibraryItemConfigTab.advanced)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 260)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()

            if let appliedPresetBanner {
                HStack(spacing: 6) {
                    Image(systemName: "wand.and.stars")
                        .foregroundStyle(Color.accentColor)
                    Text(appliedPresetBanner)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button {
                        self.appliedPresetBanner = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.08))
                Divider()
            }

            Form {
                if selectedTab == .general {
                    Section(l10n.t("基本信息", "General")) {
                        TextField(l10n.t("名称", "Title"), text: $draft.title)
                        Picker(l10n.t("分类", "Category"), selection: $draft.category) {
                            ForEach(AppCategory.allCases) { c in Text(c.title(l10n)).tag(c) }
                        }
                        .pickerStyle(.segmented)
                    }

                    Section(l10n.t("路径与启动参数", "Executable & Arguments")) {
                        LabeledContent(l10n.t("可执行文件", "Executable")) {
                            HStack(spacing: 6) {
                                TextField("", text: $draft.exePath)
                                    .font(.caption.monospaced())
                                    .labelsHidden()
                                Button(l10n.t("浏览…", "Browse…")) { browseExecutable() }
                                    .controlSize(.small)
                            }
                        }
                        LabeledContent(l10n.t("工作目录", "Work Dir")) {
                            HStack(spacing: 6) {
                                TextField("", text: $draft.workingDir)
                                    .font(.caption.monospaced())
                                    .labelsHidden()
                                Button(l10n.t("浏览…", "Browse…")) { browseWorkingDirectory() }
                                    .controlSize(.small)
                            }
                        }
                        TextField(l10n.t("启动参数", "Arguments"), text: $draft.arguments)
                            .font(.caption.monospaced())
                    }

                    Section(l10n.t("图标", "Icon")) {
                        HStack(spacing: 8) {
                            LibraryItemIcon(item: draft, size: 40, revision: store.coverRevision &+ iconRefreshToken)
                            Button(l10n.t("从 .exe 提取", "Extract from .exe")) {
                                let rawExe = draft.exePath
                                let winePrefix = draft.winePrefix
                                let itemID = draft.id
                                let iconsDir = store.iconsDir
                                Task {
                                    let prepared = await Task.detached(priority: .userInitiated) { () -> (host: String, dst: String)? in
                                        guard let host = Self.resolveHostPathSync(forPath: rawExe, winePrefix: winePrefix) else {
                                            return nil
                                        }
                                        try? FileManager.default.createDirectory(at: iconsDir, withIntermediateDirectories: true)
                                        let dst = iconsDir.appendingPathComponent("\(itemID.uuidString).png").path
                                        return (host, dst)
                                    }.value
                                    guard let prepared else { return }
                                    if await service.extractIcon(exeHostPath: prepared.host, outPngPath: prepared.dst) {
                                        store.notifyArtworkChanged(paths: [prepared.dst])
                                        iconRefreshToken &+= 1
                                        draft.iconPath = prepared.dst
                                    }
                                }
                            }
                            Button(l10n.t("选择图片…", "Choose Image…")) {
                                let p = NSOpenPanel()
                                p.allowedContentTypes = [.png, .icns, .jpeg]
                                if p.runModal() == .OK, let u = p.url {
                                    AppIconCache.shared.invalidate(path: u.path)
                                    iconRefreshToken &+= 1
                                    draft.iconPath = u.path
                                }
                            }
                            if !draft.iconPath.isEmpty {
                                Button(l10n.t("清除", "Clear"), role: .destructive) { draft.iconPath = "" }
                            }
                            Spacer()
                        }
                        .controlSize(.small)
                    }
                }

                if selectedTab == .runner {
                    Section(l10n.t("运行器与容器", "Runner & Container")) {
                        if let legacyBottle = draft.legacyCrossOverBottleName {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text(l10n.t(
                                    "此条目原指向已停用的旧版 CrossOver 容器「\(legacyBottle)」。请在下方选择一个独立 Wine 容器并保存以完成迁移。",
                                    "This item previously targeted a retired CrossOver bottle ('\(legacyBottle)'). Choose a standalone Wine container below and save to migrate."
                                ))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                            Picker(l10n.t("Wine 引擎", "Wine Engine"), selection: $draft.wineRoot) {
                                Text(l10n.t(
                                    "跟随所属容器（\(containerEffectiveEngineLabel)）",
                                    "Follow Container (\(containerEffectiveEngineLabel))"
                                ))
                                .tag("")
                                ForEach(service.detectedWineEngines) { e in Text(e.pickerLabel(l10n)).tag(e.wineRoot) }
                                if !draft.wineRoot.isEmpty
                                    && !service.detectedWineEngines.contains(where: { $0.wineRoot == draft.wineRoot }) {
                                    Text(service.engineDisplayName(forWineRoot: draft.wineRoot))
                                        .tag(draft.wineRoot)
                                }
                            }
                            .accessibilityIdentifier("edit-item-engine-picker")

                            if canRebindContainer {
                                Picker(l10n.t("Wine 容器", "Container"), selection: $draft.winePrefix) {
                                if draft.winePrefix.isEmpty {
                                    Text(l10n.t("请选择目标 Wine 容器…", "Select a Wine Container…")).tag("")
                                }
                                    ForEach(service.prefixes) { p in Text(p.name).tag(p.path) }
                                    if !draft.winePrefix.isEmpty && !service.prefixes.contains(where: { $0.path == draft.winePrefix }) {
                                        Text(draft.winePrefix).tag(draft.winePrefix)
                                    }
                                }
                                .accessibilityIdentifier("edit-item-container-picker")
                                Text(ContainerIsolationPolicy.portableRebindHint(isChinese: l10n.language == .zhHans))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                LabeledContent(l10n.t("Wine 容器", "Container")) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "lock.fill")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(lockedContainerDisplayName)
                                            .font(.callout.weight(.medium))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    .accessibilityIdentifier("edit-item-container-locked")
                                }
                                Text(ContainerIsolationPolicy.lockedExplanation(isChinese: l10n.language == .zhHans))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("edit-item-container-locked-note")
                            }
                    }

                    Section(l10n.t("图形后端与区域设置", "Graphics & Locale")) {
                        GraphicsBackendPickerView(
                            selection: $draft.graphicsBackend,
                            service: service,
                            onNavigateToLayers: { dismiss() }
                        )

                        Picker(l10n.t("区域设置 (Locale)", "Locale"), selection: $draft.locale) {
                            ForEach(AppLocaleOption.all) { opt in
                                Text(l10n.t(opt.labelZh, opt.labelEn)).tag(opt.code)
                            }
                        }

                        Picker(
                            l10n.t("Electron / Chromium 兼容模式", "Electron / Chromium Compatibility"),
                            selection: $draft.chromiumCompatMode
                        ) {
                            ForEach(ChromiumCompatMode.allCases) { mode in
                                Text(mode.title(l10n)).tag(mode)
                            }
                        }

                        Text(draft.chromiumCompatMode.description(l10n))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Picker(
                            l10n.t("Vulkan 性能监控浮层", "Vulkan Performance HUD"),
                            selection: $draft.hudOverride
                        ) {
                            ForEach(HUDOverride.allCases) { ov in
                                Text(ov.title(l10n)).tag(ov)
                            }
                        }

                        Picker(
                            l10n.t("高分显示模式（HiDPI）", "HiDPI Display Mode"),
                            selection: $draft.hiDPIMode
                        ) {
                            ForEach(AppHiDPIMode.allCases) { mode in
                                Text(mode.title(l10n)).tag(mode)
                            }
                        }

                        let containerRetinaForDraft: Bool = {
                            let targetPrefix = originalWinePrefix.isEmpty ? draft.winePrefix : originalWinePrefix
                            return service.prefixSummary(forPath: targetPrefix)?.retinaMode
                                ?? ContainerDisplayPolicy.defaultRetinaMode
                        }()
                        let effectiveRetinaForDraft = draft.hiDPIMode.effectiveRetinaMode(
                            containerRetinaMode: containerRetinaForDraft
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(
                                ContainerDisplayPolicy.effectiveOutputSummary(
                                    metrics: displayMetrics,
                                    retinaEnabled: effectiveRetinaForDraft,
                                    isChinese: l10n.language == .zhHans
                                )
                            )
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            Text(draft.hiDPIMode.description(l10n))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if isSteamClientEntry {
                            Picker(
                                l10n.t("Steam UI 缩放倍率", "Steam UI Scaling"),
                                selection: $draft.steamUIScaleOverride
                            ) {
                                Text(l10n.t(
                                    "跟随全局设置（\(service.globalSteamUIScale.localizedLabelZH)）",
                                    "Follow Global Setting (\(service.globalSteamUIScale.localizedLabelEN))"
                                ))
                                .tag(SteamUIScaleMode?.none)
                                ForEach(SteamUIScaleMode.allCases) { mode in
                                    Text(mode.title(l10n)).tag(Optional(mode))
                                }
                            }

                            Toggle(
                                l10n.t(
                                    "Steam 客户端防闪烁与视频硬解保护",
                                    "Steam Client Anti-Flicker & Safe Video Decode"
                                ),
                                isOn: $draft.steamAntiFlicker
                            )

                            let previewBackendKind = GraphicsBackendKind(rawValue: draft.graphicsBackend.rawValue) ?? .wine
                            let previewPolicy = SteamWebViewPolicy.resolve(
                                backend: previewBackendKind,
                                antiFlickerEnabled: draft.steamAntiFlicker
                            )
                            Text(previewPolicy.summaryLabel(isChinese: l10n.language == .zhHans))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Picker(
                            l10n.t("网络代理边界", "Network Proxy Policy"),
                            selection: $draft.networkProxyMode
                        ) {
                            Text(l10n.t("跟随容器默认", "Inherit Container Default"))
                                .tag(NetworkProxyMode?.none)
                            ForEach(NetworkProxyMode.allCases) { mode in
                                Text(l10n.t(mode.labelZH, mode.labelEN))
                                    .tag(Optional(mode))
                            }
                        }
                        .pickerStyle(.menu)

                        if let overrideProxy = draft.networkProxyMode {
                            Text(l10n.t(overrideProxy.descriptionZH, overrideProxy.descriptionEN))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if !isSteamEntry && !detectedDraftElectronMarkers.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkles")
                                    .foregroundStyle(Color.accentColor)
                                Text(l10n.t(
                                    "检测到 Electron / Chromium 特征（\(detectedDraftElectronMarkers.joined(separator: ", "))），默认保持当前图形后端硬件加速并自动附加 --no-sandbox。若遇渲染异常可再手动切换软件渲染兜底。",
                                    "Detected Electron / Chromium markers (\(detectedDraftElectronMarkers.joined(separator: ", "))). Hardware acceleration is kept by default with --no-sandbox; enable Software Fallback only if rendering glitches occur."
                                ))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(8)
                            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }

                    if draft.graphicsBackend == .accelvk && !isSteamClientEntry {
                        Section(l10n.t("AMD FSR 4 / OptiScaler 超分", "AMD FSR 4 / OptiScaler Upscaling")) {
                            let useCustomBinding = Binding<Bool>(
                                get: { draft.fsr4Config != nil },
                                set: { enabled in
                                    if enabled {
                                        if draft.fsr4Config == nil {
                                            draft.fsr4Config = service.globalFSR4Config
                                        }
                                    } else {
                                        draft.fsr4Config = nil
                                    }
                                }
                            )

                            Toggle(
                                l10n.t("为此应用单独覆写 FSR 4 设置", "Override Global FSR 4 Settings for This App"),
                                isOn: useCustomBinding
                            )

                            if let probe = service.fsr4StackStatus?.probe {
                                HStack(spacing: 6) {
                                    Text(l10n.t("探测档位：", "Detected GPU Tier:"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    BadgeChip(
                                        text: probe.tier.isSupported
                                            ? "\(probe.tier.rawValue) · \(probe.recommendedModel?.rawValue ?? "auto")"
                                            : l10n.t("不支持 · 自动安全回退", "Unsupported · Safe Auto-Fallback"),
                                        tint: probe.tier.isSupported ? .green : .orange
                                    )
                                }
                            }

                            if draft.fsr4Config != nil {
                                let cfgBinding = Binding<FSR4Config>(
                                    get: { draft.fsr4Config ?? service.globalFSR4Config },
                                    set: { draft.fsr4Config = $0 }
                                )

                                Picker(l10n.t("FSR 4 升级模式", "FSR 4 Upgrade Mode"), selection: cfgBinding.mode) {
                                    Text(l10n.t("自动 (Auto)", "Auto")).tag(FSR4Mode.auto)
                                    Text(l10n.t("仅原生接管 (Native)", "Native Only")).tag(FSR4Mode.native)
                                    Text(l10n.t("OptiScaler 替换", "OptiScaler")).tag(FSR4Mode.optiscaler)
                                    Text(l10n.t("关闭 (Off)", "Off")).tag(FSR4Mode.off)
                                }

                                Toggle(
                                    l10n.t("显示 OptiScaler / FSR 4 信息水印", "Show FSR 4 / OptiScaler Watermark"),
                                    isOn: cfgBinding.watermark
                                )

                                Picker(l10n.t("模型档位覆写", "Model Tier Override"), selection: cfgBinding.model) {
                                    Text(l10n.t("自动探测 (Auto)", "Auto")).tag(FSR4Model.auto)
                                    Text("fp8 (RDNA 4)").tag(FSR4Model.fp8)
                                    Text("int8 (RDNA 3)").tag(FSR4Model.int8)
                                    Text("int8_lite (iGPU)").tag(FSR4Model.int8Lite)
                                    Text("int8_rdna2 (RDNA 2)").tag(FSR4Model.int8Rdna2)
                                }

                                Picker(l10n.t("帧生成策略 (MLFG)", "Frame Generation (MLFG)"), selection: cfgBinding.mlfg) {
                                    Text(l10n.t("自动 (Auto)", "Auto")).tag(FSR4MLFGMode.auto)
                                    Text(l10n.t("开启 (On)", "On")).tag(FSR4MLFGMode.on)
                                    Text(l10n.t("关闭 (Off)", "Off")).tag(FSR4MLFGMode.off)
                                }

                                Picker(l10n.t("OptiScaler 输入源", "OptiScaler Input Source"), selection: cfgBinding.optiScalerInput) {
                                    Text(l10n.t("自动 (Auto)", "Auto")).tag(OptiScalerInputMode.auto)
                                    Text("DLSS").tag(OptiScalerInputMode.dlss)
                                    Text("XeSS").tag(OptiScalerInputMode.xess)
                                    Text("FSR").tag(OptiScalerInputMode.fsr)
                                }

                                Toggle(
                                    l10n.t("OptiScaler 菜单 Overlay (OverlayMenu)", "OptiScaler Menu Overlay (OverlayMenu)"),
                                    isOn: cfgBinding.optiScalerOverlayMenu
                                )
                                Text(l10n.t(
                                    "默认关闭可避免 OptiInput 钩子干扰手柄/键盘输入；需要按 Insert 呼出菜单时再开启。",
                                    "Off by default to prevent OptiInput hooks from interfering with gamepad/keyboard input."
                                ))
                                .font(.caption2)
                                .foregroundStyle(.secondary)

                                Picker(l10n.t("OptiScaler DXGI 伪装 (Dxgi)", "OptiScaler DXGI Spoofing (Dxgi)"), selection: cfgBinding.optiScalerDxgiSpoof) {
                                    Text(l10n.t("自动 (Auto)", "Auto")).tag(OptiScalerDxgiSpoofMode.auto)
                                    Text(l10n.t("强制开启 (On)", "On")).tag(OptiScalerDxgiSpoofMode.on)
                                    Text(l10n.t("关闭 (Off)", "Off")).tag(OptiScalerDxgiSpoofMode.off)
                                }
                                Text(l10n.t(
                                    "如遇贴图或阴影异常，可将 DXGI 伪装设为「关闭」。",
                                    "Set to Off if this game exhibits texture or shadow artifacts."
                                ))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            } else {
                                Text(l10n.t(
                                    "当前跟随全局默认：模式=\(service.globalFSR4Config.mode.rawValue) · 模型=\(service.globalFSR4Config.model.rawValue) · 水印=\(service.globalFSR4Config.watermark ? "开" : "关")",
                                    "Inheriting global default: mode=\(service.globalFSR4Config.mode.rawValue), model=\(service.globalFSR4Config.model.rawValue), watermark=\(service.globalFSR4Config.watermark ? "on" : "off")"
                                ))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }

                            if optiScalerDeployedManifest != nil {
                                HStack(spacing: 8) {
                                    StatusPill(label: l10n.t("已部署 OptiScaler（可无损还原）", "OptiScaler Deployed (Reversible)"), ok: true)
                                    Spacer()
                                    Button(l10n.t("一键还原原目录", "Restore Game Files")) {
                                        let exe = draft.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
                                        let rawCwd = draft.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)
                                        let gameDir = rawCwd.isEmpty ? URL(fileURLWithPath: exe).deletingLastPathComponent().path : rawCwd
                                        Task {
                                            if let rep = await service.restoreOptiScaler(gameDir: gameDir, exePath: exe.isEmpty ? nil : exe) {
                                                optiScalerDeployedManifest = nil
                                                fsr4RestoreStatusText = l10n.t(
                                                    "已无损还原（移除 \(rep.removedFiles.count) 项，恢复 \(rep.restoredFiles.count) 项，SHA-256 校验通过）",
                                                    "Restored cleanly (removed \(rep.removedFiles.count), restored \(rep.restoredFiles.count), SHA-256 verified)"
                                                )
                                            }
                                        }
                                    }
                                    .controlSize(.small)
                                }
                            }
                            if let msg = fsr4RestoreStatusText {
                                Text(msg)
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                            }
                        }
                        .task(id: draft.exePath) {
                            await service.refreshFSR4Status()
                            let exe = draft.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
                            let rawCwd = draft.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)
                            let gameDir = rawCwd.isEmpty ? URL(fileURLWithPath: exe).deletingLastPathComponent().path : rawCwd
                            if !gameDir.isEmpty {
                                optiScalerDeployedManifest = await Task.detached(priority: .utility) {
                                    OptiScalerDeploymentManager.isDeployed(gameDir: gameDir, exePath: exe.isEmpty ? nil : exe)
                                }.value
                            }
                        }
                    }

                    Section(l10n.t("虚拟桌面与同步", "Virtual Desktop & Sync")) {
                        Picker(l10n.t("Wine 同步模式", "Wine Sync Mode"), selection: $draft.options.syncMode) {
                            ForEach(WineSyncMode.allCases) { mode in
                                Text(l10n.t(mode.labelZH, mode.labelEN)).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: draft.options.syncMode) { _, mode in
                            switch mode {
                            case .auto:
                                break
                            case .msync:
                                draft.options.msync = true
                                draft.options.esync = false
                            case .esync:
                                draft.options.msync = false
                                draft.options.esync = true
                            case .none:
                                draft.options.msync = false
                                draft.options.esync = false
                            }
                        }

                        Text(l10n.t(draft.options.syncMode.descriptionZH, draft.options.syncMode.descriptionEN))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Picker(l10n.t("手柄输入模式", "Gamepad Input Mode"), selection: $draft.gamepadMode) {
                            Text(l10n.t("跟随容器默认", "Inherit Container Setting")).tag(GamepadInputMode?.none)
                            ForEach(GamepadInputMode.allCases) { mode in
                                Text(l10n.t(mode.labelZH, mode.labelEN)).tag(Optional(mode))
                            }
                        }
                        .pickerStyle(.menu)

                        if let mode = draft.gamepadMode {
                            Text(l10n.t(mode.descriptionZH, mode.descriptionEN))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        TextField(
                            "SDL_GAMECONTROLLERCONFIG",
                            text: $draft.sdlGameControllerConfig,
                            prompt: Text(l10n.t("可选自定义 SDL 手柄映射字符串", "Optional custom SDL controller mapping"))
                        )
                        .font(.caption.monospaced())

                        Toggle(
                            l10n.t("在独立虚拟桌面窗口内运行 (explorer /desktop)", "Run inside Wine Virtual Desktop"),
                            isOn: $draft.virtualDesktopEnabled
                        )
                        if draft.virtualDesktopEnabled {
                            Picker(l10n.t("分辨率预设", "Resolution Preset"), selection: $virtualDesktopPreset) {
                                ForEach(VirtualDesktopPreset.allCases) { preset in
                                    Text(l10n.t(preset.labelZH, preset.labelEN)).tag(preset)
                                }
                            }
                            .pickerStyle(.segmented)
                            .onChange(of: virtualDesktopPreset) { _, nextPreset in
                                if nextPreset != .custom {
                                    draft.virtualDesktopResolution = nextPreset.rawValue
                                }
                            }

                            if virtualDesktopPreset == .custom {
                                LabeledContent(l10n.t("自定义分辨率", "Custom Resolution")) {
                                    TextField("1280x720", text: $draft.virtualDesktopResolution)
                                        .font(.caption.monospaced())
                                        .frame(width: 140)
                                }
                            }
                        }

                        Picker(l10n.t("帧率上限 (DXVK_FRAME_RATE)", "Frame Rate Cap (DXVK_FRAME_RATE)"), selection: $draft.dxvkFrameRate) {
                            ForEach(FrameRateCapPreset.allCases) { preset in
                                Text(preset.label(isChinese: l10n.language == .zhHans)).tag(preset.rawValue)
                            }
                            if FrameRateCapPreset(rawValue: draft.dxvkFrameRate) == nil {
                                Text("\(draft.dxvkFrameRate) FPS").tag(draft.dxvkFrameRate)
                            }
                        }
                        .pickerStyle(.menu)

                        TextField(
                            l10n.t("启动前命令", "Pre-launch Command"),
                            text: $draft.preLaunchCommand,
                            prompt: Text(l10n.t("可选 shell 预处理命令", "Optional shell hook"))
                        )
                        .font(.caption.monospaced())
                        Toggle(l10n.t("禁用着色器缓存", "Disable Shader Cache"), isOn: $draft.noCache)
                    }
                }

                if selectedTab == .advanced {
                    if draft.graphicsBackend == .accelvk {
                        Section(l10n.t("AccelVK (RADV / vkd3d-proton) 调优", "AccelVK (RADV / vkd3d-proton) Options")) {
                            Toggle(
                                l10n.t("平铺资源模拟 (emulate_tiled_resources)", "Emulate Tiled Resources (emulate_tiled_resources)"),
                                isOn: $draft.options.emulateTiledResources
                            )
                            .help(l10n.t(
                                "默认关闭。仅当游戏需要 CreateReservedResource（如 RE Engine）时开启，向 VKD3D_CONFIG 追加 emulate_tiled_resources。",
                                "Off by default. Enable only for games requiring CreateReservedResource (e.g. RE Engine) to append emulate_tiled_resources to VKD3D_CONFIG."
                            ))
                        }
                    } else if draft.graphicsBackend == .nvidiaNVK {
                        Section(l10n.t("NVIDIA NVK (Beta) 调优", "NVIDIA NVK (Beta) Options")) {
                            Toggle(
                                l10n.t("NVK 原生性能浮层 (WINE_NVK_HUD)", "NVK Native HUD (WINE_NVK_HUD)"),
                                isOn: $draft.options.nvkNativeHUD
                            )
                            .help(l10n.t(
                                "NVK 后端默认不挂载 MangoHud-macOS，开启此项将注入 WINE_NVK_HUD=fps,frametimes。",
                                "MangoHud-macOS is skipped on NVK; enables upstream WINE_NVK_HUD=fps,frametimes instead."
                            ))

                            Toggle(
                                l10n.t("DLSS Super Resolution（实验性）", "DLSS Super Resolution (Experimental)"),
                                isOn: $draft.options.nvkDLSSEnabled
                            )
                            .disabled(!service.nvkInspection.supportsDLSS)
                            .help(service.nvkInspection.supportsDLSS
                                ? l10n.t(
                                    "启用 DXVK_ENABLE_NVAPI=1、WINE_NVK_EXPERIMENTAL=dlss 并部署上游 NGX/NVAPI。",
                                    "Enables DXVK_ENABLE_NVAPI=1, WINE_NVK_EXPERIMENTAL=dlss, and deploys upstream NGX/NVAPI."
                                )
                                : l10n.t(
                                    "当前 NVK Provider 不支持 DLSS（需 2.6.4+ 含 NGX/NVAPI 与 wine_child_options=1）。",
                                    "Current NVK provider does not support DLSS (requires 2.6.4+ with NGX/NVAPI and wine_child_options=1)."
                                )
                            )

                            Toggle(
                                l10n.t("启用 MacDrvInputShim（相对鼠标修复）", "Enable MacDrvInputShim (Relative Mouse Fix)"),
                                isOn: $draft.options.nvkMacDrvInputShimEnabled
                            )
                            .help(l10n.t(
                                "可在 NVK 呈现链路排障时独立关闭。",
                                "Can be disabled independently when troubleshooting NVK presentation."
                            ))
                        }
                    } else if draft.graphicsBackend == .d3dmetal {
                        Section(l10n.t("D3DMetal-x86 调优", "D3DMetal-x86 Options")) {
                            Toggle(
                                l10n.t("Metal 性能浮层 (MTL_HUD_ENABLED)", "Metal Performance HUD (MTL_HUD_ENABLED)"),
                                isOn: $draft.options.hud
                            )
                            .help(l10n.t(
                                "启用 macOS 原生 Metal 性能浮层（注入 MTL_HUD_ENABLED=1），不挂载 MangoHud 或 NVK HUD。",
                                "Enables macOS native Metal Performance HUD (MTL_HUD_ENABLED=1); skips MangoHud and NVK HUD."
                            ))
                            Toggle("MetalFX Compat", isOn: $draft.options.metalfx)
                            Toggle("Spatial Upscale", isOn: $draft.options.metalfxSpatial)
                            DisclosureGroup(
                                l10n.t("开发者调试选项", "Developer Diagnostics"),
                                isExpanded: $showDebugOptions
                            ) {
                                Toggle("Extended HUD", isOn: $draft.options.extendedHud)
                                Toggle("DXR Raytracing", isOn: $draft.options.dxrEnabled)
                                Toggle("AMD GPU Errors", isOn: $draft.options.gpuErrors)
                                Toggle("MTL_DEBUG_LAYER", isOn: $draft.options.debugMetal)
                                Toggle(l10n.t("性能剖析 Profile", "Mullion Profile"), isOn: $draft.profile)
                            }
                        }
                    } else if draft.graphicsBackend == .dxvk {
                        Section(l10n.t("DXVK-macOS 调优", "DXVK-macOS Tuning")) {
                            Toggle(
                                l10n.t("Metal 性能浮层 (MTL_HUD_ENABLED)", "Metal Performance HUD (MTL_HUD_ENABLED)"),
                                isOn: $draft.options.hud
                            )
                            .help(l10n.t(
                                "启用 macOS 原生 Metal 性能浮层（注入 MTL_HUD_ENABLED=1），适用于 DXVK-macOS / MoltenVK 呈现路径。",
                                "Enables macOS native Metal Performance HUD (MTL_HUD_ENABLED=1) for the DXVK-macOS / MoltenVK presentation path."
                            ))
                            Picker("DXVK_HUD", selection: $draft.dxvkHud) {
                                Text(l10n.t("默认（关闭）", "Default (Off)")).tag("")
                                Text("fps,devinfo").tag("fps,devinfo")
                                Text("fps").tag("fps")
                                Text("full").tag("full")
                            }
                            LabeledContent(l10n.t("锁帧上限", "Frame Cap")) {
                                HStack(spacing: 6) {
                                    TextField("0", value: $draft.dxvkFrameRate, format: .number)
                                        .font(.caption.monospaced())
                                        .frame(width: 64)
                                    ForEach([0, 30, 60, 120, 144], id: \.self) { fps in
                                        Button(fps == 0 ? l10n.t("不限", "Uncapped") : "\(fps)") {
                                            draft.dxvkFrameRate = fps
                                        }
                                        .controlSize(.mini)
                                    }
                                }
                            }
                            Toggle(
                                l10n.t("关闭 MoltenVK Argument Buffers", "Disable MoltenVK Argument Buffers"),
                                isOn: $draft.dxvkDisableMetalArgBuffers
                            )
                        }
                    } else if draft.graphicsBackend == .dxmt {
                        Section(l10n.t("DXMT 调优", "DXMT Tuning")) {
                            Toggle(
                                l10n.t("Metal 性能浮层 (MTL_HUD_ENABLED)", "Metal Performance HUD (MTL_HUD_ENABLED)"),
                                isOn: $draft.options.hud
                            )
                            .help(l10n.t(
                                "启用 macOS 原生 Metal 性能浮层（注入 MTL_HUD_ENABLED=1），独立于 DXMT_HUD。",
                                "Enables macOS native Metal Performance HUD (MTL_HUD_ENABLED=1), independent of DXMT_HUD."
                            ))
                            Toggle("DXMT_HUD=1", isOn: $draft.dxmtHud)
                        }
                    } else {
                        Section(l10n.t("WineD3D 选项", "WineD3D Options")) {
                            Toggle(
                                l10n.t("Metal 性能浮层 (MTL_HUD_ENABLED)", "Metal Performance HUD (MTL_HUD_ENABLED)"),
                                isOn: $draft.options.hud
                            )
                            .help(l10n.t(
                                "启用 macOS 原生 Metal 性能浮层（注入 MTL_HUD_ENABLED=1），不挂载 MangoHud 或 NVK HUD。",
                                "Enables macOS native Metal Performance HUD (MTL_HUD_ENABLED=1); skips MangoHud and NVK HUD."
                            ))
                        }
                    }

                    Section(l10n.t("DLL 覆写 (WINEDLLOVERRIDES)", "DLL Overrides (WINEDLLOVERRIDES)")) {
                        HStack(spacing: 6) {
                            Text(l10n.t("预设", "Presets"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach([("winmm", "n,b"), ("version", "n,b"), ("dinput8", "n,b"), ("dsound", "n,b")], id: \.0) { dll, mode in
                                Button("+ \(dll)=\(mode)") { draft.dllOverrides[dll] = mode }
                                    .controlSize(.mini)
                            }
                            Spacer()
                        }

                        ForEach(draft.dllOverrides.keys.sorted(), id: \.self) { dll in
                            HStack {
                                Text("\(dll) = \(draft.dllOverrides[dll] ?? "")")
                                    .font(.caption.monospaced())
                                Spacer()
                                Button(role: .destructive) {
                                    draft.dllOverrides.removeValue(forKey: dll)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }

                        HStack(spacing: 6) {
                            TextField("winmm", text: $newDllName)
                                .frame(width: 150)
                            Picker("", selection: $newDllMode) {
                                Text("n,b (原生优先)").tag("n,b")
                                Text("b,n (内置优先)").tag("b,n")
                                Text("n (仅原生)").tag("n")
                                Text("b (仅内置)").tag("b")
                            }
                            .labelsHidden()
                            .frame(width: 140)
                            Button(l10n.t("添加", "Add")) {
                                let raw = newDllName.trimmingCharacters(in: .whitespacesAndNewlines)
                                let clean = raw.lowercased().hasSuffix(".dll") ? String(raw.dropLast(4)) : raw
                                guard !clean.isEmpty else { return }
                                draft.dllOverrides[clean] = newDllMode
                                newDllName = ""
                            }
                            .controlSize(.small)
                        }
                    }

                    Section(l10n.t("环境变量", "Environment Variables")) {
                        ForEach(draft.customEnv.keys.sorted(), id: \.self) { key in
                            HStack {
                                Text("\(key)=\(draft.customEnv[key] ?? "")")
                                    .font(.caption.monospaced())
                                Spacer()
                                Button(role: .destructive) {
                                    draft.customEnv.removeValue(forKey: key)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        HStack(spacing: 6) {
                            TextField("KEY", text: $newEnvKey).frame(width: 150)
                            TextField("VALUE", text: $newEnvVal)
                            Button(l10n.t("添加", "Add")) {
                                let k = newEnvKey.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !k.isEmpty else { return }
                                draft.customEnv[k] = newEnvVal
                                newEnvKey = ""
                                newEnvVal = ""
                            }
                            .controlSize(.small)
                        }
                    }

                    Section(l10n.t("预览最终生效命令与环境变量", "Effective Launch Command & Environment Preview")) {
                        let preview = buildEffectiveCommandPreview()
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(l10n.t(
                                    "只读实时预览（反映当前未保存的调优与环境变量，方便终端排错）",
                                    "Read-only live preview reflecting current settings for easy troubleshooting."
                                ))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(preview.copyableShellPreview, forType: .string)
                                    copiedCommandPreview = true
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                        copiedCommandPreview = false
                                    }
                                } label: {
                                    Label(
                                        copiedCommandPreview
                                            ? l10n.t("已复制", "Copied")
                                            : l10n.t("一键复制", "Copy Command"),
                                        systemImage: copiedCommandPreview ? "checkmark" : "doc.on.doc"
                                    )
                                }
                                .controlSize(.small)
                            }

                            ScrollView([.vertical, .horizontal]) {
                                Text(preview.copyableShellPreview)
                                    .font(.system(size: 11, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8)
                            }
                            .frame(minHeight: 110, maxHeight: 170)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color(nsColor: .textBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                            )
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider()
            if let err = hardValidationError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
                    Text(err).font(.caption2).foregroundStyle(.red)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.08))
            } else if let warn = softPathWarning {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(warn).font(.caption2).foregroundStyle(.orange)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.08))
            }
            HStack {
                if isManagedSteamClient {
                    Button(l10n.t("恢复默认配置", "Reset to Defaults"), role: .destructive) {
                        service.resetSteamClientConfig()
                        dismiss()
                    }
                } else {
                    Button(l10n.t("删除条目", "Delete"), role: .destructive) {
                        store.delete(id: draft.id)
                        dismiss()
                    }
                }
                Button {
                    promptAndExportAppShortcut(for: draft, service: service, l10n: l10n)
                } label: {
                    Label(l10n.t("导出 .app 快捷方式…", "Export .app Shortcut…"), systemImage: "square.and.arrow.up.on.square")
                }
                Spacer()
                Button(l10n.t("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(l10n.t("保存", "Save")) {
                    draft.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.exePath = draft.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.workingDir = draft.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)
                    // Defense-in-depth: strictly preserve container binding for container-bound / Steam items.
                    if !canRebindContainer && !originalWinePrefix.isEmpty {
                        draft.winePrefix = originalWinePrefix
                        draft.legacyCrossOverBottleName = nil
                        draft.containerID = ContainerID.wine(originalWinePrefix).rawValue
                    } else if !draft.winePrefix.isEmpty {
                        draft.legacyCrossOverBottleName = nil
                        draft.containerID = ContainerID.wine(draft.winePrefix).rawValue
                    }
                    if isManagedSteamClient {
                        service.saveSteamClientConfig(from: draft)
                    } else {
                        store.update(draft)
                    }
                    let savedDraft = draft
                    Task {
                        await service.syncAppHiDPIRule(for: savedDraft, store: store)
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(hardValidationError != nil)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 660, height: 620)
        .task(id: draftProbeKey) {
            await runDebouncedDraftProbe(for: draftProbeKey)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displayMetrics = HostDisplayMetrics.currentMainScreen()
        }
        .onAppear {
            displayMetrics = HostDisplayMetrics.currentMainScreen()
        }
    }

    private var draftProbeKey: DraftProbeKey {
        let effectivePrefix = originalWinePrefix.isEmpty ? draft.winePrefix : originalWinePrefix
        return DraftProbeKey(
            exePath: draft.exePath.trimmingCharacters(in: .whitespacesAndNewlines),
            workingDir: draft.workingDir.trimmingCharacters(in: .whitespacesAndNewlines),
            winePrefix: draft.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines),
            effectivePrefix: effectivePrefix.trimmingCharacters(in: .whitespacesAndNewlines),
            linkedSourceFolder: draft.linkedSourceFolder?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            isManagedSteamClient: isManagedSteamClient,
            hasPrefixSummary: service.prefixSummary(forPath: effectivePrefix) != nil
        )
    }

    private var isSteamEntry: Bool {
        draft.isSteamProduct || SteamCompat.isSteamExecutable(draft.exePath)
    }

    private var isSteamClientEntry: Bool {
        isManagedSteamClient || (!draft.isSteamGame && SteamCompat.isSteamExecutable(draft.exePath))
    }

    private var canRebindContainer: Bool {
        if draft.isLegacyCrossOverItem && originalWinePrefix.isEmpty {
            return true
        }
        let effectivePrefix = originalWinePrefix.isEmpty ? draft.winePrefix : originalWinePrefix
        return ContainerIsolationPolicy.canRebindContainer(
            exePath: draft.exePath,
            currentPrefix: effectivePrefix,
            isSteamProduct: isSteamEntry
        )
    }

    private var lockedContainerDisplayName: String {
        let effectivePrefix = originalWinePrefix.isEmpty ? draft.winePrefix : originalWinePrefix
        if let summary = service.prefixSummary(forPath: effectivePrefix) {
            return summary.name
        }
        let last = URL(fileURLWithPath: effectivePrefix).lastPathComponent
        return last.isEmpty ? l10n.t("当前容器", "Current Container") : last
    }

    private var containerEffectiveEngineLabel: String {
        let effectivePrefix = originalWinePrefix.isEmpty ? draft.winePrefix : originalWinePrefix
        let resolution: EngineResolution
        if let summary = service.prefixSummary(forPath: effectivePrefix) {
            resolution = service.resolveEffectiveEngine(for: summary).resolution
        } else {
            let slot = fallbackPrefixEngineSlot ?? ContainerEngineSlotConfig(
                followGlobalEngine: true,
                pinnedWineRoot: nil,
                lastBootedWineRoot: nil
            )
            resolution = ContainerEnginePolicy.resolveEffectiveWineRoot(
                itemWineRoot: nil,
                containerWineRoot: slot.pinnedWineRoot,
                containerFollowsGlobal: slot.followGlobalEngine,
                globalDefaultWineRoot: service.preferredWineRoot
            )
        }
        let name = service.engineDisplayName(forWineRoot: resolution.wineRoot)
        return name.isEmpty ? l10n.t("默认引擎", "Default Engine") : name
    }

    private func applyPreset(_ kind: GameLaunchPresetKind) {
        let engineCaps = service.resolveEffectiveEngine(for: draft).engine?.resolvedCapabilities
        let hasAMDRDNA = service.recommendedDefaultBackend(isElectron: false) == .accelvk
        let accelVKInstalled = service.isLayerInstalled(.accelvk)
        let patch = GameLaunchPresets.buildPatch(
            for: kind,
            context: GameLaunchPresetContext(
                hasAMDRDNA: hasAMDRDNA,
                accelVKInstalled: accelVKInstalled,
                hasNVIDIAGPU: service.nvidiaDetection.hasNVIDIAGPU,
                nvidiaNVKReady: service.isNVIDIANVKReady,
                engineSupportsMsync: engineCaps?.supportsMsync ?? true
            )
        )
        if let locale = patch.locale {
            draft.locale = locale
        }
        if let backend = patch.graphicsBackend,
           let mapped = GraphicsBackend(rawValue: backend.rawValue) {
            draft.graphicsBackend = mapped
        }
        if let syncMode = patch.syncMode {
            draft.options.syncMode = syncMode
        }
        if let msync = patch.msync {
            draft.options.msync = msync
        }
        if let esync = patch.esync {
            draft.options.esync = esync
        }
        if let noCache = patch.noCache {
            draft.noCache = noCache
        }
        if let compat = patch.chromiumCompatMode {
            draft.chromiumCompatMode = compat
        }
        for (dll, mode) in patch.mergedDLLOverrides {
            draft.dllOverrides[dll] = mode
        }
        if !patch.appendArguments.isEmpty {
            draft.arguments = GameLaunchPresets.mergeArguments(existing: draft.arguments, append: patch.appendArguments)
        }
        for (key, value) in patch.mergedEnv {
            draft.customEnv[key] = value
        }
        appliedPresetBanner = l10n.t(
            "已填充「\(kind.titleZH)」预设，请检查后点击「保存」生效。",
            "Filled \"\(kind.titleEN)\" preset. Click Save to apply."
        )
    }

    private func buildEffectiveCommandPreview() -> EffectiveLaunchCommandPreview {
        let exe = draft.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let splitArgs = service.splitShellArgs(draft.arguments)
        let rawCwd = draft.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let workDir = WineLaunchEnvironment.resolveLaunchWorkingDirectory(
            workingDir: rawCwd.isEmpty ? nil : rawCwd,
            exePath: exe,
            prefixPath: draft.winePrefix
        )
        let isElectron = (draft.chromiumCompatMode != .off) || !detectedDraftElectronMarkers.isEmpty
        let resolution = service.backendResolution(for: draft)
        let effectiveBackend = GraphicsBackend(rawValue: resolution.effective.rawValue) ?? draft.graphicsBackend
        let backendKind = GraphicsBackendKind(rawValue: effectiveBackend.rawValue) ?? .wine
        let hudSettings = service.hudManager.effectiveSettings(for: draft.hudOverride)

        let baseEngine: WineEngineInfo?
        if let summary = service.prefixSummary(forPath: draft.winePrefix) {
            let resolved = ContainerEnginePolicy.resolveEffectiveWineRoot(
                itemWineRoot: draft.wineRoot,
                containerWineRoot: summary.wineRoot,
                containerFollowsGlobal: summary.followGlobalEngine,
                globalDefaultWineRoot: service.preferredWineRoot
            )
            baseEngine = service.resolveWineEngine(forRoot: resolved.wineRoot)
        } else {
            let slot = fallbackPrefixEngineSlot ?? ContainerEngineSlotConfig(
                followGlobalEngine: true,
                pinnedWineRoot: nil,
                lastBootedWineRoot: nil
            )
            let resolved = ContainerEnginePolicy.resolveEffectiveWineRoot(
                itemWineRoot: draft.wineRoot,
                containerWineRoot: slot.pinnedWineRoot,
                containerFollowsGlobal: slot.followGlobalEngine,
                globalDefaultWineRoot: service.preferredWineRoot
            )
            baseEngine = service.resolveWineEngine(forRoot: resolved.wineRoot)
        }
        let wineBin = baseEngine?.runner ?? "/path/to/wine"
        let wineRoot = baseEngine?.wineRoot ?? draft.wineRoot
        let accelVKDir = service.installedLayerPath(for: .accelvk)
        let mesaCache = backendKind == .nvidiaNVK
            ? ShaderCacheManager.defaultNVKMesaCacheRoot().path
            : ShaderCacheManager.defaultMesaCacheRoot().path
        let vkd3dCache = backendKind == .nvidiaNVK
            ? ShaderCacheManager.defaultNVKVKD3DCacheRoot().path
            : ShaderCacheManager.defaultVKD3DCacheRoot().path
        let d3dMetalRT = service.resolvedRuntimePath
        let containerEmulateTiled = service.prefixSummary(forPath: draft.winePrefix)?.emulateTiledResources ?? false
        let effectiveEmulateTiled = draft.options.emulateTiledResources || containerEmulateTiled
        let prefixSnap = service.prefixSummary(forPath: draft.winePrefix)
        let effectiveNVKHUD = draft.options.nvkNativeHUD || (prefixSnap?.nvkNativeHUD ?? false)
        let effectiveNVKDLSS = (draft.options.nvkDLSSEnabled || (prefixSnap?.nvkDLSSEnabled ?? false))
            && service.nvkInspection.supportsDLSS
        let effectiveNVKShim = draft.options.nvkMacDrvInputShimEnabled && (prefixSnap?.nvkMacDrvInputShimEnabled ?? true)
        let effectiveMetalHUD = draft.options.hud || (prefixSnap?.metalHUDEnabled ?? false)

        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: backendKind,
            wineRoot: wineRoot.isEmpty ? "/path/to/wine" : wineRoot,
            frameworksDir: baseEngine?.frameworksDir,
            prefixPath: draft.winePrefix,
            accelVKDir: accelVKDir,
            vkd3dCacheDir: (backendKind == .accelvk || backendKind == .nvidiaNVK) ? vkd3dCache : nil,
            mesaShaderCacheDir: (backendKind == .accelvk || backendKind == .nvidiaNVK) ? mesaCache : nil,
            d3dMetalRuntimeDir: d3dMetalRT.isEmpty ? nil : d3dMetalRT,
            locale: draft.locale,
            userDLLOverrides: draft.dllOverrides,
            userEnv: draft.customEnv,
            baseEnv: [:],
            hudSettings: backendKind == .accelvk ? hudSettings : nil,
            metalHUDEnabled: backendKind.supportsMetalHUD && effectiveMetalHUD,
            syncMode: draft.options.syncMode,
            msync: draft.options.msync,
            esync: draft.options.esync,
            dxvkDisableMetalArgBuffers: draft.dxvkDisableMetalArgBuffers,
            dxvkHud: draft.dxvkHud,
            dxvkFrameRate: draft.dxvkFrameRate,
            dxmtHud: draft.dxmtHud,
            isElectronOrChromium: isElectron,
            workingDir: workDir,
            engineCapabilities: baseEngine?.resolvedCapabilities,
            gamepadMode: draft.gamepadMode,
            sdlGameControllerConfig: draft.sdlGameControllerConfig,
            emulateTiledResources: effectiveEmulateTiled,
            nvkProviderDir: backendKind == .nvidiaNVK ? service.nvkInspection.rootPath : nil,
            nvkSupportsD3D12: backendKind == .nvidiaNVK && service.nvkInspection.supportsD3D12,
            nvkSupportsDLSS: backendKind == .nvidiaNVK && service.nvkInspection.supportsDLSS,
            nvkNativeHUDEnabled: backendKind == .nvidiaNVK && effectiveNVKHUD,
            nvkDLSSEnabled: backendKind == .nvidiaNVK && effectiveNVKDLSS,
            nvkMacDrvInputShimEnabled: effectiveNVKShim
        ))

        let appArgs = ChromiumCompatibility.mergeLaunchArguments(
            mode: draft.chromiumCompatMode,
            existingArgs: splitArgs,
            isElectronOrChromium: !isSteamEntry && isElectron,
            backend: backendKind
        )
        let wineArgs = WineCommandInvocation.buildWineArguments(
            exePath: exe.isEmpty ? "<executable.exe>" : exe,
            appArguments: appArgs,
            virtualDesktopEnabled: draft.virtualDesktopEnabled,
            virtualDesktopResolution: draft.virtualDesktopResolution
        )
        return LaunchCommandPreviewBuilder.build(
            executablePath: wineBin,
            arguments: wineArgs,
            environment: env,
            userEnvKeys: Set(draft.customEnv.keys),
            workingDirectory: workDir,
            preLaunchCommand: draft.preLaunchCommand
        )
    }

    private var isManagedSteamClient: Bool {
        draft.isManagedSteamClient
            || (draft.isSteamProduct && !store.items.contains(where: { $0.id == draft.id }))
    }

    private var hardValidationError: String? {
        if draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return l10n.t("应用名称不能为空。", "Title cannot be empty.")
        }
        if isManagedSteamClient {
            return nil
        }
        if draft.exePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return l10n.t("可执行文件路径不能为空。", "Executable path cannot be empty.")
        }
        if draft.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return l10n.t("请选择目标 Wine 容器目录。", "Please select a target Wine prefix.")
        }
        return nil
    }

    private var softPathWarning: String? {
        if isManagedSteamClient {
            return nil
        }
        let exe = draft.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.looksLikeFilesystemPath(exe) && exePathMissingOnDisk {
            return l10n.t(
                "提示：当前无法在磁盘定位该可执行文件，请检查路径或目标容器是否存在。",
                "Warning: Executable path could not be resolved inside the target prefix/host."
            )
        }
        let wd = draft.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.looksLikeFilesystemPath(wd) && workingDirMissingOnDisk {
            return l10n.t(
                "提示：工作目录当前在磁盘上不可见，请确认目录是否正确。",
                "Warning: Working directory could not be resolved on disk."
            )
        }
        return nil
    }

    @MainActor
    private func runDebouncedDraftProbe(for key: DraftProbeKey) async {
        if hasCompletedInitialProbe {
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
        }

        let result = await Task.detached(priority: .utility) { () -> (
            markers: [String],
            exeMissing: Bool,
            wdMissing: Bool,
            slot: ContainerEngineSlotConfig?
        ) in
            let hostExe = Self.resolveHostPathStrictSync(forPath: key.exePath, winePrefix: key.winePrefix)
            let exeMissing = !key.isManagedSteamClient
                && Self.looksLikeFilesystemPath(key.exePath)
                && hostExe == nil
            let wdMissing = !key.isManagedSteamClient
                && Self.looksLikeFilesystemPath(key.workingDir)
                && Self.resolveHostPathStrictSync(forPath: key.workingDir, winePrefix: key.winePrefix) == nil

            var markers: [String] = []
            if let hostExe {
                let res = ChromiumCompatibility.detectElectronOrChromium(
                    forExecutable: URL(fileURLWithPath: hostExe)
                )
                if res.detected {
                    markers = res.markers
                }
            }
            if markers.isEmpty && !key.linkedSourceFolder.isEmpty {
                let res = ChromiumCompatibility.detectElectronOrChromium(
                    atDirectory: URL(fileURLWithPath: key.linkedSourceFolder)
                )
                if res.detected {
                    markers = res.markers
                }
            }

            let slot: ContainerEngineSlotConfig?
            if !key.hasPrefixSummary && !key.effectivePrefix.isEmpty {
                let meta = WineFontManager.readPrefixMetadata(
                    root: URL(fileURLWithPath: key.effectivePrefix, isDirectory: true)
                )
                slot = ContainerEngineSlotConfig.parse(metadata: meta)
            } else {
                slot = nil
            }

            return (markers, exeMissing, wdMissing, slot)
        }.value

        guard !Task.isCancelled else { return }
        detectedDraftElectronMarkers = result.markers
        exePathMissingOnDisk = result.exeMissing
        workingDirMissingOnDisk = result.wdMissing
        fallbackPrefixEngineSlot = result.slot
        hasCompletedInitialProbe = true
    }

    private nonisolated static func looksLikeFilesystemPath(_ value: String) -> Bool {
        !value.isEmpty && (value.contains("/") || value.contains("\\") || value.contains(":"))
    }

    private nonisolated static func resolveHostPathStrictSync(forPath rawPath: String, winePrefix: String) -> String? {
        let fm = FileManager.default
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if fm.fileExists(atPath: trimmed) {
            return trimmed
        }
        if trimmed.count >= 2 && trimmed[trimmed.index(after: trimmed.startIndex)] == ":" && trimmed.uppercased().hasPrefix("C") {
            guard !winePrefix.isEmpty else { return nil }
            let rel = String(trimmed.dropFirst(2))
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let host = URL(fileURLWithPath: winePrefix).appendingPathComponent("drive_c").appendingPathComponent(rel).path
            return fm.fileExists(atPath: host) ? host : nil
        }
        return nil
    }

    private nonisolated static func resolveHostPathSync(forPath rawPath: String, winePrefix: String) -> String? {
        if let strict = resolveHostPathStrictSync(forPath: rawPath, winePrefix: winePrefix) {
            return strict
        }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2 && trimmed[trimmed.index(after: trimmed.startIndex)] == ":" && trimmed.uppercased().hasPrefix("C"),
           !winePrefix.isEmpty {
            let rel = String(trimmed.dropFirst(2))
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let host = URL(fileURLWithPath: winePrefix).appendingPathComponent("drive_c").appendingPathComponent(rel).path
            return URL(fileURLWithPath: host).deletingLastPathComponent().path
        }
        return nil
    }

    private func normalizeComparablePath(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "\\")
            .lowercased()
        while s.count > 3 && s.hasSuffix("\\") {
            s.removeLast()
        }
        return s
    }

    private func windowsParentDirectory(_ rawExe: String) -> String {
        let trimmed = rawExe.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let idx = trimmed.lastIndex(where: { $0 == "\\" || $0 == "/" }) {
            let prefix = String(trimmed[..<idx])
            if prefix.count == 2 && prefix.last == ":" {
                return prefix + "\\"
            }
            return prefix
        }
        return ""
    }

    private func browseExecutable() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.allowedContentTypes = ["exe", "msi", "bat", "cmd"].compactMap { UTType(filenameExtension: $0) }
        panel.message = l10n.t(
            "选择 Windows 可执行文件 (.exe / .msi / .bat / .cmd)",
            "Choose a Windows executable (.exe / .msi / .bat / .cmd)"
        )
        if let dirURL = service.initialDirectoryURL(for: draft.exePath, item: draft) {
            panel.directoryURL = dirURL
        }
        guard panel.runModal() == .OK, let pickedURL = panel.url else { return }

        let oldExeParentNorm = normalizeComparablePath(windowsParentDirectory(draft.exePath))
        let oldHostParentNorm = normalizeComparablePath(
            service.resolveHostPath(forPath: draft.exePath, item: draft)
                .map { URL(fileURLWithPath: $0).deletingLastPathComponent().path } ?? ""
        )
        let currentWorkNorm = normalizeComparablePath(draft.workingDir)

        let newExePath = service.hostPathToContainerPath(pickedURL, item: draft)
        let newWorkDir = service.hostPathToContainerPath(pickedURL.deletingLastPathComponent(), item: draft)
        draft.exePath = newExePath

        if currentWorkNorm.isEmpty
            || (!oldExeParentNorm.isEmpty && currentWorkNorm == oldExeParentNorm)
            || (!oldHostParentNorm.isEmpty && currentWorkNorm == oldHostParentNorm) {
            draft.workingDir = newWorkDir
        }
    }

    private func browseWorkingDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.message = l10n.t("选择程序运行时的工作目录", "Choose working directory for launching this app")
        let seedPath = draft.workingDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? draft.exePath : draft.workingDir
        if let dirURL = service.initialDirectoryURL(for: seedPath, item: draft) {
            panel.directoryURL = dirURL
        }
        guard panel.runModal() == .OK, let pickedURL = panel.url else { return }
        draft.workingDir = service.hostPathToContainerPath(pickedURL, item: draft)
    }
}

