import AppKit
import Darwin
import Foundation
import IOKit
import Metal
import Port86Kit
import SwiftUI

private final class SystemMetricsPoller: @unchecked Sendable {
    /// Cached once for the process lifetime — never invoke `MTLCopyAllDevices()` per tick.
    private static let cachedDevices: [MTLDevice] = HardwareProbe.cachedMetalDevices

    private let lock = NSLock()
    private var prevUser: UInt64 = 0
    private var prevSystem: UInt64 = 0
    private var prevIdle: UInt64 = 0
    private var prevNice: UInt64 = 0
    private var hasPrevCPU = false

    func sample(latestFPS: Double?, latestFrameTimeMs: Double?) -> PerformanceTelemetrySample {
        let cpu = sampleCPUUsagePercent()
        let gpu = sampleIOAcceleratorGPU()
        let defaultDevice = Self.cachedDevices.first
        let gpuName = defaultDevice?.name ?? "GPU"
        let vramTotal = gpu.vramTotalBytes > 0
            ? gpu.vramTotalBytes
            : (defaultDevice?.recommendedMaxWorkingSetSize ?? 0)

        return PerformanceTelemetrySample(
            timestamp: Date(),
            gpuName: gpuName,
            gpuUtilizationPercent: gpu.utilizationPercent,
            vramUsedBytes: gpu.vramUsedBytes,
            vramTotalBytes: vramTotal,
            gpuTempCelsius: gpu.tempCelsius,
            gpuClockMHz: gpu.clockMHz,
            gpuPowerWatts: gpu.powerWatts,
            cpuUtilizationPercent: cpu,
            fps: latestFPS,
            frameTimeMs: latestFrameTimeMs
        )
    }

    private func sampleCPUUsagePercent() -> Double {
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0
        var numCPUs: natural_t = 0
        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfo,
            &numCPUInfo
        )
        guard kr == KERN_SUCCESS, let info = cpuInfo else {
            return 0
        }
        defer {
            let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        var user: UInt64 = 0
        var system: UInt64 = 0
        var idle: UInt64 = 0
        var nice: UInt64 = 0
        let stride = Int(CPU_STATE_MAX)
        for i in 0..<Int(numCPUs) {
            let base = i * stride
            user += UInt64(max(0, info[base + Int(CPU_STATE_USER)]))
            system += UInt64(max(0, info[base + Int(CPU_STATE_SYSTEM)]))
            idle += UInt64(max(0, info[base + Int(CPU_STATE_IDLE)]))
            nice += UInt64(max(0, info[base + Int(CPU_STATE_NICE)]))
        }

        lock.lock()
        defer { lock.unlock() }
        if !hasPrevCPU {
            prevUser = user
            prevSystem = system
            prevIdle = idle
            prevNice = nice
            hasPrevCPU = true
            return 0
        }
        let dUser = user >= prevUser ? user - prevUser : 0
        let dSystem = system >= prevSystem ? system - prevSystem : 0
        let dIdle = idle >= prevIdle ? idle - prevIdle : 0
        let dNice = nice >= prevNice ? nice - prevNice : 0
        prevUser = user
        prevSystem = system
        prevIdle = idle
        prevNice = nice

        let total = dUser + dSystem + dIdle + dNice
        guard total > 0 else { return 0 }
        let busy = dUser + dSystem + dNice
        return min(100.0, max(0.0, (Double(busy) / Double(total)) * 100.0))
    }

    private struct GPUPollResult {
        var utilizationPercent: Double = 0
        var vramUsedBytes: UInt64 = 0
        var vramTotalBytes: UInt64 = 0
        var tempCelsius: Double? = nil
        var clockMHz: Int? = nil
        var powerWatts: Double? = nil
    }

    private func sampleIOAcceleratorGPU() -> GPUPollResult {
        var result = GPUPollResult()
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator") else { return result }
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return result
        }
        defer { IOObjectRelease(iterator) }

        var bestScore = -1
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            guard let stats = IORegistryEntryCreateCFProperty(
                service,
                "PerformanceStatistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] else {
                continue
            }

            var nameBuf = [CChar](repeating: 0, count: 256)
            let cls = IOObjectGetClass(service, &nameBuf) == KERN_SUCCESS ? String(cString: nameBuf) : ""
            let score = cls.localizedCaseInsensitiveContains("AMDRadeon") ? 2 : 1
            if score < bestScore { continue }
            bestScore = score

            let util = (stats["GPU Activity(%)"] as? NSNumber)?.doubleValue
                ?? (stats["Device Utilization %"] as? NSNumber)?.doubleValue
                ?? 0
            let inUse = (stats["inUseVidMemoryBytes"] as? NSNumber)?.int64Value ?? 0
            let vramFree = (stats["vramFreeBytes"] as? NSNumber)?.int64Value ?? 0
            let safeInUse = UInt64(max(0, inUse))
            let safeFree = UInt64(max(0, vramFree))
            let total = safeInUse > 0 && safeFree > 0 ? (safeInUse + safeFree) : 0

            let temp = (stats["Temperature(C)"] as? NSNumber)?.doubleValue
            let clock = (stats["Core Clock(MHz)"] as? NSNumber)?.intValue
            let power = (stats["Total Power(W)"] as? NSNumber)?.doubleValue

            result = GPUPollResult(
                utilizationPercent: min(100, max(0, util)),
                vramUsedBytes: safeInUse,
                vramTotalBytes: total,
                tempCelsius: temp,
                clockMHz: clock,
                powerWatts: power
            )
        }
        return result
    }
}

@MainActor
final class PerformanceHUDManager: ObservableObject {
    private enum Keys {
        static let mode = "port86.hud.globalMode"
        static let corner = "port86.hud.corner"
    }

    @Published var globalMode: HUDDisplayMode {
        didSet {
            UserDefaults.standard.set(globalMode.rawValue, forKey: Keys.mode)
            reconcileVisibility()
        }
    }

    @Published var corner: HUDCorner {
        didSet {
            UserDefaults.standard.set(corner.rawValue, forKey: Keys.corner)
            repositionPanel()
        }
    }

    @Published var isPreviewEnabled: Bool = false {
        didSet {
            reconcileVisibility()
        }
    }

    @Published private(set) var currentSample = PerformanceTelemetrySample()
    @Published private(set) var frameTimeHistory: [Double] = []
    @Published private(set) var effectiveMode: HUDDisplayMode = .off

    private var activeSessionOverrides: [UUID: HUDOverride] = [:]
    private var activeSessionOrder: [UUID] = []
    private var panel: NSPanel?
    private var pollTimer: DispatchSourceTimer?
    private let poller = SystemMetricsPoller()
    private let metricsQueue = DispatchQueue(label: "com.tesget512.port86.hud.metrics", qos: .utility)

    private var latestFPS: Double?
    private var latestFrameTimeMs: Double?
    private var lastWSIUpdateAt: Date?

    init() {
        let savedMode = UserDefaults.standard.string(forKey: Keys.mode)
            .flatMap(HUDDisplayMode.init(rawValue:)) ?? .off
        let savedCorner = UserDefaults.standard.string(forKey: Keys.corner)
            .flatMap(HUDCorner.init(rawValue:)) ?? .topLeft
        self.globalMode = savedMode
        self.corner = savedCorner
    }

    func effectiveMode(for override: HUDOverride) -> HUDDisplayMode {
        override.resolved(global: globalMode)
    }

    func cycleMode() {
        globalMode = globalMode.nextMode
    }

    func cycleCorner() {
        corner = corner.nextCorner
    }

    func sessionStarted(id: UUID, override: HUDOverride) {
        activeSessionOverrides[id] = override
        activeSessionOrder.removeAll { $0 == id }
        activeSessionOrder.append(id)
        reconcileVisibility()
    }

    func sessionEnded(id: UUID) {
        activeSessionOverrides.removeValue(forKey: id)
        activeSessionOrder.removeAll { $0 == id }
        if activeSessionOverrides.isEmpty {
            latestFPS = nil
            latestFrameTimeMs = nil
            lastWSIUpdateAt = nil
            frameTimeHistory.removeAll()
        }
        reconcileVisibility()
    }

    func ingestLogLine(_ line: String) {
        guard let parsed = AccelVKWSIStatsParser.parse(line: line) else { return }
        latestFPS = parsed.fps
        latestFrameTimeMs = parsed.frameTimeMs
        lastWSIUpdateAt = Date()
        currentSample.fps = parsed.fps
        currentSample.frameTimeMs = parsed.frameTimeMs
        frameTimeHistory.append(parsed.frameTimeMs)
        if frameTimeHistory.count > 60 {
            frameTimeHistory.removeFirst(frameTimeHistory.count - 60)
        }
    }

    private func computeEffectiveMode() -> HUDDisplayMode {
        if let latestID = activeSessionOrder.last,
           let ov = activeSessionOverrides[latestID] {
            let resolved = ov.resolved(global: globalMode)
            if resolved != .off { return resolved }
            return isPreviewEnabled ? (globalMode == .off ? .topBar : globalMode) : .off
        }
        if isPreviewEnabled {
            return globalMode == .off ? .topBar : globalMode
        }
        return .off
    }

    private func reconcileVisibility() {
        let target = computeEffectiveMode()
        effectiveMode = target
        if target == .off {
            stopPolling()
            panel?.orderOut(nil)
            return
        }
        ensurePanel()
        repositionPanel()
        panel?.orderFrontRegardless()
        startPolling()
    }

    private func ensurePanel() {
        if panel != nil { return }
        let p = NSPanel(
            contentRect: NSRect(x: 24, y: 24, width: 320, height: 140),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .statusBar
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let hosting = NSHostingView(rootView: PerformanceHUDOverlayView(manager: self))
        hosting.translatesAutoresizingMaskIntoConstraints = true
        p.contentView = hosting
        panel = p
    }

    private func panelSize(for mode: HUDDisplayMode) -> NSSize {
        switch mode {
        case .off: return NSSize(width: 1, height: 1)
        case .minimalFPS: return NSSize(width: 128, height: 34)
        case .topBar: return NSSize(width: 560, height: 32)
        case .fullCard: return NSSize(width: 268, height: 158)
        }
    }

    private func repositionPanel() {
        guard let panel, effectiveMode != .off else { return }
        let screen = NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = panelSize(for: effectiveMode)
        let margin: CGFloat = 14

        let origin: NSPoint
        if effectiveMode == .topBar {
            let x: CGFloat
            let y: CGFloat
            switch corner {
            case .topLeft:
                x = frame.minX + margin
                y = frame.maxY - size.height - margin
            case .topRight:
                x = frame.maxX - size.width - margin
                y = frame.maxY - size.height - margin
            case .bottomLeft:
                x = frame.minX + margin
                y = frame.minY + margin
            case .bottomRight:
                x = frame.maxX - size.width - margin
                y = frame.minY + margin
            }
            origin = NSPoint(x: x, y: y)
        } else {
            switch corner {
            case .topLeft:
                origin = NSPoint(x: frame.minX + margin, y: frame.maxY - size.height - margin)
            case .topRight:
                origin = NSPoint(x: frame.maxX - size.width - margin, y: frame.maxY - size.height - margin)
            case .bottomLeft:
                origin = NSPoint(x: frame.minX + margin, y: frame.minY + margin)
            case .bottomRight:
                origin = NSPoint(x: frame.maxX - size.width - margin, y: frame.minY + margin)
            }
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    private func startPolling() {
        if pollTimer != nil { return }
        let timer = DispatchSource.makeTimerSource(queue: metricsQueue)
        timer.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                // Expire stale WSI FPS after 4 seconds of silence.
                if let last = self.lastWSIUpdateAt, Date().timeIntervalSince(last) > 4.0 {
                    self.latestFPS = nil
                    self.latestFrameTimeMs = nil
                }
                let fps = self.latestFPS
                let dt = self.latestFrameTimeMs
                let poller = self.poller
                let sample = await Task.detached(priority: .utility) {
                    poller.sample(latestFPS: fps, latestFrameTimeMs: dt)
                }.value
                self.currentSample = sample
                self.repositionPanel()
            }
        }
        pollTimer = timer
        timer.resume()
    }

    private func stopPolling() {
        pollTimer?.cancel()
        pollTimer = nil
    }
}

private struct PerformanceHUDOverlayView: View {
    @ObservedObject var manager: PerformanceHUDManager

    var body: some View {
        Group {
            switch manager.effectiveMode {
            case .off:
                EmptyView()
            case .minimalFPS:
                minimalView
            case .topBar:
                topBarView
            case .fullCard:
                fullCardView
            }
        }
        .allowsHitTesting(false)
    }

    private var fpsText: String {
        if let fps = manager.currentSample.fps {
            return String(format: "%.0f FPS", fps)
        }
        return String(format: "GPU %.0f%%", manager.currentSample.gpuUtilizationPercent)
    }

    private var vramGBText: String {
        let used = Double(manager.currentSample.vramUsedBytes) / 1_073_741_824.0
        let total = Double(manager.currentSample.vramTotalBytes) / 1_073_741_824.0
        if total > 0.1 {
            return String(format: "%.1f/%.0fG", used, total)
        }
        return String(format: "%.1fG", used)
    }

    private var minimalView: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.green)
                .frame(width: 6, height: 6)
            Text(fpsText)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.75))
    }

    private var topBarView: some View {
        HStack(spacing: 12) {
            if let fps = manager.currentSample.fps {
                metricTag("FPS", String(format: "%.0f", fps), color: .green)
                if let dt = manager.currentSample.frameTimeMs {
                    metricTag("FT", String(format: "%.1fms", dt), color: .mint)
                }
            }
            metricTag("GPU", String(format: "%.0f%%", manager.currentSample.gpuUtilizationPercent), color: .cyan)
            metricTag("VRAM", vramGBText, color: .blue)
            if let temp = manager.currentSample.gpuTempCelsius {
                metricTag("TEMP", String(format: "%.0f°C", temp), color: temp >= 80 ? .orange : .yellow)
            }
            if let watts = manager.currentSample.gpuPowerWatts {
                metricTag("PWR", String(format: "%.0fW", watts), color: .orange)
            }
            metricTag("CPU", String(format: "%.0f%%", manager.currentSample.cpuUtilizationPercent), color: .white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.80), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 0.75))
    }

    private var fullCardView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(manager.currentSample.gpuName.isEmpty ? "Port86 HUD" : manager.currentSample.gpuName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                Spacer()
                if let fps = manager.currentSample.fps {
                    Text(String(format: "%.1f FPS", fps))
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(.green)
                }
            }

            HStack(spacing: 10) {
                metricTag("GPU", String(format: "%.0f%%", manager.currentSample.gpuUtilizationPercent), color: .cyan)
                metricTag("VRAM", vramGBText, color: .blue)
                metricTag("CPU", String(format: "%.0f%%", manager.currentSample.cpuUtilizationPercent), color: .white)
            }

            HStack(spacing: 10) {
                if let clk = manager.currentSample.gpuClockMHz {
                    metricTag("CLK", "\(clk)MHz", color: .teal)
                }
                if let temp = manager.currentSample.gpuTempCelsius {
                    metricTag("TEMP", String(format: "%.0f°C", temp), color: temp >= 80 ? .orange : .yellow)
                }
                if let pwr = manager.currentSample.gpuPowerWatts {
                    metricTag("PWR", String(format: "%.0fW", pwr), color: .orange)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("FRAMETIME")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.6))
                    Spacer()
                    if let dt = manager.currentSample.frameTimeMs {
                        Text(String(format: "%.2f ms", dt))
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.mint)
                    } else {
                        Text("-- ms")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
                FrameTimeSparkline(samples: manager.frameTimeHistory)
                    .frame(height: 36)
            }
        }
        .padding(10)
        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 0.75))
    }

    private func metricTag(_ label: String, _ value: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
        }
    }
}

private struct FrameTimeSparkline: View {
    let samples: [Double]

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.white.opacity(0.06))
                if samples.count >= 2 {
                    let maxVal = max(33.3, samples.max() ?? 33.3)
                    Path { path in
                        let stepX = geo.size.width / CGFloat(max(1, samples.count - 1))
                        for (idx, val) in samples.enumerated() {
                            let x = CGFloat(idx) * stepX
                            let clamped = min(maxVal, max(0, val))
                            let y = geo.size.height - (CGFloat(clamped / maxVal) * (geo.size.height - 4)) - 2
                            if idx == 0 {
                                path.move(to: CGPoint(x: x, y: y))
                            } else {
                                path.addLine(to: CGPoint(x: x, y: y))
                            }
                        }
                    }
                    .stroke(Color.mint, lineWidth: 1.5)
                }
            }
        }
    }
}
