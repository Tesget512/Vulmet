import CoreGraphics
import Foundation

public enum HUDDisplayMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case minimalFPS
    case topBar
    case fullCard

    public var id: String { rawValue }

    public var nextMode: HUDDisplayMode {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .off }
        return all[(idx + 1) % all.count]
    }
}

public enum HUDCorner: String, Codable, CaseIterable, Identifiable, Sendable {
    case topLeft
    case topRight
    case bottomRight
    case bottomLeft

    public var id: String { rawValue }

    public var nextCorner: HUDCorner {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .topLeft }
        return all[(idx + 1) % all.count]
    }
}

public enum HUDOverride: String, Codable, CaseIterable, Identifiable, Sendable {
    case inherit
    case off
    case minimalFPS
    case topBar
    case fullCard

    public var id: String { rawValue }

    public func resolved(global: HUDDisplayMode) -> HUDDisplayMode {
        switch self {
        case .inherit: return global
        case .off: return .off
        case .minimalFPS: return .minimalFPS
        case .topBar: return .topBar
        case .fullCard: return .fullCard
        }
    }
}

public struct AccelVKWSIStatsSample: Equatable, Sendable {
    public let frame: UInt64?
    public let fps: Double
    public let frameTimeMs: Double
    public let width: Int?
    public let height: Int?

    public init(
        frame: UInt64? = nil,
        fps: Double,
        frameTimeMs: Double,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.frame = frame
        self.fps = fps
        self.frameTimeMs = frameTimeMs
        self.width = width
        self.height = height
    }
}

public struct PerformanceTelemetrySample: Equatable, Sendable {
    public var timestamp: Date
    public var gpuName: String
    public var gpuUtilizationPercent: Double
    public var vramUsedBytes: UInt64
    public var vramTotalBytes: UInt64
    public var gpuTempCelsius: Double?
    public var gpuClockMHz: Int?
    public var gpuPowerWatts: Double?
    public var cpuUtilizationPercent: Double
    public var fps: Double?
    public var frameTimeMs: Double?

    public init(
        timestamp: Date = Date(),
        gpuName: String = "",
        gpuUtilizationPercent: Double = 0,
        vramUsedBytes: UInt64 = 0,
        vramTotalBytes: UInt64 = 0,
        gpuTempCelsius: Double? = nil,
        gpuClockMHz: Int? = nil,
        gpuPowerWatts: Double? = nil,
        cpuUtilizationPercent: Double = 0,
        fps: Double? = nil,
        frameTimeMs: Double? = nil
    ) {
        self.timestamp = timestamp
        self.gpuName = gpuName
        self.gpuUtilizationPercent = gpuUtilizationPercent
        self.vramUsedBytes = vramUsedBytes
        self.vramTotalBytes = vramTotalBytes
        self.gpuTempCelsius = gpuTempCelsius
        self.gpuClockMHz = gpuClockMHz
        self.gpuPowerWatts = gpuPowerWatts
        self.cpuUtilizationPercent = cpuUtilizationPercent
        self.fps = fps
        self.frameTimeMs = frameTimeMs
    }
}

public enum AccelVKWSIStatsParser {
    /// Parses lines emitted by `ACCELVK_WSI_STATS=1`, e.g.:
    /// `radv-wsi-macos: frame=120 fps=144.20 dt_last=6.93ms (1920x1080)`
    /// or `radv-perf-wsi: fps=60.12 ...`
    public static func parse(line: String) -> AccelVKWSIStatsSample? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("fps=") else { return nil }
        guard trimmed.contains("radv-wsi-macos:") || trimmed.contains("radv-perf-wsi:") else {
            return nil
        }

        guard let fps = extractDouble(after: "fps=", in: trimmed), fps >= 0 else {
            return nil
        }
        let dtLast = extractDouble(after: "dt_last=", in: trimmed)
            ?? (fps > 0.01 ? (1000.0 / fps) : 0.0)
        let frame = extractUInt64(after: "frame=", in: trimmed)

        var width: Int? = nil
        var height: Int? = nil
        if let openParen = trimmed.lastIndex(of: "("),
           let closeParen = trimmed.lastIndex(of: ")"),
           openParen < closeParen {
            let inner = String(trimmed[trimmed.index(after: openParen)..<closeParen])
            let dims = inner.split(separator: "x")
            if dims.count == 2, let w = Int(dims[0]), let h = Int(dims[1]) {
                width = w
                height = h
            }
        }

        return AccelVKWSIStatsSample(
            frame: frame,
            fps: fps,
            frameTimeMs: dtLast,
            width: width,
            height: height
        )
    }

    private static func extractDouble(after prefix: String, in text: String) -> Double? {
        guard let range = text.range(of: prefix) else { return nil }
        let rest = text[range.upperBound...]
        var num = ""
        for ch in rest {
            if ch.isNumber || ch == "." || (num.isEmpty && ch == "-") {
                num.append(ch)
            } else {
                break
            }
        }
        return Double(num)
    }

    private static func extractUInt64(after prefix: String, in text: String) -> UInt64? {
        guard let range = text.range(of: prefix) else { return nil }
        let rest = text[range.upperBound...]
        var num = ""
        for ch in rest {
            if ch.isNumber {
                num.append(ch)
            } else {
                break
            }
        }
        return UInt64(num)
    }
}

public struct HUDWindowAnchorMetrics: Equatable, Sendable {
    public let titleBarHeight: CGFloat
    public let innerInset: CGFloat
    public let fullscreenTolerance: CGFloat
    public let minimumWindowWidth: CGFloat
    public let minimumWindowHeight: CGFloat
    public let minimumWidthMultiplier: CGFloat
    public let minimumHeightMultiplier: CGFloat
    public let maximumPanelAreaRatio: CGFloat

    public init(
        titleBarHeight: CGFloat = 28,
        innerInset: CGFloat = 12,
        fullscreenTolerance: CGFloat = 4,
        minimumWindowWidth: CGFloat = 480,
        minimumWindowHeight: CGFloat = 320,
        minimumWidthMultiplier: CGFloat = 1.8,
        minimumHeightMultiplier: CGFloat = 1.8,
        maximumPanelAreaRatio: CGFloat = 0.20
    ) {
        self.titleBarHeight = titleBarHeight
        self.innerInset = innerInset
        self.fullscreenTolerance = fullscreenTolerance
        self.minimumWindowWidth = minimumWindowWidth
        self.minimumWindowHeight = minimumWindowHeight
        self.minimumWidthMultiplier = minimumWidthMultiplier
        self.minimumHeightMultiplier = minimumHeightMultiplier
        self.maximumPanelAreaRatio = maximumPanelAreaRatio
    }
}

public struct HUDWindowCandidate: Equatable, Sendable {
    public let windowNumber: Int
    public let ownerPID: Int32
    public let ownerName: String
    public let title: String
    public let boundsCG: CGRect
    public let layer: Int
    public let alpha: Double
    public let isOnScreen: Bool
    public let zOrderIndex: Int

    public init(
        windowNumber: Int,
        ownerPID: Int32,
        ownerName: String,
        title: String,
        boundsCG: CGRect,
        layer: Int,
        alpha: Double,
        isOnScreen: Bool,
        zOrderIndex: Int
    ) {
        self.windowNumber = windowNumber
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.title = title
        self.boundsCG = boundsCG
        self.layer = layer
        self.alpha = alpha
        self.isOnScreen = isOnScreen
        self.zOrderIndex = zOrderIndex
    }
}

public enum HUDWindowAnchorCalculator {
    /// Converts CoreGraphics top-left display coordinates (`kCGWindowBounds`)
    /// into AppKit bottom-left screen coordinates (`NSPanel.setFrame`).
    public static func convertCGWindowBoundsToAppKit(
        _ cgBounds: CGRect,
        primaryScreenMaxY: CGFloat
    ) -> CGRect {
        CGRect(
            x: cgBounds.origin.x,
            y: primaryScreenMaxY - cgBounds.origin.y - cgBounds.size.height,
            width: cgBounds.size.width,
            height: cgBounds.size.height
        )
    }

    /// Returns `true` when `windowFrameAppKit` matches `screenFrameAppKit` within `tolerance`.
    public static func isWindowFullscreen(
        _ windowFrameAppKit: CGRect,
        screenFrameAppKit: CGRect,
        tolerance: CGFloat = 4
    ) -> Bool {
        guard screenFrameAppKit.width > 0, screenFrameAppKit.height > 0 else {
            return false
        }
        let tol = max(0, tolerance)
        return abs(windowFrameAppKit.origin.x - screenFrameAppKit.origin.x) <= tol
            && abs(windowFrameAppKit.origin.y - screenFrameAppKit.origin.y) <= tol
            && abs(windowFrameAppKit.width - screenFrameAppKit.width) <= tol
            && abs(windowFrameAppKit.height - screenFrameAppKit.height) <= tol
    }

    /// Computes the inner content rect of a window in AppKit coordinates,
    /// deducting `titleBarHeight` from the top when not fullscreen.
    public static func contentRect(
        forWindowFrame windowFrameAppKit: CGRect,
        isFullscreen: Bool,
        titleBarHeight: CGFloat = 28
    ) -> CGRect {
        let safeWidth = max(0, windowFrameAppKit.width)
        let safeHeight = max(0, windowFrameAppKit.height)
        if isFullscreen {
            return CGRect(
                x: windowFrameAppKit.origin.x,
                y: windowFrameAppKit.origin.y,
                width: safeWidth,
                height: safeHeight
            )
        }
        let deduction = max(0, titleBarHeight)
        return CGRect(
            x: windowFrameAppKit.origin.x,
            y: windowFrameAppKit.origin.y,
            width: safeWidth,
            height: max(0, safeHeight - deduction)
        )
    }

    /// Computes the Metal-HUD-style anchored panel frame inside a window's content area.
    public static func panelFrame(
        forWindowFrame windowFrameAppKit: CGRect,
        isFullscreen: Bool,
        panelSize: CGSize,
        corner: HUDCorner,
        metrics: HUDWindowAnchorMetrics = .init(),
        clampBounds: CGRect? = nil
    ) -> CGRect {
        let content = contentRect(
            forWindowFrame: windowFrameAppKit,
            isFullscreen: isFullscreen,
            titleBarHeight: metrics.titleBarHeight
        )
        let inset = max(0, metrics.innerInset)
        let width = max(0, panelSize.width)
        let height = max(0, panelSize.height)

        var x: CGFloat
        var y: CGFloat
        switch corner {
        case .topLeft:
            x = content.minX + inset
            y = content.maxY - height - inset
        case .topRight:
            x = content.maxX - width - inset
            y = content.maxY - height - inset
        case .bottomLeft:
            x = content.minX + inset
            y = content.minY + inset
        case .bottomRight:
            x = content.maxX - width - inset
            y = content.minY + inset
        }

        // Keep the panel cleanly positioned inside contentRect when space is tight.
        if content.width >= width + inset * 2 {
            x = min(max(x, content.minX + inset), content.maxX - width - inset)
        } else {
            x = content.minX + (content.width - width) / 2
        }

        if content.height >= height + inset * 2 {
            y = min(max(y, content.minY + inset), content.maxY - height - inset)
        } else {
            y = content.minY + (content.height - height) / 2
        }

        // Prevent off-screen overflow when clampBounds (e.g. display frame) is provided.
        if let bounds = clampBounds, bounds.width > 0, bounds.height > 0 {
            if bounds.width >= width {
                x = min(max(x, bounds.minX), bounds.maxX - width)
            } else {
                x = bounds.minX
            }
            if bounds.height >= height {
                y = min(max(y, bounds.minY), bounds.maxY - height)
            } else {
                y = bounds.minY
            }
        }

        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Fallback panel frame for desktop live preview when no game session is active.
    public static func screenPreviewPanelFrame(
        visibleScreenFrame: CGRect,
        panelSize: CGSize,
        corner: HUDCorner,
        inset: CGFloat = 14
    ) -> CGRect {
        panelFrame(
            forWindowFrame: visibleScreenFrame,
            isFullscreen: true,
            panelSize: panelSize,
            corner: corner,
            metrics: HUDWindowAnchorMetrics(titleBarHeight: 0, innerInset: inset),
            clampBounds: visibleScreenFrame
        )
    }

    /// Returns `true` when `windowBounds` is large enough to host a HUD panel of `panelSize`
    /// without occluding small utility dialogs, updaters, or splash bars.
    public static func shouldDisplayHUD(
        forWindowBounds windowBounds: CGRect,
        panelSize: CGSize,
        metrics: HUDWindowAnchorMetrics = HUDWindowAnchorMetrics()
    ) -> Bool {
        guard windowBounds.width.isFinite,
              windowBounds.height.isFinite,
              panelSize.width.isFinite,
              panelSize.height.isFinite,
              windowBounds.width > 0,
              windowBounds.height > 0,
              panelSize.width > 0,
              panelSize.height > 0 else {
            return false
        }

        let requiredWidth = max(metrics.minimumWindowWidth, panelSize.width * metrics.minimumWidthMultiplier)
        let requiredHeight = max(metrics.minimumWindowHeight, panelSize.height * metrics.minimumHeightMultiplier)
        guard windowBounds.width >= requiredWidth, windowBounds.height >= requiredHeight else {
            return false
        }

        let windowArea = windowBounds.width * windowBounds.height
        let panelArea = panelSize.width * panelSize.height
        guard windowArea > 0 else { return false }
        return (panelArea / windowArea) <= metrics.maximumPanelAreaRatio
    }

    /// Selects the primary game window from on-screen window candidates.
    public static func selectBestGameWindow(
        from candidates: [HUDWindowCandidate],
        matchingPIDs: Set<Int32>,
        executableHint: String?,
        ownPID: Int32
    ) -> HUDWindowCandidate? {
        let eligible = candidates.filter { candidate in
            candidate.layer == 0
                && candidate.alpha > 0.01
                && candidate.isOnScreen
                && candidate.ownerPID != ownPID
                && candidate.boundsCG.width >= 120
                && candidate.boundsCG.height >= 80
        }
        guard !eligible.isEmpty else { return nil }

        let normalizedHint = normalizeExecutableHint(executableHint)
        let pidMatches = eligible.filter { matchingPIDs.contains($0.ownerPID) }

        let pool: [HUDWindowCandidate]
        if !pidMatches.isEmpty {
            pool = pidMatches
        } else if let hint = normalizedHint {
            pool = eligible.filter { candidateMatchesHint($0, normalizedHint: hint) }
        } else {
            pool = []
        }
        guard !pool.isEmpty else { return nil }

        return pool.min { lhs, rhs in
            let lhsArea = lhs.boundsCG.width * lhs.boundsCG.height
            let rhsArea = rhs.boundsCG.width * rhs.boundsCG.height
            let larger = max(lhsArea, rhsArea)
            let smaller = min(lhsArea, rhsArea)

            // Prefer clearly larger game viewport over smaller helper/launcher windows.
            if larger > smaller * 1.05 {
                return lhsArea > rhsArea
            }

            // For similar-sized windows, prefer an executable hint match, then frontmost z-order.
            if let hint = normalizedHint {
                let lhsHint = candidateMatchesHint(lhs, normalizedHint: hint)
                let rhsHint = candidateMatchesHint(rhs, normalizedHint: hint)
                if lhsHint != rhsHint {
                    return lhsHint
                }
            }

            if lhs.zOrderIndex != rhs.zOrderIndex {
                return lhs.zOrderIndex < rhs.zOrderIndex
            }
            if lhsArea != rhsArea {
                return lhsArea > rhsArea
            }
            return lhs.windowNumber < rhs.windowNumber
        }
    }

    /// Returns `true` when `target` belongs to the foreground app (or its Wine process group)
    /// and is not fully occluded by an unrelated normal-layer window in front of it.
    public static func isTargetWindowForeground(
        target: HUDWindowCandidate,
        allCandidates: [HUDWindowCandidate],
        frontmostAppPID: Int32?,
        matchingPIDs: Set<Int32> = [],
        ownPID: Int32
    ) -> Bool {
        guard target.isOnScreen, target.alpha > 0.01, target.layer == 0 else {
            return false
        }
        guard let frontPID = frontmostAppPID else {
            return false
        }
        let allowedPIDs = matchingPIDs.union([target.ownerPID])
        guard allowedPIDs.contains(frontPID) else {
            return false
        }

        let targetArea = target.boundsCG.width * target.boundsCG.height
        guard targetArea > 0 else { return false }

        for other in allCandidates {
            guard other.zOrderIndex < target.zOrderIndex else { continue }
            guard other.windowNumber != target.windowNumber else { continue }
            guard other.ownerPID != ownPID else { continue }
            guard !allowedPIDs.contains(other.ownerPID) else { continue }
            guard other.layer == 0, other.isOnScreen, other.alpha > 0.01 else { continue }
            guard other.boundsCG.width >= 120, other.boundsCG.height >= 80 else { continue }

            let intersection = target.boundsCG.intersection(other.boundsCG)
            if !intersection.isNull {
                let overlapArea = intersection.width * intersection.height
                if overlapArea >= targetArea * 0.90 {
                    return false
                }
            }
        }
        return true
    }

    private static func normalizeExecutableHint(_ hint: String?) -> String? {
        guard let raw = hint?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lastSlash = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? raw
        var lower = lastSlash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasSuffix(".exe") {
            lower.removeLast(4)
        }
        return lower.count >= 2 ? lower : nil
    }

    private static func isWineOwnerName(_ ownerName: String) -> Bool {
        let lower = ownerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains("wine") || lower.contains("crossover") || lower.hasSuffix(".exe")
    }

    private static func candidateMatchesHint(
        _ candidate: HUDWindowCandidate,
        normalizedHint: String
    ) -> Bool {
        var owner = candidate.ownerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if owner.hasSuffix(".exe") {
            owner.removeLast(4)
        }
        if owner == normalizedHint || (normalizedHint.count >= 3 && owner.contains(normalizedHint)) {
            return true
        }
        if isWineOwnerName(candidate.ownerName),
           candidate.title.lowercased().contains(normalizedHint) {
            return true
        }
        return false
    }
}
