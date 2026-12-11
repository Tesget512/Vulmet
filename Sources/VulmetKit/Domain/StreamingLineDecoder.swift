import Foundation

public struct StreamingLineDecoder: Sendable {
    private var buffer = ""

    public init() {}

    public mutating func append(_ text: String) -> [String] {
        buffer += text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: "\n") {
            let line = String(buffer[..<newline])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty {
                lines.append(line)
            }
            buffer = String(buffer[buffer.index(after: newline)...])
        }
        return lines
    }

    public mutating func finish() -> [String] {
        let line = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        buffer = ""
        return line.isEmpty ? [] : [line]
    }
}

/// Pre-filtered, coalesced batch emitted from a background pipe/log-tailer queue onto MainActor
/// so high-volume Wine/Steam log bursts do not trigger per-chunk SwiftUI invalidations or run
/// `MissingRuntimeDetector` on the UI thread.
public struct CoalescedLogBatch: Equatable, Sendable {
    public let text: String
    public let hudLines: [String]
    public let detectedRuntimes: [DetectedMissingRuntime]
    public let detectedLocaleEmulatorHint: Bool

    public init(
        text: String,
        hudLines: [String],
        detectedRuntimes: [DetectedMissingRuntime],
        detectedLocaleEmulatorHint: Bool
    ) {
        self.text = text
        self.hudLines = hudLines
        self.detectedRuntimes = detectedRuntimes
        self.detectedLocaleEmulatorHint = detectedLocaleEmulatorHint
    }

    public var isEmpty: Bool {
        text.isEmpty && hudLines.isEmpty && detectedRuntimes.isEmpty && !detectedLocaleEmulatorHint
    }
}

/// Accumulates pre-filtered visible log lines and HUD telemetry on a background drain queue,
/// bounding memory per batch and deduplicating missing-runtime detections before a throttled
/// MainActor flush.
public struct CoalescedLogBatchBuffer: Sendable {
    private var visibleText = ""
    private var hudLines: [String] = []
    private var detectedRuntimes: [DetectedMissingRuntime] = []
    private var seenRuntimeIDs = Set<String>()
    private var localeEmulatorHint = false

    public let flushThresholdBytes: Int
    public let maxBufferedBytes: Int

    public init(flushThresholdBytes: Int = 16_384, maxBufferedBytes: Int = 65_536) {
        self.flushThresholdBytes = max(1024, flushThresholdBytes)
        self.maxBufferedBytes = max(self.flushThresholdBytes, maxBufferedBytes)
    }

    public var hasPendingData: Bool {
        !visibleText.isEmpty || !hudLines.isEmpty || !detectedRuntimes.isEmpty || localeEmulatorHint
    }

    public var shouldFlushImmediately: Bool {
        visibleText.utf8.count >= flushThresholdBytes || hudLines.count >= 8
    }

    public mutating func append(visibleLines: [String], hudLines newHUDLines: [String] = []) {
        if !visibleLines.isEmpty {
            let joined = visibleLines.joined(separator: "\n") + "\n"
            if joined.contains("LepCreateProcess") || joined.localizedCaseInsensitiveContains("0xC0000142") {
                localeEmulatorHint = true
            }
            for runtime in MissingRuntimeDetector.detect(in: joined) {
                if seenRuntimeIDs.insert(runtime.id).inserted {
                    detectedRuntimes.append(runtime)
                }
            }
            visibleText += joined
            if visibleText.count > maxBufferedBytes {
                visibleText = LogBuffer.clampedTail(
                    visibleText,
                    limit: maxBufferedBytes,
                    keeping: max(flushThresholdBytes, maxBufferedBytes * 3 / 4)
                )
            }
        }
        if !newHUDLines.isEmpty {
            hudLines.append(contentsOf: newHUDLines)
        }
    }

    public mutating func drain() -> CoalescedLogBatch? {
        guard hasPendingData else { return nil }
        let batch = CoalescedLogBatch(
            text: visibleText,
            hudLines: hudLines,
            detectedRuntimes: detectedRuntimes,
            detectedLocaleEmulatorHint: localeEmulatorHint
        )
        visibleText = ""
        hudLines.removeAll(keepingCapacity: true)
        detectedRuntimes.removeAll(keepingCapacity: true)
        seenRuntimeIDs.removeAll(keepingCapacity: true)
        localeEmulatorHint = false
        return batch
    }
}
