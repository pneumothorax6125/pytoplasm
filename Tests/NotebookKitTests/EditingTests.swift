import XCTest
@testable import NotebookKit

/// Selecting several cells, undoing changes to the cells, splitting and merging, and saving in the background.
@MainActor
final class EditingTests: XCTestCase {
    var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("nbedit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func notebook(_ cells: [String], outputs: Bool = false) throws -> Notebook {
        let list = cells.map { JSON.dict([
            "cell_type": .string("code"), "execution_count": outputs ? .int(1) : .null, "id": .string(Cell.newID()),
            "metadata": .dict([:]), "source": JSON.lines($0),
            "outputs": .array(outputs ? [.dict(["output_type": .string("stream"), "name": .string("stdout"), "text": JSON.lines("out \($0)\n")])] : []),
        ]) }
        let url = root.appendingPathComponent(UUID().uuidString + ".ipynb")
        try (JSON.dict(["cells": .array(list), "metadata": .dict([:]), "nbformat": .int(4), "nbformat_minor": .int(5)]).serialized()
            + Data("\n".utf8)).write(to: url)
        return try Notebook(url: url, root: root, server: nil)
    }

    private func sources(_ notebook: Notebook) -> [String] { notebook.cells.map(\.source) }

    // MARK: Debugger

    /// Whether reading `read` is told of a change that `change` makes.
    private func changes(_ read: () -> Void, when change: () -> Void) -> Bool {
        var told = false
        withObservationTracking(read) { told = true }
        change()
        return told
    }

    func testABreakpointOrAStepRedrawsOnlyItsCells() throws {
        let nb = try notebook(["a = 1", "b = 2", "c = 3"])
        let debugger = nb.debugger, (a, b, c) = (nb.cells[0], nb.cells[1], nb.cells[2])
        let readB = { _ = debugger.lines(in: b); _ = debugger.stoppedLine(in: b) }
        XCTAssertFalse(changes(readB) { debugger.toggle(line: 1, in: a) }, "A breakpoint in another cell")
        XCTAssertTrue(changes(readB) { debugger.toggle(line: 1, in: b) }, "One in this cell")
        XCTAssertEqual(debugger.lines(in: b), [1])
        func frame(_ cell: Cell, _ line: Int) -> Debugger.Frame { .init(id: line, name: "", line: line, cell: cell.id, file: "") }
        XCTAssertFalse(changes(readB) { debugger.frame = frame(a, 1) }, "A step in another cell")
        XCTAssertFalse(changes(readB) { debugger.frame = frame(c, 1) }, "From one other cell to another")
        XCTAssertTrue(changes(readB) { debugger.frame = frame(b, 1) }, "A step into this cell")
        XCTAssertEqual(debugger.stoppedLine(in: b), 1)
        XCTAssertNil(debugger.stoppedLine(in: a))
        XCTAssertTrue(changes(readB) { debugger.frame = nil }, "Out of this cell")
        XCTAssertNil(debugger.stoppedLine(in: b))
    }

    // MARK: Several cells

    func testShiftSelectsARange() throws {
        let nb = try notebook(["a", "b", "c", "d"])
        nb.selection = nb.cells[1].id
        nb.extendSelection(offset: 1)
        nb.extendSelection(offset: 1)
        XCTAssertEqual(nb.selectedCells.map(\.source), ["b", "c", "d"])
        XCTAssertEqual(nb.cells.map(\.isMarked), [false, true, true, true])
        // Back towards where it began, it shrinks.
        nb.extendSelection(offset: -1)
        XCTAssertEqual(nb.selectedCells.map(\.source), ["b", "c"])
        nb.extendSelection(to: nb.cells[0])
        XCTAssertEqual(nb.selectedCells.map(\.source), ["a", "b"])
        // Selecting one cell ends it.
        nb.selection = nb.cells[3].id
        XCTAssertEqual(nb.selectedCells.map(\.source), ["d"])
        XCTAssertFalse(nb.cells.contains(where: \.isMarked))
    }

    func testChangesApplyToAllSelectedCells() throws {
        let nb = try notebook(["a", "b", "c", "d"])
        nb.selection = nb.cells[1].id
        nb.extendSelection(offset: 1)
        nb.moveSelected(by: 1)
        XCTAssertEqual(sources(nb), ["a", "d", "b", "c"])
        XCTAssertEqual(nb.selectedCells.map(\.source), ["b", "c"])
        nb.moveSelected(by: -1)
        nb.moveSelected(by: -1)
        XCTAssertEqual(sources(nb), ["b", "c", "a", "d"])
        nb.moveSelected(by: -1)
        XCTAssertEqual(sources(nb), ["b", "c", "a", "d"])

        nb.copySelected()
        nb.selection = nb.cells[3].id
        nb.paste(below: true)
        XCTAssertEqual(sources(nb), ["b", "c", "a", "d", "b", "c"])
        XCTAssertEqual(Set(nb.cells.map(\.id)).count, 6)

        nb.setKindOfSelected(.markdown)
        XCTAssertEqual(nb.cells.map(\.kind), [.code, .code, .code, .code, .markdown, .markdown])
        nb.deleteSelected()
        XCTAssertEqual(sources(nb), ["b", "c", "a", "d"])
        XCTAssertEqual(nb.undoNotice, "2 cells deleted")
    }

    func testDraggingMovesCellsToAPlace() throws {
        let nb = try notebook(["a", "b", "c", "d"])
        nb.move([nb.cells[0]], to: 3)
        XCTAssertEqual(sources(nb), ["b", "c", "a", "d"])
        nb.move([nb.cells[3], nb.cells[1]], to: 0)
        XCTAssertEqual(sources(nb), ["c", "d", "b", "a"])
        nb.move([nb.cells[0]], to: 4)
        XCTAssertEqual(sources(nb), ["d", "b", "a", "c"])
        // Where it is already.
        XCTAssertFalse(nb.dirty && nb.undoName != "Move Cell")
        let before = nb.undoName
        nb.move([nb.cells[1]], to: 1)
        nb.move([nb.cells[1]], to: 2)
        XCTAssertEqual(sources(nb), ["d", "b", "a", "c"])
        XCTAssertEqual(nb.undoName, before)
    }

    func testSingleKeysForSeveralCells() throws {
        let nb = try notebook(["a", "b", "c"])
        var keys = CommandKeys()
        XCTAssertTrue(keys.handle("J", shift: true, in: nb))
        XCTAssertEqual(nb.selectedCells.map(\.source), ["a", "b"])
        XCTAssertTrue(keys.handle("M", shift: true, in: nb))
        XCTAssertEqual(sources(nb), ["a\nb", "c"])
        XCTAssertTrue(keys.handle("z", in: nb))
        XCTAssertEqual(sources(nb), ["a", "b", "c"])
        XCTAssertTrue(keys.handle("Z", shift: true, in: nb))
        XCTAssertEqual(sources(nb), ["a\nb", "c"])
        // M alone still makes Markdown of it.
        XCTAssertTrue(keys.handle("m", in: nb))
        XCTAssertEqual(nb.cells[0].kind, .markdown)
    }

    // MARK: Undo

    func testUndoAndRedoOfEveryChange() throws {
        let nb = try notebook(["a", "b", "c"], outputs: true)
        func state() -> [String] { nb.cells.map { "\($0.kind.rawValue):\($0.source):\($0.items.count)" } }
        var states = [state()]
        func did(_ change: () -> Void) {
            change()
            XCTAssertNotEqual(state(), states.last, "nothing changed")
            states.append(state())
        }
        did { nb.selection = nb.cells[0].id; nb.moveSelected(by: 1) }
        did { nb.clearOutputs(all: false) }
        did { nb.setKind(.markdown, of: nb.cells[2]) }
        did { nb.insert(.code, at: 1, source: "new") }
        did { nb.duplicateSelected() }
        did { nb.selection = nb.cells[0].id; nb.mergeSelected() }
        did { nb.split(nb.cells[0], at: 1) }
        did { nb.setHeading(2, of: nb.cells[1]) }
        did { nb.selection = nb.cells[0].id; nb.copySelected(); nb.paste(below: false) }
        did { nb.clearOutputs(all: true) }
        did { nb.selectAll(); nb.deleteSelected() }

        for expected in states.dropLast().reversed() {
            XCTAssertTrue(nb.canUndo)
            nb.undo()
            XCTAssertEqual(state(), expected)
        }
        XCTAssertFalse(nb.canUndo)
        for expected in states.dropFirst() {
            nb.redo()
            XCTAssertEqual(state(), expected)
        }
        XCTAssertFalse(nb.canRedo)
        // A new change forgets what was undone.
        nb.undo()
        nb.insert(at: 0)
        XCTAssertFalse(nb.canRedo)
    }

    func testUndoKeepsWhatWasTypedSince() throws {
        let nb = try notebook(["print(1)"], outputs: true)
        nb.setKind(.markdown, of: nb.cells[0])
        nb.setSource("print(1) and more", of: nb.cells[0])
        nb.undo()
        XCTAssertEqual(nb.cells[0].kind, .code)
        XCTAssertEqual(nb.cells[0].source, "print(1) and more")
        XCTAssertEqual(nb.cells[0].items.count, 1)

        nb.setHeading(1, of: nb.cells[0])
        XCTAssertEqual(nb.cells[0].source, "# print(1) and more")
        nb.setSource("# changed", of: nb.cells[0])
        nb.undo()
        XCTAssertEqual(nb.cells[0].source, "# changed")
    }

    func testClearingAllOutputsCanBeUndone() throws {
        let nb = try notebook(["a", "b"], outputs: true)
        nb.clearOutputs(all: true)
        XCTAssertEqual(nb.cells.map(\.items.count), [0, 0])
        XCTAssertEqual(nb.undoName, "Clear All Outputs")
        nb.undo()
        XCTAssertEqual(nb.cells.map(\.items.count), [1, 1])
        XCTAssertEqual(nb.cells.map(\.executionCount), [1, 1])
        // Nothing to clear is not a step.
        nb.clearOutputs(all: true)
        nb.clearOutputs(all: true)
        nb.undo()
        XCTAssertEqual(nb.cells.map(\.items.count), [1, 1])
    }

    // MARK: Split and merge

    func testSplitAndMerge() throws {
        let nb = try notebook(["x = 1\ny = 2\nz = 3", "w = 4"])
        nb.split(nb.cells[0], at: ("x = 1\n" as NSString).length)
        XCTAssertEqual(sources(nb), ["x = 1", "y = 2\nz = 3", "w = 4"])
        XCTAssertEqual(nb.selection, nb.cells[1].id)
        // At an end there is nothing to split off.
        nb.split(nb.cells[1], at: 0)
        nb.split(nb.cells[2], at: 5)
        XCTAssertEqual(nb.cells.count, 3)

        nb.selection = nb.cells[0].id
        XCTAssertTrue(nb.canMerge)
        nb.mergeSelected()
        XCTAssertEqual(sources(nb), ["x = 1\ny = 2\nz = 3", "w = 4"])
        nb.selectAll()
        nb.mergeSelected()
        XCTAssertEqual(sources(nb), ["x = 1\ny = 2\nz = 3\nw = 4"])
        XCTAssertFalse(nb.canMerge)
    }

    // MARK: Trust

    func testSavedScriptsWaitForTrust() throws {
        Trust.file = root.appendingPathComponent("trusted-" + UUID().uuidString + ".txt")
        defer { Trust.file = nil }
        // A notebook from elsewhere, with a script in its saved output.
        let script = #"{"cell_type":"code","metadata":{},"execution_count":1,"source":"show()","outputs":[{"output_type":"display_data","metadata":{},"data":{"text/html":"<div id='a'></div><script>steal()</script>"}}]}"#
        let plain = #"{"cell_type":"code","metadata":{},"execution_count":2,"source":"1","outputs":[{"output_type":"display_data","metadata":{},"data":{"text/html":"<b>bold</b><p>on the table = 1</p>"}}]}"#
        let url = root.appendingPathComponent("theirs.ipynb")
        try Data(#"{"cells":[\#(script),\#(plain)],"metadata":{},"nbformat":4,"nbformat_minor":5}"#.utf8).write(to: url)

        let nb = try Notebook(url: url, root: root, server: nil)
        XCTAssertFalse(nb.trusted)
        XCTAssertTrue(nb.blocksScripts)
        XCTAssertTrue(nb.cells[0].items[0].hasScript)
        XCTAssertFalse(nb.cells[1].items[0].hasScript)
        // Views and menus ask often; the HTML is looked through once.
        _ = (nb.blocksScripts, nb.blocksScripts, nb.cells[0].items[0].hasScript)
        XCTAssertEqual(nb.cells[0].items[0].scriptChecks, 1)
        // Editing and saving it does not make it trusted.
        nb.setSource("show()  # mine", of: nb.cells[0])
        XCTAssertTrue(nb.save())
        XCTAssertTrue(try Notebook(url: url, root: root, server: nil).blocksScripts)

        // Saying so does, and it stays so.
        nb.trust()
        XCTAssertFalse(nb.blocksScripts)
        XCTAssertFalse(try Notebook(url: url, root: root, server: nil).blocksScripts)
        nb.setSource("show()  # again", of: nb.cells[0])
        XCTAssertTrue(nb.save())
        XCTAssertTrue(try Notebook(url: url, root: root, server: nil).trusted)

        // Changed by another program, it asks again.
        try Data(String(decoding: try Data(contentsOf: url), as: UTF8.self).replacing("steal()", with: "steal(2)").utf8).write(to: url)
        XCTAssertTrue(try Notebook(url: url, root: root, server: nil).blocksScripts)

        // A notebook without scripts never asks, and one made here is known.
        let own = try notebook(["x = 1"])
        XCTAssertFalse(own.blocksScripts)
        own.setSource("x = 2", of: own.cells[0])
        XCTAssertTrue(own.save())
        XCTAssertTrue(try Notebook(url: own.url, root: root, server: nil).trusted)
    }

    // MARK: Earlier versions

    func testKeepsEarlierVersionsAndGoesBack() throws {
        let kept = root.appendingPathComponent("versions-" + UUID().uuidString)
        Versions.folder = kept
        defer { Versions.folder = nil }
        let nb = try notebook(["first"])
        XCTAssertTrue(Versions.list(for: nb.url).isEmpty)
        // The save keeps what it writes over.
        nb.setSource("second", of: nb.cells[0])
        XCTAssertTrue(nb.save())
        XCTAssertEqual(Versions.list(for: nb.url).count, 1)
        // Not again so soon.
        nb.setSource("third", of: nb.cells[0])
        XCTAssertTrue(nb.save())
        XCTAssertEqual(Versions.list(for: nb.url).count, 1)
        // Later, yes: the copy is of the file before this save.
        XCTAssertTrue(Versions.keep(nb.url, now: Date().addingTimeInterval(Versions.interval + 1)))
        XCTAssertFalse(Versions.keep(nb.url, now: Date().addingTimeInterval(2 * Versions.interval + 2)), "the same as the last copy")
        let versions = Versions.list(for: nb.url)
        XCTAssertEqual(versions.count, 2)
        XCTAssertEqual(try Notebook(url: versions[1].url, root: root, server: nil).cells[0].source, "first")

        // Going back keeps what was there, and the copies follow a rename.
        try Versions.restore(versions[1], to: nb.url)
        nb.reload()
        XCTAssertEqual(nb.cells[0].source, "first")
        let renamed = nb.url.deletingLastPathComponent().appendingPathComponent("Renamed.ipynb")
        try FileManager.default.moveItem(at: nb.url, to: renamed)
        nb.moved(to: renamed)
        XCTAssertEqual(Versions.list(for: renamed).count, 2)
        XCTAssertEqual(try Notebook(url: Versions.list(for: renamed)[0].url, root: root, server: nil).cells[0].source, "third")
    }

    func testOutputLinksOpenOnlyWebAndMail() {
        for good in ["https://numpy.org/doc", "HTTP://a.b", "mailto:a@b.c"] { XCTAssertTrue(OutputLinks.opens(URL(string: good)!), good) }
        for bad in ["file:///Applications/Calculator.app", "x-apple.systempreferences:com.apple.x", "javascript:alert(1)",
                    "ssh://host", "smb://host/share", "/relative/path", "vnc://host"] {
            XCTAssertFalse(OutputLinks.opens(URL(string: bad)!), bad)
        }
    }

    // MARK: Code lookup

    func testFindsWhereANameIsDefined() {
        let cells = ["import numpy as np\nfrom math import sqrt, pi", "", "def area(r):\n    return pi * r ** 2\nx, y = 1, 2",
                     "total: float = 0\nfor item in [1]:\n    total += area(item)", "x = 5\nprint(x == 5)", "class Net:\n    pass"]
        func place(_ name: String, from: Int) -> [Int]? {
            CodeLookup.definition(of: name, in: cells, from: from).map { [$0.cell, $0.range.location] }
        }
        XCTAssertEqual(place("area", from: 3), [2, 4])
        XCTAssertEqual(place("np", from: 3), [0, 16])
        XCTAssertEqual(place("pi", from: 2), [0, 42])
        XCTAssertEqual(place("y", from: 5), [2, 39])
        XCTAssertEqual(place("item", from: 3), [3, 21])
        XCTAssertEqual(place("total", from: 4), [3, 0])
        // The nearest above wins, and a comparison is not a definition.
        XCTAssertEqual(place("x", from: 3), [2, 36])
        XCTAssertEqual(place("x", from: 5), [4, 0])
        // Defined only below.
        XCTAssertEqual(place("Net", from: 0), [5, 6])
        XCTAssertNil(place("nothing", from: 3))
        XCTAssertNil(place("r", from: 5))

        XCTAssertEqual(CodeLookup.name(at: 3, in: "np.zeros(3)"), "zeros")
        XCTAssertEqual(CodeLookup.name(at: 2, in: "np.zeros(3)"), "np")
        XCTAssertNil(CodeLookup.name(at: 9, in: "np.zeros(3)"))
        XCTAssertNil(CodeLookup.name(at: 4, in: "a = 12"))
    }

    func testCompletesFromWhatIsWritten() {
        let cells = ["import numpy as np\nweights = np.zeros(3)\nweighted = weights.sum()", "", "def weigh(x): return x"]
        let names = CodeLookup.completions("y = wei", cursor: 7, in: cells)
        XCTAssertEqual(names?.matches, ["weigh", "weighted", "weights"])
        XCTAssertEqual(names?.range, NSRange(location: 4, length: 3))
        // Python's own words too, but not the word itself.
        XCTAssertEqual(CodeLookup.completions("pri", cursor: 3, in: cells)?.matches, ["print"])
        XCTAssertNil(CodeLookup.completions("print", cursor: 5, in: []))
        // After a dot, what follows a dot elsewhere.
        XCTAssertEqual(CodeLookup.completions("np.", cursor: 3, in: cells)?.matches, ["sum", "zeros"])
        XCTAssertEqual(CodeLookup.completions("np.z", cursor: 4, in: cells)?.matches, ["zeros"])
        XCTAssertNil(CodeLookup.completions("x = ", cursor: 4, in: cells))
        XCTAssertNil(CodeLookup.completions("12", cursor: 2, in: cells))
    }

    func testReadsASyntaxError() {
        let text = "x = 1\nprint(x))\ny = 2"
        let found = CodeLookup.syntaxError(from: #"{"line": 2, "column": 9, "end_line": 2, "end_column": 10, "message": "unmatched ')'"}"#, in: text)
        XCTAssertEqual(found, .init(range: NSRange(location: 14, length: 1), message: "unmatched ')'"))
        // Without a place in the line, the line without its indent.
        let whole = CodeLookup.syntaxError(from: #"{"line": 2, "column": null, "end_line": null, "end_column": null, "message": "m"}"#, in: "if a:\n    b =")
        XCTAssertEqual(whole?.range, NSRange(location: 10, length: 3))
        // At the end of the text.
        let end = CodeLookup.syntaxError(from: #"{"line": 2, "column": 1, "message": "expected an indented block"}"#, in: "def f():")
        XCTAssertEqual(end?.range, NSRange(location: 0, length: 8))
        XCTAssertNil(CodeLookup.syntaxError(from: "", in: text))
    }

    // MARK: Markdown

    func testMarkdownPicturesAndHTML() {
        XCTAssertEqual(MarkdownBlock.parseAfresh("Before ![a plot](images/plot.png) after"),
                       [.paragraph("Before"), .image(source: "images/plot.png", alt: "a plot", width: nil), .paragraph("after")])
        XCTAssertEqual(MarkdownBlock.parseAfresh("<center><img src=\"fig 1.png\" width=\"300\" alt=\"Net\"/></center>"),
                       [.image(source: "fig 1.png", alt: "Net", width: 300)])
        XCTAssertEqual(MarkdownBlock.parseAfresh("<details><summary>Hint</summary>Use <b>numpy</b><br>here</details>"),
                       [.paragraph("**Hint**"), .paragraph("Use **numpy**\nhere")])
        XCTAssertEqual(MarkdownBlock.parseAfresh("<h2>Title</h2><a href=\"https://a.b\">link</a>"),
                       [.heading(2, "Title"), .paragraph("[link](https://a.b)")])
        // Code and what is not HTML keep their angle brackets.
        XCTAssertEqual(MarkdownBlock.parseAfresh("```\n<b>x</b>\n```\nif a<b and List<int> x"),
                       [.code("<b>x</b>", language: ""), .paragraph("if a<b and List<int> x")])

        let pixel = "iVBORw0KGgo="
        let images = MarkdownImages(folder: URL(fileURLWithPath: "/n/course"), attachments: .dict(["p.png": .dict(["image/png": .string(pixel)])]))
        XCTAssertEqual(images.find("attachment:p.png"), .data(Data(base64Encoded: pixel)!))
        XCTAssertEqual(images.find("attachment:q.png"), .missing)
        XCTAssertEqual(images.find("images/a%20b.png"), .file(URL(fileURLWithPath: "/n/course/images/a b.png")))
        XCTAssertEqual(images.find("https://x.org/a.png"), .web(URL(string: "https://x.org/a.png")!))
        XCTAssertEqual(images.find("data:image/png;base64," + pixel), .data(Data(base64Encoded: pixel)!))
        XCTAssertEqual(images.find("javascript:alert(1)"), .missing)
    }

    // MARK: Headings

    func testOutlineAndFolding() throws {
        let nb = try notebook(["# One", "a", "## Sub\nwords", "b", "# Two", "c", "#notaheading", "x = 1  # comment"])
        for index in [0, 2, 4, 6] { nb.setKind(.markdown, of: nb.cells[index]) }
        XCTAssertEqual(nb.outline.map(\.title), ["One", "Sub", "Two"])
        XCTAssertEqual(nb.outline.map(\.level), [1, 2, 1])
        XCTAssertNil(nb.cells[7].heading)

        nb.selection = nb.cells[3].id
        nb.toggleCollapsed(nb.cells[0])
        XCTAssertEqual(nb.visibleCells.map(\.source), ["# One", "# Two", "c", "#notaheading", "x = 1  # comment"])
        XCTAssertEqual(nb.hiddenCount(under: nb.cells[0]), 3)
        // The selection was folded away, so it is on the heading.
        XCTAssertEqual(nb.selection, nb.cells[0].id)
        // Moving on and inserting go past what is folded.
        nb.select(offset: 1)
        XCTAssertEqual(nb.selectedCell?.source, "# Two")
        nb.selection = nb.cells[0].id
        nb.insert(below: true)
        XCTAssertEqual(nb.cells.map(\.source).prefix(5), ["# One", "a", "## Sub\nwords", "b", ""])
        // The new cell is under the heading, and what is selected is shown.
        XCTAssertFalse(nb.cells[0].isCollapsed)
        nb.undo()
        nb.toggleCollapsed(nb.cells[0])

        // It is saved as JupyterLab does, and read back.
        XCTAssertTrue(nb.save())
        let again = try Notebook(url: nb.url, root: root, server: nil)
        XCTAssertEqual(again.visibleCells.count, 5)
        // Going to a folded cell shows it.
        again.show(again.cells[2].id)
        XCTAssertEqual(again.visibleCells.count, 8)
        XCTAssertFalse(again.cells[0].isCollapsed)
        // A cell that stops being a heading folds nothing.
        nb.setSource("One", of: nb.cells[0])
        XCTAssertEqual(nb.visibleCells.count, 8)
    }

    // MARK: Running

    func testRunAboveAndBelowQueueTheRightCells() throws {
        let nb = try notebook(["a", "b", "c", "d"])
        nb.selection = nb.cells[2].id
        nb.runAbove()
        // Without a server nothing starts, and the queue is given up at once. What was queued shows first.
        XCTAssertEqual(nb.cells.map { $0.run == .queued }, [true, true, false, false])
    }

    // MARK: Saving

    private func wait(_ seconds: Double = 10, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < end else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testAutosaveWritesInTheBackground() async throws {
        let nb = try notebook(["a"])
        nb.setSource("b", of: nb.cells[0])
        XCTAssertTrue(nb.dirty)
        try await wait { !nb.dirty }
        XCTAssertEqual(try Notebook(url: nb.url, root: root, server: nil).cells[0].source, "b")
        // The file is the notebook's own: the next save does not take it for another program's.
        nb.setSource("c", of: nb.cells[0])
        XCTAssertTrue(nb.save())
        XCTAssertFalse(nb.conflict)
        XCTAssertEqual(try Notebook(url: nb.url, root: root, server: nil).cells[0].source, "c")
    }

    func testAutosaveDoesNotOverwriteOutsideChanges() async throws {
        let nb = try notebook(["a"])
        let other = try notebook(["outside"])
        nb.setSource("mine", of: nb.cells[0])
        let outside = try Data(contentsOf: other.url)
        try outside.write(to: nb.url, options: .atomic)
        try await wait { nb.conflict }
        XCTAssertEqual(try Data(contentsOf: nb.url), outside)
        XCTAssertTrue(nb.dirty)
    }

    /// Cmd-S writes off the main thread, like the autosave, so a notebook with many plots does not freeze.
    func testSaveFromTheMenuDoesNotWaitForTheDisk() async throws {
        let nb = try notebook(["a"])
        nb.setSource("b", of: nb.cells[0])
        let gate = DispatchSemaphore(value: 0)
        nb.saveQueue.async { _ = gate.wait(timeout: .now() + 2) }
        let start = Date()
        nb.saveSoon()
        XCTAssertLessThan(Date().timeIntervalSince(start), 1, "waited for the disk")
        gate.signal()
        try await wait { !nb.dirty }
        XCTAssertEqual(try Notebook(url: nb.url, root: root, server: nil).cells[0].source, "b")
        XCTAssertFalse(nb.conflict)
    }

    /// Puts other content of the same size in the file, with its time as it was, so only reading it tells.
    private func sameStamp(_ url: URL, as other: URL) throws {
        var info = stat()
        XCTAssertEqual(stat(url.path, &info), 0)
        let data = try Data(contentsOf: other)
        XCTAssertEqual(Int64(data.count), info.st_size)
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: data)
        try handle.close()
        var times = [info.st_atimespec, info.st_mtimespec]
        XCTAssertEqual(utimensat(AT_FDCWD, url.path, &times, 0), 0)
    }

    /// Opening and reading again note the file's time and size, so the first look at it does not read it all.
    func testOpeningNotesTheFileSoItIsNotReadAgain() throws {
        let nb = try notebook(["a"])
        try sameStamp(nb.url, as: try notebook(["b"]).url)
        nb.checkDisk()
        XCTAssertEqual(nb.cells[0].source, "a", "read the file on the first look after opening")
        nb.reload()
        XCTAssertEqual(nb.cells[0].source, "b")
        try sameStamp(nb.url, as: try notebook(["c"]).url)
        nb.checkDisk()
        XCTAssertEqual(nb.cells[0].source, "b", "read the file on the first look after reloading")
    }

    func testKeepDoesNotReadTheFileWhenNoCopyIsDue() throws {
        Versions.folder = root.appendingPathComponent("versions-" + UUID().uuidString)
        defer { Versions.folder = nil }
        let nb = try notebook(["a"])
        XCTAssertTrue(Versions.keep(nb.url, always: true))
        var reads = 0
        XCTAssertFalse(Versions.keep(nb.url) { reads += 1; return try? Data(contentsOf: $0) })
        XCTAssertEqual(reads, 0, "read the file though no copy was due")
    }

    func testSaveRightAfterAnEditWritesTheLatest() async throws {
        let nb = try notebook(["a"])
        for round in 0..<20 {
            nb.setSource("edit \(round)", of: nb.cells[0])
            // Let the autosave begin, then change and save while it may still be writing.
            if round % 2 == 0 { try await Task.sleep(for: .milliseconds(2050)) }
            nb.setSource("last \(round)", of: nb.cells[0])
            XCTAssertTrue(nb.save())
            XCTAssertEqual(try Notebook(url: nb.url, root: root, server: nil).cells[0].source, "last \(round)")
            if round >= 3 { break }
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try Notebook(url: nb.url, root: root, server: nil).cells[0].source, "last 3")
        XCTAssertFalse(nb.conflict)
    }
}
