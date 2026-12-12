import AppKit
import CoreText
import NotebookKit

struct PrintOptions: Equatable {
    enum Content: Int { case everything, withoutOutputs, selectedCell }
    var content = Content.everything
    var numbers = true
    var header = true
    var scale: CGFloat = 1
}

/// A notebook as it was when printing began. Code that still runs does not change the pages.
@MainActor
struct PrintJob {
    enum Output {
        case text(NSAttributedString, more: Int, isError: Bool)
        case image(NSImage)
        case table(HTMLTable)
        case markdown(String)
        case math(String)
        case note(String)
    }

    struct Cell {
        let kind: NotebookKit.Cell.Kind
        let source: String
        let number: Int?
        let isSelected: Bool
        fileprivate let read: Read
        @MainActor var outputs: [Output] { read.outputs }
        /// The pictures of a Markdown cell, by how the cell names them. Those from the web are not fetched for paper.
        @MainActor var pictures: [String: NSImage] { read.pictures }
    }

    /// A cell's outputs and pictures, as they were when printing began, read for paper the first time they are printed.
    /// Those of cells left out are never read.
    @MainActor fileprivate final class Read {
        private let shown: [(shown: CellOutput.Shown, isError: Bool, stream: String?)]
        private let images: MarkdownImages?
        private let source: String
        lazy var outputs: [Output] = shown.map { PrintJob.output($0.shown, isError: $0.isError, stream: $0.stream) }
        lazy var pictures: [String: NSImage] = images.map { PrintJob.pictures(of: source, in: $0) } ?? [:]

        init(_ cell: NotebookKit.Cell, in notebook: Notebook) {
            source = cell.source
            // A stream's text as it is now, as code that still runs adds to it.
            shown = cell.kind != .code ? [] : cell.items.map { item in
                if case .stream(let stream) = item.shown { return (item.shown, item.isError, stream.text) }
                return (item.shown, item.isError, nil)
            }
            let pictured = cell.kind == .markdown && (cell.source.contains("![") || cell.source.localizedCaseInsensitiveContains("<img"))
            images = pictured ? MarkdownImages(folder: notebook.url.deletingLastPathComponent(), attachments: cell.attachments) : nil
        }
    }

    /// Reads the pictures a Markdown cell shows from its attachments and from files beside the notebook.
    @MainActor private static func pictures(of source: String, in images: MarkdownImages) -> [String: NSImage] {
        var found: [String: NSImage] = [:]
        for case .image(let source, _, let width) in MarkdownBlock.parse(source) where found[source] == nil {
            reads += 1
            let image: NSImage? = switch images.find(source) {
            case .data(let data): NSImage(data: data)
            case .file(let url): NSImage(contentsOf: url)
            case .web, .missing: nil
            }
            guard let image, image.size.width > 0 else { continue }
            // As wide as the notebook asked.
            if let width, width > 0 { image.size = CGSize(width: width, height: width * image.size.height / image.size.width) }
            found[source] = image
        }
        return found
    }

    /// Printed lines of an output. An error is most useful at its end.
    static let mostLines = 200
    static let mostErrorLines = 2000

    let name: String
    let date = Date()
    let cells: [Cell]
    var hasSelection: Bool { cells.contains(where: \.isSelected) }

    init(_ notebook: Notebook) {
        name = notebook.name
        let selected = notebook.selectedCell?.id
        cells = notebook.cells.map { cell in
            Cell(kind: cell.kind, source: cell.source, number: cell.executionCount, isSelected: cell.id == selected,
                 read: Read(cell, in: notebook))
        }
    }

    /// How many outputs and pictures were read for paper, for the tests.
    @MainActor static var reads = 0

    @MainActor fileprivate static func output(_ shown: CellOutput.Shown, isError: Bool, stream: String?) -> Output {
        reads += 1
        switch shown {
        case .stream(let live): return text(stream ?? live.text, isError: isError, most: mostLines)
        case .text(let text, let isError): return self.text(text, isError: isError, most: isError ? mostErrorLines : mostLines)
        case .image(let source, let width): return image(outputImage(Data(base64Encoded: source, options: .ignoreUnknownCharacters), width: width))
        case .svg(let source): return image(NSImage(data: Data(source.utf8)))
        case .table(let table): return .table(table)
        case .markdown(let source): return .markdown(source)
        case .latex(let latex): return .math(latex)
        case .widget(_, let text): return text.isEmpty ? .note("A widget is shown only on screen.") : self.text(text, isError: false, most: mostLines)
        // Paper runs no scripts: the text of the page is printed.
        case .html(let html):
            let shown = Self.plainText(html) ?? ""
            return shown.isEmpty ? .note("This output is shown only on screen.") : text(shown, isError: false, most: mostLines)
        case .unsupported: return .note("This output type is not supported.")
        }
    }

    /// The text that HTML shows, without its scripts and styles: a line for each block, as a browser would.
    /// Read here rather than by WebKit's importer, which is slow and needs the main thread.
    static func plainText(_ html: String) -> String? {
        let s = Array(html.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        func find(_ text: String, from: Int) -> Int? {
            let target = Array(text.unicodeScalars)
            var at = from
            while at + target.count <= s.count {
                if s[at..<at + target.count].elementsEqual(target, by: { $0.properties.lowercaseMapping == $1.properties.lowercaseMapping }) { return at }
                at += 1
            }
            return nil
        }
        while i < s.count {
            let c = s[i]
            if c == "<" {
                if s[i...].starts(with: "<!--".unicodeScalars) {
                    i = (find("-->", from: i + 4) ?? s.count - 3) + 3
                    continue
                }
                guard let close = s[i...].firstIndex(of: ">") else { break }
                let inside = String(String.UnicodeScalarView(s[(i + 1)..<close])).lowercased()
                let ending = inside.hasPrefix("/")
                let name = inside.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }
                i = close + 1
                if !ending, name == "script" || name == "style" {
                    i = find("</\(name)", from: i).map { end in (s[end...].firstIndex(of: ">") ?? s.count - 1) + 1 } ?? s.count
                } else if name == "li", !ending {
                    out.append(contentsOf: "\n• ".unicodeScalars)
                } else if blocks.contains(String(name)) {
                    out.append("\n")
                } else if ending, name == "td" || name == "th" {
                    out.append(" ")
                }
            } else if c == "&", let end = s[i..<min(s.count, i + 12)].firstIndex(of: ";") {
                let name = String(String.UnicodeScalarView(s[(i + 1)..<end]))
                let number = name.hasPrefix("#x") || name.hasPrefix("#X") ? UInt32(name.dropFirst(2), radix: 16)
                    : name.hasPrefix("#") ? UInt32(name.dropFirst()) : nil
                if let scalar = number.flatMap(Unicode.Scalar.init) ?? entities[name] {
                    out.append(scalar)
                    i = end + 1
                } else {
                    out.append(c)
                    i += 1
                }
            } else if c.properties.isWhitespace {
                // Spaces and line breaks count as one space, as in a browser.
                if out.last.map({ $0 != " " && $0 != "\n" }) ?? false { out.append(" ") }
                i += 1
            } else {
                out.append(c)
                i += 1
            }
        }
        return String(out).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Tags that begin and end a line.
    private static let blocks: Set = ["br", "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li", "dl", "dt", "dd",
                                      "tr", "table", "pre", "blockquote", "section", "article", "header", "footer", "hr"]
    private static let entities: [String: Unicode.Scalar] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
                                                             "nbsp": " ", "copy": "©", "reg": "®", "mdash": "—", "ndash": "–",
                                                             "hellip": "…", "times": "×", "middot": "·"]

    private static func image(_ image: NSImage?) -> Output {
        guard let image, image.size.width > 0, image.size.height > 0 else {
            return .note("This image could not be read.")
        }
        return .image(image)
    }

    private static func text(_ text: String, isError: Bool, most: Int) -> Output {
        // Lines do not depend on those after them, so only the printed ones are read.
        var source = text, more = 0, lines = 0
        let bytes = text.utf8
        if let end = bytes.indices.first(where: { index in
            if bytes[index] == 0x0A { lines += 1 }
            return lines == most
        }) {
            let rest = bytes[bytes.index(after: end)...]
            more = rest.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
            if let last = rest.last, last != 0x0A { more += 1 }
            source = String(text[..<end])
        }
        return .text(Theme.terminal(TerminalText.runs(source), zoom: PrintLayout.scale), more: more, isError: isError)
    }
}

/// Divides a notebook into pages.
@MainActor
struct PrintLayout {
    /// Code on paper is 10 points, and 13 on screen without zoom. Everything else follows.
    static let scale: CGFloat = 10 / 13

    /// Something that is never divided. Drawn with its top left corner at a point.
    struct Row {
        var height: CGFloat
        let draw: (CGPoint) -> Void
    }

    enum Box { case none, border, error, quote }

    struct Block {
        var rows: [Row]
        var box = Box.none
        var before: CGFloat = 6
        /// Not the last thing on a page, if what follows can be started there.
        var keepsNext = false
        /// How many of the first rows come again on every page.
        var headings = 0
        var label: String?
        /// Starts here.
        var x: CGFloat = 0
        /// Starts a page, as the answers after a page of problems do.
        var newPage = false

        var padding: CGFloat { box == .border || box == .error ? 5 : 0 }
        var height: CGFloat { rows.reduce(2 * padding) { $0 + $1.height } }
    }

    struct Page { var drawings: [() -> Void] = [] }

    let size: CGSize
    private(set) var pages: [Page] = []
    private let left: CGFloat
    private var width: CGFloat { size.width - left }

    init(_ job: PrintJob, options: PrintOptions, size: CGSize) {
        self.size = size
        left = options.numbers ? 30 : 0
        paginate(blocks(job, options))
    }

    // MARK: Pages

    /// Blocks up to this high stay whole.
    private var whole: CGFloat { size.height * 0.4 }

    /// The room a block needs to be started on a page, with what it must not be parted from.
    private func need(_ blocks: [Block], _ index: Int) -> CGFloat {
        var need: CGFloat = 0, index = index
        while true {
            let block = blocks[index]
            guard block.height <= whole || block.rows.count == 1 else {
                return need + block.rows.prefix(block.headings + 2).reduce(2 * block.padding) { $0 + $1.height }
            }
            need += block.height
            index += 1
            guard block.keepsNext, index < blocks.count else { return need }
            need += blocks[index].before
        }
    }

    private mutating func paginate(_ blocks: [Block]) {
        pages = [Page()]
        var y: CGFloat = 0
        func alone(_ block: Block) -> CGFloat { need([block], 0) }
        for (index, block) in blocks.enumerated() where !block.rows.isEmpty {
            if y > 0, block.newPage {
                pages.append(Page())
                y = 0
            } else if y > 0 {
                var need = need(blocks, index)
                // It cannot all be on one page.
                if need > size.height { need = alone(block) }
                y += block.before
                if y + need > size.height { pages.append(Page()); y = 0 }
            }
            place(block, &y)
        }
    }

    private mutating func place(_ block: Block, _ y: inout CGFloat) {
        let padding = block.padding
        var next = 0
        while next < block.rows.count {
            var rows: [Row] = []
            var height = 2 * padding
            func add(_ row: Row) { rows.append(row); height += row.height }
            if next > 0 {
                let headings = Array(block.rows.prefix(block.headings))
                if headings.reduce(0, { $0 + $1.height }) < size.height / 3 { headings.forEach(add) }
            }
            let repeated = rows.count
            while next + rows.count - repeated < block.rows.count {
                let row = block.rows[next + rows.count - repeated]
                guard y + height + row.height <= size.height + 0.01 else { break }
                add(row)
            }
            var count = rows.count - repeated
            let onlyHeadings = next == 0 && count > 0 && count <= block.headings && count < block.rows.count
            if count == 0 || onlyHeadings {
                guard y == 0 else {
                    pages.append(Page())
                    y = 0
                    continue
                }
                // Higher than a page, so made smaller rather than cut.
                add(Self.shrunk(block.rows[next + count], to: size.height - height))
                count += 1
            } else if block.rows.count - next - count == 1, count > 3 {
                // No single line on the next page.
                height -= rows.removeLast().height
                count -= 1
            }
            draw(rows, of: block, y, height, first: next == 0)
            next += count
            y += height
            if next < block.rows.count { pages.append(Page()); y = 0 }
        }
    }

    private static func shrunk(_ row: Row, to height: CGFloat) -> Row {
        let height = max(height, 1), scale = height / row.height
        return Row(height: height) { point in
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            context.translateBy(x: point.x, y: point.y)
            context.scaleBy(x: scale, y: scale)
            row.draw(.zero)
            context.restoreGState()
        }
    }

    private mutating func draw(_ rows: [Row], of block: Block, _ top: CGFloat, _ height: CGFloat, first: Bool) {
        let frame = CGRect(x: left + block.x, y: top, width: width - block.x, height: height)
        let inset: CGFloat = switch block.box { case .border, .error: 7; case .quote: 10; case .none: 0 }
        let label = first && left > 0 ? block.label : nil
        let labelRight = left - 6, padding = block.padding
        let line = label.map { CTLineCreateWithAttributedString(Self.plain($0, CodeFont.shared.fonts(8).regular, Self.gray)) }
        let labelTop = top + padding + 1.5
        pages[pages.count - 1].drawings.append {
            switch block.box {
            case .none: break
            case .border, .error:
                (block.box == .error ? Self.red : Self.rule).setStroke()
                let path = NSBezierPath(roundedRect: frame.insetBy(dx: 0.25, dy: 0.25), xRadius: 4, yRadius: 4)
                path.lineWidth = 0.5
                path.stroke()
            case .quote:
                Self.rule.setFill()
                NSRect(x: frame.minX, y: frame.minY, width: 2, height: frame.height).fill()
            }
            var y = frame.minY + padding
            for row in rows {
                row.draw(CGPoint(x: frame.minX + inset, y: y))
                y += row.height
            }
            if let line {
                let size = Self.measure(line)
                // A long number is made narrower, not cut.
                Self.draw(line, at: CGPoint(x: max(0, labelRight - size.width), y: labelTop + size.ascent), fitting: labelRight)
            }
        }
    }

    // MARK: Blocks

    /// A cell headed Answers or Solutions, alone.
    static func startsAnswers(_ markdown: String) -> Bool {
        guard case .heading(_, let text) = MarkdownBlock.parse(markdown).first else { return false }
        let title = MarkdownBlock.plain(text).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)).lowercased()
        return ["answers", "solutions", "answer key", "worked solutions"].contains(title)
    }

    private func blocks(_ job: PrintJob, _ options: PrintOptions) -> [Block] {
        var out: [Block] = []
        for cell in job.cells where options.content != .selectedCell || cell.isSelected {
            var blocks: [Block] = []
            let source = cell.source.replacingOccurrences(of: "\r\n", with: "\n")
            let isBlank = source.allSatisfy(\.isWhitespace)
            if cell.kind == .markdown {
                if !isBlank { blocks = markdown(source, width, pictures: cell.pictures) }
                if !blocks.isEmpty, Self.startsAnswers(source) { blocks[0].newPage = true }
            } else {
                if !isBlank {
                    var block = Block(rows: code(source, python: cell.kind == .code, width - 14), box: .border)
                    block.label = cell.number.map { "\($0)" }
                    blocks.append(block)
                }
                if options.content != .withoutOutputs { blocks += cell.outputs.flatMap(self.output) }
                // Code stays with the start of its output, and a short cell stays whole.
                let total = blocks.reduce(0) { $0 + $1.before + $1.height }
                for index in blocks.indices.dropLast() where (index == 0 && !isBlank) || total <= whole { blocks[index].keepsNext = true }
            }
            if !blocks.isEmpty { blocks[0].before = 12 }
            out += blocks
        }
        return out
    }

    private func code(_ source: String, python: Bool, language: String = "", _ width: CGFloat) -> [Row] {
        var text = Self.expandingTabs(source, 4)
        while text.last?.isNewline == true { text.removeLast() }
        let font = CodeFont.shared.fonts(10).regular
        let out = NSMutableAttributedString(attributedString: Self.plain(text, font, Theme.text))
        if python { for (range, token) in CodeHighlighter.tokens(text, language: language) { out.addAttribute(.foregroundColor, value: Theme.color(token), range: range) } }
        return Self.lines(out, width: width, font: font)
    }

    private func note(_ text: String) -> Block {
        let font = NSFont.systemFont(ofSize: 9)
        return Block(rows: Self.lines(Self.plain(text, font, Self.gray), width: width, font: font), before: 4)
    }

    private func output(_ output: PrintJob.Output) -> [Block] {
        switch output {
        case .text(let text, let more, let isError):
            let font = CodeFont.shared.fonts(10).regular
            var rows = Self.lines(Self.expandingTabs(text), width: width - 14, font: font, most: isError ? PrintJob.mostErrorLines : PrintJob.mostLines)
            let cut = rows.cut
            if cut || more > 0 {
                let small = NSFont.systemFont(ofSize: 9)
                // Long lines take several printed ones, so then only what surely follows is told.
                let message = cut || more == 0 ? "… The rest is not printed." : "… \(more.formatted()) more \(more == 1 ? "line" : "lines")"
                rows.rows += Self.lines(Self.plain(message, small, Self.gray), width: width - 14, font: small)
            }
            // A margin as wide as the box's, so that output lines up with code.
            return rows.rows.isEmpty ? [] : [isError ? Block(rows: rows.rows, box: .error) : Block(rows: rows.rows, x: 7)]
        case .image(let image):
            var size = CGSize(width: image.size.width * Self.scale, height: image.size.height * Self.scale)
            let fit = min(1, width / size.width, (self.size.height - 1) / size.height)
            size = CGSize(width: size.width * fit, height: size.height * fit)
            return [Block(rows: [Row(height: size.height) { point in
                image.draw(in: CGRect(origin: point, size: size), from: .zero, operation: .sourceOver, fraction: 1,
                           respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            }])]
        case .table(let table): return self.table(table)
        case .markdown(let source): return markdown(source, width)
        case .math(let latex): return [mathBlock(latex)]
        case .note(let text): return [note(text)]
        }
    }

    // MARK: Tables

    private func table(_ table: HTMLTable) -> [Block] {
        let rows = Array(table.shownRows)
        let columns = rows.map(\.count).max() ?? 0
        guard columns > 0 else { return [] }
        let padding: CGFloat = 5
        func line(_ item: HTMLTable.Item, _ size: CGFloat) -> CTLine {
            let text = String(item.text.map { $0.isNewline || $0 == "\t" ? " " : $0 })
            return CTLineCreateWithAttributedString(Self.plain(text, item.header ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size), .black))
        }
        func widths(_ size: CGFloat) -> [CGFloat] {
            var widths = [CGFloat](repeating: 0, count: columns)
            for row in rows {
                for (column, item) in row.enumerated() { widths[column] = max(widths[column], Self.measure(line(item, size)).width + 2 * padding) }
            }
            return widths
        }
        var size: CGFloat = 9
        var sizes = widths(size)
        var shown = columns
        let total = sizes.reduce(0, +)
        if total > width {
            size = max(4.5, size * (width / total) * 0.98)
            sizes = widths(size)
            // The padding does not shrink with the text.
            while size > 4.5, sizes.reduce(0, +) > width { size = max(4.5, size - 0.25); sizes = widths(size) }
            while shown > 1, sizes.prefix(shown).reduce(0, +) > width { shown -= 1 }
        }
        let height = ceil(size * 1.25) + 5
        // A single column can be wider than the page.
        let fit = min(1, width / max(1, sizes.prefix(shown).reduce(0, +)))
        let lineWidth = min(width, sizes.prefix(shown).reduce(0, +))
        let numeric = (0..<shown).map { column in
            rows.allSatisfy { column >= $0.count || $0[column].header || $0[column].text.isEmpty || Double($0[column].text.replacingOccurrences(of: ",", with: "")) != nil || $0[column].text == "NaN" }
        }
        let built = rows.enumerated().map { index, row in
            let lines = row.prefix(shown).map { line($0, size) }
            return Row(height: height) { point in
                var x = point.x
                for (column, line) in lines.enumerated() {
                    let measure = Self.measure(line)
                    let room = sizes[column] * fit
                    let start = numeric[column] ? max(x + padding * fit, x + room - padding - measure.width) : x + padding * fit
                    Self.draw(line, at: CGPoint(x: start, y: point.y + (height + measure.ascent - measure.descent) / 2), fitting: max(1, room - 2 * padding * fit))
                    x += room
                }
                Self.rule.setFill()
                NSRect(x: point.x, y: point.y + height - 0.5, width: lineWidth, height: 0.5).fill()
            }
        }
        let headings = rows.prefix { $0.allSatisfy(\.header) }.count
        var blocks = [Block(rows: built, headings: headings == rows.count ? 0 : headings, x: 0)]
        var missing: [String] = []
        if table.rows.count > rows.count {
            let more = table.rows.count - rows.count
            missing.append("… \(more.formatted()) more \(more == 1 ? "row" : "rows")")
        }
        if shown < columns {
            missing.append("\(columns - shown) \(columns - shown == 1 ? "column" : "columns") on the right did not fit and \(columns - shown == 1 ? "is" : "are") not printed.")
        }
        if !missing.isEmpty {
            blocks[0].keepsNext = true
            blocks.append(note(missing.joined(separator: ". ")))
        }
        return blocks
    }

    private func markdownTable(_ rows: [[String]], _ width: CGFloat) -> Block {
        let columns = rows.map(\.count).max() ?? 0
        let gap: CGFloat = 12, font = NSFont.systemFont(ofSize: 10)
        let cells = rows.enumerated().map { index, row in row.map { Self.inline($0, size: 10, bold: index == 0) } }
        var natural = [CGFloat](repeating: 10, count: columns)
        for row in cells {
            for (column, text) in row.enumerated() { natural[column] = max(natural[column], ceil(text.size().width) + 2) }
        }
        // Narrow columns keep their width, and the others share the rest.
        let room = max(CGFloat(columns) * 8, width - gap * CGFloat(max(0, columns - 1)))
        var widths = natural
        if natural.reduce(0, +) > room {
            var left = room
            for (place, column) in natural.indices.sorted(by: { natural[$0] < natural[$1] }).enumerated() {
                widths[column] = min(natural[column], left / CGFloat(columns - place))
                left -= widths[column]
            }
        }
        let lineWidth = widths.reduce(0, +) + gap * CGFloat(max(0, columns - 1))
        let built = cells.enumerated().map { index, row in
            let lines = row.enumerated().map { Self.lines($1, width: widths[$0], font: font) }
            let height = (lines.map { $0.reduce(0) { $0 + $1.height } }.max() ?? 0) + 6
            return Row(height: height) { point in
                var x = point.x
                for (column, rows) in lines.enumerated() {
                    var y = point.y + 3
                    for row in rows { row.draw(CGPoint(x: x, y: y)); y += row.height }
                    x += widths[column] + gap
                }
                (index == 0 ? Self.gray : Self.rule).setFill()
                NSRect(x: point.x, y: point.y + height - 0.5, width: lineWidth, height: 0.5).fill()
            }
        }
        return Block(rows: built, headings: rows.count > 1 ? 1 : 0)
    }

    // MARK: Markdown

    /// Display math, centered.
    private func mathBlock(_ latex: String) -> Block {
        guard let drawn = MathRenderer.draw(latex, size: 15 * Self.scale, display: true) else {
            return Block(rows: Self.lines(Self.plain(latex, CodeFont.shared.fonts(10).regular, Self.red), width: width, font: CodeFont.shared.fonts(10).regular))
        }
        let image = MathRenderer.tinted(drawn.image, .black)
        let fit = min(1, width / image.size.width)
        let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
        return Block(rows: [Row(height: size.height + 6) { [width] point in
            image.draw(in: CGRect(origin: CGPoint(x: point.x + (width - size.width) / 2, y: point.y + 3), size: size),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }])
    }

    /// A picture, no wider than the page and no taller than one.
    private func picture(_ image: NSImage, _ width: CGFloat) -> Block {
        var size = CGSize(width: image.size.width * Self.scale, height: image.size.height * Self.scale)
        let fit = min(1, width / size.width, (self.size.height - 1) / size.height)
        size = CGSize(width: size.width * fit, height: size.height * fit)
        return Block(rows: [Row(height: size.height) { point in
            image.draw(in: CGRect(origin: point, size: size), from: .zero, operation: .sourceOver, fraction: 1,
                       respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        }])
    }

    private func markdown(_ source: String, _ width: CGFloat, pictures: [String: NSImage] = [:]) -> [Block] {
        let sizes: [CGFloat] = [20, 16, 13, 11.5, 11, 10]
        let body: CGFloat = 14 * Self.scale
        let font = NSFont.systemFont(ofSize: body)
        return MarkdownBlock.parse(source).map { block in
            switch block {
            case .heading(let level, let text):
                let size = sizes[min(max(level, 1), 6) - 1], font = NSFont.boldSystemFont(ofSize: size)
                return Block(rows: Self.lines(Self.inline(text, size: size, bold: true), width: width, font: font),
                             before: level < 3 ? 12 : 8, keepsNext: true)
            case .paragraph(let text):
                return Block(rows: Self.lines(Self.inline(text, size: body), width: width, font: font, spacing: 2))
            case .item(let indent, let marker, let text):
                let x = CGFloat(min(indent, 8)) * 15 + 18
                var rows = Self.lines(Self.inline(text, size: body), width: max(60, width - x), font: font, spacing: 2)
                let mark = CTLineCreateWithAttributedString(Self.plain(marker, font, Self.gray))
                if let first = rows.first {
                    rows[0] = Row(height: first.height) { point in
                        let size = Self.measure(mark)
                        Self.draw(mark, at: CGPoint(x: point.x - 5 - size.width, y: point.y + font.ascender), fitting: nil)
                        first.draw(point)
                    }
                }
                return Block(rows: rows, before: 3, x: x)
            case .quote(let text):
                return Block(rows: Self.lines(Self.inline(text, size: body, color: Self.gray), width: width - 10, font: font, spacing: 2), box: .quote)
            case .code(let text, let language):
                return Block(rows: code(text, python: true, language: language, width - 14), box: .border)
            case .table(let rows): return markdownTable(rows, width)
            case .math(let latex): return mathBlock(latex)
            // One that could not be read, or is on the web, is named.
            case .image(let source, let alt, _):
                if let image = pictures[source] { return picture(image, width) }
                return note(alt.isEmpty ? "[Picture]" : "[Picture: \(alt)]")
            case .rule:
                return Block(rows: [Row(height: 5) { point in
                    Self.rule.setFill()
                    NSRect(x: point.x, y: point.y + 2, width: width, height: 0.5).fill()
                }])
            }
        }
    }

    // MARK: Text

    static let gray = NSColor(srgbRed: 0.4, green: 0.4, blue: 0.42, alpha: 1)
    static let rule = NSColor(srgbRed: 0.75, green: 0.75, blue: 0.77, alpha: 1)
    static let red = NSColor(srgbRed: 0.85, green: 0.35, blue: 0.3, alpha: 1)
    private static let strike = NSAttributedString.Key("PytoplasmPrintStrike")

    static func plain(_ text: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    }

    private static func inline(_ source: String, size: CGFloat, bold: Bool = false, color: NSColor = .black) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for piece in MarkdownBlock.pieces(source) {
            switch piece {
            case .text(let text): out.append(runs(text, size: size, bold: bold, color: color))
            // Lines are set by Core Text, which draws no pictures, so math in a line is printed as written.
            case .math(let latex):
                out.append(plain(latex, NSFontManager.shared.convert(.systemFont(ofSize: size), toHaveTrait: .italicFontMask), color))
            }
        }
        return out
    }

    private static func runs(_ text: AttributedString, size: CGFloat, bold: Bool, color: NSColor) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            let heavy = bold || intent.contains(.stronglyEmphasized)
            var font: NSFont
            if intent.contains(.code) {
                let fonts = CodeFont.shared.fonts(size)
                font = heavy ? fonts.bold : fonts.regular
            } else {
                font = heavy ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
            }
            if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if intent.contains(.strikethrough) { attributes[strike] = true }
            if run.link != nil { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            out.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
        }
        return out
    }

    private static func expandingTabs(_ text: String, _ interval: Int) -> String {
        guard text.contains("\t") else { return text }
        var out = "", column = 0
        for character in text {
            if character == "\t" {
                let count = interval - column % interval
                out += String(repeating: " ", count: count)
                column += count
            } else {
                out.append(character)
                column = character.isNewline ? 0 : column + 1
            }
        }
        return out
    }

    /// With its colors.
    private static func expandingTabs(_ text: NSAttributedString) -> NSAttributedString {
        guard text.string.contains("\t") else { return text }
        let out = NSMutableAttributedString(attributedString: text)
        var column = 0, shift = 0
        for (index, unit) in text.string.utf16.enumerated() {
            if unit == 9 {
                let count = 8 - column % 8
                out.replaceCharacters(in: NSRange(location: index + shift, length: 1), with: String(repeating: " ", count: count))
                shift += count - 1
                column += count
            } else { column = unit == 10 ? 0 : column + 1 }
        }
        return out
    }

    /// Core Text takes colors that do not depend on dark mode.
    private static func fixed(_ text: NSAttributedString) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: text)
        let all = NSRange(location: 0, length: out.length)
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            text.enumerateAttribute(.foregroundColor, in: all) { value, range, _ in
                guard let color = value as? NSColor else { return }
                out.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String), value: color.cgColor, range: range)
            }
        }
        out.removeAttribute(.foregroundColor, range: all)
        return out
    }

    static func lines(_ text: NSAttributedString, width: CGFloat, font: NSFont, spacing: CGFloat = 1) -> [Row] {
        lines(text, width: width, font: font, spacing: spacing, most: .max).rows
    }

    private static func lines(_ text: NSAttributedString, width: CGFloat, font: NSFont, spacing: CGFloat = 1, most: Int) -> (rows: [Row], cut: Bool) {
        let text = fixed(text), string = text.string as NSString
        let base = ceil(font.ascender - font.descender + font.leading) + spacing
        let width = max(width, 20)
        var rows: [Row] = []
        var start = 0
        guard string.length > 0 else { return ([], false) }
        while start <= string.length {
            let found = string.range(of: "\n", range: NSRange(location: start, length: string.length - start))
            let end = found.location == NSNotFound ? string.length : found.location
            if start == end {
                if rows.count == most { return (rows, true) }
                rows.append(Row(height: base) { _ in })
            } else {
                let paragraph = text.attributedSubstring(from: NSRange(location: start, length: end - start))
                let typesetter = CTTypesetterCreateWithAttributedString(paragraph)
                var place = 0
                while place < paragraph.length {
                    if rows.count == most { return (rows, true) }
                    let count = max(1, CTTypesetterSuggestLineBreak(typesetter, place, width))
                    let line = CTTypesetterCreateLine(typesetter, CFRange(location: place, length: count))
                    place += count
                    let size = measure(line)
                    let ascent = max(size.ascent, font.ascender)
                    rows.append(Row(height: max(base, ceil(ascent + size.descent) + spacing)) { point in
                        draw(line, at: CGPoint(x: point.x, y: point.y + ascent), fitting: nil)
                    })
                }
            }
            start = end + 1
        }
        return (rows, false)
    }

    static func measure(_ line: CTLine) -> (width: CGFloat, ascent: CGFloat, descent: CGFloat) {
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        return (CGFloat(width), ascent, descent)
    }

    /// The point is on the baseline, in flipped coordinates. Made narrower to fit.
    static func draw(_ line: CTLine, at point: CGPoint, fitting room: CGFloat?) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let width = measure(line).width
        let narrow = room.map { width > $0 && width > 0 ? $0 / width : 1 } ?? 1
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        context.scaleBy(x: narrow, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            guard (CTRunGetAttributes(run) as NSDictionary)[strike.rawValue] != nil else { continue }
            var position = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
            let length = CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil)
            context.setFillColor(.black)
            context.fill(CGRect(x: position.x, y: 3, width: length, height: 0.6))
        }
        context.restoreGState()
    }
}
