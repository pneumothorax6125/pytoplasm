import SwiftUI
import PDFKit
import WebKit
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

/// HTML pages and math, drawn in a window that is never shown.
@MainActor
final class RichOutputViewTests: XCTestCase {
    private var window: NSWindow!

    override func tearDown() async throws {
        window?.contentView = nil
    }

    private func host(_ view: some View) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 700, alignment: .topLeading))
        window.contentView!.layoutSubtreeIfNeeded()
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { find(type, in: $0) }
    }

    /// Drawn again, a Markdown text is not read again. Its blocks stay who they are when one is added above.
    func testMarkdownIsMadeOnceForEachText() {
        let source = "# Head \(UUID())\n\nSome **bold** and `code`\n\n```python\nx = 1\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |"
        let finder = NotebookFinder()
        host(MarkdownView(source: source, place: FindPlace(cell: UUID()), finder: finder))
        let made = MarkdownPage.of(source).made
        XCTAssertGreaterThan(made, 0)
        host(MarkdownView(source: source, place: FindPlace(cell: UUID()), finder: finder))
        XCTAssertEqual(MarkdownPage.of(source).made, made, "nothing read again")

        let before = MarkdownPage.of("a\n\n![p](x.png)\n\nb").blocks.map(\.id)
        let after = MarkdownPage.of("new\n\na\n\n![p](x.png)\n\nb").blocks.map(\.id)
        XCTAssertEqual(Array(after.dropFirst()), before)
    }

    func testMarkdownPicturesDecodeOffTheMainThread() async throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        nonisolated(unsafe) var onMain: [Bool] = []
        decodingImage = { onMain.append(Thread.isMainThread) }
        defer { decodingImage = nil }
        let images = MarkdownImages(folder: nil, attachments: .dict(["a.png": .dict(["image/png": .string(png.base64EncodedString())])]))
        host(MarkdownView(source: "![p](attachment:a.png)", place: FindPlace(cell: UUID()), finder: NotebookFinder())
            .environment(\.markdownImages, images))
        for _ in 0..<100 where onMain.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(onMain.isEmpty)
        XCTAssertFalse(onMain.contains(true), "decoded on the main thread")
    }

    func testMathIsDrawn() throws {
        let inline = try XCTUnwrap(MathRenderer.draw("\\frac{a}{b} + x_1^2", size: 14, display: false))
        let display = try XCTUnwrap(MathRenderer.draw("\\frac{a}{b} + x_1^2", size: 14, display: true))
        XCTAssertGreaterThan(inline.image.size.width, 20)
        // A fraction on a line of its own is taller than one in a line of text.
        XCTAssertGreaterThan(display.image.size.height, inline.image.size.height)
        XCTAssertGreaterThan(inline.descent, 0)
        XCTAssertNil(MathRenderer.draw("\\frac{a}{", size: 14, display: true))
        let tutor = MathRenderer.attachment("x^2", size: 14, display: false, color: .labelColor)
        XCTAssertNotNil(tutor.attribute(.attachment, at: 0, effectiveRange: nil))
    }

    /// What Claude and Jupyter notebooks write for MathJax, which SwiftMath alone does not all read.
    func testCommonMathJaxIsDrawn() {
        let math = [
            "\\vec{a} = (a_1, a_2, \\dots, a_n)", "\\bar{x} = \\dfrac{1}{n}\\sum_{i=1}^{n} x_i",
            "\\dfrac{(2-4)^2 + (4-4)^2 + (6-4)^2}{3} = \\dfrac{8}{3}", "\\tfrac{1}{2}", "a_1 + \\dotsb + a_n", "x_1, \\dotsc, x_n",
            "\\operatorname{Var}(x)", "\\lVert x \\rVert_2", "\\lvert x \\rvert", "\\boldsymbol{w}^\\top x", "\\mathbf{w}^T",
            "\\hat{y}", "\\tilde{x}", "\\nabla f", "\\partial_x f", "\\mathbb{R}^n", "\\log_b(x)", "\\exp(x)",
            "\\max_i x_i", "\\text{if } x > 0", "\\mathrm{softmax}(z)", "\\left( \\frac{a}{b} \\right)", "x \\in \\{0, 1\\}",
            "\\approx", "\\cdot", "\\times", "\\infty", "\\sigma(z) = \\frac{1}{1 + e^{-z}}", "\\binom{n}{k}",
            "\\begin{bmatrix} 1 & 2 \\\\ 3 & 4 \\end{bmatrix}", "\\begin{cases} 1 & x > 0 \\\\ 0 & \\text{otherwise} \\end{cases}",
            "\\frac{\\partial L}{\\partial w}", "\\mathbb{E}[X]", "P(A \\mid B)", "\\sqrt[3]{x}", "\\leq", "\\geq", "\\neq",
            "\\Rightarrow", "\\implies", "\\iff", "\\ldots", "\\cdots", "\\displaystyle \\sum_{i=1}^n i", "a \\quad b", "a\\,b",
            "\\overline{x}", "\\widehat{\\theta}", "\\mathcal{L}", "\\|w\\|", "\\langle a, b \\rangle", "\\top",
            // A system of equations: cases with one column.
            "\\begin{cases} x + y = 10 \\\\ x - y = 2 \\end{cases}", "\\begin{cases}\n2x + y = 11 \\\\\nx - y = 1 \\\\\n\\end{cases}",
            "f(x) = \\begin{cases} x \\\\ -x \\end{cases} \\quad g = \\begin{cases} 1 & a \\\\ 0 & b \\end{cases}",
        ]
        let unread = math.filter { MathRenderer.draw($0, size: 14, display: false) == nil }
        XCTAssertEqual(unread, [])
    }

    /// Saved output of a notebook that is not trusted: its scripts do not run, and it is still as tall as it is.
    func testHTMLWithScriptsHeldBackStillFitsAndRunsNothing() async throws {
        let html = "<div id=\"box\" style=\"height: 180px\">Saved</div><script>document.getElementById('box').innerText = 'Ran'</script>"
        host(HTMLOutput(html: html, scripts: false))
        let clock = ContinuousClock(), start = clock.now
        var page: WKWebView?
        while clock.now - start < .seconds(10) {
            window.contentView!.layoutSubtreeIfNeeded()
            page = find(WKWebView.self, in: window.contentView!).first
            if let page, abs(page.frame.height - 180) < 2 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let shown = try XCTUnwrap(page)
        XCTAssertEqual(shown.frame.height, 180, accuracy: 2)
        let text = try await shown.evaluateJavaScript("document.body.innerText") as? String
        XCTAssertEqual(text, "Saved")
    }

    func testOtherLibrariesWidgetsGetAWebPage() throws {
        let store = WidgetStore()
        XCTAssertNil(store.embedHTML(for: "m1"))
        store.handle(type: "comm_open", content: .dict(["comm_id": .string("m1"), "target_name": .string(WidgetStore.target), "data": .dict(["state": .dict([
            "_model_name": .string("LeafletMapModel"), "_model_module": .string("jupyter-leaflet"), "_model_module_version": .string("^0.19"),
            "title": .string("a </script> b"), "layout": .string("IPY_MODEL_m2"),
        ])])]))
        store.handle(type: "comm_open", content: .dict(["comm_id": .string("m2"), "target_name": .string(WidgetStore.target), "data": .dict(["state": .dict([
            "_model_name": .string("LayoutModel"), "_model_module": .string("@jupyter-widgets/base"),
        ])])]))
        // However the JSON is spaced.
        let html = try XCTUnwrap(store.embedHTML(for: "m1")).replacing(#/"\s*:\s*"/#, with: "\":\"")
        XCTAssertTrue(html.contains(#""model_module":"jupyter-leaflet""#), html)
        XCTAssertTrue(html.contains(#""model_id":"m1""#))
        // Its layout goes along, and text cannot end the script it is in.
        XCTAssertTrue(html.contains(#""model_name":"LayoutModel""#))
        XCTAssertFalse(html.contains("a </script> b"))
        XCTAssertEqual(html.components(separatedBy: "</script>").count, 5)
    }

    func testHTMLPageIsAsTallAsItsContent() async throws {
        let html = "<div style=\"height: 240px; background: teal\">Chart</div>"
        host(HTMLOutput(html: html))
        let clock = ContinuousClock(), start = clock.now
        var page: WKWebView?
        while clock.now - start < .seconds(10) {
            window.contentView!.layoutSubtreeIfNeeded()
            page = find(WKWebView.self, in: window.contentView!).first
            if let page, abs(page.frame.height - 240) < 2 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let shown = try XCTUnwrap(page)
        XCTAssertEqual(shown.frame.height, 240, accuracy: 2)
        let text = try await shown.evaluateJavaScript("document.body.innerText") as? String
        XCTAssertEqual(text, "Chart")
    }

    /// Content its scripts add later is still told, without the page asking again and again.
    func testHTMLPageFollowsContentThatGrowsLater() async throws {
        XCTAssertFalse(HTMLOutput.sizeScript.contains("setInterval"), "Each page woke twice a second")
        let html = "<div id=\"box\" style=\"height: 60px\">Chart</div><script>setTimeout(() => { document.getElementById('box').style.height = '300px' }, 400)</script>"
        host(HTMLOutput(html: html))
        let clock = ContinuousClock(), start = clock.now
        var page: WKWebView?
        while clock.now - start < .seconds(10) {
            window.contentView!.layoutSubtreeIfNeeded()
            page = find(WKWebView.self, in: window.contentView!).first
            if let page, abs(page.frame.height - 300) < 2 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(try XCTUnwrap(page).frame.height, 300, accuracy: 2)
    }

    func testExportingPDFWritesPages() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nbpdf-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("p.ipynb")
        try Data(##"{"cells":[{"cell_type":"markdown","id":"a","metadata":{},"source":["# Hello PDF"]}],"metadata":{},"nbformat":4,"nbformat_minor":5}"##.utf8).write(to: file)
        let nb = try Notebook(url: file, root: dir, server: nil)
        let out = dir.appendingPathComponent("p.pdf")
        await Exporting.write(nb, as: .pdf, to: out)
        let pdf = try XCTUnwrap(PDFDocument(url: out))
        XCTAssertGreaterThanOrEqual(pdf.pageCount, 1)
        XCTAssertTrue(pdf.string?.contains("Hello PDF") == true, pdf.string ?? "")
    }

    func testShiftTabAsksForHelpOnlyAfterAName() {
        XCTAssertTrue(CellTextView.asksForHelp(before: "print"))
        XCTAssertTrue(CellTextView.asksForHelp(before: "x = len("))
        XCTAssertTrue(CellTextView.asksForHelp(before: "f(a, "))
        XCTAssertFalse(CellTextView.asksForHelp(before: ""))
        XCTAssertFalse(CellTextView.asksForHelp(before: "if x:\n    "))
        XCTAssertFalse(CellTextView.asksForHelp(before: "x = 1 +"))
    }

    func testRunTimesFitTheGutter() {
        XCTAssertEqual(CellGutter.time(0.0421), "42ms")
        XCTAssertEqual(CellGutter.time(1.26), "1.3s")
        XCTAssertEqual(CellGutter.time(125), "2m 05s")
        XCTAssertEqual(CellGutter.time(3840), "1h 04m")
    }

    func testVariableValuesLeaveOutAddresses() {
        XCTAssertEqual(VariablesView.short("<function check at 0x10b5f34c0>"), "<function check>")
        XCTAssertEqual(VariablesView.short("[120, 75]"), "[120, 75]")
        XCTAssertEqual(VariablesView.short("<__main__.Shelf object at 0xABC>"), "<__main__.Shelf object>")
    }

    func testAnswerStandsApartFromTheQuestion() throws {
        let view = TutorTextView.make()
        view.show(question: "Why?", answer: "Because.\n\nAnd so.", zoom: 1, family: "")
        let storage = try XCTUnwrap(view.textStorage), string = storage.string as NSString
        func before(_ text: String) -> CGFloat? {
            (storage.attribute(.paragraphStyle, at: string.range(of: text).location, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacingBefore
        }
        XCTAssertEqual(before("Because."), 9 + TutorTextView.answerGap)
        XCTAssertEqual(before("And so."), 9)
        // A code block's box does not grow: the gap is outside it.
        view.show(question: "Why?", answer: "```\nx = 1\n```", zoom: 1, family: "")
        XCTAssertEqual(before("x = 1"), 10 + TutorTextView.answerGap + 10)
    }

    func testAnswerIsLetOutAWordAtATime() {
        let text = "The quick brown fox jumps"
        // A few letters, then to the end of the word.
        XCTAssertEqual(AnswerPacer.next(shown: 0, in: text), 9)
        XCTAssertEqual(AnswerPacer.next(shown: 9, in: text), 15)
        XCTAssertEqual(AnswerPacer.next(shown: 25, in: text), 25)
        // Far behind, it takes bigger steps.
        let long = String(repeating: "word ", count: 200)
        XCTAssertGreaterThanOrEqual(AnswerPacer.next(shown: 0, in: long), 200)
    }

    /// Each tick looks at what it lets out, not at all of a long answer.
    func testPacerStepIsQuickInALongAnswer() {
        let long = String(repeating: "word ", count: 100_000)
        let start = ContinuousClock.now
        for shown in stride(from: 400_000, to: 400_500, by: 5) { _ = AnswerPacer.next(shown: shown, in: long) }
        XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(50))
    }

    func testPacerCatchesUpAndShowsSavedAnswersAtOnce() async throws {
        let saved = AnswerPacer()
        saved.start("Already here.", streaming: false)
        XCTAssertEqual(saved.text, "Already here.")

        let live = AnswerPacer(), full = "One two three four five six seven eight nine ten."
        live.start("", streaming: true)
        live.follow(full)
        XCTAssertNotEqual(live.text, full)
        let clock = ContinuousClock(), start = clock.now
        while live.text != full, clock.now - start < .seconds(3) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(live.text, full)
        // Quick: under half a second for a sentence.
        XCTAssertLessThan(clock.now - start, .milliseconds(500))
        // Tried again: starts over.
        live.follow("New")
        XCTAssertTrue("New".hasPrefix(live.text))
    }

    /// The rest of an answer that comes after the pacer caught up with the first part, as in the middle of a word.
    func testPacerGoesOnWithWhatComesAfterItCaughtUp() async throws {
        let pacer = AnswerPacer(), clock = ContinuousClock()
        let first = "Sounds good — no changes made. If you want a simpler ph"
        let full = first + "rasing later, just ask."
        pacer.start("", streaming: true)
        pacer.follow(first)
        var start = clock.now
        while pacer.text != first, clock.now - start < .seconds(2) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(pacer.text, first)
        pacer.follow(full)
        start = clock.now
        while pacer.text != full, clock.now - start < .seconds(2) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(pacer.text, full)
    }

    /// SwiftUI can tell of the whole answer before the view that shows it appears with the part it was made with.
    /// Starting with that part must not take back what was followed already, or the rest never comes.
    func testPacerIsNotSetBackByAStartWithLess() async throws {
        let pacer = AnswerPacer(), clock = ContinuousClock()
        let first = "That's a good edit — the", full = first + " comment is accurate now."
        pacer.follow(full)
        pacer.start(first, streaming: true)
        let start = clock.now
        while pacer.text != full, clock.now - start < .seconds(2) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(pacer.text, full)
    }

    func testEditorLines() {
        let text = "a = 1\n\nb = 2\nc"
        XCTAssertEqual(CellTextView.line(at: 0, in: text), 1)
        XCTAssertEqual(CellTextView.line(at: 6, in: text), 2)
        XCTAssertEqual(CellTextView.line(at: 7, in: text), 3)
        XCTAssertEqual(CellTextView.line(at: 99, in: text), 4)
        XCTAssertEqual(CellTextView.range(ofLine: 1, in: text), NSRange(location: 0, length: 6))
        XCTAssertEqual(CellTextView.range(ofLine: 3, in: text), NSRange(location: 7, length: 6))
        XCTAssertEqual(CellTextView.range(ofLine: 4, in: text), NSRange(location: 13, length: 1))
        XCTAssertNil(CellTextView.range(ofLine: 5, in: text))
    }

    func testPrintingHTMLPrintsItsText() {
        XCTAssertEqual(PrintJob.plainText("<style>p{}</style><p>Hello <b>there</b></p><script>alert(1)</script>"), "Hello there")
    }
}

/// A notebook of many HTML outputs, in a window that is never shown.
@MainActor
final class HTMLPagesTests: XCTestCase {
    private var folder: URL!
    private var window: NSWindow!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        window?.contentView = nil
        try? FileManager.default.removeItem(at: folder)
    }

    /// 40 code cells, each with a page taller or shorter than the room it takes before it is made.
    private func open() async throws -> Notebook {
        let cells: [[String: Any]] = (0..<40).map { index in
            ["cell_type": "code", "id": "c\(index)", "metadata": [:], "execution_count": index + 1, "source": ["x = \(index)  # mark_\(index)_"],
             "outputs": [["output_type": "display_data", "metadata": [:],
                          "data": ["text/html": "<div style=\"height: \(index % 2 == 0 ? 260 : 120)px\">Output \(index)</div>"]]]]
        }
        let url = folder.appendingPathComponent("Pages.ipynb")
        let json: [String: Any] = ["cells": cells, "metadata": [:], "nbformat": 4, "nbformat_minor": 4]
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let notebook = try Notebook(url: url, root: folder, server: nil)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let defaults = UserDefaults(suiteName: folder.lastPathComponent)!
        window.contentView = NSHostingView(rootView: NotebookView(notebook: notebook, zoom: Zoom(defaults: defaults)).defaultAppStorage(defaults))
        try await settlePages()
        return notebook
    }

    private func settle(_ seconds: Double = 1.5) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < end {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Until every page that is made has loaded, and none is added or changes its place for half a second. Loading takes
    /// far longer on a busy Mac, so no fixed time will do.
    private func settlePages() async throws {
        let end = ContinuousClock.now + .seconds(60)
        var places: [NSRect] = [], since = ContinuousClock.now
        while ContinuousClock.now < end {
            try await settle(0.1)
            let now = pages.map { $0.convert($0.bounds, to: nil) }
            let loaded = try await shown().count == now.count
            if now.isEmpty || !loaded || now != places { places = now; since = .now }
            else if ContinuousClock.now - since > .milliseconds(500) { return }
        }
        XCTFail("the pages did not settle")
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { find(type, in: $0) }
    }

    private var pages: [WKWebView] { find(WKWebView.self, in: window.contentView!) }

    /// The numbers of the outputs that have their pages.
    private func shown() async throws -> Set<Int> {
        var numbers = Set<Int>()
        for page in pages {
            let text = try await page.evaluateJavaScript("document.body.innerText") as? String ?? ""
            if let number = Int(text.replacing("Output ", with: "")) { numbers.insert(number) }
        }
        return numbers
    }

    private var scroll: NSScrollView { get throws { try XCTUnwrap(pages.first?.enclosingScrollView) } }

    /// The part of the page that is on screen, in the window.
    private func visible() throws -> NSRect {
        let scroll = try scroll
        return scroll.convert(scroll.bounds, to: nil)
    }

    func testOnlyPagesNearTheScreenAreMade() async throws {
        _ = try await open()
        // About 3 pages fit the window: those and the next two screens, not all 40.
        let first = try await shown()
        XCTAssertTrue(first.contains(0), "\(first.sorted())")
        XCTAssertLessThanOrEqual(first.count, 15, "\(first.sorted())")
        XCTAssertFalse(first.contains(39), "\(first.sorted())")

        // Scrolled there, the outputs near it get theirs, and those made before are kept.
        let clip = try scroll.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 25 * 250))
        try scroll.reflectScrolledClipView(clip)
        try await settlePages()
        let later = try await shown()
        XCTAssertTrue(later.contains(25), "\(later.sorted())")
        XCTAssertTrue(later.isSuperset(of: first), "\(later.sorted())")
        XCTAssertLessThan(later.count, 40, "\(later.sorted())")
    }

    /// A page made when the notebook opened, which takes its height only after a jump past it, as a slow one does,
    /// does not move what was jumped to.
    func testAPageThatGrowsAboveTheScreenDoesNotMoveIt() async throws {
        let notebook = try await open()
        var top: WKWebView?
        for page in pages where try await page.evaluateJavaScript("document.body.innerText") as? String == "Output 0" { top = page }
        let first = try XCTUnwrap(top)
        let before = first.frame.height
        notebook.finder.open()
        notebook.finder.query = "mark_35_"
        try await settlePages()
        let editor = try XCTUnwrap(find(CellTextView.self, in: window.contentView!).first { $0.string.contains("mark_35_") })
        let found = editor.convert(editor.bounds, to: nil)
        XCTAssertTrue(try visible().contains(found), "\(found)")

        // As the page's own script tells it. That one waits for the page to be drawn, which this window never does.
        _ = try await first.evaluateJavaScript("window.webkit.messageHandlers.size.postMessage(460); 0")
        let end = ContinuousClock.now + .seconds(10)
        while first.frame.height < before + 100, ContinuousClock.now < end { try await settle(0.1) }
        XCTAssertEqual(first.frame.height, before + 200, accuracy: 2, "the page took its new height")
        try await settle(0.5)
        XCTAssertEqual(editor.convert(editor.bounds, to: nil).minY, found.minY, accuracy: 2)
    }

    /// Text found far down, past many pages, and then back up, comes into view where it did when all pages were made
    /// at once, and stays there as the pages near it are made.
    func testFoundTextPastManyPagesLandsAndStays() async throws {
        let notebook = try await open()
        notebook.finder.open()
        // Down, then up: each in the middle of the window, as with every page made at open.
        for number in [35, 12] {
            notebook.finder.query = "mark_\(number)_"
            // As soon as it is in the middle, while the pages near it are still to come.
            var match: CellTextView?
            let end = ContinuousClock.now + .seconds(20)
            while ContinuousClock.now < end {
                try await settle(0.05)
                match = find(CellTextView.self, in: window.contentView!).first { $0.string.contains("mark_\(number)_") }
                if let match, abs(match.convert(match.bounds, to: nil).midY - (try visible()).midY) < 6 { break }
            }
            let editor = try XCTUnwrap(match)
            let found = editor.convert(editor.bounds, to: nil)
            try await settlePages()
            let after = editor.convert(editor.bounds, to: nil)
            let screen = try visible()
            XCTAssertEqual(after.minY, found.minY, accuracy: 2, "cell \(number) moved after it was found")
            XCTAssertTrue(screen.contains(after), "cell \(number): \(after) not in \(screen)")
            XCTAssertEqual(after.midY, screen.midY, accuracy: 6, "cell \(number): \(after) in \(screen)")
        }
    }
}
