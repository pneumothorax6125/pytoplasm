import AppKit
import SwiftUI
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

/// The fast ways must give what the slow ways give.
@MainActor
final class ShortcutTests: XCTestCase {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ (state >> 29)
        }
    }

    private let texts = ["", "x", "a\nb", "a\n", "\n\n", "x\n\ny\n", "tab\there", "é", "日本\nx",
                         String(repeating: "word ", count: 60), String(repeating: "x", count: 300) + "\ny",
                         (0..<25).map { "line \($0)" }.joined(separator: "\n")]

    func testHeightsWithoutLayout() {
        for zoom in [0.5, 0.75, 0.93, 1, 1.25, 1.37, 2, 3] as [CGFloat] {
            for text in texts {
                for width in [300, 611.5, 900] as [CGFloat] {
                    let editor = CellTextView.make()
                    editor.string = text
                    editor.setZoom(zoom)
                    XCTAssertEqual(editor.height(forWidth: width), editor.layOut(width), accuracy: 0.01, "editor \(zoom) \(width) \(text)")
                    let output = OutputScrollView()
                    output.setZoom(zoom)
                    output.show(text)
                    XCTAssertEqual(output.height(forWidth: width), output.layOut(width), accuracy: 0.01, "output \(zoom) \(width) \(text)")
                }
            }
        }
    }

    /// Text that just fits or just does not, where rounding matters.
    func testHeightsAtTheEdge() {
        for zoom in [0.75, 1, 1.25] as [CGFloat] {
            for length in 40...80 {
                let text = String(repeating: "x", count: length)
                let editor = CellTextView.make()
                editor.string = text
                editor.setZoom(zoom)
                XCTAssertEqual(editor.height(forWidth: 480), editor.layOut(480), accuracy: 0.01, "editor \(zoom) \(length)")
                let output = OutputScrollView()
                output.setZoom(zoom)
                output.show(text)
                XCTAssertEqual(output.height(forWidth: 480), output.layOut(480), accuracy: 0.01, "output \(zoom) \(length)")
            }
        }
    }

    /// The same text in pieces of any size, whole lines taken at once or letter by letter.
    func testTerminalInAnyPieces() {
        var random = Random(state: 7)
        let parts = ["plain line\n", "é日本😀\n", "\n", "\r", "\r\n", "x", "more text", "\u{8}", "\t", "\u{1B}[31m", "\u{1B}[0m", "\u{1B}[1m", "\u{1B}[m", "\u{1B}[38m", "\u{1B}[1;32m", "\u{1B}[38;5;3m", "\u{1B}[97m", "\u{1B}[131m", "\u{1B}",
                     "\u{1B}[K", "\u{1B}[2K", "\u{1B}[1K", "100%\r", "two\nlines\n", "\u{7}"]
        func show(_ pieces: [String]) -> (String, Int, Int) {
            var buffer = TerminalBuffer()
            let shown = NSMutableString()
            // Each letter with its style.
            var styles: [String] = []
            for piece in pieces {
                let edit = buffer.feed(piece)
                shown.replaceCharacters(in: NSRange(location: edit.keep, length: shown.length - edit.keep), with: edit.runs.map(\.text).joined())
                styles = styles.prefix(edit.keep) + edit.runs.flatMap { run in Array(repeating: "\(run.color ?? -1)\(run.bold)", count: run.text.utf16.count) }
            }
            XCTAssertEqual(buffer.length, shown.length)
            return (shown as String + styles.joined(), buffer.lineCount, buffer.length)
        }
        for _ in 0..<3_000 {
            let text = (0..<Int.random(in: 1...25, using: &random)).map { _ in parts.randomElement(using: &random)! }.joined()
            let letters = show(text.unicodeScalars.map { String($0) })
            let whole = show([text])
            XCTAssertEqual(whole.0, letters.0, text.debugDescription)
            XCTAssertEqual(whole.1, letters.1, text.debugDescription)
            var pieces: [String] = [""]
            for scalar in text.unicodeScalars {
                if Int.random(in: 0..<6, using: &random) == 0 { pieces.append("") }
                pieces[pieces.count - 1].unicodeScalars.append(scalar)
            }
            let some = show(pieces)
            XCTAssertEqual(some.0, letters.0, text.debugDescription)
            XCTAssertEqual(some.1, letters.1, text.debugDescription)
        }
    }

    /// Saved again and again while it grows, the lines are those of the whole text.
    func testLinesOfGrowingOutput() {
        var random = Random(state: 3)
        for _ in 0..<200 {
            let stream = StreamText(.dict(["output_type": .string("stream"), "name": .string("stdout"), "text": .string("start")]))
            var all = "start"
            for _ in 0..<12 {
                let piece = ["a", "b\n", "\n", "\r\n", "c\nd", "é\n"].randomElement(using: &random)!
                stream.append(piece)
                all += piece
                // A return just before a line break changes nothing.
                if Bool.random(using: &random) { XCTAssertEqual(stream.json["text"], JSON.lines(all.replacing("\r\n", with: "\n"))) }
            }
            XCTAssertEqual(stream.json["text"], JSON.lines(all.replacing("\r\n", with: "\n")))
        }
    }

    private func stream() -> StreamText {
        StreamText(.dict(["output_type": .string("stream"), "name": .string("stdout"), "text": .string("")]))
    }

    private func saved(_ stream: StreamText) -> [String] { stream.json["text"]?.array?.compactMap(\.string) ?? [] }

    /// The letters a terminal shows for the text.
    private func shown(_ text: String) -> String {
        var buffer = TerminalBuffer()
        let edit = buffer.feed(text)
        return edit.runs.map(\.text).joined()
    }

    /// What is saved is what a terminal shows: text written over is gone, as JupyterLab saves it.
    func testOverwrittenTextIsSavedAsShown() {
        func saved(_ pieces: [String]) -> [String] {
            let stream = stream()
            pieces.forEach(stream.append)
            return self.saved(stream)
        }
        XCTAssertEqual(saved(["10%\r20%\r30%"]), ["30%"])
        XCTAssertEqual(saved(["10%\r", "20%\r", "30%\n", "done\n"]), ["30%\n", "done\n"])
        XCTAssertEqual(saved(["abcdef\rxy\n"]), ["xycdef\n"])
        XCTAssertEqual(saved(["ab\u{8}", "c\n"]), ["ac\n"])
        XCTAssertEqual(saved(["abcdef\r\u{1B}", "[Kxy"]), ["xy"])
        XCTAssertEqual(saved(["\u{1B}[31mred\u{1B}[0m plain\n", "é日本😀\n"]), ["\u{1B}[31mred\u{1B}[0m plain\n", "é日本😀\n"])

        // Any text, in any pieces, saved at any time, shows as the whole text does. So does what Find reads.
        // A line break at the end shows once anything follows it, even a return; the saved text need not keep that.
        func sameShown(_ saved: [String], _ all: String) -> Bool {
            let saved = shown(saved.joined()), all = shown(all)
            return saved == all || saved + "\n" == all
        }
        var random = Random(state: 11)
        let parts = ["plain line\n", "é日本😀\n", "\n", "\r", "\r\n", "x", "more text", "\u{8}", "\t", "\u{1B}[31m", "\u{1B}[0m", "\u{1B}",
                     "\u{1B}[K", "\u{1B}[2K", "\u{1B}[1K", "100%\r", "two\nlines\n", "\u{7}", "[", "1K"]
        for _ in 0..<2_000 {
            let stream = stream()
            var all = ""
            for _ in 0..<Int.random(in: 1...20, using: &random) {
                let piece = parts.randomElement(using: &random)!
                stream.append(piece)
                all += piece
                if Int.random(in: 0..<4, using: &random) == 0 { XCTAssertTrue(sameShown(self.saved(stream), all), all.debugDescription) }
            }
            XCTAssertTrue(sameShown(self.saved(stream), all), all.debugDescription)
            XCTAssertEqual(stream.shownText as String, shown(all), all.debugDescription)
        }
    }

    /// Very long output keeps its start and its end, and says how much is left out between.
    /// What is saved and what Find reads agree, and what came in is not kept twice.
    func testLongOutputKeepsStartAndEnd() throws {
        let stream = stream()
        for n in 0..<30_000 { stream.append("line \(n)\n") }
        let lines = saved(stream)
        XCTAssertLessThan(lines.count, 20_001)
        XCTAssertEqual(lines.first, "line 0\n")
        XCTAssertEqual(lines.last, "line 29999\n")
        let marker = try XCTUnwrap(lines.firstIndex { $0.contains("lines not kept") })
        let left = try XCTUnwrap(Int(lines[marker].filter(\.isNumber)))
        XCTAssertEqual(lines[..<marker], ArraySlice((0..<marker).map { "line \($0)\n" }))
        XCTAssertEqual(lines[(marker + 1)...], ArraySlice(((marker + left)..<30_000).map { "line \($0)\n" }))
        XCTAssertEqual(stream.shownText as String + "\n", lines.joined())
        XCTAssertLessThan(stream.chunks.count, 10)

        // One very long line.
        let long = self.stream()
        for _ in 0..<300 { long.append(String(repeating: "x", count: 10_000)) }
        long.append("\nend\n")
        let both = saved(long)
        XCTAssertEqual(both.count, 2)
        XCTAssertEqual(both.last, "end\n")
        XCTAssertLessThan(both[0].utf8.count, 100_000)
        XCTAssertTrue(both[0].hasPrefix("xxxxxxxxxx") && both[0].hasSuffix("xxxxxxxxxx\n"), String(both[0].prefix(100)))
        let cut = try XCTUnwrap(both[0].firstMatch(of: #/… (\d+) characters not kept …/#))
        XCTAssertEqual(try XCTUnwrap(Int(cut.1)) + both[0].count(where: { $0 == "x" }), 3_000_000)
        XCTAssertEqual(long.shownText as String + "\n", both.joined())
    }

    func testJSONStrings() throws {
        for text in ["", "plain", "\"", "\\", "a\nb\tc\r\u{8}\u{C}\u{1}\u{1F}z", "é日本😀\\\"", String(repeating: "x\"", count: 100)] {
            let json = JSON.dict([text: .array([.string(text)])])
            XCTAssertEqual(try JSON.parse(json.serialized()), json)
            XCTAssertEqual(try JSONSerialization.jsonObject(with: json.serialized()) as? [String: [String]], [text: [text]])
        }
        // Short and long escapes, plain text and other text, in any mix: as Foundation reads it.
        var random = Random(state: 5)
        for _ in 0..<3_000 {
            let body = (0..<Int.random(in: 0...12, using: &random)).map { _ in
                ["a", "long text", "\\n", "\\t", "\\r", "\\b", "\\f", "\\\"", "\\\\", "\\/", "é", "😀", "\\u00e9", "\\ud83d\\ude00"].randomElement(using: &random)!
            }.joined()
            let data = Data("[\"\(body)\", 12, -1.5e3, 0]".utf8)
            let mine = try XCTUnwrap(JSON.parse(data).array)
            XCTAssertEqual(mine[0].string, try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [Any])[0] as? String, body)
            XCTAssertEqual(Array(mine[1...]), [.number("12"), .number("-1.5e3"), .number("0")])
        }
        for bad in ["\"abc", "\"a\\", "\"\\u12", "{\"a\"", "[1,", "\"\\x\"", "", "tru", "-"] {
            XCTAssertThrowsError(try JSON.parse(Data(bad.utf8)), bad)
        }
        XCTAssertEqual(try JSON.parse(Data("\"\u{FFFD}\\n\"".utf8)), .string("\u{FFFD}\n"))
        for bad in [[0xFF], [0xF0, 0x9F, 0x98], [0xC3], [0xED, 0xA0, 0x80], [0x80]] as [[UInt8]] {
            XCTAssertThrowsError(try JSON.parse(Data([0x22] + bad + [0x22])))
            XCTAssertThrowsError(try JSON.parse(Data([0x22] + bad + Array("\\n\"".utf8))))
        }
        XCTAssertEqual(JSON.lines("a\r\nb\n\nc"), .array([.string("a\r\n"), .string("b\n"), .string("\n"), .string("c")]))
    }

    /// Colored piece by piece while typing, the text looks as if it was colored at once.
    func testColorsWhileTyping() {
        var random = Random(state: 11)
        func colors(_ view: CellTextView) -> [NSColor?] {
            (0..<(view.string as NSString).length).map {
                view.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: $0, effectiveRange: nil) as? NSColor
            }
        }
        let view = CellTextView.make()
        view.string = "def f(x):\n    return 'a' # b\n"
        view.highlight()
        for step in 0..<1_500 {
            let length = (view.string as NSString).length
            let start = Int.random(in: 0...length, using: &random)
            let range = NSRange(location: start, length: min(length - start, Int.random(in: 0...2, using: &random) * Int.random(in: 0...2, using: &random)))
            let piece = ["x", "'", "\"", "#", "\n", " ", "def ", "1", "\"\"\"", "é", "", "="].randomElement(using: &random)!
            view.insertText(piece, replacementRange: range)
            view.highlight()
            let fresh = CellTextView.make()
            fresh.string = view.string
            fresh.highlight()
            XCTAssertEqual(colors(view), colors(fresh), "step \(step): \(view.string.debugDescription)")
            if colors(view) != colors(fresh) { return }
        }
    }

    func testMarkdownRules() {
        for text in ["---", "***", "___", "- - -", "**  *", "--", "-*-", "- item", "* a", "1. one", "#x", "# x #", "##  two"] {
            XCTAssertEqual(MarkdownBlock.parse(text), MarkdownBlock.parseAfresh(text))
        }
        XCTAssertEqual(MarkdownBlock.parse("---"), [.rule])
        XCTAssertEqual(MarkdownBlock.parse("- - -"), [.rule])
        XCTAssertEqual(MarkdownBlock.parse("**  *"), [.rule])
        XCTAssertEqual(MarkdownBlock.parse("--"), [.paragraph("--")])
        XCTAssertEqual(MarkdownBlock.parse("-*-"), [.paragraph("-*-")])
        XCTAssertEqual(MarkdownBlock.parse("# x #"), [.heading(1, "x")])
        XCTAssertEqual(MarkdownBlock.parse("#x"), [.paragraph("#x")])
        XCTAssertEqual(MarkdownBlock.parse("2) two"), [.item(indent: 0, marker: "2)", text: "two")])
    }

    /// Both ways of reading a table, as valid XML and as any HTML.
    func testTables() {
        let pandas = "<div>\n<style scoped>\n.dataframe { x: y }\n</style>\n<table border=\"1\" class=\"dataframe\">\n<thead>\n<tr style=\"text-align: right;\">\n<th></th>\n<th>a &amp; b</th>\n</tr>\n</thead>\n<tbody>\n<tr>\n<th>0</th>\n<td>1 &lt; 2</td>\n</tr>\n</tbody>\n</table>\n</div>"
        XCTAssertEqual(HTMLTable(pandas)?.rows.map { $0.map(\.text) }, [["", "a & b"], ["0", "1 < 2"]])
        XCTAssertEqual(HTMLTable(pandas)?.rows.map { $0.map(\.header) }, [[true, true], [true, false]])
        XCTAssertEqual(HTMLTable("<TABLE><TR><TD>x<br>y</TD><TD colspan=2>z&nbsp;</TABLE>")?.rows.count, 1)
        XCTAssertEqual(HTMLTable("<table><tr><td colspan=\"2\">x</td><td>\n y\tz </td></tr></table>")?.shownText, "\tx\t\ty z")
    }

    func testCopyingFromATable() throws {
        let view = TableTextView()
        view.show(try XCTUnwrap(HTMLTable("<table><tr><td></td><td>a</td></tr><tr><td>0</td><td>x</td></tr></table>")), zoom: 1)
        view.text.selectAll(nil)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(view.text.writeSelection(to: board, types: [.string]))
        XCTAssertEqual(board.string(forType: .string), "\ta\n0\tx")
    }

    /// In Dark Mode the lines and the band are lighter than the page, not darker, or the grid disappears into it.
    func testATableIsLightOnADarkPage() throws {
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        func brightness(_ color: NSColor) -> CGFloat {
            var out: CGFloat = 0
            dark.performAsCurrentDrawingAppearance { out = color.usingColorSpace(.sRGB)?.brightnessComponent ?? 0 }
            return out
        }
        // As when something was drawn in light first, such as a printed page, before the window is dark.
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            _ = Theme.tableLineNS.cgColor
            _ = Theme.tableBandNS.cgColor
            _ = Theme.tableLineNS.usingColorSpace(.sRGB)
        }
        XCTAssertGreaterThan(brightness(Theme.tableLineNS), 0.5, "The lines")
        XCTAssertGreaterThan(brightness(Theme.tableBandNS), 0.5, "The band")
        // As SwiftUI draws them, around a table and in a Markdown one: by the color scheme, not the drawing appearance.
        var environment = EnvironmentValues()
        environment.colorScheme = .dark
        for (name, color) in [("lines", Theme.tableLine), ("band", Color(nsColor: Theme.tableBandNS))] {
            let resolved = color.resolve(in: environment)
            XCTAssertGreaterThan(min(resolved.red, resolved.green, resolved.blue), 0.5, "The \(name) in SwiftUI")
        }

        let view = TableTextView()
        view.appearance = dark
        view.show(try XCTUnwrap(HTMLTable("<table><tr><th>a</th></tr><tr><td>1</td></tr></table>")), zoom: 1)
        for (name, color) in [("lines", view.grid.strokeColor), ("band", view.band.backgroundColor)] {
            let rgb = try XCTUnwrap(color.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB), name)
            XCTAssertGreaterThan(rgb.brightnessComponent, 0.5, "The \(name) of a table from the kernel")
        }
    }

    /// Like a spreadsheet: a line between every two rows and every two columns.
    func testATableHasLinesBetweenItsRowsAndColumns() throws {
        let view = TableTextView()
        let rows = (0..<4).map { "<tr><td>\($0)</td><td>x</td><td>y</td></tr>" }.joined()
        view.show(try XCTUnwrap(HTMLTable("<table>\(rows)</table>")), zoom: 1)
        var starts: [CGPoint] = []
        try XCTUnwrap(view.grid.path).applyWithBlock { element in
            if element.pointee.type == .moveToPoint { starts.append(element.pointee.points[0]) }
        }
        XCTAssertEqual(starts.filter { $0.x == 0 }.count, 3, "Under each row but the last")
        XCTAssertEqual(starts.filter { $0.y == 0 }.count, 2, "After each column but the last")
        for (start, edge) in zip(starts.filter { $0.y == 0 }, view.edges) {
            XCTAssertEqual(start.x, edge.rounded() - 0.5, "On the edge of its column")
        }
        XCTAssertTrue(starts.allSatisfy { $0.x < view.size.width && $0.y < view.size.height })
        XCTAssertNotNil(view.grid.strokeColor)
        XCTAssertEqual(view.band.frame.height, 0, "No names of columns, no band")
    }

    func testAMarkdownTableKnowsItsColumnsOfNumbers() {
        XCTAssertEqual(markdownNumeric([["name", "price", "note"], ["Notebook", "4.5", ""], ["Mug", "1,234.99"]]), [false, true, false])
        XCTAssertEqual(markdownNumeric([["only", "names"]]), [false, false])
    }

    /// The names of the columns have a band behind them, numbers end together and other text starts together.
    func testATableLinesItsColumnsUp() throws {
        let html = "<table><thead><tr><th></th><th>name</th><th>price</th></tr></thead><tbody>"
            + "<tr><th>0</th><td>Notebook</td><td>4.5</td></tr><tr><th>1</th><td>Coffee Mug</td><td>1,234.99</td></tr></tbody></table>"
        for zoom in [1, 1.75] as [CGFloat] {
            let view = TableTextView()
            view.show(try XCTUnwrap(HTMLTable(html)), zoom: zoom)
            XCTAssertEqual(view.numeric, [true, false, true])
            XCTAssertEqual(view.band.frame, CGRect(x: 0, y: 0, width: view.size.width, height: (view.size.height / 3).rounded()))
            XCTAssertNotNil(view.band.backgroundColor)
            let text = view.text.string as NSString
            let padding = TableTextView.padding * zoom
            for item in ["name", "Notebook", "Coffee Mug"] {
                let frame = try XCTUnwrap(view.text.frame(of: text.range(of: item)))
                XCTAssertEqual(frame.minX, view.edges[0] + padding, accuracy: 1, "\(item) at zoom \(zoom)")
            }
            for item in ["price", "4.5", "1,234.99"] {
                let frame = try XCTUnwrap(view.text.frame(of: text.range(of: item)))
                XCTAssertEqual(frame.maxX, view.edges[2] - padding, accuracy: 1, "\(item) at zoom \(zoom)")
            }
            // The names of rows are quieter than those of columns.
            let storage = try XCTUnwrap(view.text.textStorage)
            XCTAssertEqual(storage.attribute(.foregroundColor, at: text.range(of: "name").location, effectiveRange: nil) as? NSColor, .labelColor)
            XCTAssertEqual(storage.attribute(.foregroundColor, at: text.range(of: "\n\t0").location + 2, effectiveRange: nil) as? NSColor, .secondaryLabelColor)
        }
        for (text, number) in [("4.5", true), ("-3", true), ("1,234.5", true), ("12%", true), ("NaN", true), ("Desk Lamp", false), ("2024-01-05", false)] {
            XCTAssertEqual(TableTextView.isNumber(text), number, text)
        }
    }

    /// The stripes and lines are drawn by the height of a row, so the text has to be laid out by the same.
    func testTheRowsOfATableAreAsHighAsItsLines() throws {
        for zoom in [1, 1.3, 1.75] as [CGFloat] {
            let view = TableTextView()
            let rows = (0..<9).map { "<tr><td>\($0)</td><td>Parable of the Sower</td></tr>" }.joined()
            view.show(try XCTUnwrap(HTMLTable("<table>\(rows)</table>")), zoom: zoom)
            let layout = try XCTUnwrap(view.text.textLayoutManager)
            layout.ensureLayout(for: layout.documentRange)
            var tops: [CGFloat] = [], middles: [CGFloat] = []
            layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: []) { fragment in
                tops.append(fragment.layoutFragmentFrame.minY)
                if let line = fragment.textLineFragments.first {
                    middles.append(view.text.frame.minY + fragment.layoutFragmentFrame.minY + line.typographicBounds.midY)
                }
                return true
            }
            XCTAssertEqual(tops.count, 9)
            XCTAssertEqual(middles.count, 9)
            let row = view.size.height / 9
            for (index, top) in tops.enumerated() {
                XCTAssertEqual(top, row * CGFloat(index), accuracy: 0.01, "Row \(index) at zoom \(zoom)")
            }
            for (index, middle) in middles.enumerated() {
                XCTAssertEqual(middle, row * (CGFloat(index) + 0.5), accuracy: 0.6, "The text of row \(index) at zoom \(zoom)")
            }
            // And inside its column: a number at the end of it, other text at the start.
            let edge = try XCTUnwrap(view.edges.first)
            let padding = TableTextView.padding * zoom
            let text = view.text.string as NSString
            let number = try XCTUnwrap(view.text.frame(of: text.range(of: "0")))
            XCTAssertEqual(number.maxX, edge - padding, accuracy: 1, "At zoom \(zoom)")
            let words = try XCTUnwrap(view.text.frame(of: text.range(of: "Parable of the Sower")))
            XCTAssertEqual(words.minX, edge + padding, accuracy: 1, "At zoom \(zoom)")
        }
    }

    /// All cores find what one finds, in the same order.
    func testSearchingALot() throws {
        let cells = (0..<80).map { n in JSON.dict(["cell_type": .string("code"), "execution_count": .null, "id": .string("c\(n)"), "metadata": .dict([:]),
            "outputs": .array([]), "source": .string(String(repeating: "Some text é \(n)\n", count: 300) + "needle\(n % 7) NEEDLE")]) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-\(UUID()).ipynb")
        defer { try? FileManager.default.removeItem(at: url) }
        try JSON.dict(["cells": .array(cells), "metadata": .dict([:]), "nbformat": .int(4), "nbformat_minor": .int(5)]).serialized().write(to: url)
        let notebook = try Notebook(url: url, root: url.deletingLastPathComponent(), server: nil)
        notebook.finder.open()
        for query in ["needle", "É", "needle3", "absent", "text"] {
            notebook.finder.query = query
            var expected: [FindMatch] = []
            for cell in notebook.cells {
                let text = cell.source as NSString
                var from = 0
                while from < text.length {
                    let range = text.range(of: query, options: .caseInsensitive, range: NSRange(location: from, length: text.length - from))
                    if range.location == NSNotFound { break }
                    expected.append(FindMatch(place: FindPlace(cell: cell.id), range: range))
                    from = NSMaxRange(range)
                }
            }
            XCTAssertEqual(notebook.finder.matches, Array(expected.prefix(NotebookFinder.limit)), query)
            XCTAssertEqual(notebook.finder.truncated, expected.count > NotebookFinder.limit, query)
        }
    }

    /// A table is as wide as its text needs.
    func testTableIsNotCutOff() throws {
        let table = try XCTUnwrap(HTMLTable("<table><tr><th>Wide header WWW</th><td>1,234.5</td><td>日本 é</td></tr><tr><td>b</td><td>AVAVAV To</td><td>c</td></tr></table>"))
        for zoom in [0.75, 1, 2.5] as [CGFloat] {
            let view = TableTextView()
            view.show(table, zoom: zoom)
            view.frame = NSRect(origin: .zero, size: view.size)
            for item in ["Wide header WWW", "1,234.5", "日本 é", "AVAVAV To", "c"] {
                let frame = try XCTUnwrap(view.text.frame(of: (table.shownText as NSString).range(of: item)))
                // The names of columns and rows are in the font of code.
                let font = item.hasPrefix("Wide") ? CodeFont.shared.semibold(12 * zoom)
                    : NSFont.monospacedDigitSystemFont(ofSize: 12 * zoom, weight: .regular)
                let needed = NSAttributedString(string: item, attributes: [.font: font]).size().width
                XCTAssertEqual(frame.width, needed, accuracy: 2, "\(item) at \(zoom)")
                XCTAssertGreaterThanOrEqual(frame.minX, 0)
                XCTAssertLessThanOrEqual(frame.maxX, view.size.width)
            }
            let last = try XCTUnwrap(view.text.frame(of: (table.shownText as NSString).range(of: "AVAVAV")))
            XCTAssertLessThanOrEqual(last.maxY, view.size.height + 0.5)
        }
    }
}
