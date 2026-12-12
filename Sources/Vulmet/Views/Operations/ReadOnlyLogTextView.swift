import AppKit
import SwiftUI

struct ReadOnlyLogTextView: NSViewRepresentable {
    let text: String
    var placeholder: String = ""
    var autoScrollToBottom: Bool = true
    var fontSize: CGFloat = 11
    var maxLines: Int = 400
    var maxCharacters: Int = 32_768
    var horizontalInset: CGFloat = 4
    var verticalInset: CGFloat = 4

    private static let anchorByteLength = 128

    static func boundedTail(
        _ raw: String,
        maxLines: Int = 400,
        maxCharacters: Int = 32_768
    ) -> String {
        guard !raw.isEmpty else { return "" }
        let charLimited: Substring
        if maxCharacters > 0, raw.utf8.count > maxCharacters, raw.count > maxCharacters {
            let start = raw.index(raw.endIndex, offsetBy: -maxCharacters, limitedBy: raw.startIndex) ?? raw.startIndex
            charLimited = raw[start...]
        } else {
            charLimited = raw[...]
        }

        guard maxLines > 0 else { return String(charLimited) }

        // Walk backwards counting line breaks so we keep at most `maxLines` lines without splitting the whole buffer.
        var cursor = charLimited.endIndex
        if cursor > charLimited.startIndex {
            let prev = charLimited.index(before: cursor)
            if charLimited[prev] == "\n" {
                cursor = prev
            }
        }

        var linesSeen = 0
        var sliceStart = charLimited.startIndex
        while cursor > charLimited.startIndex {
            cursor = charLimited.index(before: cursor)
            if charLimited[cursor] == "\n" {
                linesSeen += 1
                if linesSeen >= maxLines {
                    sliceStart = charLimited.index(after: cursor)
                    break
                }
            }
        }

        return String(charLimited[sliceStart...])
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let fallback = CGSize(width: 400, height: 200)
        let resolved = proposal.replacingUnspecifiedDimensions(by: fallback)
        let width = resolved.width.isFinite && resolved.width >= 0 ? resolved.width : fallback.width
        let height = resolved.height.isFinite && resolved.height >= 0 ? resolved.height : fallback.height
        return CGSize(width: width, height: height)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.usesFindBar = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: horizontalInset, height: verticalInset)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: max(1, scrollView.contentSize.width),
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.textColor = .labelColor

        scrollView.documentView = textView
        context.coordinator.textView = textView
        updateContent(in: textView, coordinator: context.coordinator)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView ?? (scrollView.documentView as? NSTextView) else {
            return
        }
        let desiredInset = NSSize(width: horizontalInset, height: verticalInset)
        if textView.textContainerInset != desiredInset {
            textView.textContainerInset = desiredInset
        }
        updateContent(in: textView, coordinator: context.coordinator)
    }

    private func updateContent(in textView: NSTextView, coordinator: Coordinator) {
        let isPlaceholder = text.isEmpty && !placeholder.isEmpty
        let configUnchanged = coordinator.lastWasPlaceholder == isPlaceholder
            && coordinator.lastFontSize == fontSize
            && coordinator.lastMaxLines == maxLines
            && coordinator.lastMaxCharacters == maxCharacters

        if configUnchanged {
            if isPlaceholder {
                if coordinator.lastRawText == placeholder {
                    return
                }
            } else if text.utf8.count == coordinator.lastRawUTF8Count,
                      Self.anchorsMatchEqual(text, coordinator: coordinator),
                      coordinator.lastRawText == text {
                return
            }
        }

        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let color: NSColor = isPlaceholder ? .secondaryLabelColor : .labelColor
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]

        if !isPlaceholder,
           configUnchanged,
           let storage = textView.textStorage,
           storage.length == coordinator.lastRenderedUTF16Length,
           let appended = Self.detectAppendedSuffix(in: text, coordinator: coordinator) {
            let appendedCharCount = appended.count
            if maxCharacters <= 0 || appendedCharCount < maxCharacters {
                let appendedNewlines = Self.countNewlines(in: appended)
                let appendedEndsWithNewline = appended.utf8.last == 0x0A
                var newCharCount = coordinator.lastRenderedCharCount + appendedCharCount
                var newLineBreakCount = coordinator.lastRenderedLineBreakCount + appendedNewlines
                let newEndsWithNewline = appended.isEmpty ? coordinator.lastRenderedEndedWithNewline : appendedEndsWithNewline

                storage.beginEditing()
                storage.append(NSAttributedString(string: String(appended), attributes: attributes))
                Self.trimLeadingOverflowIfNeeded(
                    in: storage,
                    charCount: &newCharCount,
                    lineBreakCount: &newLineBreakCount,
                    endsWithNewline: newEndsWithNewline,
                    maxLines: maxLines,
                    maxCharacters: maxCharacters
                )
                storage.endEditing()

                coordinator.lastRawText = text
                coordinator.lastRawUTF8Count = text.utf8.count
                if coordinator.lastRawHeadAnchor.count < Self.anchorByteLength {
                    coordinator.lastRawHeadAnchor = Self.headAnchor(of: text)
                }
                coordinator.lastRawTailAnchor = Self.tailAnchor(of: text)
                coordinator.lastRenderedUTF16Length = storage.length
                coordinator.lastRenderedCharCount = newCharCount
                coordinator.lastRenderedLineBreakCount = newLineBreakCount
                coordinator.lastRenderedEndedWithNewline = newEndsWithNewline
                if autoScrollToBottom {
                    scheduleScrollToEnd(coordinator: coordinator)
                }
                return
            }
        }

        let rendered = isPlaceholder
            ? placeholder
            : Self.boundedTail(text, maxLines: maxLines, maxCharacters: maxCharacters)

        if let storage = textView.textStorage {
            storage.beginEditing()
            storage.setAttributedString(NSAttributedString(string: rendered, attributes: attributes))
            storage.endEditing()
        } else {
            textView.font = font
            textView.textColor = color
            textView.string = rendered
        }

        coordinator.lastRawText = isPlaceholder ? placeholder : text
        coordinator.lastRawUTF8Count = isPlaceholder ? placeholder.utf8.count : text.utf8.count
        coordinator.lastRawHeadAnchor = isPlaceholder ? [] : Self.headAnchor(of: text)
        coordinator.lastRawTailAnchor = isPlaceholder ? [] : Self.tailAnchor(of: text)
        coordinator.lastRenderedUTF16Length = textView.textStorage?.length ?? rendered.utf16.count
        coordinator.lastRenderedCharCount = rendered.count
        coordinator.lastRenderedLineBreakCount = Self.countNewlines(in: rendered[...])
        coordinator.lastRenderedEndedWithNewline = rendered.utf8.last == 0x0A
        coordinator.lastWasPlaceholder = isPlaceholder
        coordinator.lastFontSize = fontSize
        coordinator.lastMaxLines = maxLines
        coordinator.lastMaxCharacters = maxCharacters

        if autoScrollToBottom && !isPlaceholder {
            scheduleScrollToEnd(coordinator: coordinator)
        }
    }

    private static func headAnchor(of text: String) -> [UInt8] {
        let utf8 = text.utf8
        guard !utf8.isEmpty else { return [] }
        return Array(utf8.prefix(anchorByteLength))
    }

    private static func tailAnchor(of text: String) -> [UInt8] {
        let utf8 = text.utf8
        let count = utf8.count
        guard count > 0 else { return [] }
        let take = min(count, anchorByteLength)
        let start = utf8.index(utf8.endIndex, offsetBy: -take)
        return Array(utf8[start..<utf8.endIndex])
    }

    private static func anchorsMatchEqual(_ text: String, coordinator: Coordinator) -> Bool {
        let utf8 = text.utf8
        if !coordinator.lastRawHeadAnchor.isEmpty,
           !utf8.prefix(coordinator.lastRawHeadAnchor.count).elementsEqual(coordinator.lastRawHeadAnchor) {
            return false
        }
        if !coordinator.lastRawTailAnchor.isEmpty {
            let take = coordinator.lastRawTailAnchor.count
            guard utf8.count >= take else { return false }
            let start = utf8.index(utf8.endIndex, offsetBy: -take)
            if !utf8[start..<utf8.endIndex].elementsEqual(coordinator.lastRawTailAnchor) {
                return false
            }
        }
        return true
    }

    /// O(1) anchored boundary check for append-only log growth without O(N) prefix scanning.
    private static func detectAppendedSuffix(in text: String, coordinator: Coordinator) -> Substring? {
        let prevCount = coordinator.lastRawUTF8Count
        let utf8 = text.utf8
        guard prevCount > 0, utf8.count > prevCount else { return nil }
        guard !coordinator.lastRawHeadAnchor.isEmpty,
              !coordinator.lastRawTailAnchor.isEmpty else {
            return nil
        }
        guard utf8.prefix(coordinator.lastRawHeadAnchor.count).elementsEqual(coordinator.lastRawHeadAnchor) else {
            return nil
        }
        let boundaryUTF8 = utf8.index(utf8.startIndex, offsetBy: prevCount)
        let tailStart = utf8.index(boundaryUTF8, offsetBy: -coordinator.lastRawTailAnchor.count)
        guard utf8[tailStart..<boundaryUTF8].elementsEqual(coordinator.lastRawTailAnchor),
              let boundaryIndex = boundaryUTF8.samePosition(in: text) else {
            return nil
        }
        return text[boundaryIndex...]
    }

    private static func countNewlines(in slice: Substring) -> Int {
        var count = 0
        for byte in slice.utf8 where byte == 0x0A {
            count += 1
        }
        return count
    }

    private static func trimLeadingOverflowIfNeeded(
        in storage: NSTextStorage,
        charCount: inout Int,
        lineBreakCount: inout Int,
        endsWithNewline: Bool,
        maxLines: Int,
        maxCharacters: Int
    ) {
        let effectiveLines = { (breaks: Int) -> Int in
            endsWithNewline ? breaks : (breaks + 1)
        }
        let needsCharTrim = maxCharacters > 0 && charCount > maxCharacters
        let needsLineTrim = maxLines > 0 && effectiveLines(lineBreakCount) > maxLines
        guard needsCharTrim || needsLineTrim else { return }

        let current = storage.string
        var cursor = current.startIndex
        var droppedUTF16 = 0

        if maxCharacters > 0, charCount > maxCharacters {
            var toDrop = charCount - maxCharacters
            while toDrop > 0 && cursor < current.endIndex {
                let ch = current[cursor]
                if ch == "\n" { lineBreakCount -= 1 }
                droppedUTF16 += ch.utf16.count
                charCount -= 1
                toDrop -= 1
                cursor = current.index(after: cursor)
            }
        }

        if maxLines > 0 {
            while effectiveLines(lineBreakCount) > maxLines && cursor < current.endIndex {
                let ch = current[cursor]
                droppedUTF16 += ch.utf16.count
                charCount -= 1
                cursor = current.index(after: cursor)
                if ch == "\n" {
                    lineBreakCount -= 1
                }
            }
        }

        if droppedUTF16 > 0, droppedUTF16 <= storage.length {
            storage.deleteCharacters(in: NSRange(location: 0, length: droppedUTF16))
        }
    }

    private func scheduleScrollToEnd(coordinator: Coordinator) {
        guard !coordinator.pendingScroll else { return }
        coordinator.pendingScroll = true
        DispatchQueue.main.async { [weak coordinator] in
            guard let coordinator else { return }
            coordinator.pendingScroll = false
            coordinator.textView?.scrollToEndOfDocument(nil)
        }
    }

    final class Coordinator {
        weak var textView: NSTextView?
        var lastRawText: String = ""
        var lastRawUTF8Count: Int = 0
        var lastRawHeadAnchor: [UInt8] = []
        var lastRawTailAnchor: [UInt8] = []
        var lastRenderedUTF16Length: Int = 0
        var lastRenderedCharCount: Int = 0
        var lastRenderedLineBreakCount: Int = 0
        var lastRenderedEndedWithNewline: Bool = false
        var lastWasPlaceholder: Bool = false
        var lastFontSize: CGFloat = 0
        var lastMaxLines: Int = 0
        var lastMaxCharacters: Int = 0
        var pendingScroll: Bool = false
    }
}
