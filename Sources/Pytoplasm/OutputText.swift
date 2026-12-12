import AppKit
import NotebookKit
import SwiftUI

/// Text from Python. Short output grows with its text. Long output gets a box of fixed height,
/// so more of it never moves the cells below.
struct TerminalView: View {
    enum Content {
        case stream(StreamText)
        case text(String)
    }

    let content: Content
    let marks: FindMarks
    let finder: NotebookFinder
    /// A click that selects no text.
    let click: () -> Void
    @State private var long = false
    @State private var expanded = false
    @Environment(\.zoom) private var zoom

    var body: some View {
        VStack(alignment: .leading, spacing: 4 * zoom) {
            OutputText(content: content, zoom: zoom, family: CodeFont.shared.family, maxLines: expanded ? OutputScrollView.expandedLines : OutputScrollView.boxLines,
                       marks: marks, finder: finder, click: click, long: $long)
                .padding(long ? 6 * zoom : 0)
                .overlay { if long { RoundedRectangle(cornerRadius: Theme.Radius.well * zoom).strokeBorder(Theme.line) } }
            if long {
                Button(expanded ? "Collapse" : "Expand") { expanded.toggle() }
                    .buttonStyle(.link).font(.system(size: 12 * zoom))
            }
        }
    }
}

struct OutputText: NSViewRepresentable {
    let content: TerminalView.Content
    let zoom: CGFloat
    let family: String
    let maxLines: Int
    let marks: FindMarks
    let finder: NotebookFinder
    let click: () -> Void
    @Binding var long: Bool

    func makeNSView(context: Context) -> OutputScrollView {
        let view = OutputScrollView()
        view.cell = context.environment.cell
        configure(view)
        return view
    }

    func updateNSView(_ view: OutputScrollView, context: Context) {
        view.cell = context.environment.cell
        configure(view)
    }

    static func dismantleNSView(_ view: OutputScrollView, coordinator: ()) { view.stop() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: OutputScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        nsView.setZoom(zoom)
        return CGSize(width: width, height: nsView.height(forWidth: width))
    }

    private func configure(_ view: OutputScrollView) {
        view.onClick = click
        view.onLong = { value in if long != value { long = value } }
        view.setZoom(zoom)
        view.setMaxLines(maxLines)
        switch content {
        case .stream(let stream): view.show(stream)
        case .text(let text): view.show(text)
        }
        view.setMarks(marks)
        guard marks.current != nil else { return }
        // After layout.
        DispatchQueue.main.async { [weak view] in
            guard let view, view.window != nil, finder.claimReveal() else { return }
            view.revealCurrent()
        }
    }
}

/// A read-only text view that appends. Long text uses TextKit 2, which lays out only what
/// is visible. That costs more per view than it saves for short text, which uses TextKit 1.
final class OutputScrollView: NSScrollView {
    static let boxLines = 30
    static let expandedLines = 200
    /// Text longer than this is long even without line breaks. It also bounds what is measured.
    private static let shortLength = 6_000

    private(set) var text: OutputTextView
    var cell: Cell.ID?
    var onClick: () -> Void = {}
    var onLong: (Bool) -> Void = { _ in }
    private(set) var isLong = false
    private(set) var flushes = 0

    private var buffer = TerminalBuffer()
    private weak var stream: StreamText?
    private var place = StreamText.Place()
    private var plain: String?
    private var flushing = false
    private var following = true
    private var zoom: CGFloat = 1
    private var maxLines = boxLines
    private var measured: (width: CGFloat, height: CGFloat)?
    /// Where the current scroll gesture goes. Decided once, so it does not change hands midway.
    private var passesOn = false

    init() {
        text = Self.makeText(long: false)
        super.init(frame: .zero)
        drawsBackground = false
        borderType = .noBorder
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .none
        autohidesScrollers = true
        documentView = text
        // Dragging the scroller, as well as the wheel.
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSScrollView.didLiveScrollNotification, object: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private static func makeText(long: Bool) -> OutputTextView {
        let text = OutputTextView(usingTextLayoutManager: long)
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.selectedTextAttributes = [.backgroundColor: Theme.selectionNS]
        text.setAccessibilityLabel("Output")
        return text
    }

    /// Keeps what is shown, marked and selected.
    private func useText(long: Bool) {
        guard (text.textLayoutManager != nil) != long else { return }
        let old = text, new = Self.makeText(long: long)
        new.frame.size.width = old.frame.width
        new.takeOver(old)
        let focused = window?.firstResponder === old
        text = new
        documentView = new
        if focused { window?.makeFirstResponder(new) }
    }

    func stop() { stream?.stopListening(self) }

    // MARK: Content

    func show(_ new: StreamText) {
        guard stream !== new else { return }
        stop()
        reset()
        stream = new
        plain = nil
        new.listen(self) { [weak self] in self?.schedule() }
        flush()
    }

    func show(_ new: String) {
        guard plain != new || stream != nil else { return }
        stop()
        reset()
        stream = nil
        plain = new
        append(new)
    }

    private func reset() {
        buffer = TerminalBuffer()
        place = StreamText.Place()
        measured = nil
        if isLong { reportLong() }
        isLong = false
        hasVerticalScroller = false
        text.textStorage?.setAttributedString(NSAttributedString())
    }

    /// However many messages arrive, the screen changes at most once per frame.
    private func schedule() {
        guard !flushing else { return }
        flushing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
            self?.flushing = false
            self?.flush()
        }
    }

    private func flush() {
        guard let stream, let (new, fresh) = stream.unread(&place, by: self) else { return }
        // Very long output was cut short: all of it is shown again, in place of what was.
        if fresh { buffer = TerminalBuffer() }
        append(new)
    }

    private func append(_ new: String) {
        guard !new.isEmpty else { return }
        flushes += 1
        // Output from a file starts at its top. New output is followed.
        if !isLong { following = stream?.live ?? false }
        let edit = buffer.feed(new)
        let becomesLong = !isLong && (buffer.lineCount > Self.boxLines || buffer.length > Self.shortLength)
        useText(long: isLong || becomesLong)
        guard let storage = text.textStorage else { return }
        let tail = NSRange(location: edit.keep, length: storage.length - edit.keep)
        if tail.length > 0 || !edit.runs.isEmpty {
            let styled = Theme.terminal(edit.runs, zoom: zoom)
            if let content = text.textContentStorage {
                content.performEditingTransaction { storage.replaceCharacters(in: tail, with: styled) }
            } else {
                storage.replaceCharacters(in: tail, with: styled)
            }
            // The text that was replaced lost its marks.
            text.repaint(after: edit.keep)
        }
        if becomesLong {
            isLong = true
            hasVerticalScroller = true
            resized()
            reportLong()
        } else if let old = measured {
            // A progress bar redraws its line, and a full box scrolls, without changing the size.
            measured = nil
            if height(forWidth: old.width) != old.height { resized() }
        } else {
            resized()
        }
        follow()
    }

    // MARK: Find

    func setMarks(_ new: FindMarks) { text.setMarks(new) }

    func revealCurrent() {
        // Output that is still arriving must not scroll the match away.
        following = false
        text.revealCurrent()
    }

    func frame(of range: NSRange) -> NSRect? { text.frame(of: range) }

    private func reportLong() {
        // Not during a SwiftUI update.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            onLong(isLong)
            follow()
        }
    }

    private func resized() {
        measured = nil
        invalidateIntrinsicContentSize()
    }

    // MARK: Size

    private lazy var lineHeight = Self.metrics(zoom).height
    private static var known: [CGFloat: (height: CGFloat, exact: CGFloat, advance: CGFloat)] = [:]

    private static var knownFamily = ""

    /// Shared by all outputs, as they all zoom together.
    private static func metrics(_ zoom: CGFloat) -> (height: CGFloat, exact: CGFloat, advance: CGFloat) {
        if knownFamily != CodeFont.shared.family {
            knownFamily = CodeFont.shared.family
            known = [:]
        }
        if let known = known[zoom] { return known }
        func rows(_ text: String) -> CGFloat {
            exactHeight(NSAttributedString(string: text, attributes: [.font: Theme.code(zoom)]), width: 1000)
        }
        let one = rows("X")
        // Short text is the one whose rows are counted, and it is laid out by TextKit 1.
        let new = (height: max(ceil(one), 1), exact: NSLayoutManager().defaultLineHeight(for: Theme.code(zoom)),
                   advance: Theme.advance(zoom))
        if known.count > 200 { known = [:] }
        known[zoom] = new
        return new
    }
    private var boxLineCount: Int { max(Self.boxLines, buffer.lineCount, buffer.length / 80) }

    func height(forWidth width: CGFloat) -> CGFloat {
        if let measured, measured.width == width { return measured.height }
        let height: CGFloat
        if isLong {
            height = CGFloat(min(maxLines, boxLineCount)) * lineHeight
        } else {
            let metrics = Self.metrics(zoom), shown = text.string
            if !shown.isEmpty, !shown.hasSuffix("\n"), let rows = Theme.rows(shown, width: width, advance: metrics.advance) {
                height = max(ceil(CGFloat(rows) * metrics.exact), 1)
            } else {
                height = layOut(width)
            }
        }
        measured = (width, height)
        return height
    }

    /// Only for short text. Long text is never measured.
    func layOut(_ width: CGFloat) -> CGFloat {
        guard let storage = text.textStorage, storage.length > 0 else { return lineHeight }
        return max(ceil(text.usedHeight(width) ?? Self.exactHeight(storage, width: width)), 1)
    }

    private static func exactHeight(_ string: NSAttributedString, width: CGFloat) -> CGFloat {
        let content = NSTextContentStorage()
        let layout = NSTextLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: 0))
        container.lineFragmentPadding = 0
        layout.textContainer = container
        content.addTextLayoutManager(layout)
        content.textStorage?.setAttributedString(string)
        layout.ensureLayout(for: layout.documentRange)
        return layout.usageBoundsForTextContainer.height
    }

    func setMaxLines(_ new: Int) {
        guard new != maxLines else { return }
        maxLines = new
        if isLong { resized() }
    }

    private var family = CodeFont.shared.family

    /// Also takes a newly chosen font.
    func setZoom(_ new: CGFloat) {
        guard new != zoom || family != CodeFont.shared.family, let storage = text.textStorage else { return }
        zoom = new
        family = CodeFont.shared.family
        lineHeight = Self.metrics(new).height
        guard storage.length > 0 else { return resized() }
        let regular = Theme.code(new), bold = Theme.boldCode(new)
        let change = {
            storage.enumerateAttribute(Theme.boldKey, in: NSRange(location: 0, length: storage.length)) { isBold, range, _ in
                storage.addAttribute(.font, value: isBold == nil ? regular : bold, range: range)
            }
        }
        if let content = text.textContentStorage { content.performEditingTransaction(change) } else { change() }
        resized()
    }

    // MARK: Scrolling

    /// Stays at the end while output arrives, unless the user scrolled away from it.
    private func follow() {
        guard isLong, following else { return }
        text.scrollToEndOfDocument(nil)
    }

    /// The end of long text is only estimated until it is laid out there, which can move it.
    /// Not during that layout.
    func textGrew() {
        guard isLong, following, !followingLater else { return }
        followingLater = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            followingLater = false
            if contentView.bounds.maxY < text.frame.height - 1 { follow() }
        }
    }
    private var followingLater = false

    private var atEnd: Bool { contentView.bounds.maxY >= text.frame.height - lineHeight * 2 }

    @objc private func scrolled() { following = atEnd }

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || event.phase == .mayBegin || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            let up = event.scrollingDeltaY > 0
            let sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            let atLimit = up ? contentView.bounds.minY <= 0.5 : contentView.bounds.maxY >= text.frame.height - 0.5
            passesOn = !isLong || sideways || (event.phase != .mayBegin && event.scrollingDeltaY != 0 && atLimit)
        }
        if passesOn { nextResponder?.scrollWheel(with: event); return }
        super.scrollWheel(with: event)
        following = atEnd
    }
}

final class OutputTextView: NSTextView {
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)  // Returns when the mouse is released.
        if selectedRange().length == 0 { onClick?() ?? (enclosingScrollView as? OutputScrollView)?.onClick() }
    }

    /// Instead of the scroll view's.
    var onClick: (() -> Void)?
    /// Every row starts with a tab that only aligns it.
    var isTable = false

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard isTable else { return super.writeSelection(to: pboard, types: types) }
        let rows = (string as NSString).substring(with: selectedRange()).split(separator: "\n", omittingEmptySubsequences: false)
        pboard.clearContents()
        return pboard.setString(rows.map { $0.hasPrefix("\t") ? $0.dropFirst() : $0 }.joined(separator: "\n"), forType: .string)
    }

    func replaceText(with new: NSAttributedString) {
        edit { $0.setAttributedString(new) }
        repaint(after: 0)
    }

    // MARK: TextKit 1

    /// Asking a TextKit 2 view for its layout manager would turn it into a TextKit 1 view.
    private var shortLayout: NSLayoutManager? { textLayoutManager == nil ? layoutManager : nil }
    private var measuring = false

    /// Nil with TextKit 2.
    func usedHeight(_ width: CGFloat) -> CGFloat? {
        guard let layout = shortLayout, let container = textContainer else { return nil }
        measuring = true
        defer { measuring = false }
        container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return layout.usedRect(for: container).height
    }

    override func setFrameSize(_ size: NSSize) {
        // NSTextView resizes itself while being laid out, which would put the old width back.
        guard !measuring else { return }
        let old = frame.height
        super.setFrameSize(size)
        if frame.height > old { (enclosingScrollView as? OutputScrollView)?.textGrew() }
    }

    func takeOver(_ old: OutputTextView) {
        if let shown = old.textStorage, shown.length > 0 {
            replaceText(with: shown)
            setSelectedRange(old.selectedRange())
        }
        setMarks(old.marks)
    }

    // MARK: Find

    private var marks = FindMarks()

    func setMarks(_ new: FindMarks) {
        guard new != marks else { return }
        let old = marks
        marks = new
        guard old.ranges != new.ranges || old.current != new.current else { return }
        if let layout = shortLayout, let storage = textStorage {
            // Drawn over the text, without laying it out again.
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: storage.length))
            paint(new.ranges)
        } else if old.ranges == new.ranges {
            // Only the current match moved.
            paint([old.current, new.current].compactMap { $0 })
        } else {
            edit { storage in
                for range in old.ranges where NSMaxRange(range) <= storage.length { storage.removeAttribute(.backgroundColor, range: range) }
                color(new.ranges, in: storage)
            }
        }
    }

    /// Text that was replaced lost its marks.
    func repaint(after start: Int) {
        if !marks.ranges.isEmpty { paint(marks.ranges.filter { NSMaxRange($0) > start }) }
    }

    private func paint(_ ranges: [NSRange]) {
        guard !ranges.isEmpty, let storage = textStorage else { return }
        guard let layout = shortLayout else { return edit { color(ranges, in: $0) } }
        for range in ranges where NSMaxRange(range) <= storage.length {
            layout.addTemporaryAttribute(.backgroundColor, value: range == marks.current ? Theme.currentMatch : Theme.match,
                                         forCharacterRange: range)
        }
    }

    private func color(_ ranges: [NSRange], in storage: NSTextStorage) {
        for range in ranges where NSMaxRange(range) <= storage.length {
            storage.addAttribute(.backgroundColor, value: range == marks.current ? Theme.currentMatch : Theme.match, range: range)
        }
    }

    private func edit(_ change: (NSTextStorage) -> Void) {
        guard let storage = textStorage else { return }
        if let content = textContentStorage {
            content.performEditingTransaction {
                storage.beginEditing()
                change(storage)
                storage.endEditing()
            }
        } else {
            change(storage)
        }
    }

    func revealCurrent() {
        guard let current = marks.current, NSMaxRange(current) <= textStorage?.length ?? 0 else { return }
        // Text far away has only an estimated position until it is laid out there.
        for _ in 0..<3 {
            guard let rect = frame(of: current) else { return }
            PageScroll.reveal(rect, in: self)
            guard textLayoutManager != nil else { return }
            textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
    }

    func frame(of range: NSRange) -> NSRect? {
        if let layout = shortLayout, let container = textContainer {
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            return layout.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        }
        guard let layout = textLayoutManager, let content = layout.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: range.location),
              let end = content.location(start, offsetBy: range.length),
              let target = NSTextRange(location: start, end: end) else { return nil }
        layout.ensureLayout(for: target)
        var frame: NSRect?
        layout.enumerateTextSegments(in: target, type: .standard, options: []) { _, rect, _, _ in
            frame = frame?.union(rect) ?? rect
            return true
        }
        return frame?.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
