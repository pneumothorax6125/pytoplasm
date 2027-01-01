import AppKit
import NotebookKit
import SwiftUI

/// A question and its answer as one text, so that all of it can be selected at once.
struct TutorText: NSViewRepresentable {
    let question: String
    /// What is let out so far of what `arrived`.
    let answer: String
    let arrived: String
    let pacer: AnswerPacer
    // Passed as values so the view updates when they change.
    let zoom: CGFloat
    let family: String

    func makeNSView(context: Context) -> TutorTextBox { TutorTextBox() }

    func updateNSView(_ view: TutorTextBox, context: Context) {
        view.text.show(question: question, answer: answer, zoom: zoom, family: family)
        view.needsLayout = true
        // Here, not in `onChange`: SwiftUI leaves out calls of that when pieces come within one frame, and with the last
        // one left out the end of the answer was never shown. A view is always updated with the newest.
        pacer.follow(arrived)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TutorTextBox, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        nsView.text.show(question: question, answer: answer, zoom: zoom, family: family) // Layout can come before updateNSView.
        nsView.needsLayout = true
        return CGSize(width: width, height: nsView.text.height(forWidth: width))
    }
}

/// The text, above the glass of the question's bubble.
final class TutorTextBox: NSView {
    let text = TutorTextView.make()
    let glass = NSGlassEffectView()

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        // Dark enough for the question's white text.
        glass.tintColor = Theme.accentNS
        addSubview(glass)
        addSubview(text)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        text.frame = bounds
        guard let bubble = text.bubble else { return glass.isHidden = true }
        glass.isHidden = false
        glass.frame = bubble.frame
        glass.cornerRadius = bubble.radius
    }
}

final class TutorTextView: NSTextView {
    private enum Piece: Equatable {
        case question(String)
        case block(MarkdownBlock)
    }

    private var pieces: [(piece: Piece, length: Int)] = []
    private var source: (question: String, answer: String)?
    /// The answer grows while it arrives: only its new part is parsed.
    private var stream = MarkdownStream()
    private var zoom: CGFloat = 1
    private var family = ""
    private var measured: (width: CGFloat, height: CGFloat)?
    private var measuring = false
    /// The width of the text the bubble was placed for.
    private var bubbleWidth: CGFloat?
    private static let bubblePadding: CGFloat = 7

    static func make() -> TutorTextView {
        // TextKit 1, for synchronous layout when measuring the height, and for boxes.
        let storage = NSTextStorage(), layout = DecoratedLayout()
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        let view = TutorTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.selectedTextAttributes = [.backgroundColor: Theme.selectionNS]
        view.linkTextAttributes = [.foregroundColor: Theme.accentNS, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
        view.setAccessibilityLabel("Question and answer")
        return view
    }

    // MARK: Text

    /// Only what is new is replaced, so that a selection stays while an answer arrives.
    func show(question: String, answer: String, zoom: CGFloat, family: String) {
        let restyled = self.zoom != zoom || self.family != family
        if let source, source == (question, answer), !restyled { return }
        source = (question, answer)
        self.zoom = zoom
        self.family = family
        let new = [.question(question)] + stream.blocks(answer).map { Piece.block($0) }
        let same = restyled ? 0 : zip(pieces, new).prefix { $0.piece == $1 }.count
        let start = pieces.prefix(same).reduce(0) { $0 + $1.length }
        let tail = NSMutableAttributedString()
        pieces = Array(pieces.prefix(same))
        for (index, piece) in new.enumerated().dropFirst(same) {
            let text = styled(piece, first: index == 1)
            pieces.append((piece, text.length))
            tail.append(text)
        }
        guard let storage = textStorage else { return }
        let selection = selectedRange()
        storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start), with: tail)
        let from = min(selection.location, storage.length)
        setSelectedRange(NSRange(location: from, length: min(selection.length, storage.length - from)))
        if same == 0 { bubbleWidth = nil }
        if let textContainer { placeBubble(textContainer.size.width) }
        measured = nil
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    /// Between the question and its answer, besides each block's own space.
    static let answerGap: CGFloat = 14

    /// Each ends with a new line. The first block of the answer has more space above, apart from the question.
    private func styled(_ piece: Piece, first: Bool = false) -> NSAttributedString {
        let body = 14 * zoom, gap = first ? Self.answerGap : 0
        switch piece {
        case .question(let text):
            // Its place comes from `placeBubble`. The first line of a text has no space above, so the view has it.
            return decorated(NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: body, weight: .medium), .foregroundColor: NSColor.white,
            ]), .bubble, margin: -TutorTextView.bubblePadding, padding: TutorTextView.bubblePadding, left: 0, spacing: 0)
        case .block(.heading(let level, let text)):
            let sizes: [CGFloat] = [26, 21, 17, 15, 14, 13]
            return paragraph(inline(text, size: sizes[min(max(level, 1), 6) - 1] * zoom, bold: true), before: 12 + gap)
        case .block(.paragraph(let text)): return paragraph(inline(text, size: body), before: 9 + gap)
        case .block(.item(let indent, let marker, let text)):
            let left = CGFloat(min(indent, 8)) * 18 * zoom + 6 * zoom, x = left + max(16, CGFloat(marker.count) * 9) * zoom
            let out = NSMutableAttributedString(string: marker + "\t", attributes: [.font: NSFont.systemFont(ofSize: body), .foregroundColor: NSColor.secondaryLabelColor])
            out.append(inline(text, size: body))
            return paragraph(out, before: 7 + gap) {
                $0.firstLineHeadIndent = left
                $0.headIndent = x
                $0.tabStops = [NSTextTab(textAlignment: .left, location: x)]
                $0.defaultTabInterval = 28 * self.zoom
            }
        case .block(.quote(let text)):
            return decorated(inline(text, size: body, color: .secondaryLabelColor), .quote, margin: 9 + gap, padding: 0, left: 12, spacing: 3)
        case .block(.code(let text, let language)):
            var text = text
            while text.last?.isNewline == true { text.removeLast() }
            let out = NSMutableAttributedString(string: text.isEmpty ? " " : text, attributes: [.font: Theme.code(zoom), .foregroundColor: Theme.text])
            for (range, token) in CodeHighlighter.tokens(text, language: language) { out.addAttribute(.foregroundColor, value: Theme.color(token), range: range) }
            return decorated(out, .code, margin: 10 + gap, padding: 10, left: 10, spacing: 0)
        case .block(.table(let rows)): return table(rows, gap: gap)
        // The tutor writes words. A picture it names is shown by its name.
        case .block(.image(_, let alt, _)):
            return paragraph(inline(alt.isEmpty ? "[Picture]" : "[Picture: \(alt)]", size: body, color: .secondaryLabelColor), before: 9 + gap)
        case .block(.math(let latex)):
            return paragraph(MathRenderer.attachment(latex, size: 15 * zoom, display: true, color: Theme.text), before: 9 + gap) {
                $0.alignment = .center
            }
        case .block(.rule):
            let line = NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 4 * zoom)])
            return decorated(line, .rule, margin: 9 + gap, padding: 0, left: 0, spacing: 0)
        }
    }

    private func decorated(_ text: NSAttributedString, _ kind: Decoration.Kind, margin: CGFloat, padding: CGFloat, left: CGFloat, spacing: CGFloat) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: paragraph(text, spacing: spacing) {
            $0.firstLineHeadIndent = left * self.zoom
            $0.headIndent = left * self.zoom
            $0.tailIndent = -padding * self.zoom
        })
        // The space is above the first line and below the last, which are each a paragraph.
        let string = out.string as NSString
        let first = string.paragraphRange(for: NSRange(location: 0, length: 0)), last = string.paragraphRange(for: NSRange(location: string.length - 1, length: 0))
        func change(_ range: NSRange, _ change: (NSMutableParagraphStyle) -> Void) {
            guard let style = (out.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
            change(style)
            out.addAttribute(.paragraphStyle, value: style, range: range)
        }
        change(first) { $0.paragraphSpacingBefore = (margin + padding) * self.zoom }
        change(last) { $0.paragraphSpacing = padding * self.zoom }
        out.addAttribute(Decoration.key, value: Decoration(kind, above: margin * zoom, zoom: zoom), range: NSRange(location: 0, length: out.length))
        return out
    }

    private func table(_ rows: [[String]], gap above: CGFloat) -> NSAttributedString {
        // A table has no space above itself.
        let spacing = NSMutableParagraphStyle()
        spacing.paragraphSpacingBefore = above * zoom
        let gap = NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 6 * zoom), .paragraphStyle: spacing])
        let out = NSMutableAttributedString(attributedString: gap), table = NSTextTable(), columns = rows.map(\.count).max() ?? 0
        table.numberOfColumns = columns
        table.collapsesBorders = true
        // Less than all, or its right border is cut off.
        table.setContentWidth(98,type: .percentageValueType)
        for (index, row) in rows.enumerated() {
            for column in 0..<columns {
                let cell = NSTextTableBlock(table: table, startingRow: index, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.setWidth(5 * zoom, type: .absoluteValueType, for: .padding)
                cell.setWidth(1, type: .absoluteValueType, for: .border)
                cell.setBorderColor(.separatorColor)
                let text = inline(column < row.count ? row[column] : "", size: 13 * zoom, bold: index == 0)
                out.append(paragraph(text, spacing: 0) { $0.textBlocks = [cell] })
            }
        }
        return out
    }

    private func paragraph(_ text: NSAttributedString, before: CGFloat = 0, spacing: CGFloat = 3,
                           _ change: (NSMutableParagraphStyle) -> Void = { _ in }) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = before * zoom
        style.lineSpacing = spacing * zoom
        change(style)
        let out = NSMutableAttributedString(attributedString: text)
        // With the font of the text, or the line would be another height.
        let last = text.length > 0 ? text.attributes(at: text.length - 1, effectiveRange: nil) : [.font: NSFont.systemFont(ofSize: 14 * zoom)]
        out.append(NSAttributedString(string: "\n", attributes: last.filter { $0.key == .font }))
        out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: out.length))
        return out
    }

    private func inline(_ source: String, size: CGFloat, bold: Bool = false, color: NSColor = .labelColor) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for piece in MarkdownBlock.pieces(source) {
            switch piece {
            case .text(let text): out.append(runs(text, size: size, bold: bold, color: color))
            case .math(let latex): out.append(MathRenderer.attachment(latex, size: size, display: false, color: color))
            }
        }
        return out
    }

    private func runs(_ text: AttributedString, size: CGFloat, bold: Bool, color: NSColor) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            let heavy = bold || intent.contains(.stronglyEmphasized)
            var font: NSFont = heavy ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
            if intent.contains(.code) {
                let fonts = CodeFont.shared.fonts(size)
                font = heavy ? fonts.bold : fonts.regular
            }
            if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attributes[.link] = link }
            out.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
        }
        return out
    }

    /// Where the question's bubble is.
    var bubble: (frame: NSRect, radius: CGFloat)? { (layoutManager as? DecoratedLayout)?.bubble(at: textContainerOrigin) }

    /// Plain text only, without the colors and fonts.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let range = selectedRange()
        guard range.length > 0 else { return false }
        pboard.clearContents()
        return pboard.setString((string as NSString).substring(with: range), forType: .string)
    }

    // MARK: Size

    override var textContainerOrigin: NSPoint { NSPoint(x: 0, y: Self.bubblePadding * zoom) }

    /// On the right, and only as wide as its text.
    private func placeBubble(_ width: CGFloat) {
        guard bubbleWidth != width, let storage = textStorage, let length = pieces.first?.length, length <= storage.length else { return }
        bubbleWidth = width
        let side = 12 * zoom, widest = max(width * 0.88 - 2 * side, 20)
        let text = storage.attributedSubstring(from: NSRange(location: 0, length: max(length - 1, 0)))
        let plain = NSAttributedString(string: text.string, attributes: [.font: NSFont.systemFont(ofSize: 14 * zoom, weight: .medium)])
        let natural = plain.boundingRect(with: NSSize(width: widest, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).width
        let left = max(0, width - side - min(ceil(natural) + 1, widest))
        storage.beginEditing()
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: length)) { value, range, _ in
            guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
            style.firstLineHeadIndent = left
            style.headIndent = left
            style.tailIndent = -side
            storage.addAttribute(.paragraphStyle, value: style, range: range)
        }
        storage.endEditing()
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        if let measured, measured.width == width { return measured.height }
        guard let layout = layoutManager, let container = textContainer else { return 1 }
        measuring = true
        defer { measuring = false }
        container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        placeBubble(width)
        layout.ensureLayout(for: container)
        // Without the empty line after the last new line.
        let extra = layout.extraLineFragmentRect
        let height = ceil((extra.height > 0 ? extra.minY : layout.usedRect(for: container).height) + textContainerOrigin.y)
        measured = (width, max(height, 1))
        return max(height, 1)
    }

    override func setFrameSize(_ size: NSSize) {
        // NSTextView resizes itself while being laid out, which would put the old width back.
        guard !measuring else { return }
        super.setFrameSize(size)
        if size.width > 0, let container = textContainer, container.size.width != size.width {
            container.size = NSSize(width: size.width, height: .greatestFiniteMagnitude)
            placeBubble(size.width)
        }
    }
}

/// Drawn behind the text that has it.
private final class Decoration: NSObject {
    enum Kind { case bubble, code, quote, rule }
    static let key = NSAttributedString.Key("PytoplasmDecoration")
    let kind: Kind
    /// The empty space above, of which the rest is inside the box.
    let above: CGFloat
    let zoom: CGFloat
    init(_ kind: Kind, above: CGFloat, zoom: CGFloat) { (self.kind, self.above, self.zoom) = (kind, above, zoom) }
}

private final class DecoratedLayout: NSLayoutManager {
    private static let fill = Theme.dynamic(0xF5F5F7, 0x28282A)

    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        if let storage = textStorage, storage.length > 0 {
            let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let all = NSRange(location: 0, length: storage.length)
            storage.enumerateAttribute(Decoration.key, in: characters) { value, range, _ in
                guard let decoration = value as? Decoration, decoration.kind != .bubble else { return }
                // All of it, also when only a part is drawn.
                var whole = range
                _ = storage.attribute(Decoration.key, at: range.location, longestEffectiveRange: &whole, in: all)
                draw(decoration, whole, origin)
            }
        }
        super.drawBackground(forGlyphRange: glyphs, at: origin)
    }

    /// The orange of a selection can't be seen on the orange bubble, so there it is darker.
    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor) {
        super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color)
        guard let view = firstTextView, let bubble = bubble(at: view.textContainerOrigin) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: bubble.frame, xRadius: bubble.radius, yRadius: bubble.radius).addClip()
        NSColor.black.withAlphaComponent(0.22).setFill()
        // At once, or it would be darker where they overlap.
        let path = NSBezierPath()
        for index in 0..<count { path.appendRect(rects[index]) }
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Glass, so not drawn here.
    func bubble(at origin: NSPoint) -> (frame: NSRect, radius: CGFloat)? {
        guard let storage = textStorage, storage.length > 0, let container = textContainers.first else { return nil }
        var range = NSRange()
        guard let decoration = storage.attribute(Decoration.key, at: 0, longestEffectiveRange: &range, in: NSRange(location: 0, length: storage.length)) as? Decoration,
              decoration.kind == .bubble else { return nil }
        var box = NSRect.null, left = CGFloat.greatestFiniteMagnitude
        enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { rect, used, _, _, _ in
            box = box.union(rect)
            left = min(left, used.minX)
        }
        guard !box.isNull else { return nil }
        let x = max(0, origin.x + left - 12 * decoration.zoom), height = box.height - decoration.above
        let frame = NSRect(x: x, y: box.minY + origin.y + decoration.above, width: origin.x + container.size.width - x, height: height)
        return (frame, min(14 * decoration.zoom, height / 2))
    }

    private func draw(_ decoration: Decoration, _ characters: NSRange, _ origin: NSPoint) {
        var box = NSRect.null
        enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: characters, actualCharacterRange: nil)) { rect, _, _, _, _ in
            box = box.union(rect)
        }
        guard !box.isNull, let container = textContainers.first else { return }
        box = NSRect(x: origin.x, y: box.minY + origin.y + decoration.above, width: container.size.width, height: box.height - decoration.above)
        switch decoration.kind {
        case .bubble: break
        case .code:
            Self.fill.setFill()
            NSBezierPath(roundedRect: box, xRadius: 8 * decoration.zoom, yRadius: 8 * decoration.zoom).fill()
        case .quote:
            NSColor.tertiaryLabelColor.setFill()
            let width = 3 * decoration.zoom
            NSBezierPath(roundedRect: NSRect(x: box.minX, y: box.minY, width: width, height: box.height), xRadius: width / 2, yRadius: width / 2).fill()
        case .rule:
            NSColor.separatorColor.setFill()
            NSRect(x: box.minX, y: box.midY, width: box.width, height: 1).fill()
        }
    }
}
