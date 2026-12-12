import AppKit
import PDFKit
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

/// The real print operation, into a PDF. Without its sheet.
@MainActor
final class PrintTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func code(_ source: String, _ outputs: [[String: Any]] = [], count: Int? = 1) -> [String: Any] {
        ["cell_type": "code", "metadata": [:], "source": source, "outputs": outputs, "execution_count": count as Any? ?? NSNull()]
    }
    private func text(_ source: String) -> [String: Any] { ["cell_type": "markdown", "metadata": [:], "source": source] }
    private func stream(_ text: String) -> [String: Any] { ["output_type": "stream", "name": "stdout", "text": text] }
    private func data(_ type: String, _ value: String) -> [String: Any] {
        ["output_type": "display_data", "metadata": [:], "data": [type: value]]
    }

    private func notebook(_ cells: [[String: Any]], name: String = "Sample") throws -> Notebook {
        let url = folder.appendingPathComponent(name + ".ipynb")
        let json: [String: Any] = ["cells": cells, "metadata": [:], "nbformat": 4, "nbformat_minor": 4]
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        return try Notebook(url: url, root: folder, server: nil)
    }

    private func pdf(_ notebook: Notebook, _ options: PrintOptions = PrintOptions(), landscape: Bool = false, scale: CGFloat = 1,
                     name: String = "out") throws -> PDFDocument {
        let info = NSPrintInfo()
        info.paperSize = CGSize(width: 595, height: 842)
        info.orientation = landscape ? .landscape : .portrait
        info.scalingFactor = scale
        info.jobDisposition = .save
        let keep = ProcessInfo.processInfo.environment["PYTOPLASM_PRINT_FOLDER"].map { URL(fileURLWithPath: $0) } ?? folder!
        let url = keep.appendingPathComponent(name + ".pdf")
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        let operation = Printing.operation(PrintJob(notebook), info: info, options: options)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        XCTAssertTrue(operation.run())
        return try XCTUnwrap(PDFDocument(url: url))
    }

    private func pages(_ pdf: PDFDocument) -> [String] { (0..<pdf.pageCount).map { pdf.page(at: $0)?.string ?? "" } }

    private func png(_ width: Int, _ height: Int) -> String {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGradient(starting: .systemOrange, ending: .systemBlue)!.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 90)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!.base64EncodedString()
    }

    private func table(rows: Int, columns: Int) -> String {
        "<table><thead><tr><th></th>" + (0..<columns).map { "<th>column\($0)x</th>" }.joined() + "</tr></thead><tbody>"
            + (0..<rows).map { row in "<tr><th>\(row)</th>" + (0..<columns).map { "<td>\(row * $0).25</td>" }.joined() + "</tr>" }.joined()
            + "</tbody></table>"
    }

    private var sample: [[String: Any]] {
        [
            text("# Dictionaries\n\nSome **bold**, *italic*, ~~struck~~, `inline_code()` and a [link](https://example.com).\n\n- first\n  - nested\n1. numbered\n\n> A quote.\n\n| Name | Meaning |\n|---|---|\n| a | " + String(repeating: "long words ", count: 30) + "|\n| b | short |\n\n---\n\n```\nx = 1\n```"),
            code("def greet(name):\n\treturn f\"Hello, {name}! ğüşİ 日本 🙂\"  # " + String(repeating: "wide ", count: 40) + "\n\nprint(greet(1))",
                 [stream("plain \u{1B}[31mred\u{1B}[0m \u{1B}[1mbold\u{1B}[0m\na\tb\n")], count: 12),
            code("boom", [["output_type": "error", "ename": "NameError", "evalue": "x", "traceback": ["\u{1B}[31mNameError\u{1B}[39m: name 'boom' is not defined"]]]),
            code("plot", [data("image/png", png(640, 420)), data("image/svg+xml", "<svg xmlns='http://www.w3.org/2000/svg' width='100' height='60'><circle cx='30' cy='30' r='25' fill='red'/></svg>"),
                          data("image/png", "broken"), data("application/x-unknown", "x")]),
            code("df", [data("text/html", table(rows: 60, columns: 4))]),
            code("wide", [data("text/html", table(rows: 3, columns: 30))]),
            code((0..<90).map { "line_\($0) = \($0)" }.joined(separator: "\n")),
        ]
    }

    /// A printed problem sheet does not show its answers under the last problem.
    func testPrintsThePicturesOfMarkdown() throws {
        let picture = try XCTUnwrap(Data(base64Encoded: png(40, 20)))
        try picture.write(to: folder.appendingPathComponent("plot.png"))
        var attached = text("Kept in the cell: ![inside](attachment:in.png)")
        attached["attachments"] = ["in.png": ["image/png": png(30, 30)]]
        let nb = try notebook([
            text("Before\n\n![plot](plot.png)\n\n<img src=\"plot.png\" width=\"200\">\n\n![gone](missing.png)\n\nAfter"), attached,
        ], name: "pictures")
        let job = PrintJob(nb)
        XCTAssertEqual(job.cells[0].pictures.keys.sorted(), ["plot.png"])
        XCTAssertEqual(job.cells[1].pictures.keys.sorted(), ["attachment:in.png"])
        let all = pages(try pdf(nb, name: "pictures")).joined(separator: "\n")
        // What could be read is drawn, so only the one that is missing is named.
        XCTAssertTrue(all.contains("[Picture: gone]"), all)
        XCTAssertFalse(all.contains("[Picture: plot]"), all)
        XCTAssertFalse(all.contains("[Picture: inside]"), all)
        XCTAssertTrue(all.contains("Before") && all.contains("After"))
    }

    func testAnswersStartOnANewPage() throws {
        let pdf = try pdf(notebook([
            text("# Practice: Derivatives\n\n**Problem 1.** Find $\\frac{d}{dx} x^2$."),
            text("**Problem 2.** Find $\\frac{d}{dx} e^x$."),
            text("## Answers\n\n**1.** $2x$"),
            text("**2.** $e^x$"),
        ]), name: "answers")
        let pages = pages(pdf)
        XCTAssertEqual(pages.count, 2, "\(pages)")
        XCTAssertTrue(pages[0].contains("Problem 2") && !pages[0].contains("Answers"), pages[0])
        XCTAssertTrue(pages.last?.contains("Answers") == true)
        // Only a heading that is just that.
        XCTAssertEqual(self.pages(try self.pdf(notebook([text("# A"), text("## Answers to the quiz are below")]), name: "plain")).count, 1)
    }

    func testEverythingIsThere() throws {
        let pdf = try pdf(notebook(sample), name: "sample")
        let pages = pages(pdf), all = pages.joined(separator: "\n")
        for part in ["Dictionaries", "inline_code()", "nested", "A quote.", "ğüşİ", "日本", "red", "NameError", "This image could not be read.",
                     "This output type is not supported.", "line_0 = 0", "line_89 = 89", "did not fit and are not printed", "Page 1 of \(pages.count)"] {
            XCTAssertTrue(all.contains(part), part)
        }
        XCTAssertTrue(pages.allSatisfy { $0.contains("Sample") && $0.contains("of \(pages.count)") })
        for number in 0..<90 { XCTAssertEqual(all.components(separatedBy: "line_\(number) = \(number)\n").count, 2, "\(number)") }
        // Names of columns come again on the next page.
        XCTAssertGreaterThanOrEqual(pages.filter { $0.contains("column0x") && $0.contains("column3x") }.count, 2)
    }

    func testOptions() throws {
        let notebook = try notebook([code("first = 1", [stream("shown\n")], count: 77), code("second = 2")])
        let plain = pages(try pdf(notebook, PrintOptions(content: .withoutOutputs, numbers: false, header: false))).joined()
        XCTAssertTrue(plain.contains("first"))
        for part in ["shown", "77", "Sample", "Page"] { XCTAssertFalse(plain.contains(part), part) }
        notebook.selection = notebook.cells[1].id
        let one = pages(try pdf(notebook, PrintOptions(content: .selectedCell))).joined()
        XCTAssertTrue(one.contains("second"))
        XCTAssertFalse(one.contains("first"))
    }

    func testLongOutputIsCut() throws {
        let all = pages(try pdf(notebook([code("x", [stream((0..<1440).map { "row\($0)\n" }.joined())])]))).joined(separator: "\n")
        XCTAssertTrue(all.contains("row199\n"))
        XCTAssertFalse(all.contains("row200\n"))
        XCTAssertTrue(all.contains("… \(1240.formatted()) more lines"), all.suffix(200).description)
        let whole = pages(try pdf(notebook([code("x", [stream((0..<200).map { "row\($0)\n" }.joined())])], name: "B"))).joined()
        XCTAssertFalse(whole.contains("more line"))
        let long = pages(try pdf(notebook([code("x", [stream(String(repeating: "abc ", count: 60000))])], name: "C"))).joined()
        XCTAssertTrue(long.contains("The rest is not printed"))
    }

    func testBreaks() throws {
        // Every position on the page comes up.
        for count in 1..<60 {
            let source = (0..<count).map { "a\($0)" }.joined(separator: "\n")
            let notebook = try notebook([code(source), text("## Title"), code("near = 1\nfar = 2", [stream("result\n")])], name: "N\(count)")
            let pages = pages(try pdf(notebook))
            let page = try XCTUnwrap(pages.first { $0.contains("Title") })
            for part in ["near = 1", "far = 2", "result"] { XCTAssertTrue(page.contains(part), "\(count) \(part)") }
        }
    }

    func testPaperAndScale() throws {
        let notebook = try notebook(sample)
        let portrait = try pdf(notebook), wide = try pdf(notebook, landscape: true, name: "landscape"), small = try pdf(notebook, scale: 0.5, name: "half"), large = try pdf(notebook, scale: 2, name: "double")
        XCTAssertGreaterThan(wide.page(at: 0)!.bounds(for: .mediaBox).width, 800)
        XCTAssertLessThan(small.pageCount, portrait.pageCount)
        XCTAssertGreaterThan(large.pageCount, portrait.pageCount)
        for pdf in [portrait, wide, small, large] {
            let all = pages(pdf).joined(separator: "\n")
            for part in ["Dictionaries", "line_89 = 89", "Page \(pdf.pageCount) of \(pdf.pageCount)"] { XCTAssertTrue(all.contains(part), part) }
        }
    }

    func testOddNotebooks() throws {
        XCTAssertEqual(try pdf(notebook([])).pageCount, 1)
        XCTAssertEqual(try pdf(notebook([code("", count: nil), text("  ")], name: "B")).pageCount, 1)
        // Higher and wider than the page.
        let cell = "| a |\n|---|\n| " + String(repeating: "words ", count: 4000) + "|"
        let odd = try pdf(notebook([text(cell), code("x", [data("image/png", png(20, 3000))]), code(String(repeating: "x", count: 3000))], name: "C"), name: "odd")
        XCTAssertLessThan(odd.pageCount, 8)
        // Names of columns are not left alone above a row that does not fit.
        XCTAssertTrue(pages(odd)[0].contains("words"))
        let huge = try pdf(notebook([code("x", [stream(String(repeating: "y\n", count: 300_000))])], name: "D"))
        XCTAssertLessThan(huge.pageCount, 8)
    }

    func testPrintingChangesNothing() throws {
        let notebook = try notebook(sample)
        let before = try Data(contentsOf: notebook.url)
        let job = PrintJob(notebook)
        notebook.setSource("changed = 1", of: notebook.cells[1])
        XCTAssertTrue(job.cells[1].source.hasPrefix("def greet"))
        _ = try pdf(self.notebook(sample, name: "Other"))
        XCTAssertEqual(try Data(contentsOf: notebook.url), before)
    }

    /// Outputs and pictures are read for paper only when they are printed, and once.
    func testReadsOnlyWhatIsPrinted() throws {
        try Data(base64Encoded: png(40, 20))!.write(to: folder.appendingPathComponent("plot.png"))
        let outputs = [data("image/png", png(64, 32)), data("text/html", "<p>Some <b>HTML</b></p>"), stream("out\n")]
        let notebook = try notebook([code("a", outputs), text("![plot](plot.png)"), code("b", outputs), code("c", outputs)], name: "lazy")
        notebook.selection = notebook.cells[2].id
        let size = CGSize(width: 500, height: 700)
        PrintJob.reads = 0
        let job = PrintJob(notebook)
        XCTAssertEqual(PrintJob.reads, 0, "Nothing before the pages are laid out")
        _ = PrintLayout(job, options: PrintOptions(content: .withoutOutputs), size: size)
        XCTAssertEqual(PrintJob.reads, 1, "Without outputs: only the picture of the text cell")
        _ = PrintLayout(job, options: PrintOptions(content: .selectedCell), size: size)
        XCTAssertEqual(PrintJob.reads, 4, "The selected cell's three outputs")
        _ = PrintLayout(job, options: PrintOptions(), size: size)
        _ = PrintLayout(job, options: PrintOptions(), size: CGSize(width: 400, height: 600))
        XCTAssertEqual(PrintJob.reads, 10, "The rest, once however often the pages are laid out")
    }

    /// The text of HTML is read without WebKit's importer, which is slow and needs the main thread.
    func testHTMLTextIsQuick() {
        let html = (0..<200).map { "<div><h2>Part \($0)</h2><p>Some <b>bold</b> &amp; <i>more</i>&nbsp;text&#33;</p><ul><li>one</li><li>two</li></ul></div>" }
        let start = Date()
        for one in html { _ = PrintJob.plainText(one) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.1)
        XCTAssertEqual(PrintJob.plainText(html[0]), "Part 0\nSome bold & more text!\n• one\n• two")
        XCTAssertEqual(PrintJob.plainText("a<br>b &lt;c&gt; &#x41;&quot;  \n  d"), "a\nb <c> A\" d")
    }

    func testSheetOptions() throws {
        let keys = ["PrintContent", "PrintNumbers", "PrintHeader"]
        let old = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, old) { UserDefaults.standard.set(value, forKey: key) } }
        let view = PrintView(PrintJob(try notebook([code("a")])), PrintOptions())
        let settings = PrintSettings(view)
        let popUp = try XCTUnwrap(settings.view.subviews.first?.subviews.compactMap { $0 as? NSPopUpButton }.first)
        popUp.selectItem(at: 1)
        settings.change()
        XCTAssertEqual(view.options.content, .withoutOutputs)
        XCTAssertEqual(PrintSettings.saved.content, .withoutOutputs)
        popUp.selectItem(at: 2)
        settings.change()
        XCTAssertEqual(view.options.content, .selectedCell)
        XCTAssertEqual(PrintSettings.saved.content, .withoutOutputs)
        for path in settings.keyPathsForValuesAffectingPreview() { XCTAssertNotNil(settings.value(forKeyPath: path)) }
    }
}
