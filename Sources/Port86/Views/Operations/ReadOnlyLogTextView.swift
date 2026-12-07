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

    static func boundedTail(
        _ raw: String,
        maxLines: Int = 400,
        maxCharacters: Int = 32_768
    ) -> String {
        guard !raw.isEmpty else { return "" }
        let charLimited: Substring
        if maxCharacters > 0, raw.count > maxCharacters {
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
        let rendered = isPlaceholder
            ? placeholder
            : Self.boundedTail(text, maxLines: maxLines, maxCharacters: maxCharacters)

        if coordinator.lastRenderedText == rendered,
           coordinator.lastWasPlaceholder == isPlaceholder,
           coordinator.lastFontSize == fontSize {
            return
        }

        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let color: NSColor = isPlaceholder ? .secondaryLabelColor : .labelColor
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]

        if let storage = textView.textStorage {
            let canAppendIncrementally = !isPlaceholder
                && !coordinator.lastWasPlaceholder
                && coordinator.lastFontSize == fontSize
                && !coordinator.lastRenderedText.isEmpty
                && rendered.count > coordinator.lastRenderedText.count
                && rendered.hasPrefix(coordinator.lastRenderedText)
                && storage.length == coordinator.lastRenderedUTF16Length

            if canAppendIncrementally {
                let suffix = String(rendered.dropFirst(coordinator.lastRenderedText.count))
                storage.beginEditing()
                storage.append(NSAttributedString(string: suffix, attributes: attributes))
                storage.endEditing()
            } else {
                storage.beginEditing()
                storage.setAttributedString(NSAttributedString(string: rendered, attributes: attributes))
                storage.endEditing()
            }
        } else {
            textView.font = font
            textView.textColor = color
            textView.string = rendered
        }

        coordinator.lastRenderedText = rendered
        coordinator.lastRenderedUTF16Length = textView.textStorage?.length ?? rendered.utf16.count
        coordinator.lastWasPlaceholder = isPlaceholder
        coordinator.lastFontSize = fontSize

        if autoScrollToBottom && !isPlaceholder {
            scheduleScrollToEnd(coordinator: coordinator)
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
        var lastRenderedText: String = ""
        var lastRenderedUTF16Length: Int = 0
        var lastWasPlaceholder: Bool = false
        var lastFontSize: CGFloat = 0
        var pendingScroll: Bool = false
    }
}
