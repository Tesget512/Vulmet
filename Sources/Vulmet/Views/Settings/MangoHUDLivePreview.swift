import AppKit
import Darwin
import Foundation
import IOKit
import SwiftUI
import VulmetKit

/// Real-time macOS hardware telemetry + live simulated game frame metrics for the Settings HUD preview.
struct MangoHUDTelemetrySnapshot: Equatable, Sendable {
    var fps: Double = 60.0
    var frametimeMs: Double = 16.6
    var minFrametimeMs: Double = 14.2
    var maxFrametimeMs: Double = 19.8
    var frametimeSamples: [Double] = Array(repeating: 16.6, count: 120)

    var gpuLoad: Int?
    var gpuTemp: Int?
    var gpuCoreClock: Int?
    var gpuPower: Double?
    var vramUsedGiB: Double?
    var gpuMemClock: Int?
    var cpuLoad: Int = 0
    var cpuModelName: String = ""
    var ramUsedGiB: Double = 0.0
    var hasRealGPU: Bool = false
}

/// Lightweight Darwin IOKit / Mach hardware telemetry reader matching MangoHud-macOS's
/// `macos_gpu_ioaccel.cpp` and `macos_cpu_mem.cpp` data sources.
final class MangoHUDHostTelemetryReader: @unchecked Sendable {
    private struct CPUTickSample {
        var user: UInt64 = 0
        var system: UInt64 = 0
        var idle: UInt64 = 0
        var nice: UInt64 = 0
    }

    private var previousCPU: CPUTickSample?
    private lazy var cachedCPUModel: String = Self.readCPUModelName()

    struct HardwareReading: Sendable {
        var gpuLoad: Int?
        var gpuTemp: Int?
        var gpuCoreClock: Int?
        var gpuPower: Double?
        var vramUsedGiB: Double?
        var gpuMemClock: Int?
        var cpuLoad: Int
        var cpuModelName: String
        var ramUsedGiB: Double
        var hasRealGPU: Bool
    }

    func read() -> HardwareReading {
        let gpu = readIOAcceleratorMetrics()
        let cpu = readCPULoadPercent()
        let ram = readRAMUsedGiB()
        return HardwareReading(
            gpuLoad: gpu.load,
            gpuTemp: gpu.temp,
            gpuCoreClock: gpu.coreClock,
            gpuPower: gpu.power,
            vramUsedGiB: gpu.vramUsedGiB,
            gpuMemClock: gpu.memClock,
            cpuLoad: cpu,
            cpuModelName: cachedCPUModel,
            ramUsedGiB: ram,
            hasRealGPU: gpu.found
        )
    }

    static func readCPUModelName() -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        var size = buffer.count
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0, size > 0 else {
            return ""
        }
        buffer[buffer.count - 1] = 0
        return String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct GPUReading {
        var found = false
        var load: Int?
        var temp: Int?
        var coreClock: Int?
        var memClock: Int?
        var power: Double?
        var vramUsedGiB: Double?
    }

    private func readIOAcceleratorMetrics() -> GPUReading {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return GPUReading()
        }
        defer { IOObjectRelease(iterator) }

        var fallback: GPUReading?
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }

            guard let statsRef = IORegistryEntryCreateCFProperty(
                service,
                "PerformanceStatistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue(),
            let stats = statsRef as? [String: Any] else {
                continue
            }

            var reading = GPUReading(found: true)
            if let v = Self.doubleValue(stats["Device Utilization %"]) ?? Self.doubleValue(stats["GPU Activity(%)"]) {
                reading.load = Int(v.rounded())
            }
            if let v = Self.doubleValue(stats["Temperature(C)"]) {
                reading.temp = Int(v.rounded())
            }
            if let v = Self.doubleValue(stats["Core Clock(MHz)"]) {
                reading.coreClock = Int(v.rounded())
            }
            if let v = Self.doubleValue(stats["Memory Clock(MHz)"]) {
                reading.memClock = Int(v.rounded())
            }
            if let v = Self.doubleValue(stats["Total Power(W)"]) {
                reading.power = v
            }
            if let used = Self.doubleValue(stats["vramUsedBytes"]) ?? Self.doubleValue(stats["inUseVidMemoryBytes"]) {
                reading.vramUsedGiB = max(0.0, used) / (1024.0 * 1024.0 * 1024.0)
            }

            let vendorID = Self.parentPCIVendorID(of: service)
            if vendorID == 0x1002 {
                return reading
            }
            if fallback == nil {
                fallback = reading
            }
        }
        return fallback ?? GPUReading()
    }

    private static func parentPCIVendorID(of service: io_registry_entry_t) -> UInt32? {
        var entry: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &entry) == KERN_SUCCESS else {
            return nil
        }
        while entry != 0 {
            if let raw = IORegistryEntryCreateCFProperty(
                entry,
                "vendor-id" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() {
                if let data = raw as? Data, data.count >= 4 {
                    let value = UInt32(data[0])
                        | (UInt32(data[1]) << 8)
                        | (UInt32(data[2]) << 16)
                        | (UInt32(data[3]) << 24)
                    IOObjectRelease(entry)
                    return value
                }
                if let num = raw as? NSNumber {
                    IOObjectRelease(entry)
                    return num.uint32Value
                }
            }
            var next: io_registry_entry_t = 0
            let rc = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &next)
            IOObjectRelease(entry)
            if rc != KERN_SUCCESS { break }
            entry = next
        }
        return nil
    }

    private static func doubleValue(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        return nil
    }

    private func readCPULoadPercent() -> Int {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0
        let rc = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfo,
            &numCPUInfo
        )
        guard rc == KERN_SUCCESS, let info = cpuInfo else { return 0 }
        defer {
            let size = vm_size_t(Int(numCPUInfo) * MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        var total = CPUTickSample()
        let stride = Int(CPU_STATE_MAX)
        for cpu in 0..<Int(numCPUs) {
            let base = cpu * stride
            total.user += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            total.system += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            total.idle += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            total.nice += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
        }

        defer { previousCPU = total }
        guard let prev = previousCPU else { return 0 }
        let dUser = total.user >= prev.user ? total.user - prev.user : 0
        let dSys = total.system >= prev.system ? total.system - prev.system : 0
        let dIdle = total.idle >= prev.idle ? total.idle - prev.idle : 0
        let dNice = total.nice >= prev.nice ? total.nice - prev.nice : 0
        let active = dUser + dSys + dNice
        let sum = active + dIdle
        guard sum > 0 else { return 0 }
        return min(100, max(0, Int((Double(active) * 100.0 / Double(sum)).rounded())))
    }

    private func readRAMUsedGiB() -> Double {
        var memSize: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname("hw.memsize", &memSize, &size, nil, 0) == 0, memSize > 0 else {
            return 0.0
        }
        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let rc = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard rc == KERN_SUCCESS else { return 0.0 }
        let pageSize = UInt64(vm_kernel_page_size)
        let reclaimablePages = UInt64(vmStats.free_count)
            + UInt64(vmStats.inactive_count)
            + UInt64(vmStats.speculative_count)
        let available = min(memSize, reclaimablePages &* pageSize)
        return Double(memSize - available) / (1024.0 * 1024.0 * 1024.0)
    }
}

@MainActor
final class MangoHUDLivePreviewModel: ObservableObject {
    @Published private(set) var snapshot = MangoHUDTelemetrySnapshot()

    private let reader = MangoHUDHostTelemetryReader()
    private var frameTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private var phase: Double = 0
    private var tickCount: Int = 0
    private var samples: [Double] = []

    init() {
        var initial: [Double] = []
        initial.reserveCapacity(120)
        for idx in 0..<120 {
            let t = Double(idx) * 0.14
            let ms = 14.2 + sin(t) * 1.4 + sin(t * 2.7) * 0.6
            initial.append(ms)
        }
        samples = initial
        snapshot.frametimeSamples = initial
        snapshot.cpuModelName = MangoHUDHostTelemetryReader.readCPUModelName()
        updateDerivedFrameMetrics()
    }

    func start() {
        guard frameTask == nil else { return }
        frameTask = Task { [weak self] in
            while !Task.isCancelled {
                // Matches MangoHud's ~500 ms sampling cadence while keeping the scrolling curve smooth
                // and avoiding SwiftUI List layout / Accessibility churn.
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, let self else { break }
                self.stepFrameSimulation()
            }
        }
        telemetryTask = Task { [weak self] in
            guard let self else { return }
            let reader = self.reader
            while !Task.isCancelled {
                let hw = await Task.detached(priority: .utility) {
                    reader.read()
                }.value
                guard !Task.isCancelled else { break }
                var next = self.snapshot
                next.gpuLoad = hw.gpuLoad
                next.gpuTemp = hw.gpuTemp
                next.gpuCoreClock = hw.gpuCoreClock
                next.gpuPower = hw.gpuPower
                next.vramUsedGiB = hw.vramUsedGiB
                next.gpuMemClock = hw.gpuMemClock
                next.cpuLoad = hw.cpuLoad
                next.cpuModelName = hw.cpuModelName
                next.ramUsedGiB = hw.ramUsedGiB
                next.hasRealGPU = hw.hasRealGPU
                if next != self.snapshot {
                    self.snapshot = next
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func stop() {
        frameTask?.cancel()
        frameTask = nil
        telemetryTask?.cancel()
        telemetryTask = nil
    }

    private func stepFrameSimulation() {
        // Advance 3 frame points per 350 ms tick so the 120-sample curve scrolls crisply at low CPU cost.
        for _ in 0..<3 {
            tickCount += 1
            phase += 0.16
            let wave = 14.6 + sin(phase * 0.65) * 1.7 + cos(phase * 1.9) * 0.8 + sin(phase * 4.3) * 0.35
            let hitch: Double = (tickCount % 47 == 0) ? Double.random(in: 5.5...10.5) : 0.0
            let jitter = Double.random(in: -0.45...0.45)
            let nextMs = min(46.0, max(6.5, wave + hitch + jitter))
            if samples.count >= 120 {
                samples.removeFirst()
            }
            samples.append(nextMs)
        }
        var next = snapshot
        next.frametimeSamples = samples
        let recentWindow = samples.suffix(12)
        let avgMs = recentWindow.reduce(0, +) / Double(max(1, recentWindow.count))
        next.frametimeMs = avgMs
        next.fps = max(1.0, 1000.0 / avgMs)
        next.minFrametimeMs = samples.min() ?? avgMs
        next.maxFrametimeMs = samples.max() ?? avgMs
        snapshot = next
    }

    private func updateDerivedFrameMetrics() {
        let recentWindow = samples.suffix(12)
        let avgMs = recentWindow.reduce(0, +) / Double(max(1, recentWindow.count))
        snapshot.frametimeMs = avgMs
        snapshot.fps = max(1.0, 1000.0 / avgMs)
        snapshot.minFrametimeMs = samples.min() ?? avgMs
        snapshot.maxFrametimeMs = samples.max() ?? avgMs
    }
}

/// Exact MangoHud-macOS default palette (`overlay_params.cpp:944-979`).
private enum MangoHUDPalette {
    static let gpu = Color(red: 0x2E / 255.0, green: 0x97 / 255.0, blue: 0x62 / 255.0)
    static let cpu = Color(red: 0x2E / 255.0, green: 0x97 / 255.0, blue: 0xCB / 255.0)
    static let vram = Color(red: 0xAD / 255.0, green: 0x64 / 255.0, blue: 0xC1 / 255.0)
    static let ram = Color(red: 0xC2 / 255.0, green: 0x66 / 255.0, blue: 0x93 / 255.0)
    static let engine = Color(red: 0xEB / 255.0, green: 0x5B / 255.0, blue: 0x5B / 255.0)
    static let frametime = Color(red: 0x00 / 255.0, green: 0xFF / 255.0, blue: 0x00 / 255.0)
    static let separator = Color(red: 0xAD / 255.0, green: 0x64 / 255.0, blue: 0xC1 / 255.0)
    static let background = Color(red: 0x02 / 255.0, green: 0x02 / 255.0, blue: 0x02 / 255.0)
    static let text = Color.white
}

/// 1:1 style simulation strictly aligned with `MangoHud-macOS` (`overlay.cpp`, `hud_elements.cpp`,
/// `font.cpp`, `overlay_params.cpp`) driven by live frame pacing + real macOS host hardware telemetry.
struct MangoHUDLivePreviewView: View {
    let config: MangoHUDConfiguration
    let isOverlayVisible: Bool
    @StateObject private var model = MangoHUDLivePreviewModel()
    @EnvironmentObject private var l10n: L10n

    /// Proportional scale mapping MangoHud's pixel font size (12...48, default 24) cleanly into the preview stage.
    private static let previewScale: CGFloat = 0.54

    private var effectiveFontSize: CGFloat {
        CGFloat(min(48, max(12, config.fontSize))) * Self.previewScale
    }

    private var smallFontSize: CGFloat {
        // Exact MangoHud ratio from `src/font.cpp`: `font_size * 0.55f`.
        max(6.5, effectiveFontSize * 0.55)
    }

    private var cornerRadius: CGFloat {
        CGFloat(min(24, max(0, config.rounding))) * Self.previewScale
    }

    private var backgroundAlpha: Double {
        Double(min(100, max(0, config.opacity))) / 100.0
    }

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

    private var enabled: Set<MangoHUDMetric> {
        config.effectiveMetrics
    }

    private var isFPSOnly: Bool {
        enabled == [.fps]
    }

    private var cpuLabelText: String {
        if config.showCPUModel, !model.snapshot.cpuModelName.isEmpty {
            return model.snapshot.cpuModelName
        }
        return "CPU"
    }

    private var valueColumnWidth: CGFloat {
        // Matches `ralign_width = CalcTextSize("A").x * 4` in `overlay.cpp:684`.
        effectiveFontSize * 2.5
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isOverlayVisible ? Color.green : Color.secondary)
                    .frame(width: 7, height: 7)
                Text(l10n.t("实时模拟预览 · 宿主机硬件遥测", "Live Preview · Host Hardware Telemetry"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if !isOverlayVisible {
                    Text(l10n.t("游戏内已隐藏", "Hidden in game"))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                } else if config.startHidden {
                    Text(l10n.t("默认隐藏（热键唤出）", "Hidden on start"))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }
            }

            ZStack(alignment: alignment) {
                previewBackdrop
                if enabled.isEmpty {
                    Text(l10n.t("请选择至少一项监控指标", "Select at least one metric below"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(12)
                } else {
                    hudWindow
                        .padding(10)
                        .opacity(isOverlayVisible ? 1.0 : 0.42)
                }
            }
            .frame(maxWidth: .infinity)
            // Constant game-viewport height across all presets/layouts prevents SwiftUI List
            // row-height invalidation loops during segmented-control clicks.
            .frame(height: 244)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 1)
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(l10n.t("MangoHud 实时模拟预览", "MangoHud Live Preview"))
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    /// Neutral dark game-scene viewport so `#020202` translucency, rounding, text outline,
    /// and `#00FF00` frametime lines match in-game appearance without loud gradient tinting.
    private var previewBackdrop: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.11, green: 0.13, blue: 0.15),
                        Color(red: 0.16, green: 0.19, blue: 0.20),
                        Color(red: 0.08, green: 0.09, blue: 0.10),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                Canvas { context, size in
                    let horizonY = size.height * 0.56
                    var horizon = Path()
                    horizon.move(to: CGPoint(x: 0, y: horizonY))
                    horizon.addLine(to: CGPoint(x: size.width, y: horizonY))
                    context.stroke(horizon, with: .color(.white.opacity(0.06)), lineWidth: 1)

                    let vanish = CGPoint(x: size.width * 0.5, y: horizonY)
                    for i in -5...5 {
                        var ray = Path()
                        ray.move(to: vanish)
                        ray.addLine(to: CGPoint(
                            x: size.width * 0.5 + CGFloat(i) * size.width * 0.18,
                            y: size.height
                        ))
                        context.stroke(ray, with: .color(.white.opacity(0.035)), lineWidth: 1)
                    }
                    for step in 1...4 {
                        let frac = CGFloat(step * step) / 16.0
                        let y = horizonY + (size.height - horizonY) * frac
                        var line = Path()
                        line.move(to: CGPoint(x: 0, y: y))
                        line.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(line, with: .color(.white.opacity(0.03)), lineWidth: 1)
                    }
                }
                RadialGradient(
                    colors: [Color.clear, Color.black.opacity(0.35)],
                    center: .center,
                    startRadius: min(geo.size.width, geo.size.height) * 0.25,
                    endRadius: max(geo.size.width, geo.size.height) * 0.78
                )
            }
        }
    }

    @ViewBuilder
    private var hudWindow: some View {
        Group {
            if isFPSOnly {
                outlinedText(String(format: "%.0f", model.snapshot.fps), color: MangoHUDPalette.text)
                    .padding(.horizontal, max(5, effectiveFontSize * 0.45))
                    .padding(.vertical, max(3, effectiveFontSize * 0.24))
            } else if config.layout == .horizontal {
                horizontalHUDContent
                    .padding(.horizontal, max(6, effectiveFontSize * 0.42))
                    .padding(.vertical, max(4, effectiveFontSize * 0.25))
            } else {
                cardHUDContent
                    .padding(.horizontal, max(7, effectiveFontSize * 0.45))
                    .padding(.vertical, max(5, effectiveFontSize * 0.35))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(MangoHUDPalette.background.opacity(backgroundAlpha))
        )
    }

    // MARK: - Horizontal Bar Layout (`horizontal=1`)

    private enum HorizontalGroupKind: Hashable {
        case fps, gpu, vram, cpu, ram, engineVersion, frameTiming
    }

    private var activeHorizontalGroups: [HorizontalGroupKind] {
        var out: [HorizontalGroupKind] = []
        if enabled.contains(.fps) { out.append(.fps) }
        if enabled.contains(.gpuStats) { out.append(.gpu) }
        if enabled.contains(.vram) { out.append(.vram) }
        if enabled.contains(.cpuStats) { out.append(.cpu) }
        if enabled.contains(.ram) { out.append(.ram) }
        if enabled.contains(.engineVersion) { out.append(.engineVersion) }
        if enabled.contains(.frameTiming) { out.append(.frameTiming) }
        return out
    }

    private var horizontalHUDContent: some View {
        let groups = activeHorizontalGroups
        return HStack(alignment: .center, spacing: 0) {
            ForEach(Array(groups.enumerated()), id: \.element) { idx, kind in
                HStack(alignment: .center, spacing: 0) {
                    horizontalGroupView(kind)
                    if idx + 1 < groups.count {
                        horizontalSeparator
                    }
                }
            }
        }
        .lineLimit(1)
    }

    private var horizontalSeparator: some View {
        let sepHeight = max(8, effectiveFontSize * 0.85)
        return ZStack {
            Rectangle()
                .fill(Color.black)
                .frame(width: 3, height: sepHeight + 2)
            Rectangle()
                .fill(MangoHUDPalette.separator)
                .frame(width: 1, height: sepHeight)
        }
        .padding(.horizontal, max(5, effectiveFontSize * 0.42))
    }

    @ViewBuilder
    private func horizontalGroupView(_ kind: HorizontalGroupKind) -> some View {
        let snap = model.snapshot
        let gap = max(4, effectiveFontSize * 0.35)
        switch kind {
        case .fps:
            HStack(alignment: .top, spacing: gap) {
                outlinedText("FPS", color: MangoHUDPalette.engine)
                outlinedText(String(format: "%.0f", snap.fps), color: MangoHUDPalette.text)
                if enabled.contains(.frametime) {
                    metricCell(value: String(format: "%.1f", snap.frametimeMs), smallUnit: "ms")
                }
            }
        case .gpu:
            HStack(alignment: .top, spacing: gap) {
                outlinedText("GPU", color: MangoHUDPalette.gpu)
                if let load = snap.gpuLoad {
                    metricCell(value: "\(load)", fullUnit: "%")
                }
                if enabled.contains(.gpuTemp), let temp = snap.gpuTemp {
                    metricCell(value: "\(temp)", fullUnit: "°C")
                }
                if enabled.contains(.gpuCoreClock), let clock = snap.gpuCoreClock {
                    metricCell(value: "\(clock)", smallUnit: "MHz")
                }
                if enabled.contains(.gpuPower), let power = snap.gpuPower {
                    metricCell(value: formatPower(power), smallUnit: "W")
                }
            }
        case .vram:
            HStack(alignment: .top, spacing: gap) {
                outlinedText("VRAM", color: MangoHUDPalette.vram)
                if let vram = snap.vramUsedGiB {
                    metricCell(value: String(format: "%.1f", vram), smallUnit: "GiB")
                }
                if enabled.contains(.gpuMemClock), let memClock = snap.gpuMemClock {
                    metricCell(value: "\(memClock)", smallUnit: "MHz")
                }
            }
        case .cpu:
            HStack(alignment: .top, spacing: gap) {
                outlinedText(cpuLabelText, color: MangoHUDPalette.cpu)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                metricCell(value: "\(snap.cpuLoad)", fullUnit: "%")
            }
        case .ram:
            HStack(alignment: .top, spacing: gap) {
                outlinedText("RAM", color: MangoHUDPalette.ram)
                metricCell(value: String(format: "%.1f", snap.ramUsedGiB), smallUnit: "GiB")
            }
        case .engineVersion:
            outlinedText("2.14.1/1.4.305", color: MangoHUDPalette.engine)
        case .frameTiming:
            frametimeGraph(
                width: 150 * Self.previewScale,
                height: max(10, effectiveFontSize * 0.85)
            )
        }
    }

    // MARK: - 3-Column Card Layout (`horizontal=0`, `table_columns=3`)

    private struct CardMetricValue {
        let value: String
        let unit: String
        let isSmallUnit: Bool
    }

    private struct CardRow: Identifiable {
        let id: String
        let label: String
        let labelColor: Color
        let col1: CardMetricValue?
        let col2: CardMetricValue?
    }

    private var baseCardWidth: CGFloat {
        // Scaled 3-column MangoHud card width wide enough for 4-digit MHz values and "Mem clock" without wrapping.
        max(168, effectiveFontSize * 16.5)
    }

    private func cardLayoutMetrics(for rows: [CardRow]) -> (cardWidth: CGFloat, col0Width: CGFloat, cellSlotWidth: CGFloat) {
        let baseCol0Width = max(58, effectiveFontSize * 5.3)
        let cellSlotWidth = max(52, (baseCardWidth - baseCol0Width - 8) / 2.0)
        let labelFont = NSFont.systemFont(ofSize: effectiveFontSize)
        let maxLabelWidth = rows
            .map { ceil(($0.label as NSString).size(withAttributes: [.font: labelFont]).width) }
            .max() ?? 0
        let col0Width = max(baseCol0Width, maxLabelWidth + max(8, effectiveFontSize * 0.7))
        let cardWidth = max(baseCardWidth, col0Width + cellSlotWidth * 2.0 + 8.0)
        return (cardWidth, col0Width, cellSlotWidth)
    }

    private var cardHUDContent: some View {
        let rows = buildCardRows()
        let snap = model.snapshot
        let rowSpacing = max(1.0, effectiveFontSize * 0.14)
        let layout = cardLayoutMetrics(for: rows)
        let cardWidth = layout.cardWidth
        let col0Width = layout.col0Width
        let cellSlotWidth = layout.cellSlotWidth

        return VStack(alignment: .leading, spacing: rowSpacing) {
            ForEach(rows) { row in
                HStack(alignment: .top, spacing: 4) {
                    outlinedText(row.label, color: row.labelColor)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(width: col0Width, alignment: .leading)
                        .lineLimit(1)
                    if let col1 = row.col1 {
                        cardMetricView(col1)
                            .frame(width: cellSlotWidth, alignment: .trailing)
                    } else {
                        Spacer().frame(width: cellSlotWidth)
                    }
                    if let col2 = row.col2 {
                        cardMetricView(col2)
                            .frame(width: cellSlotWidth, alignment: .trailing)
                    }
                }
            }

            if enabled.contains(.engineVersion) {
                outlinedText("2.14.1/1.4.305", color: MangoHUDPalette.engine)
                    .lineLimit(1)
            }

            if enabled.contains(.frameTiming) {
                VStack(alignment: .leading, spacing: max(2, effectiveFontSize * 0.2)) {
                    HStack(alignment: .firstTextBaseline) {
                        outlinedSmallText("Frametime", color: MangoHUDPalette.engine)
                        Spacer(minLength: 4)
                        outlinedSmallText(
                            String(format: "min: %.1fms, max: %.1fms", snap.minFrametimeMs, snap.maxFrametimeMs),
                            color: MangoHUDPalette.text
                        )
                    }
                    .padding(.top, max(3, effectiveFontSize * 0.28))

                    frametimeGraph(
                        width: cardWidth,
                        height: 50.0 * Self.previewScale
                    )
                }
            }
        }
        .frame(width: cardWidth, alignment: .leading)
    }

    private func buildCardRows() -> [CardRow] {
        var rows: [CardRow] = []
        let snap = model.snapshot

        // Order strictly matches `MangoHUDMetric.allCases` emitted under `legacy_layout=0`.
        if enabled.contains(.fps) {
            let fpsCell = CardMetricValue(value: String(format: "%.0f", snap.fps), unit: "FPS", isSmallUnit: true)
            let ftCell: CardMetricValue? = enabled.contains(.frametime)
                ? CardMetricValue(value: String(format: "%.1f", snap.frametimeMs), unit: "ms", isSmallUnit: true)
                : nil
            rows.append(CardRow(
                id: "fps",
                label: "VKD3D",
                labelColor: MangoHUDPalette.engine,
                col1: fpsCell,
                col2: ftCell
            ))
        }

        if enabled.contains(.gpuStats) {
            var gpuCells: [CardMetricValue] = []
            if let load = snap.gpuLoad {
                gpuCells.append(CardMetricValue(value: "\(load)", unit: "%", isSmallUnit: false))
            }
            if enabled.contains(.gpuTemp), let temp = snap.gpuTemp {
                gpuCells.append(CardMetricValue(value: "\(temp)", unit: "°C", isSmallUnit: false))
            }
            if enabled.contains(.gpuCoreClock), let clock = snap.gpuCoreClock {
                gpuCells.append(CardMetricValue(value: "\(clock)", unit: "MHz", isSmallUnit: true))
            }
            if enabled.contains(.gpuPower), let power = snap.gpuPower {
                gpuCells.append(CardMetricValue(value: formatPower(power), unit: "W", isSmallUnit: true))
            }
            if gpuCells.isEmpty {
                rows.append(CardRow(id: "gpu-0", label: "GPU", labelColor: MangoHUDPalette.gpu, col1: nil, col2: nil))
            } else {
                // `table_columns=3`: col 0 = "GPU", cols 1..2 hold 2 values per row (`ImguiNextColumnOrNewRow`).
                var idx = 0
                while idx < gpuCells.count {
                    let c1 = gpuCells[idx]
                    let c2 = (idx + 1 < gpuCells.count) ? gpuCells[idx + 1] : nil
                    rows.append(CardRow(
                        id: "gpu-\(idx)",
                        label: idx == 0 ? "GPU" : "",
                        labelColor: MangoHUDPalette.gpu,
                        col1: c1,
                        col2: c2
                    ))
                    idx += 2
                }
            }
        }

        if enabled.contains(.vram) {
            let vramCell = snap.vramUsedGiB.map {
                CardMetricValue(value: String(format: "%.1f", $0), unit: "GiB", isSmallUnit: true)
            }
            rows.append(CardRow(
                id: "vram",
                label: "VRAM",
                labelColor: MangoHUDPalette.vram,
                col1: vramCell,
                col2: nil
            ))
            // Matches macOS `hud_elements.cpp:588-601`: Mem clock gets its own card row.
            if enabled.contains(.gpuMemClock), let memClock = snap.gpuMemClock {
                rows.append(CardRow(
                    id: "mem-clock",
                    label: "Mem clock",
                    labelColor: MangoHUDPalette.vram,
                    col1: CardMetricValue(value: "\(memClock)", unit: "MHz", isSmallUnit: true),
                    col2: nil
                ))
            }
        }

        if enabled.contains(.cpuStats) {
            rows.append(CardRow(
                id: "cpu",
                label: cpuLabelText,
                labelColor: MangoHUDPalette.cpu,
                col1: CardMetricValue(value: "\(snap.cpuLoad)", unit: "%", isSmallUnit: false),
                col2: nil
            ))
        }

        if enabled.contains(.ram) {
            rows.append(CardRow(
                id: "ram",
                label: "RAM",
                labelColor: MangoHUDPalette.ram,
                col1: CardMetricValue(value: String(format: "%.1f", snap.ramUsedGiB), unit: "GiB", isSmallUnit: true),
                col2: nil
            ))
        }

        return rows
    }

    // MARK: - Primitives matching ImGui `RenderOutlinedText` & `PlotLines`

    @ViewBuilder
    private func cardMetricView(_ cell: CardMetricValue) -> some View {
        if cell.isSmallUnit {
            metricCell(value: cell.value, smallUnit: cell.unit)
        } else {
            metricCell(value: cell.value, fullUnit: cell.unit)
        }
    }

    private func formatPower(_ watts: Double) -> String {
        let s = String(format: "%.1f", watts)
        return s.count > 4 ? String(format: "%.0f", watts) : s
    }

    private func metricCell(value: String, smallUnit: String) -> some View {
        HStack(alignment: .top, spacing: 1) {
            outlinedText(value, color: MangoHUDPalette.text)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            outlinedSmallText(smallUnit, color: MangoHUDPalette.text)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func metricCell(value: String, fullUnit: String) -> some View {
        HStack(alignment: .top, spacing: 1) {
            outlinedText(value, color: MangoHUDPalette.text)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            outlinedText(fullUnit, color: MangoHUDPalette.text)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func outlinedText(_ string: String, color: Color) -> some View {
        Text(string)
            .font(.system(size: effectiveFontSize, weight: .regular, design: .default).monospacedDigit())
            .foregroundStyle(color)
            .shadow(color: .black, radius: 0, x: 1, y: 1)
    }

    private func outlinedSmallText(_ string: String, color: Color) -> some View {
        Text(string)
            .font(.system(size: smallFontSize, weight: .regular, design: .default).monospacedDigit())
            .foregroundStyle(color)
            .shadow(color: .black, radius: 0, x: 0.8, y: 0.8)
    }

    private func frametimeGraph(width: CGFloat, height: CGFloat) -> some View {
        let samples = model.snapshot.frametimeSamples
        return Canvas { context, size in
            guard samples.count > 1 else { return }
            let minTime = 0.0
            let maxTime = 50.0
            var path = Path()
            let stepX = size.width / CGFloat(samples.count - 1)
            for (idx, ms) in samples.enumerated() {
                let clamped = min(maxTime, max(minTime, ms))
                let normY = CGFloat((clamped - minTime) / (maxTime - minTime))
                let pt = CGPoint(x: CGFloat(idx) * stepX, y: size.height * (1.0 - normY))
                if idx == 0 {
                    path.move(to: pt)
                } else {
                    path.addLine(to: pt)
                }
            }
            context.stroke(path, with: .color(MangoHUDPalette.frametime), lineWidth: 1.25)
        }
        .frame(width: width, height: height)
        .accessibilityLabel(l10n.t("帧时间曲线", "Frame time graph"))
    }
}
