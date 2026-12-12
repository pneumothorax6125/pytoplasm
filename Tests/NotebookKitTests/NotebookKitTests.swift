import ShellCore
import XCTest
@testable import NotebookKit

/// Works on copies in a temporary folder. The real notebooks are only read.
@MainActor
final class NotebookKitTests: XCTestCase {
    static let home = URL(fileURLWithPath: NSHomeDirectory() + "/notebooks")
    var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("nbkit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func write(_ text: String, _ name: String = "a.ipynb") throws -> URL {
        let url = root.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func source(_ cells: [String]) -> String {
        let list = cells.map { JSON.dict([
            "cell_type": .string("code"), "execution_count": .null, "id": .string(Cell.newID()),
            "metadata": .dict([:]), "outputs": .array([]), "source": JSON.lines($0),
        ]) }
        return String(decoding: JSON.dict(["cells": .array(list), "metadata": .dict([:]), "nbformat": .int(4),
                                           "nbformat_minor": .int(5)]).serialized(), as: UTF8.self) + "\n"
    }

    // MARK: Files

    func testRealNotebooksSaveByteForByte() throws {
        let found = try XCTUnwrap(FileManager.default.enumerator(at: Self.home, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))
        let files = found.compactMap { $0 as? URL }.filter { $0.pathExtension == "ipynb" }
        XCTAssertFalse(files.isEmpty)
        for (index, file) in files.enumerated() {
            let copy = root.appendingPathComponent("\(index)-" + file.lastPathComponent)
            try FileManager.default.copyItem(at: file, to: copy)
            let before = try Data(contentsOf: copy)
            let notebook = try Notebook(url: copy, root: root, server: nil)
            XCTAssertTrue(notebook.save(overwrite: true))
            XCTAssertEqual(try Data(contentsOf: copy), before, file.lastPathComponent)

            // Changing one cell and changing it back leaves the file as it was.
            let cell = try XCTUnwrap(notebook.cells.first)
            let original = cell.source
            notebook.setSource(original + "\nx = 'é😀\\t'", of: cell)
            XCTAssertTrue(notebook.save())
            XCTAssertNotEqual(try Data(contentsOf: copy), before)
            notebook.setSource(original, of: cell)
            XCTAssertTrue(notebook.save())
            XCTAssertEqual(try Data(contentsOf: copy), before, file.lastPathComponent)
        }
    }

    func testKeepsUnknownDataAndNumberSpelling() throws {
        let text = "{\n \"cells\": [],\n \"metadata\": {\n  \"a\": 1.0,\n  \"b\": 1e-07,\n  \"c\": \"\\u0001\\\\\",\n  \"d\": null\n },\n \"nbformat\": 4,\n \"nbformat_minor\": 5,\n \"zz\": {}\n}\n"
        let url = try write(text)
        XCTAssertEqual(String(decoding: try Notebook(url: url, root: root, server: nil).data, as: UTF8.self), text)
    }

    func testRefusesLoneSurrogatesAndOldFormats() throws {
        XCTAssertThrowsError(try JSON.parse(Data(#"["\ud800"]"#.utf8)))
        XCTAssertEqual(try JSON.parse(Data(#"["😀"]"#.utf8)), .array([.string("😀")]))
        for bad in ["{", "[1,]", "{\"a\"}", "nope", "\"abc", "1 2"] { XCTAssertThrowsError(try JSON.parse(Data(bad.utf8)), bad) }
        let url = try write("{\"nbformat\": 3, \"worksheets\": []}")
        XCTAssertThrowsError(try Notebook(url: url, root: root, server: nil))
    }

    func testDoesNotOverwriteOutsideChanges() throws {
        let url = try write(source(["1"]))
        let notebook = try Notebook(url: url, root: root, server: nil)
        notebook.setSource("2", of: notebook.cells[0])
        let outside = source(["outside"])
        try outside.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertFalse(notebook.save())
        XCTAssertTrue(notebook.conflict)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), outside)
        notebook.reload()
        XCTAssertEqual(notebook.cells[0].source, "outside")
    }

    func testCellEditing() throws {
        let notebook = try Notebook(url: write(source(["a", "b"])), root: root, server: nil)
        notebook.insert(below: true)
        XCTAssertEqual(notebook.cells.map(\.source), ["a", "", "b"])
        notebook.deleteSelected()
        XCTAssertEqual(notebook.cells.map(\.source), ["a", "b"])
        notebook.undoDelete()
        XCTAssertEqual(notebook.cells.count, 3)
        notebook.moveSelected(by: -1)
        XCTAssertEqual(notebook.cells.map(\.source), ["", "a", "b"])
        notebook.setKind(.markdown, of: notebook.cells[0])
        XCTAssertTrue(notebook.save())
        let again = try Notebook(url: notebook.url, root: root, server: nil)
        XCTAssertEqual(again.cells[0].kind, .markdown)
    }

    func testNewNotebookIsValid() throws {
        let url = try Notebook.createFile(in: root)
        XCTAssertNotEqual(try Notebook.createFile(in: root), url)
        XCTAssertEqual(try Notebook(url: url, root: root, server: nil).cells.count, 1)
        try validate(url)
    }

    private func validate(_ url: URL) throws {
        let process = Process()
        process.executableURL = Self.home.appendingPathComponent(".venv/bin/python")
        process.arguments = ["-I", "-c", "import nbformat,sys; nbformat.validate(nbformat.read(sys.argv[1], 4))", url.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "Jupyter's own validator rejected \(url.lastPathComponent)")
    }

    // MARK: Kernel

    private func wait(_ seconds: Double = 20, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < end else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private func text(_ cell: Cell) -> String {
        cell.outputs.map { $0["text"]?.text ?? $0["data"]?["text/plain"]?.text ?? $0["ename"]?.string ?? "" }.joined()
    }

    func testRunsCells() async throws {
        let server = try JupyterServer(root: root, venv: Self.home.appendingPathComponent(".venv"))
        try await server.start()
        defer { server.stop() }
        let url = try write(source([
            "x = 20\nfor i in range(3): print(i)", "x + 1", "name = input('who? ')\nprint('hi', name)",
            "1/0", "print('never')", "import time\ntime.sleep(60)", "xylophone = 1", "x",
            "from IPython.display import display, HTML, clear_output\nh = display('one', display_id=True)\nh.update('two')",
            "print('old')\nclear_output(wait=True)\nprint('new')",
        ]))
        let notebook = try Notebook(url: url, root: root, server: server)
        let c = notebook.cells

        notebook.run([c[0], c[1]])
        try await wait { !notebook.isBusy }
        XCTAssertEqual(text(c[0]), "0\n1\n2\n")
        XCTAssertEqual(c[0].outputs.count, 1)
        XCTAssertEqual(text(c[1]), "21")
        XCTAssertEqual(c[1].executionCount, 2)

        notebook.run([c[2]])
        try await wait { c[2].input != nil }
        XCTAssertEqual(c[2].input?.prompt, "who? ")
        notebook.answer(c[2], "Ada")
        try await wait { !notebook.isBusy }
        XCTAssertTrue(text(c[2]).hasSuffix("hi Ada\n"), text(c[2]))

        // An error stops the queue.
        notebook.run([c[3], c[4]])
        try await wait { !notebook.isBusy }
        XCTAssertEqual(text(c[3]), "ZeroDivisionError")
        XCTAssertEqual(c[4].outputs, [])

        notebook.run([c[5]])
        try await wait { c[5].run == .running && c[5].executionCount != nil }
        notebook.interrupt()
        try await wait { !notebook.isBusy }
        XCTAssertEqual(text(c[5]), "KeyboardInterrupt")

        notebook.run([c[6]])
        try await wait { !notebook.isBusy }
        let found = await notebook.complete("é = '😀'; xyloph", cursor: "é = '😀'; xyloph".utf16.count)
        XCTAssertEqual(found?.matches, ["xylophone"])
        XCTAssertEqual(found?.range, NSRange(location: 10, length: 6))

        notebook.run([c[8], c[9]])
        try await wait { !notebook.isBusy }
        XCTAssertEqual(text(c[8]), "'two'")
        XCTAssertEqual(text(c[9]), "new\n")

        notebook.restart()
        try await wait { notebook.status == "restarting" }
        try await wait { notebook.status == "idle" }
        notebook.run([c[7]])
        try await wait { !notebook.isBusy }
        XCTAssertEqual(text(c[7]), "NameError")

        XCTAssertTrue(notebook.save())
        try validate(url)
    }

    /// A kernel is not called ready before its setup has run. Code sent at the very moment it is called idle
    /// already has the sharp plots: otherwise a cell run right after a restart would draw at half the sharpness.
    func testKernelIsReadyOnlyAfterItsSetup() async throws {
        let server = try JupyterServer(root: root, venv: Self.home.appendingPathComponent(".venv"))
        try await server.start()
        defer { server.stop() }
        let kernel = KernelClient(server: server)
        try await kernel.start(path: "ready.ipynb", kernelName: "python3")
        let ask = "from matplotlib_inline.config import InlineBackend\nprint(sorted(InlineBackend.instance().figure_formats))"
        var asked = false
        var answer = ""
        var done = false
        kernel.onStatus = { [unowned kernel] state in
            guard state == "idle", !asked else { return }
            asked = true
            // Sent now, before anything that connecting still has to do.
            Task { @MainActor in
                _ = await kernel.execute(ask) { event in
                    if case .output(let output) = event { answer += output["text"]?.text ?? "" }
                }
                done = true
            }
        }
        try await kernel.restart()
        try await wait { done }
        kernel.onStatus = nil
        await kernel.shutDown()
        XCTAssertEqual(answer.trimmingCharacters(in: .whitespacesAndNewlines), "['retina']")
    }

    /// Plots are drawn at twice their size, like `%config InlineBackend.figure_format = 'retina'`.
    func testPlotsAreSharp() async throws {
        let server = try JupyterServer(root: root, venv: Self.home.appendingPathComponent(".venv"))
        try await server.start()
        defer { server.stop() }
        let url = try write(source(["import matplotlib.pyplot as plt\nplt.plot([1, 2])\nplt.show()"]))
        let notebook = try Notebook(url: url, root: root, server: server)
        let cell = notebook.cells[0]
        for restarted in [false, true] {
            if restarted {
                notebook.restart()
                try await wait { notebook.status == "restarting" }
                try await wait { notebook.status == "idle" }
            }
            notebook.run([cell])
            try await wait { !notebook.isBusy }
            let output = try XCTUnwrap(cell.outputs.first { $0["data"]?["image/png"] != nil }, text(cell))
            let width = try XCTUnwrap(output["metadata"]?["image/png"]?["width"]?.double, "\(restarted)")
            let png = try XCTUnwrap(Data(base64Encoded: output["data"]?["image/png"]?.text ?? "", options: .ignoreUnknownCharacters))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
            let pixels = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)).width
            XCTAssertEqual(Double(pixels), width * 2, accuracy: 2)
            XCTAssertEqual(cell.executionCount, 1)
        }
    }

    // MARK: Text

    func testHighlighting() {
        let code = "def f(x):  # hi\n    return f'{x}' + 1.5 if True else print(x)"
        let tokens = PythonHighlighter.tokens(code).map { (code as NSString).substring(with: $0.range) + ":\($0.token)" }
        for want in ["def:keyword", "f:definition", "# hi:comment", "f'{x}':string", "1.5:number", "True:atom", "print:builtin"] {
            XCTAssertTrue(tokens.contains(want), "\(want) in \(tokens)")
        }
        for open in ["'abc", "\"\"\"abc", "'\\", "@", "r'"] { _ = PythonHighlighter.tokens(open) }
    }

    /// Tokens kept from edit to edit are those of the whole text tokenized at once,
    /// also when a quote opens or closes a string over many lines.
    func testTokensKeptWhileEditingAreThoseOfTheWholeText() {
        var state: UInt64 = 7
        func random(_ range: ClosedRange<Int>) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return range.lowerBound + Int((state ^ (state >> 29)) % UInt64(range.count))
        }
        let pieces = ["x", "'", "\"", "#", "\n", "\n", " ", "def ", "class ", "1", ".5", "\"\"\"", "'''", "\\", "@", "f'", "é", "日本",
                      "", "=", "(", "\r\n", "    return 'a' # b\n", "s = \"\"\"\nmany\nlines\n\"\"\"\n"]
        var text = "def f(x):\n    '''doc\n    more'''\n    return 'a' # b\n@dec\nclass A: pass\n"
        var kept = PythonTokens()
        kept.update(text)
        func same(_ a: [(range: NSRange, token: PythonHighlighter.Token)], _ b: [(range: NSRange, token: PythonHighlighter.Token)]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { $0.range == $1.range && $0.token == $1.token }
        }
        for step in 0..<4_000 {
            let units = Array(text.utf16)
            let start = random(0...units.count)
            let end = min(units.count, start + random(0...3) * random(0...3))
            let edited = String(decoding: units[..<start], as: UTF16.self) + pieces[random(0...pieces.count - 1)]
                + String(decoding: units[end...], as: UTF16.self)
            // Edits that split a letter leave the text as it is in UTF-16 anyway.
            text = edited
            if text.utf16.count > 2_000 { text = String(decoding: Array(text.utf16)[..<1_000], as: UTF16.self) }
            kept.update(text)
            let whole = PythonHighlighter.tokens(text)
            XCTAssertTrue(same(kept.tokens, whole), "step \(step): \(text.debugDescription)")
            if !same(kept.tokens, whole) { return }
            let at = random(0...text.utf16.count)
            let before = String(decoding: Array(text.utf16)[..<at], as: UTF16.self)
            let last = PythonHighlighter.tokens(before + " ").last
            let open = last.map { ($0.token == .string || $0.token == .comment) && NSMaxRange($0.range) > at } ?? false
            XCTAssertEqual(kept.inText(before: at), open, "step \(step) at \(at): \(text.debugDescription)")
        }
    }

    /// A letter typed in a long cell tokenizes its own line again, not the whole cell.
    func testATypedLetterTokenizesItsLine() {
        let lines = (0..<2_000).map { "value_\($0) = compute(\($0), 'text') # note" }
        var text = lines.joined(separator: "\n")
        var kept = PythonTokens()
        kept.update(text)
        let middle = lines[..<1_000].joined(separator: "\n").utf16.count + 5
        text = String(decoding: Array(text.utf16)[..<middle] + Array("x".utf16) + Array(text.utf16)[middle...], as: UTF16.self)
        kept.update(text)
        XCTAssertLessThan(kept.tokenized, 200)
        XCTAssertTrue(kept.tokens.count == PythonHighlighter.tokens(text).count)
        XCTAssertFalse(kept.inText(before: middle + 1))
        XCTAssertLessThan(kept.tokenized, 200, "Whether a quote opens a string: from where its line begins")
        // A quote that opens a string over many lines reaches as far as the string does.
        text = "\"\"\"\n" + text
        kept.update(text)
        XCTAssertTrue(kept.inText(before: middle + 4))
        XCTAssertEqual(kept.tokens.count, PythonHighlighter.tokens(text).count)
    }

    func testTerminalText() {
        XCTAssertEqual(TerminalText.runs("a\u{1B}[1;31mb\u{1B}[0mc"),
                       [.init(text: "a"), .init(text: "b", color: 1, bold: true), .init(text: "c")])
        XCTAssertEqual(TerminalText.runs("10%\r100%\nok\u{1B}["), [.init(text: "100%\nok")])
    }

    /// However the text is cut into pieces, the result is the same as in one piece.
    func testTerminalTextInPieces() {
        func shown(_ pieces: [String]) -> [TerminalText.Run] {
            var buffer = TerminalBuffer()
            var glyphs: [TerminalText.Run] = []   // One per UTF-16 unit.
            for piece in pieces {
                let edit = buffer.feed(piece)
                glyphs.removeSubrange(edit.keep...)
                for run in edit.runs {
                    for unit in run.text.utf16 { glyphs.append(.init(text: "\(unit)", color: run.color, bold: run.bold)) }
                }
                XCTAssertEqual(buffer.length, glyphs.count)
            }
            return glyphs
        }
        func plain(_ source: String) -> String { TerminalText.runs(source).map(\.text).joined() }
        XCTAssertEqual(plain("a\r\nb\r\n"), "a\nb")
        XCTAssertEqual(plain("a\n\n"), "a\n")
        XCTAssertEqual(plain("abcdef\rxy\u{1B}[K"), "xy")
        XCTAssertEqual(plain("abc\u{8}\u{8}X"), "aXc")
        XCTAssertEqual(plain("abc\u{1B}[2K\rz"), "z  ")

        let parts = ["a", "é", "😀", "\n", "\r", "\u{8}", "\u{1B}[31m", "\u{1B}[0m", "\u{1B}[1;92m", "\u{1B}[K", "\u{1B}[2K", "hello", "\r\n", "\u{1B}", "\u{1B}[38;5;9m"]
        var random = SystemRandomNumberGenerator()
        for _ in 0..<2_000 {
            let source = (0..<Int.random(in: 1...25, using: &random)).map { _ in parts.randomElement(using: &random)! }.joined()
            let scalars = source.unicodeScalars.map { String(Character($0)) }
            var pieces: [String] = [""]
            for scalar in scalars {
                if Bool.random(using: &random) { pieces.append("") }
                pieces[pieces.count - 1].unicodeScalars.append(contentsOf: scalar.unicodeScalars)
            }
            XCTAssertEqual(shown(pieces), shown([source]), source.debugDescription)
        }
    }

    /// A text that grows is parsed as it would be all at once, at every length.
    func testMarkdownThatArrivesIsParsedAsAWhole() {
        let text = "# Title\n\nWords and *more*.\r\n\r\n```python\nx = 1\n\nif x < 2:\n    y = 3\n```\n\n- a\n- b\n\n"
            + "| a | b |\n|---|---|\n| 1 | 2 |\n\n> said\n> more\n\n$$\nE = mc^2\n$$\n\nI <3 this, as 2 < 3.\n\n"
            + "~~~\n```\n\n~~~\n\nA <b>bold\n\nword</b> and <!-- a\n\nnote --> here.\n\nAfter.\n"
        var stream = MarkdownStream()
        for end in 0...text.unicodeScalars.count {
            let shown = String(text.unicodeScalars.prefix(end))
            XCTAssertEqual(stream.blocks(shown), MarkdownBlock.parseAfresh(shown), shown)
        }
        // Started over, as when asked again.
        XCTAssertEqual(stream.blocks("New"), [.paragraph("New")])
    }

    func testTablesAndMarkdown() {
        let html = "<div><style>.a{}</style><table><thead><tr><th></th><th>n</th></tr></thead><tbody><tr><th>0</th><td>5</td></tr></tbody></table></div>"
        XCTAssertEqual(HTMLTable(html)?.rows.map { $0.map(\.text) }, [["", "n"], ["0", "5"]])
        XCTAssertNil(HTMLTable("<b>no</b>"))
        XCTAssertEqual(MarkdownBlock.parse("# T\nhello\nthere\n\n- a\n  1. b\n```py\nx\n```\n---\n|a|b|\n|-|-|\n|1|2|"), [
            .heading(1, "T"), .paragraph("hello\nthere"), .item(indent: 0, marker: "•", text: "a"),
            .item(indent: 1, marker: "1.", text: "b"), .code("x", language: "py"), .rule, .table([["a", "b"], ["1", "2"]]),
        ])
    }
}
