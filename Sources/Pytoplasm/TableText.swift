import AppKit
import NotebookKit
import SwiftUI

/// A table as one text view, with a view for each cell it would take seconds to open.
struct TableText: NSViewRepresentable {
    let table: HTMLTable
    let zoom: CGFloat
    let marks: FindMarks
    let finder: NotebookFinder
    let click: () -> Void

    func makeNSView(context: Context) -> TableTextView {
        let view = TableTextView()
        view.cell = context.environment.cell
        update(view)
        return view
    }

    func updateNSView(_ view: TableTextView, context: Context) {
        view.cell = context.environment.cell
        update(view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TableTextView, context: Context) -> CGSize? {
        nsView.show(table, zoom: zoom)
        return nsView.size
    }

    private func update(_ view: TableTextView) {
        view.onClick = click
        view.show(table, zoom: zoom)
        view.text.setMarks(marks)
        guard marks.current != nil else { return }
        // After layout.
        DispatchQueue.main.async { [weak view] in
            guard let view, view.window != nil, finder.claimReveal() else { return }
            view.text.revealCurrent()
        }
    }
}

final class TableTextView: NSView {
    let text = OutputTextView(usingTextLayoutManager: true)
    var cell: Cell.ID?
    var onClick: () -> Void = {} { didSet { text.onClick = onClick } }
    private(set) var size = CGSize.zero
    private var table: HTMLTable?
    private var zoom: CGFloat = 0
    /// The lines between rows and between columns.
    let grid = CAShapeLayer()
    /// Behind the names of the columns.
    let band = CALayer()
    /// Where each column ends.
    private(set) var edges: [CGFloat] = []
    /// The columns of numbers, which end at the same place. Other columns start at the same place.
    private(set) var numeric: [Bool] = []
    /// Between the text of a column and its edges, before zoom.
    static let padding: CGFloat = 12

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        text.isTable = true
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        text.isVerticallyResizable = false
        text.isHorizontallyResizable = false
        text.selectedTextAttributes = [.backgroundColor: Theme.selectionNS]
        text.setAccessibilityLabel("Table")
        addSubview(text)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    func show(_ new: HTMLTable, zoom newZoom: CGFloat) {
        guard newZoom != zoom || new != table else { return }
        table = new
        zoom = newZoom
        let regular = NSFont.monospacedDigitSystemFont(ofSize: 12 * zoom, weight: .regular)
        // The names of columns and rows are in the font of code.
        let bold = CodeFont.shared.semibold(12 * zoom)
        let padding = Self.padding * zoom
        let line = ceil(max(regular.ascender - regular.descender + regular.leading, bold.ascender - bold.descender + bold.leading))
        let row = line + 12 * zoom
        let above = ((row - line) / 2).rounded()

        // The rows at the top that only name the columns. Not all of them, or there would be nothing to name.
        var headings = new.shownRows.prefix { $0.allSatisfy(\.header) }.count
        if headings == new.shownRows.count { headings = 0 }

        let measure = [false: Ruler(regular), true: Ruler(bold)]
        var widths: [CGFloat] = []
        // Whether a column has anything under its names, and whether all of that is numbers.
        var filled: [Bool] = [], numbers: [Bool] = []
        for (index, items) in new.shownRows.enumerated() {
            for (column, item) in items.enumerated() {
                let width = measure[item.header]!.width(item.text)
                if column == widths.count {
                    widths.append(width)
                    filled.append(false)
                    numbers.append(true)
                } else {
                    widths[column] = max(widths[column], width)
                }
                guard index >= headings, !item.text.isEmpty else { continue }
                filled[column] = true
                if numbers[column], !Self.isNumber(item.text) { numbers[column] = false }
            }
        }
        numeric = zip(filled, numbers).map { $0 && $1 }
        var tabs: [NSTextTab] = []
        var x: CGFloat = 0
        edges = []
        for (index, width) in widths.enumerated() {
            let column = ceil(width) + padding * 2
            // Numbers end at the same place, so that their digits line up. Other text starts at the same place.
            tabs.append(numeric[index] ? NSTextTab(textAlignment: .right, location: x + column - padding)
                        : NSTextTab(textAlignment: .left, location: x + padding))
            x += column
            edges.append(x)
        }
        let style = NSMutableParagraphStyle()
        style.tabStops = tabs
        style.lineBreakMode = .byClipping
        style.minimumLineHeight = line
        style.maximumLineHeight = line
        // The room of a row is all under its text, and the text view starts half of it lower, so that the text is
        // in the middle. Lifting the text from its baseline instead would make the rows lower than asked for, and
        // the lines would not be where the rows are. Room before a paragraph is not given to the first one.
        style.paragraphSpacing = row - line
        let string = NSMutableAttributedString(string: new.shownText, attributes: [
            .font: regular, .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
        ])
        // Where the rows under the names start in the text.
        let all = new.shownText as NSString
        var body = 0
        for _ in 0..<headings {
            let end = all.range(of: "\n", range: NSRange(location: body, length: all.length - body))
            body = end.location == NSNotFound ? all.length : NSMaxRange(end)
        }
        string.beginEditing()
        for range in new.headers {
            string.addAttribute(.font, value: bold, range: range)
            // The names of rows are quieter than those of columns, which have the band behind them.
            if range.location >= body { string.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range) }
        }
        string.endEditing()
        size = CGSize(width: x, height: row * CGFloat(new.shownRows.count))
        text.replaceText(with: string)
        text.frame = NSRect(x: 0, y: above, width: size.width, height: size.height - above)
        layOutGrid(row: row, rows: new.shownRows.count, headings: headings)
        invalidateIntrinsicContentSize()
    }

    /// A number as a table shows one, such as `1,234.5`, `-3`, `12%` or `NaN`.
    static func isNumber(_ text: String) -> Bool {
        var text = Substring(text)
        if text.hasSuffix("%") { text = text.dropLast() }
        return Double(text.contains(",") ? text.replacingOccurrences(of: ",", with: "") : String(text)) != nil
    }

    /// As in a spreadsheet: a line under each row but the last, one after each column but the last,
    /// and a band behind the names of the columns.
    private func layOutGrid(row: CGFloat, rows: Int, headings: Int) {
        let path = CGMutablePath()
        // On the middle of a point, so that a line is one point wide and sharp.
        for index in 1..<max(rows, 1) {
            let y = (row * CGFloat(index)).rounded() - 0.5
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
        }
        for edge in edges.dropLast() {
            path.move(to: CGPoint(x: edge.rounded() - 0.5, y: 0))
            path.addLine(to: CGPoint(x: edge.rounded() - 0.5, y: size.height))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if grid.superlayer == nil {
            grid.fillColor = nil
            grid.lineWidth = 1
            layer?.addSublayer(grid)
            // Under the text.
            layer?.insertSublayer(band, at: 0)
        }
        grid.frame = CGRect(origin: .zero, size: size)
        grid.path = path
        band.frame = CGRect(x: 0, y: 0, width: size.width, height: (row * CGFloat(headings)).rounded())
        CATransaction.commit()
        colorGrid()
    }

    private func colorGrid() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            grid.strokeColor = Theme.tableLineNS.cgColor
            band.backgroundColor = Theme.tableBandNS.cgColor
            CATransaction.commit()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colorGrid()
    }

    override var intrinsicContentSize: NSSize { size }

    /// Adds up the widths of letters, which is much faster than laying text out.
    private final class Ruler {
        private let font: NSFont
        private let letters: [CGFloat]

        init(_ font: NSFont) {
            self.font = font
            letters = (0..<128).map { code in
                guard code >= 32 else { return 0 }
                return NSAttributedString(string: String(UnicodeScalar(UInt8(code))), attributes: [.font: font]).size().width
            }
        }

        func width(_ text: String) -> CGFloat {
            var sum: CGFloat = 1
            for byte in text.utf8 {
                guard byte < 128 else { return ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width) + 1 }
                sum += letters[Int(byte)]
            }
            return sum
        }
    }
}
