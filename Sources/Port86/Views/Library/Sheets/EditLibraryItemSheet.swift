import AppKit
import Port86Kit
import SwiftUI
import UniformTypeIdentifiers

private enum LibraryItemConfigTab: String, CaseIterable, Identifiable {
    case general
    case runner
    case advanced

    var id: String { rawValue }
}

struct EditLibraryItemSheet: View {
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
                LibraryItemIcon(item: draft, size: 32)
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
                            LibraryItemIcon(item: draft, size: 40)
                            Button(l10n.t("从 .exe 提取", "Extract from .exe")) {
                                Task {
                                    if let host = service.resolveHostPath(forPath: draft.exePath, item: draft) {
                                        let dst = store.iconDestinationPath(for: draft.id)
                                        if await service.extractIcon(exeHostPath: host, outPngPath: dst) {
                                            draft.iconPath = dst
                                        }
                                    }
                                }
                            }
                            Button(l10n.t("选择图片…", "Choose Image…")) {
                                let p = NSOpenPanel()
                                p.allowedContentTypes = [.png, .icns, .jpeg]
                                if p.runModal() == .OK, let u = p.url { draft.iconPath = u.path }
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
                        if canRebindContainer {
                            Picker(l10n.t("运行模式", "Mode"), selection: $draft.runnerMode) {
                                ForEach(LaunchTargetMode.allCases) { m in Text(m.title(l10n)).tag(m) }
                            }
                            .pickerStyle(.segmented)
                        } else {
                            LabeledContent(l10n.t("运行模式", "Mode")) {
                                Text(draft.runnerMode.title(l10n))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if draft.runnerMode == .crossoverBottle {
                            Picker(l10n.t("CrossOver 容器", "Bottle"), selection: $draft.selectedBottle) {
                                ForEach(service.bottlesResponse?.bottles ?? []) { b in Text(b.bottle).tag(b.bottle) }
                            }
                        } else {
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
                    }

                    Section(l10n.t("图形后端与区域设置", "Graphics & Locale")) {
                        GraphicsBackendPickerView(
                            selection: $draft.graphicsBackend,
                            runnerMode: draft.runnerMode,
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
                            l10n.t("原生性能监控浮层", "Performance HUD Overlay"),
                            selection: $draft.hudOverride
                        ) {
                            ForEach(HUDOverride.allCases) { ov in
                                Text(ov.title(l10n)).tag(ov)
                            }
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
                                l10n.t("关闭 Steam 网页硬件加速 (GPUAccelWebViews=0)", "Disable Steam WebView GPU Acceleration"),
                                isOn: $draft.steamAntiFlicker
                            )
                        }

                        if !isSteamEntry && (draft.chromiumCompatMode == .off || draft.graphicsBackend == .d3dmetal || draft.graphicsBackend == .accelvk) && !detectedDraftElectronMarkers.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkles")
                                    .foregroundStyle(Color.accentColor)
                                Text(l10n.t(
                                    "检测到 Electron / Chromium 特征（\(detectedDraftElectronMarkers.joined(separator: ", "))），建议使用 WineD3D + 软件渲染兜底。",
                                    "Detected Electron / Chromium markers (\(detectedDraftElectronMarkers.joined(separator: ", "))); WineD3D + Software Rendering Fallback is recommended."
                                ))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 4)
                                Button(l10n.t("一键开启", "Enable")) {
                                    draft.chromiumCompatMode = .softwareFallback
                                    draft.graphicsBackend = .wineNative
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.mini)
                            }
                            .padding(8)
                            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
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
                    if draft.graphicsBackend == .d3dmetal {
                        Section(l10n.t("D3DMetal-x86 调优", "D3DMetal-x86 Options")) {
                            Toggle("Metal HUD", isOn: $draft.options.hud)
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
                            Picker("DXVK_HUD", selection: $draft.dxvkHud) {
                                Text(l10n.t("默认（跟随 Metal HUD）", "Default (Follow HUD Toggle)")).tag("")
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
                            Toggle("DXMT_HUD=1", isOn: $draft.dxmtHud)
                        }
                    } else {
                        Section(l10n.t("WineD3D 选项", "WineD3D Options")) {
                            Toggle("Metal HUD", isOn: $draft.options.hud)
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
                        draft.runnerMode = .customWine
                        draft.winePrefix = originalWinePrefix
                        draft.containerID = ContainerID.wine(originalWinePrefix).rawValue
                    } else if draft.runnerMode == .customWine && !draft.winePrefix.isEmpty {
                        draft.containerID = ContainerID.wine(draft.winePrefix).rawValue
                    }
                    if isManagedSteamClient {
                        service.saveSteamClientConfig(from: draft)
                    } else {
                        store.update(draft)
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
    }

    private var isSteamEntry: Bool {
        draft.isSteamProduct || SteamCompat.isSteamExecutable(draft.exePath)
    }

    private var isSteamClientEntry: Bool {
        isManagedSteamClient || (!draft.isSteamGame && SteamCompat.isSteamExecutable(draft.exePath))
    }

    private var canRebindContainer: Bool {
        if draft.runnerMode == .crossoverBottle && originalWinePrefix.isEmpty {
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
            let meta = effectivePrefix.isEmpty
                ? [:]
                : WineFontManager.readPrefixMetadata(root: URL(fileURLWithPath: effectivePrefix, isDirectory: true))
            let slot = ContainerEngineSlotConfig.parse(metadata: meta)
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
        let isElectron = ChromiumCompatibility.isElectronOrChromiumApp(
            exePath: exe,
            mode: draft.chromiumCompatMode,
            prefixPath: draft.winePrefix
        )
        let resolution = service.backendResolution(for: draft)
        let effectiveBackend = GraphicsBackend(rawValue: resolution.effective.rawValue) ?? draft.graphicsBackend
        let backendKind = GraphicsBackendKind(rawValue: effectiveBackend.rawValue) ?? .wine
        let effectiveHUD = service.hudManager.effectiveMode(for: draft.hudOverride) != .off

        let baseEngine = service.resolveEffectiveEngine(for: draft).engine
        let wineBin = baseEngine?.runner ?? "/path/to/wine"
        let wineRoot = baseEngine?.wineRoot ?? draft.wineRoot
        let accelVKDir = service.installedLayerPath(for: .accelvk)
        let mesaCache = ShaderCacheManager.defaultMesaCacheRoot().path
        let vkd3dCache = ShaderCacheManager.defaultVKD3DCacheRoot().path
        let d3dMetalRT = service.resolvedRuntimePath

        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: backendKind,
            wineRoot: wineRoot.isEmpty ? "/path/to/wine" : wineRoot,
            frameworksDir: baseEngine?.frameworksDir,
            prefixPath: draft.winePrefix,
            accelVKDir: accelVKDir,
            vkd3dCacheDir: backendKind == .accelvk ? vkd3dCache : nil,
            mesaShaderCacheDir: backendKind == .accelvk ? mesaCache : nil,
            d3dMetalRuntimeDir: d3dMetalRT.isEmpty ? nil : d3dMetalRT,
            locale: draft.locale,
            userDLLOverrides: draft.dllOverrides,
            userEnv: draft.customEnv,
            baseEnv: [:],
            hudEnabled: effectiveHUD,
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
            sdlGameControllerConfig: draft.sdlGameControllerConfig
        ))

        let appArgs = ChromiumCompatibility.mergeLaunchArguments(
            mode: draft.chromiumCompatMode,
            existingArgs: splitArgs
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
        if draft.runnerMode == .crossoverBottle && draft.selectedBottle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return l10n.t("请选择目标 CrossOver 容器。", "Please select a CrossOver bottle.")
        }
        if draft.runnerMode == .customWine && draft.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return l10n.t("请选择目标 Wine 容器目录。", "Please select a target Wine prefix.")
        }
        return nil
    }

    private var detectedDraftElectronMarkers: [String] {
        if let hostExe = service.resolveHostPathStrict(forPath: draft.exePath, item: draft) {
            let res = ChromiumCompatibility.detectElectronOrChromium(
                forExecutable: URL(fileURLWithPath: hostExe)
            )
            if res.detected { return res.markers }
        }
        if let linked = draft.linkedSourceFolder, !linked.isEmpty {
            let res = ChromiumCompatibility.detectElectronOrChromium(
                atDirectory: URL(fileURLWithPath: linked)
            )
            if res.detected { return res.markers }
        }
        return []
    }

    private var softPathWarning: String? {
        if isManagedSteamClient {
            return nil
        }
        let exe = draft.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !exe.isEmpty && (exe.contains("/") || exe.contains("\\") || exe.contains(":")) {
            if service.resolveHostPathStrict(forPath: exe, item: draft) == nil {
                return l10n.t(
                    "提示：当前无法在磁盘定位该可执行文件，请检查路径或目标容器是否存在。",
                    "Warning: Executable path could not be resolved inside the target prefix/host."
                )
            }
        }
        let wd = draft.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !wd.isEmpty && (wd.contains("/") || wd.contains("\\") || wd.contains(":")) {
            if service.resolveHostPathStrict(forPath: wd, item: draft) == nil {
                return l10n.t(
                    "提示：工作目录当前在磁盘上不可见，请确认目录是否正确。",
                    "Warning: Working directory could not be resolved on disk."
                )
            }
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

