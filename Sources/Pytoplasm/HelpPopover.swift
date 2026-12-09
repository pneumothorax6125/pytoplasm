import AppKit
import NotebookKit

/// A function's signature and docstring, as the kernel tells it, in its colors. It scrolls when long.
final class HelpController: NSViewController {
    private let text: String
    private let zoom: CGFloat

    init(text: String, zoom: CGFloat) {
        self.text = text
        self.zoom = zoom
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func attributed(_ text: String, zoom: CGFloat) -> NSAttributedString {
        Theme.terminal(TerminalText.runs(text.trimmingCharacters(in: .whitespacesAndNewlines)), zoom: zoom)
    }

    override func loadView() {
        let shown = Self.attributed(text, zoom: zoom)
        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.textStorage?.setAttributedString(shown)
        textView.setAccessibilityLabel("Help")

        let width: CGFloat = min(640 * zoom, max(280, ceil(shown.size().width) + 28))
        textView.textContainer?.containerSize = NSSize(width: width - 20, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.frame = NSRect(x: 0, y: 0, width: width, height: 10)
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        let used = textView.layoutManager?.usedRect(for: textView.textContainer!).height ?? 100
        let height = min(420 * zoom, ceil(used) + 22)

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = textView
        textView.autoresizingMask = [.width]
        view = scroll
        preferredContentSize = scroll.frame.size
    }
}
