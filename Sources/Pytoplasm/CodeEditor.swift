import AppKit
import NotebookKit
import SwiftUI

/// A self-sizing native code editor for one cell.
struct CodeEditor: NSViewRepresentable {
    let notebook: Notebook
    let cell: Cell
    // Passed as values so the view updates when they change.
    let source: String
    let python: Bool
    let editing: Bool
    let zoom: CGFloat
    let family: String
    let marks: FindMarks
    var breakpoints: Set<Int> = []
    var stoppedLine: Int?
    /// From Settings > Code Intelligence.
    var lineNumbers = false
    var marksErrors = false
    /// A plain `%%sql` line is shown, rather than the badge alone.
    var showsMagic = false
    /// What VoiceOver calls it, such as "Code of cell 3".
    var label = ""

    func makeNSView(context: Context) -> CellTextView {
        let view = CellTextView.make()
        view.notebook = notebook
        view.cell = cell
        view.delegate = context.coordinator
        view.string = source
        view.setShowsMagic(showsMagic)
        view.python = python
        view.setZoom(zoom)
        view.setAids(lineNumbers: lineNumbers && python, errors: marksErrors && python)
        return view
    }

    func updateNSView(_ view: CellTextView, context: Context) {
        view.notebook = notebook
        view.cell = cell
        if view.accessibilityLabel() != label { view.setAccessibilityLabel(label) }
        if view.string != source, !view.hasMarkedText() {
            if notebook.finder.claimReplacement(in: cell) {
                view.replaceAllText(with: source)
            } else {
                view.string = source
                context.coordinator.undo.removeAllActions()
            }
            view.invalidateIntrinsicContentSize()
        }
        view.setShowsMagic(showsMagic)
        if view.python != python || view.lastHighlighted != source {
            view.python = python
            view.highlight()
        }
        view.setZoom(zoom)
        view.setAids(lineNumbers: lineNumbers && python, errors: marksErrors && python)
        view.setEditing(editing)
        view.setMarks(marks)
        view.setDebugLines(breakpoints: breakpoints, stopped: stoppedLine)
        guard marks.current != nil else { return }
        // After layout.
        DispatchQueue.main.async { [weak view] in
            guard let view, view.window != nil, view.notebook?.finder.claimReveal() == true else { return }
            view.revealCurrent()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CellTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        nsView.setZoom(zoom) // Layout can come before updateNSView.
        nsView.setShowsMagic(showsMagic)
        nsView.setAids(lineNumbers: lineNumbers && python, errors: marksErrors && python)
        return CGSize(width: width, height: nsView.height(forWidth: width))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        /// Each cell has its own undo history.
        let undo = UndoManager()

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? CellTextView, let cell = view.cell else { return }
            view.highlight()
            view.resizeIfNeeded()
            view.notebook?.setSource(view.string, of: cell)
            view.checkSoon()
        }
    }
}

extension CellTextView: NSLayoutManagerDelegate {
    /// The line that is not shown takes no room: its glyphs are left out. Not its line break, which still has to end the line.
    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>,
                       font: NSFont, forGlyphRange range: NSRange) -> Int {
        guard unshown > 0, range.length > 0, characterIndexes[0] < unshown - 1 else { return 0 }
        var changed = Array(UnsafeBufferPointer(start: properties, count: range.length))
        for index in 0..<range.length where characterIndexes[index] < unshown - 1 { changed[index] = .null }
        layoutManager.setGlyphs(glyphs, properties: changed, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        return range.length
    }

    /// And its line has no height, so the next one starts where it would.
    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in container: NSTextContainer, forGlyphRange range: NSRange) -> Bool {
        guard unshown > 0, NSMaxRange(layoutManager.characterRange(forGlyphRange: range, actualGlyphRange: nil)) <= unshown else { return false }
        rect.pointee.size.height = 0
        used.pointee.size.height = 0
        baselineOffset.pointee = 0
        return true
    }
}

/// On a line of 8 to 19 spaces, AppKit puts every space at the line's start with some fonts, such as Lilex and JetBrains Mono.
/// The caret then stays there while Tab is pressed. Here they go where they belong.
private final class CodeLayoutManager: NSLayoutManager {
    private static let space = unichar(0x20), lineBreak = unichar(0x0A)

    override func setLocation(_ location: NSPoint, forStartOfGlyphRange range: NSRange) {
        var location = location
        let text = textStorage?.mutableString, at = characterIndexForGlyph(at: range.location)
        // A space or a line break after nothing but spaces never wraps. A word there can.
        if let text, at < text.length, [Self.space, Self.lineBreak].contains(text.character(at: at)),
           let width = widthOfSpaces(before: at), let padding = textContainers.first?.lineFragmentPadding {
            location.x = max(location.x, padding + width)
        }
        super.setLocation(location, forStartOfGlyphRange: range)
    }

    /// The caret at the end of a line goes no further than what the line uses.
    override func setLineFragmentRect(_ rect: NSRect, forGlyphRange range: NSRange, usedRect used: NSRect) {
        var used = used
        if let text = textStorage?.mutableString, range.length > 0 {
            var end = NSMaxRange(characterRange(forGlyphRange: range, actualGlyphRange: nil))
            if end > 0, text.character(at: end - 1) == Self.lineBreak { end -= 1 }
            if let width = widthOfSpaces(before: end), let padding = textContainers.first?.lineFragmentPadding {
                used.size.width = max(used.width, min(width + padding * 2, rect.width))
            }
        }
        super.setLineFragmentRect(rect, forGlyphRange: range, usedRect: used)
    }

    /// Nil if anything else is before this on its line, or nothing is.
    private func widthOfSpaces(before end: Int) -> CGFloat? {
        guard let storage = textStorage else { return nil }
        let text = storage.mutableString
        var start = end
        while start > 0, text.character(at: start - 1) == Self.space { start -= 1 }
        guard start < end, start == 0 || text.character(at: start - 1) == Self.lineBreak,
              let font = storage.attribute(.font, at: start, effectiveRange: nil) as? NSFont else { return nil }
        return CGFloat(end - start) * font.advancement(forCGGlyph: cgGlyph(at: glyphIndexForCharacter(at: start))).width
    }
}

final class CellTextView: NSTextView {
    weak var notebook: Notebook?
    weak var cell: Cell?
    var python = true
    private(set) var lastHighlighted: String?
    private var wantsFocus = false
    private var completions: KernelClient.Completions?

    static func make() -> CellTextView {
        // TextKit 1, for synchronous layout when measuring the height.
        let storage = NSTextStorage()
        let layout = CodeLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        // The width is set when measuring and in setFrameSize.
        container.widthTracksTextView = false
        let view = CellTextView(frame: .zero, textContainer: container)
        view.font = Theme.code(1)
        view.textColor = Theme.text
        view.typingAttributes = [.font: Theme.code(1), .foregroundColor: Theme.text]
        view.insertionPointColor = Theme.accentNS
        view.selectedTextAttributes = [.backgroundColor: Theme.selectionNS]
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.textContainerInset = NSSize(width: 6, height: 8)
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.inlinePredictionType = .no
        view.focusRingType = .none
        layout.delegate = view
        return view
    }

    // MARK: The SQL line

    private var showsMagic = false
    /// How much at the start is a plain `%%sql` line. It is in the text, as the file and the kernel need it,
    /// and is not laid out: a badge on the cell says it instead.
    private(set) var unshown = 0

    /// Also after the text was set, which tells nobody.
    func setShowsMagic(_ shows: Bool) {
        showsMagic = shows
        refreshHidden()
    }

    private func refreshHidden() {
        let new = showsMagic ? 0 : SQL.magicLine(string)
        guard new != unshown else { return }
        unshown = new
        measured = nil
        if let layout = layoutManager, let length = textStorage?.length, length > 0 {
            // The lines after it move up or down with it.
            let all = NSRange(location: 0, length: length)
            layout.invalidateGlyphs(forCharacterRange: all, changeInLength: 0, actualCharacterRange: nil)
            layout.invalidateLayout(forCharacterRange: all, actualCharacterRange: nil)
        }
        if selectedRange().location < unshown { setSelectedRange(selectedRange()) }
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    /// The caret and the selection stay in what is shown.
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        guard unshown > 0, let length = textStorage?.length else {
            return super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        }
        let shown = ranges.map { value in
            let range = value.rangeValue, start = min(max(range.location, unshown), length)
            return NSValue(range: NSRange(location: start, length: max(0, min(NSMaxRange(range), length) - start)))
        }
        super.setSelectedRanges(shown, affinity: affinity, stillSelecting: stillSelecting)
    }

    // MARK: Size

    private var zoom: CGFloat = 1
    private var family = CodeFont.shared.family

    /// Also takes a newly chosen font.
    func setZoom(_ new: CGFloat) {
        guard new != zoom || family != CodeFont.shared.family else { return }
        zoom = new
        family = CodeFont.shared.family
        measured = nil
        metrics = nil
        font = Theme.code(new)
        typingAttributes = [.font: Theme.code(new), .foregroundColor: Theme.text]
        textContainer?.lineFragmentPadding = 5 * new
        textContainerInset = NSSize(width: 6 * new, height: 8 * new)
        fitContainer()
        invalidateIntrinsicContentSize()
    }

    // MARK: Line numbers and syntax errors, from Settings > Code Intelligence

    private var lineNumbers = false
    private var marksErrors = false
    /// The room for line numbers, left of the code.
    private var gutter: CGFloat { lineNumbers ? ceil(Theme.advance(zoom) * 3 + 8 * zoom) : 0 }

    func setAids(lineNumbers: Bool, errors: Bool) {
        if lineNumbers != self.lineNumbers {
            self.lineNumbers = lineNumbers
            measured = nil
            fitContainer()
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
        if errors != marksErrors {
            marksErrors = errors
            if errors { checkSoon() } else { mark(nil) }
        }
    }

    /// The code begins right of the line numbers.
    override var textContainerOrigin: NSPoint {
        let origin = super.textContainerOrigin
        return NSPoint(x: origin.x + gutter, y: origin.y)
    }

    private func fitContainer() {
        guard bounds.width > 0 else { return }
        textContainer?.size = NSSize(width: max(20, bounds.width - textContainerInset.width * 2 - gutter), height: .greatestFiniteMagnitude)
    }

    private func drawLineNumbers(in dirty: NSRect) {
        guard lineNumbers, let layout = layoutManager else { return }
        let text = string as NSString
        let font = Theme.code(zoom * 0.85)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]
        let top = textContainerOrigin.y, right = super.textContainerOrigin.x + gutter - 4 * zoom
        func draw(_ number: Int, in line: NSRect) {
            guard line.height > 0, line.maxY + top >= dirty.minY, line.minY + top <= dirty.maxY else { return }
            let label = "\(number)" as NSString, size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: right - size.width, y: line.minY + top + (line.height - size.height) / 2), withAttributes: attributes)
        }
        // Counted from the first line that is shown.
        var number = 1, location = min(unshown, text.length)
        while location < text.length {
            let range = text.lineRange(for: NSRange(location: location, length: 0))
            draw(number, in: layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: location), effectiveRange: nil))
            location = NSMaxRange(range)
            number += 1
        }
        // The empty line the caret can be on, after the last line break or in an empty cell.
        if text.length <= unshown || text.hasSuffix("\n") { draw(number, in: layout.extraLineFragmentRect) }
    }

    private var checking: Task<Void, Never>?
    private var syntaxError: CodeLookup.SyntaxError?

    /// Looks for a syntax error once typing has paused.
    func checkSoon() {
        checking?.cancel()
        // A mark from before the change would be at the wrong place.
        mark(nil)
        guard marksErrors, python else { return }
        let text = string
        guard !text.allSatisfy(\.isWhitespace) else { return }
        let python = AppState.shared.python
        checking = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            let found = await PythonTool.check(text, python: python)
            guard !Task.isCancelled, let self, self.string == text, self.marksErrors else { return }
            self.mark(found)
        }
    }

    private func mark(_ error: CodeLookup.SyntaxError?) {
        guard error != syntaxError, let layout = layoutManager else { return }
        let length = (string as NSString).length
        if let old = syntaxError, NSMaxRange(old.range) <= length {
            for key in [NSAttributedString.Key.underlineStyle, .underlineColor, .toolTip] { layout.removeTemporaryAttribute(key, forCharacterRange: old.range) }
        }
        syntaxError = error
        guard let error, error.range.length > 0, NSMaxRange(error.range) <= length else { return }
        layout.addTemporaryAttributes([.underlineStyle: NSUnderlineStyle.thick.rawValue, .underlineColor: NSColor.systemRed,
                                       .toolTip: error.message], forCharacterRange: error.range)
    }

    private var measured: (width: CGFloat, height: CGFloat)?

    /// Set as a whole, the text loses its colors.
    override var string: String {
        didSet {
            measured = nil
            colored = []
            coloredLength = 0
            syntaxError = nil
            if marksErrors { checkSoon() }
        }
    }

    override func didChangeText() {
        lastMeasured = measured
        measured = nil
        refreshHidden()
        super.didChangeText()
    }
    private var lastMeasured: (width: CGFloat, height: CGFloat)?

    /// Most typing does not change the height, and then nothing needs to be laid out again.
    func resizeIfNeeded() {
        if let old = lastMeasured, height(forWidth: old.width) == old.height { return }
        invalidateIntrinsicContentSize()
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        if let measured, measured.width == width { return measured.height }
        let height = measure(width)
        measured = (width, height)
        return height
    }

    private func measure(_ width: CGFloat) -> CGFloat {
        guard let container = textContainer, let layout = layoutManager else { return 32 }
        if metrics?.zoom != zoom {
            metrics = (zoom, Theme.advance(zoom), layout.defaultLineHeight(for: Theme.code(zoom)))
        }
        let inside = width - textContainerInset.width * 2 - container.lineFragmentPadding * 2 - gutter
        let shown = unshown > 0 ? (string as NSString).substring(from: min(unshown, (string as NSString).length)) : string
        if let metrics, let rows = Theme.rows(shown, width: inside, advance: metrics.advance) {
            return ceil(CGFloat(rows) * metrics.line) + textContainerInset.height * 2
        }
        return layOut(width)
    }

    private var metrics: (zoom: CGFloat, advance: CGFloat, line: CGFloat)?

    func layOut(_ width: CGFloat) -> CGFloat {
        guard let container = textContainer, let layout = layoutManager else { return 32 }
        measuring = true
        defer { measuring = false }
        container.size = NSSize(width: max(20, width - textContainerInset.width * 2 - gutter), height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let line = layout.defaultLineHeight(for: Theme.code(zoom))
        return ceil(max(layout.usedRect(for: container).height, line)) + textContainerInset.height * 2
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height(forWidth: bounds.width > 0 ? bounds.width : 400))
    }

    private var measuring = false

    override func setFrameSize(_ size: NSSize) {
        // NSTextView resizes itself while being laid out, which would put the old width back.
        guard !measuring else { return }
        super.setFrameSize(size)
        textContainer?.size = NSSize(width: max(20, size.width - textContainerInset.width * 2 - gutter), height: .greatestFiniteMagnitude)
    }

    func highlight() {
        let source = string
        lastHighlighted = source
        guard let layout = layoutManager else { return }
        let length = (source as NSString).length
        if !marks.ranges.isEmpty { paintMarks() }
        var tokens: [(range: NSRange, token: PythonHighlighter.Token)] = []
        if python, SQL.isSQLCell(source) { tokens = CodeHighlighter.tokens(source) }
        else if python {
            syntax.update(source)
            tokens = syntax.tokens
        }
        // Only what differs from what is colored now: usually the word being typed.
        // The edited letters have no color, even in a token that stayed the same.
        let edit = edited ?? NSRange(location: 0, length: length)
        edited = nil
        edits = 0
        let same = zip(tokens, colored).prefix {
            $0.range == $1.range && $0.token == $1.token && NSMaxRange($0.range) <= edit.location
        }.count
        let shift = length - coloredLength
        let most = min(tokens.count, colored.count) - same
        var tail = 0
        while tail < most {
            let new = tokens[tokens.count - 1 - tail], old = colored[colored.count - 1 - tail]
            guard new.token == old.token, new.range.length == old.range.length, new.range.location >= NSMaxRange(edit),
                  new.range.location == old.range.location + shift else { break }
            tail += 1
        }
        // The edit itself may be next to the tokens that stayed the same.
        let start = same > 0 ? NSMaxRange(tokens[same - 1].range) : 0
        let end = tail > 0 ? tokens[tokens.count - tail].range.location : length
        if end > start {
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: start, length: end - start))
        }
        for (range, token) in tokens[same..<(tokens.count - tail)] {
            layout.addTemporaryAttribute(.foregroundColor, value: Theme.color(token), forCharacterRange: range)
        }
        colored = tokens
        coloredLength = length
    }

    /// The Python tokens, kept so that a typed letter tokenizes its own line again and not the whole cell.
    private var syntax = PythonTokens()
    private var colored: [(range: NSRange, token: PythonHighlighter.Token)] = []
    private var coloredLength = 0
    /// What was put in since the text was colored. Nil if it is not known.
    private var edited: NSRange?
    private var edits = 0

    // MARK: Find

    private var marks = FindMarks()

    func setMarks(_ new: FindMarks) {
        guard new != marks else { return }
        marks = new
        paintMarks()
    }

    private func paintMarks() {
        guard let layout = layoutManager else { return }
        let all = NSRange(location: 0, length: (string as NSString).length)
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
        for range in marks.ranges where NSMaxRange(range) <= all.length {
            layout.addTemporaryAttribute(.backgroundColor, value: range == marks.current ? Theme.currentMatch : Theme.match,
                                         forCharacterRange: range)
        }
    }

    /// Unlike setting `string`, this can be undone.
    func replaceAllText(with new: String) {
        let all = NSRange(location: 0, length: (string as NSString).length)
        breakUndoCoalescing()
        guard shouldChangeText(in: all, replacementString: new) else { return }
        // An empty cell has no text to take the font from.
        textStorage?.replaceCharacters(in: all, with: NSAttributedString(string: new, attributes: typingAttributes))
        didChangeText()
        breakUndoCoalescing()
    }

    func revealCurrent() {
        guard let current = marks.current, NSMaxRange(current) <= (string as NSString).length,
              let layout = layoutManager, let container = textContainer else { return }
        let glyphs = layout.glyphRange(forCharacterRange: current, actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        PageScroll.reveal(rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y), in: self)
    }

    // MARK: Debugging

    private var breakpoints: Set<Int> = []
    private var stoppedLine: Int?

    func setDebugLines(breakpoints: Set<Int>, stopped: Int?) {
        guard breakpoints != self.breakpoints || stopped != stoppedLine else { return }
        self.breakpoints = breakpoints
        stoppedLine = stopped
        needsDisplay = true
        if let stopped, let rect = rect(ofLine: stopped) { DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil else { return }
            PageScroll.reveal(rect, in: self)
        } }
    }

    /// The line, from 1, that a UTF-16 offset is on.
    static func line(at location: Int, in text: String) -> Int {
        (text as NSString).substring(to: min(location, (text as NSString).length)).reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
    }

    static func range(ofLine line: Int, in text: String) -> NSRange? {
        let text = text as NSString
        var start = 0
        for _ in 1..<max(1, line) {
            let next = text.range(of: "\n", range: NSRange(location: start, length: text.length - start))
            guard next.location != NSNotFound else { return nil }
            start = NSMaxRange(next)
        }
        return text.lineRange(for: NSRange(location: start, length: 0))
    }

    private func rect(ofLine line: Int) -> NSRect? {
        guard let range = Self.range(ofLine: line, in: string), let layout = layoutManager, let container = textContainer else { return nil }
        var rect: NSRect
        if range.length == 0 || range.location >= (string as NSString).length {
            rect = layout.extraLineFragmentRect
        } else {
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        }
        guard rect.height > 0 else { return nil }
        return NSRect(x: 0, y: rect.minY + textContainerOrigin.y, width: bounds.width, height: rect.height)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        defer { drawLineNumbers(in: rect) }
        for line in breakpoints.sorted() {
            guard let shown = self.rect(ofLine: line) else { continue }
            NSColor.systemRed.withAlphaComponent(0.12).setFill()
            shown.fill()
            NSColor.systemRed.setFill()
            NSRect(x: 0, y: shown.minY, width: 3, height: shown.height).fill()
        }
        if let stoppedLine, let shown = self.rect(ofLine: stoppedLine) {
            NSColor.systemGreen.withAlphaComponent(0.22).setFill()
            shown.fill()
            NSColor.systemGreen.setFill()
            NSRect(x: 0, y: shown.minY, width: 3, height: shown.height).fill()
        }
    }

    /// At the caret's line, with Command-B, or Command-\ as in Xcode.
    @objc func toggleBreakpoint() {
        guard python, let notebook, let cell else { return }
        notebook.debugger.toggle(line: Self.line(at: selectedRange().location, in: string), in: cell)
    }

    // MARK: Tutor

    override func menu(for event: NSEvent) -> NSMenu? {
        // A copy: the system shares its menu between text views.
        guard let menu = super.menu(for: event)?.copy() as? NSMenu else { return nil }
        let item = NSMenuItem(title: "Ask Tutor…", action: #selector(askTutor), keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "eyeglasses", accessibilityDescription: nil)
        item.target = self
        menu.insertItem(item, at: 0)
        var at = 1
        if python {
            // At the line clicked, not the caret's.
            let point = convert(event.locationInWindow, from: nil)
            let clicked = characterIndexForInsertion(at: point)
            let line = Self.line(at: clicked, in: string)
            let has = cell.map { notebook?.debugger.lines(in: $0).contains(line) == true } ?? false
            let breakpoint = NSMenuItem(title: has ? "Remove Breakpoint" : "Add Breakpoint", action: #selector(toggleClickedBreakpoint(_:)),
                                        keyEquivalent: "")
            breakpoint.target = self
            breakpoint.tag = line
            menu.insertItem(breakpoint, at: at)
            at += 1
            if CodeAid.definition.isOn, let name = CodeLookup.name(at: clicked, in: string) {
                let jump = NSMenuItem(title: "Jump to Definition of “\(name.prefix(40))”", action: #selector(jumpToClicked(_:)), keyEquivalent: "")
                jump.target = self
                jump.tag = clicked
                menu.insertItem(jump, at: at)
                at += 1
            }
        }
        menu.insertItem(.separator(), at: at)
        return menu
    }

    @objc private func toggleClickedBreakpoint(_ item: NSMenuItem) {
        guard let notebook, let cell else { return }
        notebook.debugger.toggle(line: item.tag, in: cell)
    }

    @objc private func jumpToClicked(_ item: NSMenuItem) { CodeJump.go(from: self, at: item.tag) }

    /// Command-click on a name goes to where it is defined, if that is switched on.
    override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
        guard flags == .command, python, CodeAid.definition.isOn else { return super.mouseDown(with: event) }
        CodeJump.go(from: self, at: characterIndexForInsertion(at: convert(event.locationInWindow, from: nil)))
    }

    /// Selects a part of the code and scrolls to it.
    func show(_ range: NSRange) {
        guard NSMaxRange(range) <= (string as NSString).length, let layout = layoutManager, let container = textContainer else { return }
        window?.makeFirstResponder(self)
        setSelectedRange(range)
        let rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
        PageScroll.reveal(rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y), in: self)
    }

    /// Asks about the selection, or the whole cell without one.
    @objc func askTutor() {
        guard let notebook, let cell else { return }
        notebook.selection = cell.id
        if selectedRange().length > 0 { TutorAsk.openSelection(notebook, in: self) } else { TutorAsk.openCell(notebook, cell) }
    }

    // MARK: Focus

    func setEditing(_ editing: Bool) {
        guard editing != wantsFocus else { return }
        wantsFocus = editing
        // Not during a SwiftUI update.
        DispatchQueue.main.async { [weak self] in self?.applyFocus() }
    }

    private func applyFocus() {
        guard let window else { return }
        if wantsFocus, window.firstResponder !== self { window.makeFirstResponder(self) }
        if !wantsFocus, window.firstResponder === self { window.makeFirstResponder(nil) }
        // After a jump to a definition in this cell.
        if wantsFocus, let jump = CodeJump.pending, jump.cell == cell?.id {
            CodeJump.pending = nil
            show(jump.range)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wantsFocus { DispatchQueue.main.async { [weak self] in self?.applyFocus() } }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.firstResponder === self, let cell = self.cell,
                      self.notebook?.editing != cell.id else { return }
                self.notebook?.edit(cell)
            }
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            DispatchQueue.main.async { [weak self] in
                // Moving straight into another cell is not the end of editing.
                guard let self, !(self.window?.firstResponder is CellTextView),
                      self.notebook?.editing == self.cell?.id else { return }
                self.notebook?.editing = nil
            }
        }
        return ok
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), event.keyCode == 36 || event.keyCode == 76 {
            let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
            if flags == .shift { notebook?.runSelected(advance: true); return }
            if flags == .command || flags == .control { notebook?.runSelected(advance: false); return }
            if flags == .option { notebook?.runSelectedAndInsert(); return }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
        // The slash may need Shift, as Shift-7 does on a Turkish keyboard.
        if flags.subtracting(.shift) == .command, event.charactersIgnoringModifiers == "/", python { toggleComment(); return true }
        if flags == .command, event.charactersIgnoringModifiers == "\\", python { toggleBreakpoint(); return true }
        // Command-B too: Command-\ cannot be pressed on every layout.
        if flags == .command, event.charactersIgnoringModifiers == "b", python { toggleBreakpoint(); return true }
        // Control-Shift-Minus, as in Jupyter. With Control, the key itself comes as a control character.
        if flags == [.control, .shift], event.keyCode == 27, let notebook, let cell {
            notebook.split(cell, at: selectedRange().location)
            return true
        }
        if flags == .command, event.keyCode == 36 || event.keyCode == 76 { notebook?.runSelected(advance: false); return true }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { notebook?.editing = nil }

    override func moveUp(_ sender: Any?) {
        let before = selectedRange()
        // On the first line that is shown.
        let start = min(unshown, before.location)
        let above = (string as NSString).substring(with: NSRange(location: start, length: before.location - start))
        if before.length == 0, !above.contains("\n"),
           notebook?.select(offset: -1, edit: notebook?.neighbor(-1)?.kind == .code) == true { return }
        super.moveUp(sender)
    }

    override func moveDown(_ sender: Any?) {
        let before = selectedRange()
        if before.length == 0, !string.suffixUTF16(before.location).contains("\n"),
           notebook?.select(offset: 1, edit: notebook?.neighbor(1)?.kind == .code) == true { return }
        super.moveDown(sender)
    }

    override func insertNewline(_ sender: Any?) {
        guard python else { return super.insertNewline(sender) }
        let text = string as NSString
        let cursor = selectedRange().location
        let lineStart = text.lineRange(for: NSRange(location: cursor, length: 0)).location
        let line = text.substring(with: NSRange(location: lineStart, length: cursor - lineStart))
        var indent = String(line.prefix { $0 == " " || $0 == "\t" })
        let code = line.trimmingCharacters(in: .whitespaces)
        if code.hasSuffix(":") { indent += "    " }
        else if code.firstMatch(of: #/^(return|pass|break|continue|raise)\b/#) != nil { indent = String(indent.dropLast(4)) }
        if selectedRange().length == 0, let last = code.last, line.last == last, let closer = Self.brackets[String(last)] {
            // Inside an open bracket. Its closing one goes on a line of its own.
            let outer = String(line.prefix { $0 == " " || $0 == "\t" })
            let inner = "\n" + outer + "    "
            insertText(inner + (character(at: cursor) == closer ? "\n" + outer : ""), replacementRange: selectedRange())
            return setSelectedRange(NSRange(location: cursor + (inner as NSString).length, length: 0))
        }
        insertText("\n" + indent, replacementRange: selectedRange())
    }

    // MARK: Closing brackets and quotes

    private static let brackets = ["(": ")", "[": "]", "{": "}"]
    private static let quotes: Set<String> = ["\"", "'"]
    /// Each on its own: in one string, "\r\n" is a single character, and a line break alone is not found in it.
    private static let closesBefore: Set<String> = [" ", "\t", "\r", "\n", ")", "]", "}", ":", ";", ",", ">"]
    /// Where closing characters were put in. Typing one of them there moves past it.
    private var closers: Set<Int> = []

    private func character(at index: Int) -> String? {
        let text = string as NSString
        guard index >= 0, index < text.length else { return nil }
        return text.substring(with: NSRange(location: index, length: 1))
    }

    override func shouldChangeText(in range: NSRange, replacementString new: String?) -> Bool {
        // Nothing typed reaches the line that is not shown. The whole text can still be changed, and an undo goes through.
        if unshown > 0, range.location < unshown, !(range.location == 0 && NSMaxRange(range) >= textStorage?.length ?? 0),
           undoManager?.isUndoing != true, undoManager?.isRedoing != true { return false }
        guard super.shouldChangeText(in: range, replacementString: new) else { return false }
        edits += 1
        // More than one edit is rare, and then everything is colored again.
        edited = edits == 1 ? new.map { NSRange(location: range.location, length: ($0 as NSString).length) } : nil
        if let new {
            let change = (new as NSString).length - range.length
            closers = Set(closers.compactMap { $0 < range.location ? $0 : $0 < NSMaxRange(range) ? nil : $0 + change })
        }
        return true
    }

    override func insertText(_ typed: Any, replacementRange: NSRange) {
        // Only what is typed. Other changes say where they go.
        if python, replacementRange.location == NSNotFound, !hasMarkedText(),
           let key = (typed as? String) ?? (typed as? NSAttributedString)?.string, close(key) { return }
        super.insertText(typed, replacementRange: replacementRange)
    }

    /// Follows the rules of Jupyter's editor. Returns false for keys to be inserted as usual.
    private func close(_ key: String) -> Bool {
        let selected = selectedRange(), cursor = selected.location
        let closer = Self.brackets[key] ?? (Self.quotes.contains(key) ? key : nil)
        if selected.length > 0 {
            guard let closer else { return false }
            let inside = (string as NSString).substring(with: selected)
            super.insertText(key + inside + closer, replacementRange: selected)
            setSelectedRange(NSRange(location: cursor + 1, length: selected.length))
            return true
        }
        let next = character(at: cursor)
        if next == key, closers.contains(cursor) {
            closers.remove(cursor)
            setSelectedRange(NSRange(location: cursor + 1, length: 0))
            return true
        }
        guard let closer, next.map(Self.closesBefore.contains) ?? true else { return false }
        if key != closer {
            pair(key, closer, at: cursor)
            return true
        }
        let before = string.prefixUTF16(cursor)
        if before.hasSuffix(key + key), !before.hasSuffix(key + key + key), !inText(before), !inText(String(before.dropLast(2))) {
            pair(key, key + key + key, at: cursor)
            return true
        }
        // Not after a word, as in don't, unless it is a prefix such as f.
        let word = before.reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" }
        let prefix = word.count <= 2 && word.allSatisfy { "rbfutRBFUT".contains($0) }
        guard prefix, before.last.map({ String($0) != key }) ?? true, !inText(before) else { return false }
        pair(key, key, at: cursor)
        return true
    }

    private func pair(_ opening: String, _ closing: String, at cursor: Int) {
        super.insertText(opening + closing, replacementRange: NSRange(location: cursor, length: 0))
        setSelectedRange(NSRange(location: cursor + 1, length: 0))
        for index in 0..<closing.utf16.count { closers.insert(cursor + 1 + index) }
    }

    /// Whether something typed after this, the text's beginning, would be part of a string or a comment.
    private func inText(_ before: String) -> Bool {
        syntax.update(string)
        return syntax.inText(before: before.utf16.count)
    }

    /// Deletes both halves of an empty pair.
    private func deletePair() -> Bool {
        let selected = selectedRange()
        guard python, selected.length == 0, let before = character(at: selected.location - 1),
              let closer = Self.brackets[before] ?? (Self.quotes.contains(before) ? before : nil),
              character(at: selected.location) == closer else { return false }
        insertText("", replacementRange: NSRange(location: selected.location - 1, length: 2))
        return true
    }

    override func insertTab(_ sender: Any?) {
        guard python else { return super.insertTab(sender) }
        let range = selectedRange()
        if range.length > 0 { return changeLines { "    " + $0 } }
        let before = string.prefixUTF16(range.location)
        // Only if it is switched on in Settings. Otherwise Tab indents, here too.
        if CodeAid.completion.isOn, let last = before.last, last.isLetter || last.isNumber || last == "_" || last == "." {
            return askForCompletions()
        }
        let column = before.split(separator: "\n", omittingEmptySubsequences: false).last?.count ?? 0
        insertText(String(repeating: " ", count: 4 - column % 4), replacementRange: range)
    }

    /// Shift-Tab after a name, or inside a call's parentheses, shows help, as in Jupyter. Elsewhere it unindents.
    override func insertBacktab(_ sender: Any?) {
        let range = selectedRange()
        if python, CodeAid.help.isOn, range.length == 0, Self.asksForHelp(before: string.prefixUTF16(range.location)) { return showHelp() }
        changeLines { line in
            if line.hasPrefix("\t") { return String(line.dropFirst()) }
            return String(line.dropFirst(min(4, line.prefix { $0 == " " }.count)))
        }
    }

    override func deleteBackward(_ sender: Any?) {
        let range = selectedRange()
        let line = string.prefixUTF16(range.location).split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        if python, range.length == 0, !line.isEmpty, line.allSatisfy({ $0 == " " }) {
            let count = (line.count - 1) % 4 + 1
            return insertText("", replacementRange: NSRange(location: range.location - count, length: count))
        }
        if deletePair() { return }
        super.deleteBackward(sender)
    }

    private func changeLines(_ change: (String) -> String) {
        let text = string as NSString
        let selected = selectedRange()
        var range = text.lineRange(for: selected)
        if range.length > 0, text.substring(with: range).hasSuffix("\n") { range.length -= 1 }
        let old = text.substring(with: range)
        let new = old.components(separatedBy: "\n").map(change).joined(separator: "\n")
        guard new != old else { return }
        insertText(new, replacementRange: range)
        let length = (new as NSString).length
        if selected.length > 0 {
            setSelectedRange(NSRange(location: range.location, length: length))
        } else {
            let moved = selected.location + length - range.length
            setSelectedRange(NSRange(location: min(max(range.location, moved), range.location + length), length: 0))
        }
    }

    private func toggleComment() {
        let text = string as NSString
        let lines = text.substring(with: text.lineRange(for: selectedRange())).components(separatedBy: "\n")
            .filter { !$0.allSatisfy(\.isWhitespace) }
        let remove = !lines.isEmpty && lines.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        changeLines { line in
            guard !line.allSatisfy(\.isWhitespace) else { return line }
            let indent = line.prefix { $0 == " " || $0 == "\t" }
            var rest = line.dropFirst(indent.count)
            guard remove else { return indent + "# " + rest }
            rest = rest.dropFirst()
            if rest.first == " " { rest = rest.dropFirst() }
            return String(indent + rest)
        }
    }

    // MARK: Help

    static func asksForHelp(before text: String) -> Bool {
        guard let last = text.last(where: { $0 != " " }) else { return false }
        let line = text.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        guard !line.allSatisfy(\.isWhitespace) else { return false }
        return last.isLetter || last.isNumber || last == "_" || last == "(" || last == ","
    }

    private var help: NSPopover?

    private func showHelp() {
        let text = string
        let range = selectedRange()
        Task {
            guard let found = await notebook?.inspect(text, cursor: range.location), string == text, selectedRange() == range,
                  window?.firstResponder === self else { return NSSound.beep() }
            help?.close()
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = HelpController(text: found, zoom: zoom)
            let caret = firstRect(forCharacterRange: range, actualRange: nil)
            let local = window.map { convert($0.convertFromScreen(caret), from: nil) } ?? .zero
            popover.show(relativeTo: NSRect(x: local.minX, y: local.minY, width: 1, height: max(1, local.height)),
                         of: self, preferredEdge: .maxY)
            help = popover
        }
    }

    // MARK: Completion, shown in the system's completion list

    private func askForCompletions() {
        let text = string
        let range = selectedRange()
        /// From the notebook's own text, where Python cannot be asked.
        func written() -> KernelClient.Completions? {
            guard let notebook else { return nil }
            let sources = notebook.cells.map { $0.kind == .code ? $0.source : "" }
            return CodeLookup.completions(text, cursor: range.location, in: sources).map { .init(matches: $0.matches, range: $0.range) }
        }
        Task {
            // Python is not started for this, and not interrupted: then the names come from what is written.
            var found = notebook.map { !$0.hasKernel || $0.isBusy } == true ? nil : await notebook?.complete(text, cursor: range.location)
            if found?.matches.isEmpty != false { found = written() }
            guard let found, string == text, selectedRange() == range,
                  window?.firstResponder === self, !found.matches.isEmpty,
                  NSMaxRange(found.range) <= (text as NSString).length else { return }
            if found.matches.count == 1 { return insertText(found.matches[0], replacementRange: found.range) }
            completions = found
            complete(nil)
            completions = nil
        }
    }

    override var rangeForUserCompletion: NSRange { completions?.range ?? super.rangeForUserCompletion }

    override func completions(forPartialWordRange range: NSRange,
                              indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String]? {
        completions?.matches
    }
}

private extension String {
    func prefixUTF16(_ offset: Int) -> String { (self as NSString).substring(to: min(offset, utf16.count)) }
    func suffixUTF16(_ offset: Int) -> String { (self as NSString).substring(from: min(offset, utf16.count)) }
}

extension Notebook {
    func neighbor(_ offset: Int) -> Cell? {
        guard let index = selectionIndex, cells.indices.contains(index + offset) else { return nil }
        return cells[index + offset]
    }
}
