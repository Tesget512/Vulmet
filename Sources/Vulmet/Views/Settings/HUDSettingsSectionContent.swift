import AppKit
import SwiftUI
import VulmetKit

extension HUDBackend {
    @MainActor
    func hudTitle(_ l10n: L10n) -> String {
        switch self {
        case .off: return l10n.t("关闭", "Off")
        case .mangohud: return "MangoHud"
        case .mesa: return "Mesa Overlay"
        }
    }
}

extension MangoHUDPreset {
    @MainActor
    func hudTitle(_ l10n: L10n) -> String {
        switch self {
        case .minimal: return l10n.t("极简 FPS", "Minimal FPS")
        case .horizontal: return l10n.t("横向顶栏", "Top Bar")
        case .detailed: return l10n.t("详细监控卡片", "Detailed Card")
        case .custom: return l10n.t("自定义", "Custom")
        }
    }
}

struct HUDSettingsSectionContent: View {
    @ObservedObject var hudManager: PerformanceHUDManager
    @EnvironmentObject private var l10n: L10n

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ContainerLabeledRow(
                l10n.t("浮层后端", "HUD Backend"),
                subtitle: l10n.t("下次启动 AccelVK 游戏时生效。", "Applies on the next AccelVK launch.")
            ) {
                Picker(l10n.t("浮层后端", "HUD Backend"), selection: $hudManager.backend) {
                    ForEach(HUDBackend.allCases, id: \.self) { backend in
                        Text(backend == .mangohud
                             ? l10n.t("MangoHud（推荐）", "MangoHud (Recommended)")
                             : backend.hudTitle(l10n)).tag(backend)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 240)
            }

            switch hudManager.backend {
            case .off:
                EmptyView()
            case .mangohud:
                MangoHUDEditor(config: $hudManager.mango)
            case .mesa:
                ContainerLabeledRow(l10n.t("显示档位", "HUD Preset")) {
                    Picker("Mesa Overlay", selection: $hudManager.globalMode) {
                        ForEach([HUDDisplayMode.compact, .detailed]) { mode in
                            Text(mode.shortTitle(l10n)).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 240)
                }
                ContainerLabeledRow(l10n.t("停靠位置", "Screen Corner")) {
                    Picker(l10n.t("位置", "Position"), selection: $hudManager.corner) {
                        ForEach(HUDCorner.allCases) { corner in
                            Text(corner.title(l10n)).tag(corner)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }
            }
        }
    }
}

private struct MangoHUDEditor: View {
    @Binding var config: MangoHUDConfiguration
    @EnvironmentObject private var l10n: L10n
    @State private var advanced = false

    // Selecting Custom starts with the current combination, rather than resetting
    // all the checkboxes before the user has edited the first one.
    private var preset: Binding<MangoHUDPreset> {
        Binding(get: { config.preset }, set: { value in
            if value == .custom {
                config.preset = .custom
            } else {
                config = MangoHUDConfiguration(preset: value)
            }
        })
    }

    private var layout: Binding<MangoHUDLayout> {
        Binding(get: { config.layout }, set: { value in
            config.preset = .custom
            config.layout = value
        })
    }

    private func customBinding<Value>(_ keyPath: WritableKeyPath<MangoHUDConfiguration, Value>) -> Binding<Value> {
        Binding(get: { config[keyPath: keyPath] }, set: { value in
            config.preset = .custom
            config[keyPath: keyPath] = value
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(l10n.t("预设", "Preset"), selection: preset) {
                ForEach(MangoHUDPreset.allCases, id: \.self) { option in
                    Text(option.hudTitle(l10n)).tag(option)
                }
            }
            .pickerStyle(.segmented)

            MangoHUDPreview(config: config)

            ContainerFlowLayout(horizontalSpacing: 16) {
                Picker(l10n.t("布局", "Layout"), selection: layout) {
                    Text(l10n.t("横条", "Bar")).tag(MangoHUDLayout.horizontal)
                    Text(l10n.t("卡片", "Card")).tag(MangoHUDLayout.card)
                }
                .pickerStyle(.segmented)
                Picker(l10n.t("停靠位置", "Position"), selection: customBinding(\.position)) {
                    Text(l10n.t("左上", "Top Left")).tag(MangoHUDPosition.topLeft)
                    Text(l10n.t("顶部居中", "Top Center")).tag(MangoHUDPosition.topCenter)
                    Text(l10n.t("右上", "Top Right")).tag(MangoHUDPosition.topRight)
                    Text(l10n.t("左下", "Bottom Left")).tag(MangoHUDPosition.bottomLeft)
                    Text(l10n.t("底部居中", "Bottom Center")).tag(MangoHUDPosition.bottomCenter)
                    Text(l10n.t("右下", "Bottom Right")).tag(MangoHUDPosition.bottomRight)
                }
                Toggle(l10n.t("启动时隐藏", "Start hidden"), isOn: customBinding(\.startHidden))
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 20)], spacing: 8) {
                slider(l10n.t("字号", "Font size"), value: customBinding(\.fontSize), range: 12...48)
                slider(l10n.t("背景不透明度", "Background opacity"), value: customBinding(\.opacity), range: 0...100, unit: "%")
                slider(l10n.t("圆角", "Corner radius"), value: customBinding(\.rounding), range: 0...24)
            }

            Divider()
            metricGroup(l10n.t("画面", "Rendering"), [.fps, .frametime, .frameTiming, .engineVersion])
            metricGroup("GPU", [.gpuStats, .gpuTemp, .gpuCoreClock, .gpuPower, .vram, .gpuMemClock])
            metricGroup(l10n.t("系统", "System"), [.cpuStats, .ram])
            Divider()

            ContainerDisclosureSection(
                title: l10n.t("高级设置与组件", "Advanced & Component"),
                isExpanded: $advanced
            ) {
                ContainerLabeledRow(
                    l10n.t("显隐热键", "Toggle HUD"),
                    subtitle: l10n.t("仅在游戏窗口接收按键时有效。", "Requires keyboard events in the focused game window.")
                ) {
                    TextField("Shift_R+F12", text: customBinding(\.toggleHUD))
                        .font(.body.monospaced())
                        .frame(maxWidth: 200)
                }
                TextField(l10n.t("追加原始配置（逗号分隔）", "Extra options (comma-separated)"), text: customBinding(\.extra))
                    .font(.body.monospaced())
                Text(l10n.t("原始项可覆盖上方设置，预览不解析这些选项。", "Raw options can override these settings and aren't reflected in the preview."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
                MangoHUDComponentControls()
            }
        }
    }

    private func slider(_ title: String, value: Binding<Int>, range: ClosedRange<Int>, unit: String = "") -> some View {
        VStack(spacing: 3) {
            HStack {
                Text(title)
                Spacer()
                Text("\(value.wrappedValue)\(unit)").monospacedDigit()
            }
            .font(.caption)
            Slider(
                value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: 1
            ) { Text(title) }
            .labelsHidden()
            .controlSize(.small)
        }
    }

    private func metricGroup(_ title: String, _ metrics: [MangoHUDMetric]) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .frame(width: 78, alignment: .leading)
            ContainerFlowLayout(horizontalSpacing: 14) {
                ForEach(metrics, id: \.self) { metric in
                    Toggle(metric.title(l10n), isOn: Binding(
                        get: { config.effectiveMetrics.contains(metric) },
                        set: { config.setMetric(metric, enabled: $0) }
                    ))
                    .toggleStyle(.checkbox)
                }
            }
        }
    }
}

private extension MangoHUDMetric {
    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .fps: return "FPS"
        case .frametime: return l10n.t("帧时间", "Frame time")
        case .frameTiming: return l10n.t("帧时间曲线", "Frame time graph")
        case .engineVersion: return l10n.t("Vulkan API 版本", "Vulkan API version")
        case .gpuStats: return l10n.t("负载", "Load")
        case .gpuTemp: return l10n.t("温度", "Temperature")
        case .gpuCoreClock: return l10n.t("核心频率", "Core clock")
        case .gpuPower: return l10n.t("功耗", "Power")
        case .vram: return "VRAM"
        case .gpuMemClock: return l10n.t("显存频率", "Memory clock")
        case .cpuStats: return l10n.t("CPU 总负载", "CPU load")
        case .ram: return "RAM"
        }
    }
}

/// A scaled style swatch, not a sampler. Group child fields as MangoHud does,
/// and wrap long bars inside the settings pane rather than clipping metrics.
private struct MangoHUDPreview: View {
    let config: MangoHUDConfiguration
    @EnvironmentObject private var l10n: L10n

    private var alignment: Alignment {
        switch config.position {
        case .topLeft: return .topLeading
        case .topCenter: return .top
        case .topRight: return .topTrailing
        case .bottomLeft: return .bottomLeading
        case .bottomCenter: return .bottom
        case .bottomRight: return .bottomTrailing
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(l10n.t("样式预览 · 示例数据", "Style preview · Sample data"))
                .font(.caption)
                .foregroundStyle(.secondary)
            LinearGradient(colors: [.indigo, .teal.opacity(0.75), .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(height: 184)
                .overlay(alignment: alignment) {
                    if !config.effectiveMetrics.isEmpty {
                        Group {
                            if config.layout == .horizontal {
                                ContainerFlowLayout(horizontalSpacing: 12, verticalSpacing: 4) { rows }
                            } else {
                                VStack(alignment: .leading, spacing: 3) { rows }
                            }
                        }
                        .font(.system(size: 6 + CGFloat(config.fontSize) * 0.22, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(
                            Color.black.opacity(Double(config.opacity) / 100),
                            in: RoundedRectangle(cornerRadius: CGFloat(config.rounding) / 2)
                        )
                        .padding(8)
                    } else {
                        Text(l10n.t("请选择指标", "Select metrics below"))
                            .foregroundStyle(.white)
                            .padding()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    @ViewBuilder
    private var rows: some View {
        let enabled = config.effectiveMetrics
        if enabled.contains(.fps) {
            HStack(spacing: 6) {
                Text(enabled.contains(.engineVersion) ? "Vulkan" : "FPS").foregroundStyle(.green)
                Text("60")
                if enabled.contains(.frametime) { Text("16.7 ms") }
            }
        }
        if enabled.contains(.gpuStats) {
            HStack(spacing: 6) {
                Text("GPU").foregroundStyle(.cyan)
                Text("87%")
                if enabled.contains(.gpuTemp) { Text("63°C") }
                if enabled.contains(.gpuCoreClock) { Text("2100 MHz") }
                if enabled.contains(.gpuPower) { Text("140 W") }
            }
        }
        if enabled.contains(.vram) {
            HStack(spacing: 6) {
                Text("VRAM").foregroundStyle(.cyan)
                Text("5.2 GB")
                if enabled.contains(.gpuMemClock) { Text("1800 MHz") }
            }
        }
        if enabled.contains(.cpuStats) {
            HStack(spacing: 6) {
                Text("CPU").foregroundStyle(.yellow)
                Text("36%")
            }
        }
        if enabled.contains(.ram) {
            HStack(spacing: 6) {
                Text("RAM").foregroundStyle(.yellow)
                Text("9.6 GB")
            }
        }
        if enabled.contains(.frameTiming) {
            Path { path in
                let samples: [CGFloat] = [11, 10, 11, 8, 11, 12, 9, 11, 8, 10, 3, 9, 11, 10, 9, 10, 11, 10]
                path.addLines(samples.enumerated().map { CGPoint(x: CGFloat($0.offset) * 7, y: $0.element) })
            }
            .stroke(.green, lineWidth: 1.5)
            .frame(width: 120, height: 16)
            .accessibilityLabel(l10n.t("帧时间曲线", "Frame time graph"))
        }
    }
}

private struct MangoHUDComponentControls: View {
    @EnvironmentObject private var l10n: L10n
    @State private var status: MangoHUDComponent.Status?
    @State private var failure: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let status {
                ContainerLabeledRow(l10n.t("MangoHud 来源", "MangoHud source")) {
                    switch status.source {
                    case "bundled": BadgeChip(text: l10n.t("内置", "Bundled"), tint: .green)
                    case "override": BadgeChip(text: l10n.t("自定义覆盖", "Custom override"), tint: .blue)
                    default: BadgeChip(text: l10n.t("组件缺失", "Missing"), tint: .orange)
                    }
                }
                if status.invalidOverride {
                    Text(l10n.t("已忽略无效的覆盖版本。", "The invalid override was ignored."))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let directory = status.directory {
                    Text(directory)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(directory)
                }
                HStack {
                    Button(l10n.t("导入新版覆盖…", "Import Override…")) { chooseFolder() }
                    Button(l10n.t("恢复内置版本", "Restore Bundled")) { update { try $0.restore() } }
                        .disabled(status.bundledDirectory == nil || (status.source != "override" && !status.invalidOverride))
                    if busy { ProgressView().controlSize(.small) }
                }
                .controlSize(.small)
                .disabled(busy)
            }
            if let failure {
                Text(l10n.t("组件操作失败：\(failure)", "Component operation failed: \(failure)"))
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
        .onAppear { status = MangoHUDComponent().status() }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = l10n.t(
            "请选择可信的 MangoHud 包目录或其中的 explicit_layer.d 文件夹。",
            "Select a trusted MangoHud package folder or its explicit_layer.d directory."
        )
        guard panel.runModal() == .OK, let url = panel.url else { return }
        update { try $0.install(from: url) }
    }

    private func update(_ operation: @escaping @Sendable (MangoHUDComponent) throws -> Void) {
        busy = true
        failure = nil
        Task {
            let component = MangoHUDComponent()
            do {
                try await Task.detached(priority: .userInitiated) { try operation(component) }.value
            } catch {
                failure = error.localizedDescription
            }
            status = component.status()
            busy = false
        }
    }
}
