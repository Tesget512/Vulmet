import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import IOKit
import UniformTypeIdentifiers

/// Automation and profiling environment settings injected into AccelVK / vkd3d-proton / Wine launches.
public struct AutomationProfileConfig: Codable, Equatable, Sendable {
    public var frameProfPath: String?
    public var perfStats: Bool
    public var wsiStats: Bool
    public var infoLog: Bool
    public var wsiDumpDir: String?
    public var wsiDumpTrigger: String?
    public var wsiDumpCount: Int?
    public var wsiDumpStride: Int?
    public var radvDebug: String?
    public var vkd3dDebug: String?
    public var wineDebug: String?
    public var disableRT: Bool
    public var softwareRT: Bool
    public var extraEnv: [String: String]

    public init(
        frameProfPath: String? = nil,
        perfStats: Bool = false,
        wsiStats: Bool = false,
        infoLog: Bool = false,
        wsiDumpDir: String? = nil,
        wsiDumpTrigger: String? = nil,
        wsiDumpCount: Int? = nil,
        wsiDumpStride: Int? = nil,
        radvDebug: String? = nil,
        vkd3dDebug: String? = nil,
        wineDebug: String? = nil,
        disableRT: Bool = false,
        softwareRT: Bool = false,
        extraEnv: [String: String] = [:]
    ) {
        self.frameProfPath = frameProfPath
        self.perfStats = perfStats
        self.wsiStats = wsiStats
        self.infoLog = infoLog
        self.wsiDumpDir = wsiDumpDir
        self.wsiDumpTrigger = wsiDumpTrigger
        self.wsiDumpCount = wsiDumpCount
        self.wsiDumpStride = wsiDumpStride
        self.radvDebug = radvDebug
        self.vkd3dDebug = vkd3dDebug
        self.wineDebug = wineDebug
        self.disableRT = disableRT
        self.softwareRT = softwareRT
        self.extraEnv = extraEnv
    }

    public func toEnvironment() -> [String: String] {
        var out: [String: String] = [:]
        if let frameProfPath, !frameProfPath.isEmpty {
            out["ACCELVK_FRAME_PROF"] = frameProfPath
        }
        if perfStats {
            out["ACCELVK_PERF_STATS"] = "1"
        }
        if wsiStats {
            out["ACCELVK_WSI_STATS"] = "1"
        }
        if infoLog {
            out["ACCELVK_INFO_LOG"] = "1"
        }
        if let wsiDumpDir, !wsiDumpDir.isEmpty {
            out["ACCELVK_WSI_DUMP_DIR"] = wsiDumpDir
        }
        if let wsiDumpTrigger, !wsiDumpTrigger.isEmpty {
            out["ACCELVK_WSI_DUMP_TRIGGER"] = wsiDumpTrigger
        }
        if let wsiDumpCount, wsiDumpCount > 0 {
            out["ACCELVK_WSI_DUMP_COUNT"] = String(wsiDumpCount)
        }
        if let wsiDumpStride, wsiDumpStride > 0 {
            out["ACCELVK_WSI_DUMP_STRIDE"] = String(wsiDumpStride)
        }
        if let radvDebug, !radvDebug.isEmpty {
            out["RADV_DEBUG"] = radvDebug
        }
        if let vkd3dDebug, !vkd3dDebug.isEmpty {
            out["VKD3D_DEBUG"] = vkd3dDebug
        }
        if let wineDebug, !wineDebug.isEmpty {
            out["WINEDEBUG"] = wineDebug
        }
        if disableRT {
            out["ACCELVK_DISABLE_RT"] = "1"
        }
        if softwareRT {
            out["ACCELVK_SW_RT"] = "1"
        }
        for (k, v) in extraEnv where !k.isEmpty {
            out[k] = v
        }
        return out
    }

    public static func fromEnvironment(_ env: [String: String]) -> AutomationProfileConfig {
        let managedKeys: Set<String> = [
            "ACCELVK_FRAME_PROF",
            "ACCELVK_PERF_STATS",
            "ACCELVK_WSI_STATS",
            "ACCELVK_INFO_LOG",
            "ACCELVK_WSI_DUMP_DIR",
            "ACCELVK_WSI_DUMP_TRIGGER",
            "ACCELVK_WSI_DUMP_COUNT",
            "ACCELVK_WSI_DUMP_STRIDE",
            "RADV_DEBUG",
            "VKD3D_DEBUG",
            "WINEDEBUG",
            "ACCELVK_DISABLE_RT",
            "ACCELVK_SW_RT",
        ]
        var extra: [String: String] = [:]
        for (k, v) in env where !managedKeys.contains(k) {
            extra[k] = v
        }
        return AutomationProfileConfig(
            frameProfPath: env["ACCELVK_FRAME_PROF"].flatMap { $0.isEmpty ? nil : $0 },
            perfStats: env["ACCELVK_PERF_STATS"] == "1",
            wsiStats: env["ACCELVK_WSI_STATS"] == "1",
            infoLog: env["ACCELVK_INFO_LOG"] == "1",
            wsiDumpDir: env["ACCELVK_WSI_DUMP_DIR"].flatMap { $0.isEmpty ? nil : $0 },
            wsiDumpTrigger: env["ACCELVK_WSI_DUMP_TRIGGER"].flatMap { $0.isEmpty ? nil : $0 },
            wsiDumpCount: env["ACCELVK_WSI_DUMP_COUNT"].flatMap(Int.init),
            wsiDumpStride: env["ACCELVK_WSI_DUMP_STRIDE"].flatMap(Int.init),
            radvDebug: env["RADV_DEBUG"].flatMap { $0.isEmpty ? nil : $0 },
            vkd3dDebug: env["VKD3D_DEBUG"].flatMap { $0.isEmpty ? nil : $0 },
            wineDebug: env["WINEDEBUG"].flatMap { $0.isEmpty ? nil : $0 },
            disableRT: env["ACCELVK_DISABLE_RT"] == "1",
            softwareRT: env["ACCELVK_SW_RT"] == "1",
            extraEnv: extra
        )
    }
}

/// Instantaneous GPU & memory counters sampled directly from macOS IOKit `IOAccelerator`.
public struct IOAcceleratorTelemetrySnapshot: Codable, Equatable, Sendable {
    public let timestamp: String
    public let elapsedSec: Double
    public let acceleratorClass: String
    public let deviceUtilizationPct: Int
    public let gpuActivityPct: Int
    public let vramUsedBytes: UInt64
    public let vramFreeBytes: UInt64
    public let orphanedReusableVidMemoryBytes: UInt64
    public let gartUsedBytes: UInt64
    public let gartFreeBytes: UInt64
    public let gartSizeBytes: UInt64
    public let coreClockMHz: Int
    public let memoryClockMHz: Int
    public let temperatureC: Int
    public let totalPowerW: Int
    public let recoveryCount: Int
    public let gpuRestartReportCount: Int

    public init(
        timestamp: String,
        elapsedSec: Double,
        acceleratorClass: String,
        deviceUtilizationPct: Int,
        gpuActivityPct: Int,
        vramUsedBytes: UInt64,
        vramFreeBytes: UInt64,
        orphanedReusableVidMemoryBytes: UInt64,
        gartUsedBytes: UInt64,
        gartFreeBytes: UInt64,
        gartSizeBytes: UInt64,
        coreClockMHz: Int,
        memoryClockMHz: Int,
        temperatureC: Int,
        totalPowerW: Int,
        recoveryCount: Int,
        gpuRestartReportCount: Int
    ) {
        self.timestamp = timestamp
        self.elapsedSec = elapsedSec
        self.acceleratorClass = acceleratorClass
        self.deviceUtilizationPct = deviceUtilizationPct
        self.gpuActivityPct = gpuActivityPct
        self.vramUsedBytes = vramUsedBytes
        self.vramFreeBytes = vramFreeBytes
        self.orphanedReusableVidMemoryBytes = orphanedReusableVidMemoryBytes
        self.gartUsedBytes = gartUsedBytes
        self.gartFreeBytes = gartFreeBytes
        self.gartSizeBytes = gartSizeBytes
        self.coreClockMHz = coreClockMHz
        self.memoryClockMHz = memoryClockMHz
        self.temperatureC = temperatureC
        self.totalPowerW = totalPowerW
        self.recoveryCount = recoveryCount
        self.gpuRestartReportCount = gpuRestartReportCount
    }

    public static var csvHeader: String {
        [
            "timestamp",
            "elapsed_s",
            "accelerator_class",
            "device_utilization_pct",
            "gpu_activity_pct",
            "vram_used_bytes",
            "vram_free_bytes",
            "orphaned_reusable_vid_memory_bytes",
            "gart_used_bytes",
            "gart_free_bytes",
            "gart_size_bytes",
            "core_clock_mhz",
            "memory_clock_mhz",
            "temperature_c",
            "total_power_w",
            "recovery_count",
            "gpu_restart_reports",
        ].joined(separator: ",")
    }

    public func csvRow() -> String {
        [
            timestamp,
            String(format: "%.2f", elapsedSec),
            acceleratorClass,
            String(deviceUtilizationPct),
            String(gpuActivityPct),
            String(vramUsedBytes),
            String(vramFreeBytes),
            String(orphanedReusableVidMemoryBytes),
            String(gartUsedBytes),
            String(gartFreeBytes),
            String(gartSizeBytes),
            String(coreClockMHz),
            String(memoryClockMHz),
            String(temperatureC),
            String(totalPowerW),
            String(recoveryCount),
            String(gpuRestartReportCount),
        ].joined(separator: ",")
    }

    public func circuitBreakerTripped(baselineRecoveryCount: Int, baselineRestartCount: Int) -> Bool {
        recoveryCount > baselineRecoveryCount || gpuRestartReportCount > baselineRestartCount
    }
}

public enum IOAcceleratorTelemetrySampler {
    public static let defaultDiagnosticReportsDir = URL(
        fileURLWithPath: "/Library/Logs/DiagnosticReports",
        isDirectory: true
    )

    public static func countGPURestartReports(
        in dir: URL = defaultDiagnosticReportsDir
    ) -> Int {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        return entries.filter { $0.pathExtension.lowercased() == "gpurestart" }.count
    }

    public static func sample(
        elapsedSec: Double = 0,
        diagnosticReportsDir: URL = defaultDiagnosticReportsDir
    ) -> IOAcceleratorTelemetrySnapshot {
        let nowStr = ISO8601DateFormatter().string(from: Date())
        let restartCount = countGPURestartReports(in: diagnosticReportsDir)

        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return IOAcceleratorTelemetrySnapshot(
                timestamp: nowStr,
                elapsedSec: elapsedSec,
                acceleratorClass: "",
                deviceUtilizationPct: -1,
                gpuActivityPct: -1,
                vramUsedBytes: 0,
                vramFreeBytes: 0,
                orphanedReusableVidMemoryBytes: 0,
                gartUsedBytes: 0,
                gartFreeBytes: 0,
                gartSizeBytes: 0,
                coreClockMHz: -1,
                memoryClockMHz: -1,
                temperatureC: -1,
                totalPowerW: -1,
                recoveryCount: 0,
                gpuRestartReportCount: restartCount
            )
        }
        defer { IOObjectRelease(iterator) }

        var bestScore = -1
        var bestClass = ""
        var bestStats: [String: Any]? = nil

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
            let score: Int
            if cls.localizedCaseInsensitiveContains("AMDRadeonX6000") {
                score = 3
            } else if cls.localizedCaseInsensitiveContains("AMDRadeon") {
                score = 2
            } else {
                score = 1
            }
            if score > bestScore {
                bestScore = score
                bestClass = cls
                bestStats = stats
            }
        }

        let stats = bestStats ?? [:]
        func intVal(_ key: String) -> Int {
            (stats[key] as? NSNumber)?.intValue ?? -1
        }
        func uint64Val(_ key: String) -> UInt64 {
            let v = (stats[key] as? NSNumber)?.int64Value ?? 0
            return UInt64(max(0, v))
        }

        let inUse = uint64Val("inUseVidMemoryBytes")
        let vramUsed = stats["vramUsedBytes"] != nil ? uint64Val("vramUsedBytes") : inUse
        let rec = max(0, (stats["recoveryCount"] as? NSNumber)?.intValue ?? 0)

        return IOAcceleratorTelemetrySnapshot(
            timestamp: nowStr,
            elapsedSec: elapsedSec,
            acceleratorClass: bestClass,
            deviceUtilizationPct: intVal("Device Utilization %"),
            gpuActivityPct: intVal("GPU Activity(%)"),
            vramUsedBytes: vramUsed,
            vramFreeBytes: uint64Val("vramFreeBytes"),
            orphanedReusableVidMemoryBytes: uint64Val("orphanedReusableVidMemoryBytes"),
            gartUsedBytes: uint64Val("gartUsedBytes"),
            gartFreeBytes: uint64Val("gartFreeBytes"),
            gartSizeBytes: uint64Val("gartSizeBytes"),
            coreClockMHz: intVal("Core Clock(MHz)"),
            memoryClockMHz: intVal("Memory Clock(MHz)"),
            temperatureC: intVal("Temperature(C)"),
            totalPowerW: intVal("Total Power(W)"),
            recoveryCount: rec,
            gpuRestartReportCount: restartCount
        )
    }
}

public enum WSIDumpCaptureError: LocalizedError, Equatable {
    case timeout(triggerFile: String, dumpDir: String)
    case invalidFrameFilename(String)
    case truncatedFrameData(expectedBytes: Int, actualBytes: Int)
    case pngEncodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .timeout(triggerFile, dumpDir):
            return "Timed out waiting for WSI dump in \(dumpDir) after creating \(triggerFile)"
        case let .invalidFrameFilename(name):
            return "Invalid WSI dump frame filename (expected _<W>x<H>_s<STRIDE>.bgra): \(name)"
        case let .truncatedFrameData(expectedBytes, actualBytes):
            return "Truncated WSI frame buffer: expected at least \(expectedBytes) bytes, got \(actualBytes)"
        case let .pngEncodingFailed(path):
            return "Failed to encode lossless PNG at \(path)"
        }
    }
}

public struct WSIDumpCaptureResult: Codable, Equatable, Sendable {
    public let rawFramePath: String
    public let outputPNGPath: String
    public let width: Int
    public let height: Int
    public let strideBytes: Int
    public let is10Bit: Bool
    public let removedRawFilesCount: Int
}

public enum WSIDumpCaptureClient {
    public static func parseDimensions(fromFilename name: String) -> (width: Int, height: Int, strideBytes: Int)? {
        let pattern = #"_(\d+)x(\d+)_s(\d+)\.bgra$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: name, range: NSRange(location: 0, length: name.utf16.count)),
              let rW = Range(match.range(at: 1), in: name),
              let rH = Range(match.range(at: 2), in: name),
              let rS = Range(match.range(at: 3), in: name),
              let w = Int(name[rW]),
              let h = Int(name[rH]),
              let s = Int(name[rS]),
              w > 0, h > 0, s >= w * 4 else {
            return nil
        }
        return (w, h, s)
    }

    public static func decodeRawFrameToPNG(
        rawData: Data,
        width: Int,
        height: Int,
        strideBytes: Int?,
        is10Bit: Bool,
        outputURL: URL
    ) throws {
        guard width > 0, height > 0 else {
            throw WSIDumpCaptureError.truncatedFrameData(expectedBytes: 4, actualBytes: rawData.count)
        }
        let tightRowBytes = width * 4
        let candidateStride = strideBytes.flatMap { $0 >= tightRowBytes ? $0 : nil } ?? tightRowBytes
        let effectiveStride: Int
        if rawData.count >= candidateStride * height {
            effectiveStride = candidateStride
        } else if rawData.count >= tightRowBytes * height {
            effectiveStride = tightRowBytes
        } else {
            throw WSIDumpCaptureError.truncatedFrameData(
                expectedBytes: tightRowBytes * height,
                actualBytes: rawData.count
            )
        }

        var rgba = Data(count: tightRowBytes * height)
        rawData.withUnsafeBytes { srcRaw in
            rgba.withUnsafeMutableBytes { dstRaw in
                guard let srcBase = srcRaw.bindMemory(to: UInt8.self).baseAddress,
                      let dstBase = dstRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return
                }
                for y in 0..<height {
                    let rowSrc = srcBase + y * effectiveStride
                    let rowDst = dstBase + y * tightRowBytes
                    if is10Bit {
                        for x in 0..<width {
                            let off = x * 4
                            let px = UInt32(rowSrc[off])
                                | (UInt32(rowSrc[off + 1]) << 8)
                                | (UInt32(rowSrc[off + 2]) << 16)
                                | (UInt32(rowSrc[off + 3]) << 24)
                            let r10 = (px >> 20) & 0x3FF
                            let g10 = (px >> 10) & 0x3FF
                            let b10 = px & 0x3FF
                            rowDst[off] = UInt8((r10 * 255) / 1023)
                            rowDst[off + 1] = UInt8((g10 * 255) / 1023)
                            rowDst[off + 2] = UInt8((b10 * 255) / 1023)
                            rowDst[off + 3] = 255
                        }
                    } else {
                        for x in 0..<width {
                            let off = x * 4
                            rowDst[off] = rowSrc[off + 2]
                            rowDst[off + 1] = rowSrc[off + 1]
                            rowDst[off + 2] = rowSrc[off]
                            rowDst[off + 3] = 255
                        }
                    }
                }
            }
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: rgba as CFData),
              let cgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: tightRowBytes,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else {
            throw WSIDumpCaptureError.pngEncodingFailed(outputURL.path)
        }

        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard let dest = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw WSIDumpCaptureError.pngEncodingFailed(outputURL.path)
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw WSIDumpCaptureError.pngEncodingFailed(outputURL.path)
        }
    }

    public static func triggerAndCapture(
        dumpDir: URL,
        triggerFile: URL,
        outputPNG: URL,
        is10Bit: Bool = false,
        timeoutSeconds: Double = 6.0,
        removeRawFiles: Bool = true
    ) throws -> WSIDumpCaptureResult {
        let fm = FileManager.default
        try fm.createDirectory(at: dumpDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: triggerFile.deletingLastPathComponent(), withIntermediateDirectories: true)

        func listBGRA() -> [URL] {
            (try? fm.contentsOfDirectory(at: dumpDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))?
                .filter { $0.pathExtension.lowercased() == "bgra" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        }

        let before = Set(listBGRA().map(\.path))
        try Data().write(to: triggerFile, options: .atomic)
        defer { try? fm.removeItem(at: triggerFile) }

        let deadline = Date().addingTimeInterval(max(0.2, timeoutSeconds))
        var detectedNew: [URL] = []
        while Date() < deadline {
            let current = listBGRA()
            let added = current.filter { !before.contains($0.path) }
            if !added.isEmpty {
                detectedNew = added
                break
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        guard !detectedNew.isEmpty else {
            throw WSIDumpCaptureError.timeout(triggerFile: triggerFile.path, dumpDir: dumpDir.path)
        }
        Thread.sleep(forTimeInterval: 0.15)

        func findNewestCompleteFrame(in files: [URL]) -> (url: URL, dims: (width: Int, height: Int, strideBytes: Int))? {
            for candidate in files.reversed() {
                guard let dims = parseDimensions(fromFilename: candidate.lastPathComponent),
                      let attrs = try? fm.attributesOfItem(atPath: candidate.path),
                      let fileSize = attrs[.size] as? Int else {
                    continue
                }
                let tightNeeded = dims.width * 4 * dims.height
                let strideNeeded = dims.strideBytes * dims.height
                if fileSize >= min(tightNeeded, strideNeeded) && fileSize >= tightNeeded {
                    return (candidate, dims)
                }
            }
            return nil
        }

        var allNow = listBGRA()
        var chosen = findNewestCompleteFrame(in: allNow)
        if chosen == nil {
            let flushDeadline = Date().addingTimeInterval(0.6)
            while Date() < flushDeadline {
                Thread.sleep(forTimeInterval: 0.05)
                allNow = listBGRA()
                if let ready = findNewestCompleteFrame(in: allNow) {
                    chosen = ready
                    break
                }
            }
        }

        let target: URL
        let dims: (width: Int, height: Int, strideBytes: Int)
        if let chosen {
            target = chosen.url
            dims = chosen.dims
        } else if let last = allNow.last,
                  let parsed = parseDimensions(fromFilename: last.lastPathComponent) {
            target = last
            dims = parsed
        } else {
            throw WSIDumpCaptureError.invalidFrameFilename(allNow.last?.lastPathComponent ?? "")
        }

        let rawData = try Data(contentsOf: target)
        try decodeRawFrameToPNG(
            rawData: rawData,
            width: dims.width,
            height: dims.height,
            strideBytes: dims.strideBytes,
            is10Bit: is10Bit,
            outputURL: outputPNG
        )

        var removedCount = 0
        if removeRawFiles {
            for f in allNow {
                if (try? fm.removeItem(at: f)) != nil {
                    removedCount += 1
                }
            }
        }

        return WSIDumpCaptureResult(
            rawFramePath: target.path,
            outputPNGPath: outputPNG.path,
            width: dims.width,
            height: dims.height,
            strideBytes: dims.strideBytes,
            is10Bit: is10Bit,
            removedRawFilesCount: removedCount
        )
    }
}

public struct VulmetLibraryRecord: Codable, Equatable, Sendable {
    public struct Options: Codable, Equatable, Sendable {
        public var msync: Bool
        public var esync: Bool
        public var hud: Bool
        public var emulateTiledResources: Bool
        public var syncMode: String
        public var nvkNativeHUD: Bool
        public var nvkDLSSEnabled: Bool
        public var nvkMacDrvInputShimEnabled: Bool

        enum CodingKeys: String, CodingKey {
            case msync, esync, hud
            case emulateTiledResources = "emulate_tiled_resources"
            case syncMode = "sync_mode"
            case nvkNativeHUD = "nvk_native_hud"
            case nvkDLSSEnabled = "nvk_dlss_enabled"
            case nvkMacDrvInputShimEnabled = "nvk_macdrv_input_shim"
        }

        public init(
            msync: Bool = false,
            esync: Bool = false,
            hud: Bool = false,
            emulateTiledResources: Bool = false,
            syncMode: String = "auto",
            nvkNativeHUD: Bool = false,
            nvkDLSSEnabled: Bool = false,
            nvkMacDrvInputShimEnabled: Bool = true
        ) {
            self.msync = msync
            self.esync = esync
            self.hud = hud
            self.emulateTiledResources = emulateTiledResources
            self.syncMode = syncMode
            self.nvkNativeHUD = nvkNativeHUD
            self.nvkDLSSEnabled = nvkDLSSEnabled
            self.nvkMacDrvInputShimEnabled = nvkMacDrvInputShimEnabled
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            msync = try c.decodeIfPresent(Bool.self, forKey: .msync) ?? false
            esync = try c.decodeIfPresent(Bool.self, forKey: .esync) ?? false
            hud = try c.decodeIfPresent(Bool.self, forKey: .hud) ?? false
            emulateTiledResources = try c.decodeIfPresent(Bool.self, forKey: .emulateTiledResources) ?? false
            syncMode = try c.decodeIfPresent(String.self, forKey: .syncMode) ?? "auto"
            nvkNativeHUD = try c.decodeIfPresent(Bool.self, forKey: .nvkNativeHUD) ?? false
            nvkDLSSEnabled = try c.decodeIfPresent(Bool.self, forKey: .nvkDLSSEnabled) ?? false
            nvkMacDrvInputShimEnabled = try c.decodeIfPresent(Bool.self, forKey: .nvkMacDrvInputShimEnabled) ?? true
        }
    }

    public var id: String
    public var title: String
    public var category: String
    public var provider: String
    public var productID: String
    public var steamAppID: String
    public var exePath: String
    public var workingDir: String
    public var arguments: String
    public var wineRoot: String
    public var winePrefix: String
    public var graphicsBackend: String
    public var locale: String
    public var customEnv: [String: String]
    public var dllOverrides: [String: String]
    public var dxvkDisableMetalArgBuffers: Bool
    public var dxvkHud: String
    public var dxvkFrameRate: Int
    public var dxmtHud: Bool
    public var steamAntiFlicker: Bool
    public var chromiumCompatMode: String
    public var isSteamClient: Bool?
    public var options: Options
    public var hudOverride: HUDOverride?
    public var hiDPIMode: AppHiDPIMode?
    public var fsr4Config: FSR4Config?

    public var isGenericSteamClient: Bool {
        let trimmedAppID = steamAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        if isSteamClient == true && trimmedAppID.isEmpty {
            return true
        }
        return SteamCompat.isSteamExecutable(exePath) && trimmedAppID.isEmpty
    }

    public init(
        id: String,
        title: String,
        category: String = "game",
        provider: String = "manual",
        productID: String = "",
        steamAppID: String = "",
        exePath: String,
        workingDir: String = "",
        arguments: String = "",
        wineRoot: String = "",
        winePrefix: String = "",
        graphicsBackend: String = "accelvk",
        locale: String = "zh_CN.UTF-8",
        customEnv: [String: String] = [:],
        dllOverrides: [String: String] = [:],
        dxvkDisableMetalArgBuffers: Bool = true,
        dxvkHud: String = "",
        dxvkFrameRate: Int = 0,
        dxmtHud: Bool = false,
        steamAntiFlicker: Bool = true,
        chromiumCompatMode: String = "off",
        isSteamClient: Bool? = nil,
        options: Options = Options(),
        hiDPIMode: AppHiDPIMode? = nil,
        fsr4Config: FSR4Config? = nil
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.provider = provider
        self.productID = productID
        self.steamAppID = steamAppID
        self.exePath = exePath
        self.workingDir = workingDir
        self.arguments = arguments
        self.wineRoot = wineRoot
        self.winePrefix = winePrefix
        self.graphicsBackend = graphicsBackend
        self.locale = locale
        self.customEnv = customEnv
        self.dllOverrides = dllOverrides
        self.dxvkDisableMetalArgBuffers = dxvkDisableMetalArgBuffers
        self.dxvkHud = dxvkHud
        self.dxvkFrameRate = dxvkFrameRate
        self.dxmtHud = dxmtHud
        self.steamAntiFlicker = steamAntiFlicker
        self.chromiumCompatMode = chromiumCompatMode
        self.isSteamClient = isSteamClient
        self.options = options
        self.hiDPIMode = hiDPIMode
        self.fsr4Config = fsr4Config
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? "game"
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? "manual"
        productID = try c.decodeIfPresent(String.self, forKey: .productID) ?? ""
        steamAppID = try c.decodeIfPresent(String.self, forKey: .steamAppID) ?? ""
        exePath = try c.decodeIfPresent(String.self, forKey: .exePath) ?? ""
        workingDir = try c.decodeIfPresent(String.self, forKey: .workingDir) ?? ""
        arguments = try c.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        wineRoot = try c.decodeIfPresent(String.self, forKey: .wineRoot) ?? ""
        winePrefix = try c.decodeIfPresent(String.self, forKey: .winePrefix) ?? ""
        graphicsBackend = try c.decodeIfPresent(String.self, forKey: .graphicsBackend) ?? "accelvk"
        locale = try c.decodeIfPresent(String.self, forKey: .locale) ?? "zh_CN.UTF-8"
        customEnv = try c.decodeIfPresent([String: String].self, forKey: .customEnv) ?? [:]
        dllOverrides = try c.decodeIfPresent([String: String].self, forKey: .dllOverrides) ?? [:]
        dxvkDisableMetalArgBuffers = try c.decodeIfPresent(Bool.self, forKey: .dxvkDisableMetalArgBuffers) ?? true
        dxvkHud = try c.decodeIfPresent(String.self, forKey: .dxvkHud) ?? ""
        dxvkFrameRate = try c.decodeIfPresent(Int.self, forKey: .dxvkFrameRate) ?? 0
        dxmtHud = try c.decodeIfPresent(Bool.self, forKey: .dxmtHud) ?? false
        steamAntiFlicker = try c.decodeIfPresent(Bool.self, forKey: .steamAntiFlicker) ?? true
        chromiumCompatMode = try c.decodeIfPresent(String.self, forKey: .chromiumCompatMode) ?? "off"
        isSteamClient = try c.decodeIfPresent(Bool.self, forKey: .isSteamClient)
        options = try c.decodeIfPresent(Options.self, forKey: .options) ?? Options()
        hudOverride = try c.decodeIfPresent(HUDOverride.self, forKey: .hudOverride)
        hiDPIMode = try c.decodeIfPresent(AppHiDPIMode.self, forKey: .hiDPIMode)
        fsr4Config = try c.decodeIfPresent(FSR4Config.self, forKey: .fsr4Config)
    }
}

public enum VulmetLibraryIndex {
    public static func load(supportDir: URL = VulmetPaths.supportDirectory()) throws -> [VulmetLibraryRecord] {
        let url = supportDir.appendingPathComponent("library.json")
        guard FileManager.default.fileExists(atPath: url.path) else {
            return []
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([VulmetLibraryRecord].self, from: data)
    }

    public static func resolve(query: String, in items: [VulmetLibraryRecord]) -> VulmetLibraryRecord? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        if lower == "steam" {
            if let generic = items.first(where: { $0.isGenericSteamClient }) {
                return generic
            }
        }
        if let exactID = items.first(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return exactID
        }
        if let exactAppID = items.first(where: {
            !$0.steamAppID.isEmpty && $0.steamAppID.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return exactAppID
        }
        if let exactProductID = items.first(where: {
            !$0.productID.isEmpty && $0.productID.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return exactProductID
        }
        if let exactTitle = items.first(where: { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return exactTitle
        }
        let subMatches = items.filter { $0.title.localizedCaseInsensitiveContains(trimmed) }
        if subMatches.count == 1 {
            return subMatches[0]
        }
        return nil
    }
}

public struct VulmetLayerSnapshot: Codable, Equatable, Sendable {
    public let kind: String
    public let version: String
    public let path: String
    public let sha256: String?
    public let sourceURL: String?
    public let radeonLibSha256: String?
    public let radeonLibSize: UInt64?
}

public struct VulmetEngineSnapshot: Codable, Equatable, Sendable {
    public let name: String
    public let wineRoot: String
    public let runner: String
    public let frameworksDir: String?
    public let flavor: String
    public let isDefault: Bool
}

public struct VulmetPrefixSnapshot: Codable, Equatable, Sendable {
    public let name: String
    public let path: String
    public let emulateTiledResources: Bool
    public let accelvkDeployedVersion: String?
    public let runningProcessCount: Int
}

public struct VulmetRuntimeCacheSnapshot: Codable, Equatable, Sendable {
    public let name: String
    public let path: String
    public let accelvkDir: String?
    public let radeonLibSize: UInt64?
    public let radeonLibMTime: Int?
    public let sourceWineRoot: String?
}

public struct VulmetWorkspaceStatus: Codable, Equatable, Sendable {
    public let appVersion: String
    public let supportDir: String
    public let cachesDir: String
    public let logsDir: String
    public let rdnaGPUDetected: Bool
    public let acceleratorClass: String?
    public let layers: [VulmetLayerSnapshot]
    public let engines: [VulmetEngineSnapshot]
    public let prefixes: [VulmetPrefixSnapshot]
    public let runtimeCaches: [VulmetRuntimeCacheSnapshot]
    public let telemetry: IOAcceleratorTelemetrySnapshot
}

private struct LayerCurrentPointerJSON: Codable {
    let kind: String?
    let version: String?
    let path: String?
    let sha256: String?
    let sourceURL: String?

    enum CodingKeys: String, CodingKey {
        case kind, version, path, sha256
        case sourceURL = "source_url"
    }
}

private struct RuntimeCacheStampJSON: Codable {
    let accelvkDir: String?
    let radeonLibSize: UInt64?
    let radeonLibMTime: Int?
    let sourceWineRoot: String?
}

public enum VulmetWorkspaceInspector {
    public static func resolveEnginePayload(in rootURL: URL) -> (wineRoot: String, runner: String, frameworksDir: String?)? {
        let fm = FileManager.default
        if WineEngineBundleNormalizer.hasWineBinary(in: rootURL) {
            return (rootURL.path, rootURL.appendingPathComponent("bin/wine").path, nil)
        }
        let libWine = rootURL.appendingPathComponent("Libraries/Wine", isDirectory: true)
        if WineEngineBundleNormalizer.hasWineBinary(in: libWine) {
            let fw = rootURL.appendingPathComponent("Libraries/Frameworks", isDirectory: true)
            let fwPath = fm.fileExists(atPath: fw.path) ? fw.path : nil
            return (libWine.path, libWine.appendingPathComponent("bin/wine").path, fwPath)
        }
        let engWine = rootURL.appendingPathComponent("engine", isDirectory: true)
        if WineEngineBundleNormalizer.hasWineBinary(in: engWine) {
            let fw = rootURL.appendingPathComponent("frameworks", isDirectory: true)
            let fwPath = fm.fileExists(atPath: fw.path) ? fw.path : nil
            return (engWine.path, engWine.appendingPathComponent("bin/wine").path, fwPath)
        }
        if let bundle = WineEngineBundleNormalizer.locatePayloadInsideAppBundle(rootURL) {
            return (bundle.wineRoot.path, bundle.wineRoot.appendingPathComponent("bin/wine").path, bundle.frameworksDir?.path)
        }
        return nil
    }

    public static func discoverEngines(supportDir: URL = VulmetPaths.supportDirectory()) -> [VulmetEngineSnapshot] {
        let fm = FileManager.default
        let enginesRoot = supportDir.appendingPathComponent("Engines", isDirectory: true)
        let savedDefault = DefaultEngineConfigStore.readDefaultWineRoot(supportDir: supportDir)
        let entries = (try? fm.contentsOfDirectory(
            at: enginesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var payloads: [(name: String, wineRoot: String, runner: String, frameworksDir: String?, flavor: WineEngineFlavor)] = []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let resolved = resolveEnginePayload(in: entry) else { continue }
            let flavor = WineEngineCatalog.classifyFlavor(
                explicit: nil,
                name: entry.lastPathComponent,
                wineRoot: resolved.wineRoot,
                appPath: nil
            )
            payloads.append((entry.lastPathComponent, resolved.wineRoot, resolved.runner, resolved.frameworksDir, flavor))
        }

        let preferredRoot = WineEngineCatalog.selectPreferredWineRoot(
            engines: payloads.map { ($0.wineRoot, $0.flavor, false) },
            savedDefault: savedDefault
        )
        return payloads.map {
            VulmetEngineSnapshot(
                name: $0.name,
                wineRoot: $0.wineRoot,
                runner: $0.runner,
                frameworksDir: $0.frameworksDir,
                flavor: $0.flavor.rawValue,
                isDefault: $0.wineRoot == preferredRoot
            )
        }
    }

    public static func resolveDefaultEngine(supportDir: URL = VulmetPaths.supportDirectory()) -> VulmetEngineSnapshot? {
        let all = discoverEngines(supportDir: supportDir)
        return all.first(where: \.isDefault) ?? all.first
    }

    public static func discoverLayers(supportDir: URL = VulmetPaths.supportDirectory()) -> [VulmetLayerSnapshot] {
        let layersRoot = supportDir.appendingPathComponent("Layers", isDirectory: true)
        var snapshots: [VulmetLayerSnapshot] = []
        for kind in [ManagedLayerKind.accelvk, .nvidiaNVK, .vkd3dProton, .dxvkUpstream, .dxvk, .dxmt] {
            let kindRoot = layersRoot.appendingPathComponent(kind.storageFolderName, isDirectory: true)
            let ptrURL = kindRoot.appendingPathComponent("current.json")
            guard let data = try? Data(contentsOf: ptrURL),
                  let ptr = try? JSONDecoder().decode(LayerCurrentPointerJSON.self, from: data),
                  let path = ptr.path, !path.isEmpty else {
                continue
            }
            var radeonSha: String? = nil
            var radeonSize: UInt64? = nil
            if kind == .accelvk {
                let radeonURL = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("libvulkan_radeon.dylib")
                if let info = try? AccelVKPrefixDeployment.computeSHA256AndSize(at: radeonURL) {
                    radeonSha = info.sha256
                    radeonSize = info.size
                }
            }
            snapshots.append(VulmetLayerSnapshot(
                kind: kind.rawValue,
                version: ptr.version ?? URL(fileURLWithPath: path).lastPathComponent,
                path: path,
                sha256: ptr.sha256,
                sourceURL: ptr.sourceURL,
                radeonLibSha256: radeonSha,
                radeonLibSize: radeonSize
            ))
        }
        if !snapshots.contains(where: { $0.kind == ManagedLayerKind.nvidiaNVK.rawValue }) {
            let sysNVK = NVIDIANVKProviderInspector.inspectDirectory(
                at: URL(fileURLWithPath: NVIDIANVKPaths.systemProviderRoot, isDirectory: true),
                source: .system,
                driverDetection: HardwareProbe.detectNVIDIADriverViaIOKit()
            )
            if sysNVK.isDiskProviderValid, let root = sysNVK.rootPath {
                snapshots.append(VulmetLayerSnapshot(
                    kind: ManagedLayerKind.nvidiaNVK.rawValue,
                    version: sysNVK.version ?? sysNVK.runtimeID ?? "system",
                    path: root,
                    sha256: nil,
                    sourceURL: NVIDIANVKPaths.upstreamReleasesURL,
                    radeonLibSha256: nil,
                    radeonLibSize: nil
                ))
            }
        }
        return snapshots
    }

    public static func discoverPrefixes(supportDir: URL = VulmetPaths.supportDirectory()) -> [VulmetPrefixSnapshot] {
        let fm = FileManager.default
        let prefixesRoot = supportDir.appendingPathComponent("Prefixes", isDirectory: true)
        let entries = (try? fm.contentsOfDirectory(
            at: prefixesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var out: [VulmetPrefixSnapshot] = []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let isPrefix = fm.fileExists(atPath: entry.appendingPathComponent("system.reg").path)
                || fm.fileExists(atPath: entry.appendingPathComponent("drive_c").path)
            guard isPrefix else { continue }
            let manifest = AccelVKPrefixDeployment.readManifest(at: entry.path)
            let procs = ContainerProcessMonitor.runningProcesses(forPrefix: entry.path)
            out.append(VulmetPrefixSnapshot(
                name: entry.lastPathComponent,
                path: entry.path,
                emulateTiledResources: ContainerAccelVKPolicy.readEmulateTiledResources(prefixPath: entry.path),
                accelvkDeployedVersion: manifest?.accelvkVersion,
                runningProcessCount: procs.count
            ))
        }
        return out
    }

    public static func discoverRuntimeCaches(supportDir: URL = VulmetPaths.supportDirectory()) -> [VulmetRuntimeCacheSnapshot] {
        let fm = FileManager.default
        let cacheRoot = supportDir.appendingPathComponent("RuntimeCache", isDirectory: true)
        let entries = (try? fm.contentsOfDirectory(
            at: cacheRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).compactMap { entry in
            let stamp = entry.appendingPathComponent(".vulmet-accelvk-runtime.json")
            guard fm.fileExists(atPath: stamp.path) else { return nil }
            let parsed = (try? Data(contentsOf: stamp)).flatMap {
                try? JSONDecoder().decode(RuntimeCacheStampJSON.self, from: $0)
            }
            return VulmetRuntimeCacheSnapshot(
                name: entry.lastPathComponent,
                path: entry.path,
                accelvkDir: parsed?.accelvkDir,
                radeonLibSize: parsed?.radeonLibSize,
                radeonLibMTime: parsed?.radeonLibMTime,
                sourceWineRoot: parsed?.sourceWineRoot
            )
        }
    }

    public static func resolvePrefixPath(_ queryOrPath: String, supportDir: URL = VulmetPaths.supportDirectory()) -> String? {
        let trimmed = queryOrPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fm = FileManager.default
        if trimmed.hasPrefix("/") {
            return fm.fileExists(atPath: trimmed) ? URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL.path : nil
        }
        let candidate = supportDir.appendingPathComponent("Prefixes", isDirectory: true).appendingPathComponent(trimmed, isDirectory: true)
        return fm.fileExists(atPath: candidate.path) ? candidate.standardizedFileURL.path : nil
    }

    public static func inspect(
        supportDir: URL = VulmetPaths.supportDirectory(),
        cachesDir: URL = VulmetPaths.cachesDirectory(),
        logsDir: URL = VulmetPaths.logsDirectory(),
        bundle: Bundle = .main
    ) -> VulmetWorkspaceStatus {
        let rdna = HardwareProbe.detectAMDRDNAViaIOKit()
        return VulmetWorkspaceStatus(
            appVersion: AppUpdateChecker.currentAppVersion(bundle: bundle),
            supportDir: supportDir.path,
            cachesDir: cachesDir.path,
            logsDir: logsDir.path,
            rdnaGPUDetected: rdna.isAMDRDNA,
            acceleratorClass: rdna.acceleratorClass,
            layers: discoverLayers(supportDir: supportDir),
            engines: discoverEngines(supportDir: supportDir),
            prefixes: discoverPrefixes(supportDir: supportDir),
            runtimeCaches: discoverRuntimeCaches(supportDir: supportDir),
            telemetry: IOAcceleratorTelemetrySampler.sample()
        )
    }
}

/// Thread-safe append-only file tee writer used by GUI session automation (`VULMET_SESSION_LOG_FILE`)
/// and CLI process runners to guarantee raw stdout/stderr logs reach disk promptly.
public final class SessionLogTeeWriter: @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()
    private var handle: FileHandle?
    private var closed = false

    public init(fileURL: URL) throws {
        self.fileURL = fileURL
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: fileURL.path) {
            guard fm.createFile(atPath: fileURL.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let fh = try FileHandle(forWritingTo: fileURL)
        try fh.seekToEnd()
        self.handle = fh
    }

    public func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !closed, let handle else { return }
        do {
            try handle.write(contentsOf: data)
        } catch {
            let msg = "[Vulmet SessionLogTeeWriter] write failed for \(fileURL.path): \(error.localizedDescription)\n"
            fputs(msg, stderr)
        }
    }

    public func append(_ text: String) {
        guard !text.isEmpty, let data = text.data(using: .utf8) else { return }
        append(data)
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil
    }
}

public struct CacheDirectoryStats: Codable, Equatable, Sendable {
    public let path: String
    public let exists: Bool
    public let fileCount: Int
    public let totalBytes: UInt64
    public let zeroByteFileCount: Int
}

public struct CacheInspectionReport: Codable, Equatable, Sendable {
    public let directories: [CacheDirectoryStats]
}

public struct CachePruneReport: Codable, Equatable, Sendable {
    public let dryRun: Bool
    public let matchedFiles: [String]
    public let deletedCount: Int
    public let reclaimedBytes: UInt64
}

public enum VulmetCacheMaintenance {
    public static func inspect(
        mesaRoot: URL = ShaderCacheManager.defaultMesaCacheRoot(),
        vkd3dRoot: URL = ShaderCacheManager.defaultVKD3DCacheRoot()
    ) -> CacheInspectionReport {
        CacheInspectionReport(directories: [inspectDirectory(mesaRoot), inspectDirectory(vkd3dRoot)])
    }

    private static func inspectDirectory(_ dir: URL) -> CacheDirectoryStats {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            return CacheDirectoryStats(path: dir.path, exists: false, fileCount: 0, totalBytes: 0, zeroByteFileCount: 0)
        }
        var count = 0
        var total: UInt64 = 0
        var zero = 0
        if let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: []
        ) {
            for case let fileURL as URL in enumerator {
                guard let rv = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      rv.isRegularFile == true else {
                    continue
                }
                count += 1
                let sz = UInt64(max(0, rv.fileSize ?? 0))
                total += sz
                if sz == 0 {
                    zero += 1
                }
            }
        }
        return CacheDirectoryStats(path: dir.path, exists: true, fileCount: count, totalBytes: total, zeroByteFileCount: zero)
    }

    public static func pruneCorrupt(
        roots: [URL] = [
            ShaderCacheManager.defaultMesaCacheRoot(),
            ShaderCacheManager.defaultVKD3DCacheRoot(),
        ],
        sinceEpoch: TimeInterval? = nil,
        untilEpoch: TimeInterval? = nil,
        dryRun: Bool = false
    ) -> CachePruneReport {
        let fm = FileManager.default
        var matched: [String] = []
        var deleted = 0
        var reclaimed: UInt64 = 0

        for root in roots {
            guard fm.fileExists(atPath: root.path),
                  let enumerator = fm.enumerator(
                      at: root,
                      includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                      options: []
                  ) else {
                continue
            }
            for case let fileURL as URL in enumerator {
                guard let rv = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                      rv.isRegularFile == true else {
                    continue
                }
                let sz = UInt64(max(0, rv.fileSize ?? 0))
                let isZero = (sz == 0)
                var inWindow = false
                if sinceEpoch != nil || untilEpoch != nil, let mtime = rv.contentModificationDate?.timeIntervalSince1970 {
                    let afterStart = sinceEpoch.map { mtime >= $0 } ?? true
                    let beforeEnd = untilEpoch.map { mtime <= $0 } ?? true
                    inWindow = afterStart && beforeEnd
                }
                guard isZero || inWindow else { continue }
                matched.append(fileURL.path)
                if dryRun {
                    reclaimed += sz
                } else if (try? fm.removeItem(at: fileURL)) != nil {
                    deleted += 1
                    reclaimed += sz
                }
            }
        }

        return CachePruneReport(
            dryRun: dryRun,
            matchedFiles: matched.sorted(),
            deletedCount: deleted,
            reclaimedBytes: reclaimed
        )
    }
}
