import SwiftUI
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

/// Find, first in the notebook alone, then in the whole view in a window that is never shown.
@MainActor
final class FindTests: XCTestCase {
    private var folder: URL!
    private var notebook: Notebook!
    private var window: NSWindow!
    private var finder: NotebookFinder { notebook.finder }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil)
    }

    override func tearDown() async throws {
        window?.contentView = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func stream(_ text: String) -> KernelClient.Event {
        .output(.dict(["output_type": .string("stream"), "name": .string("stdout"), "text": .string(text)]))
    }

    private func display(_ data: [String: JSON]) -> KernelClient.Event {
        .output(.dict(["output_type": .string("display_data"), "data": .dict(data), "metadata": .dict([:])]))
    }

    private func find(_ query: String) {
        finder.open()
        finder.query = query
    }

    // MARK: Searching

    func testFindsCodeAndEveryKindOfOutputInPageOrder() {
        let cell = notebook.cells[0]
        notebook.setSource("needle = 1", of: cell)
        cell.apply(stream("a \u{1B}[31mnee\u{1B}[0mdle\n"))
        cell.apply(display(["text/html": .string("<table><tr><th>x</th><td>Needle</td></tr></table>")]))
        cell.apply(display(["text/markdown": .string("# Title\n\nsome **nee**dle")]))
        cell.apply(.output(.dict(["output_type": .string("error"), "ename": .string("E"), "evalue": .string(""),
                                  "traceback": .array([.string("\u{1B}[0;31mNEEDLE\u{1B}[0m")])])))
        // Hidden behind the image.
        cell.apply(display(["image/png": .string(""), "text/plain": .string("needle")]))
        find("needle")
        XCTAssertEqual(finder.matches.map(\.place.output), [nil] + cell.items.prefix(4).map(\.id))
        XCTAssertEqual(finder.matches.map(\.range.location), [0, 2, 3, 5, 0])
        XCTAssertEqual(finder.matches.map(\.place.part), [0, 0, 0, 1, 0])
        XCTAssertEqual(finder.summary, "1 of 5")
    }

    func testMovesAroundAndWraps() {
        notebook.setSource("x x", of: notebook.cells[0])
        notebook.insert(at: 1, source: "x")
        notebook.selection = notebook.cells[1].id
        find("x")
        XCTAssertEqual(finder.index, 2, "starts at the selected cell")
        finder.next(); XCTAssertEqual(finder.index, 0)
        XCTAssertEqual(notebook.selection, notebook.cells[0].id)
        finder.previous(); XCTAssertEqual(finder.index, 2)
        find("absent"); XCTAssertEqual(finder.summary, "Not found")
        finder.next(); XCTAssertNil(finder.current)
        finder.close()
        XCTAssertTrue(finder.matches.isEmpty)
        finder.next(); XCTAssertTrue(finder.isOpen)
        XCTAssertEqual(finder.query, "absent")
    }

    func testMarkdownIsSearchedAsShown() {
        let cell = notebook.cells[0]
        notebook.setKind(.markdown, of: cell)
        notebook.setSource("a **b** c", of: cell)
        find("a b c"); XCTAssertEqual(finder.matches.count, 0, "still shown as source")
        cell.rendered = true
        finder.refresh(); XCTAssertEqual(finder.matches.count, 1)
    }

    func testSearchingAgainDoesNotRemakeUnchangedText() {
        let cell = notebook.cells[0]
        notebook.setKind(.markdown, of: cell)
        notebook.setSource("some **needle**", of: cell)
        cell.rendered = true
        let code = notebook.insert(at: 1, source: "x")
        code.apply(display(["text/markdown": .string("a *needle*")]))
        code.apply(.output(.dict(["output_type": .string("error"), "ename": .string("E"), "evalue": .string(""),
                                  "traceback": .array([.string("\u{1B}[0;31mneedle\u{1B}[0m")])])))
        find("needle")
        XCTAssertEqual(finder.matches.count, 3)
        let made = finder.made
        finder.refresh()
        XCTAssertEqual(finder.made, made, "nothing changed, so nothing is parsed again")
        notebook.setSource("more needle", of: cell)
        finder.refresh()
        XCTAssertEqual(finder.made, made + 1, "only the changed cell")
        XCTAssertEqual(finder.matches.count, 3)
    }

    func testNewOutputIsFoundAndCurrentStays() async throws {
        let cell = notebook.cells[0]
        cell.apply(stream("hit hit\n"))
        find("hit"); finder.next()
        XCTAssertEqual(finder.summary, "2 of 2")
        cell.apply(stream("hit\n"))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(finder.summary, "2 of 3")
        // A new output, and one more on it, after the first refresh.
        cell.apply(display(["text/plain": .string("hit")]))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(finder.summary, "2 of 4")
        cell.clearOutputs()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(finder.summary, "Not found")
    }

    func testLimit() {
        notebook.cells[0].apply(stream(String(repeating: "e", count: NotebookFinder.limit + 5)))
        find("e")
        XCTAssertEqual(finder.summary, "1 of \(NotebookFinder.limit)+")
    }

    func testMatchCase() {
        notebook.setSource("Cat cat CAT", of: notebook.cells[0])
        find("cat"); XCTAssertEqual(finder.matches.count, 3)
        finder.matchCase = true
        XCTAssertEqual(finder.matches.map(\.range.location), [4])
    }

    func testReplaceStepsOnAndLeavesOutputAlone() {
        let cell = notebook.cells[0]
        notebook.setSource("a a", of: cell)
        cell.apply(stream("a"))
        notebook.insert(at: 1, source: "a")
        notebook.selection = cell.id
        find("a")
        finder.replacement = "aa"
        finder.replace()
        XCTAssertEqual(cell.source, "aa a")
        XCTAssertEqual(finder.current?.range.location, 3, "not inside what was put in")
        finder.replace()
        XCTAssertEqual(cell.source, "aa aa")
        XCTAssertNotNil(finder.current?.place.output)
        XCTAssertFalse(finder.canReplace)
        finder.replace()
        XCTAssertEqual(cell.outputs[0]["text"]?.text, "a")
    }

    func testReplaceAll() {
        notebook.setSource("Dog dog", of: notebook.cells[0])
        notebook.insert(at: 1, source: "dog")
        notebook.insert(.markdown, at: 2, source: "dog")
        notebook.cells[0].apply(stream("dog"))
        find("dog")
        finder.replacement = "$0"
        finder.replaceAll()
        XCTAssertEqual(notebook.cells.map(\.source), ["$0 $0", "$0", "dog"])
        XCTAssertEqual(finder.summary, "Replaced 3")
        XCTAssertEqual(finder.matches.count, 2)
        XCTAssertFalse(finder.canReplaceAll)
    }

    // MARK: Showing

    func testBarStaysNarrow() {
        func width() -> CGFloat { NSHostingView(rootView: FindBar(finder: finder)).fittingSize.width }
        finder.open()
        let empty = width()
        XCTAssertLessThan(empty, 330)
        notebook.cells[0].apply(stream(String(repeating: "e", count: NotebookFinder.limit + 5)))
        find("e")
        finder.previous()
        XCTAssertEqual(width(), empty)
        finder.showsReplace = true
        XCTAssertEqual(width(), empty)
    }

    func testReplaceCanBeUndone() async throws {
        notebook.setSource("one one", of: notebook.cells[0])
        try await show()
        find("one")
        finder.replacement = "three"
        finder.replaceAll()
        try await settle()
        let editor = try XCTUnwrap(views(CellTextView.self).first)
        XCTAssertEqual(editor.string, "three three")
        XCTAssertEqual(editor.undoManager?.canUndo, true)
        editor.undoManager?.undo()
        try await settle()
        XCTAssertEqual(notebook.cells[0].source, "one one")
        XCTAssertEqual(editor.string, "one one")
    }

    func testUsesTheSelection() async throws {
        notebook.setSource("x y x y", of: notebook.cells[0])
        try await show()
        notebook.edit(notebook.cells[0])
        try await settle()
        let editor = try XCTUnwrap(window.firstResponder as? CellTextView)
        editor.setSelectedRange(NSRange(location: 4, length: 1))
        FindSelection.use(in: notebook, window: window)
        try await settle()
        XCTAssertEqual(finder.query, "x")
        XCTAssertEqual(finder.summary, "2 of 2")
        XCTAssertTrue(window.firstResponder === editor, "\(String(describing: window.firstResponder))")
    }

    private func show() async throws {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let defaults = UserDefaults(suiteName: folder.lastPathComponent)!
        window.contentView = NSHostingView(rootView: NotebookView(notebook: notebook, zoom: Zoom(defaults: defaults)).defaultAppStorage(defaults))
        try await settle()
    }

    private func settle() async throws {
        for _ in 0..<25 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func views<V: NSView>(_ type: V.Type) -> [V] {
        func find(_ view: NSView) -> [V] { ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap(find) }
        return find(window.contentView!)
    }

    private var page: NSScrollView { views(NSScrollView.self).first { $0.enclosingScrollView == nil }! }

    /// Where the current match is marked in the output's text.
    private func marked(_ view: OutputScrollView) -> NSRange? {
        var found: NSRange?
        let storage = view.text.textStorage!
        storage.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: storage.length)) { color, range, _ in
            if color as? NSColor == Theme.currentMatch { found = range }
        }
        return found
    }

    func testScrollsInsideTheBoxAndThePage() async throws {
        for index in 1..<40 { notebook.insert(at: index, source: "x = \(index)") }
        let cell = notebook.cells[30]
        cell.apply(stream((0..<5_000).map { "line \($0)\n" }.joined()))
        notebook.selection = notebook.cells[0].id
        try await show()
        find("line 3456")
        try await settle()
        let box = try XCTUnwrap(views(OutputScrollView.self).first)
        XCTAssertTrue(box.isLong)
        XCTAssertEqual(marked(box), finder.current?.range)
        // On screen, in both the box and the page.
        let rect = try XCTUnwrap(box.frame(of: XCTUnwrap(finder.current).range))
        XCTAssertTrue(box.contentView.bounds.contains(rect), "\(rect) in \(box.contentView.bounds)")
        let onPage = page.contentView.convert(rect, from: box.text)
        XCTAssertTrue(page.contentView.bounds.contains(onPage), "\(onPage) in \(page.contentView.bounds)")

        // Output that keeps coming does not move it away.
        let before = box.contentView.bounds.minY
        cell.apply(stream("more\n"))
        try await settle()
        XCTAssertEqual(box.contentView.bounds.minY, before, accuracy: 1)
        finder.close()
        try await settle()
        XCTAssertNil(marked(box))
    }

    func testScrollsToCodeAndToTables() async throws {
        for index in 1..<40 { notebook.insert(at: index, source: "x = \(index)") }
        notebook.setSource("target", of: notebook.cells[35])
        let rows = (0..<100).map { "<tr><td>\($0)</td><td>cell\($0)</td></tr>" }.joined()
        notebook.cells[5].apply(display(["text/html": .string("<table>\(rows)</table>")]))
        notebook.selection = notebook.cells[0].id
        try await show()
        find("target")
        try await settle()
        let editor = try XCTUnwrap(views(CellTextView.self).first { $0.string == "target" })
        XCTAssertNotNil(editor.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil))
        XCTAssertTrue(page.contentView.bounds.contains(page.contentView.convert(editor.bounds, from: editor)))

        notebook.selection = notebook.cells[0].id
        let there = page.contentView.bounds.minY
        finder.query = "cell50"
        try await settle()
        XCTAssertEqual(finder.summary, "1 of 1")
        let here = page.contentView.bounds.minY
        XCTAssertGreaterThan(here, 300)
        XCTAssertNotEqual(here, there)
        finder.query = "cell99"
        try await settle()
        XCTAssertGreaterThan(page.contentView.bounds.minY, here)
    }

    private func picture() throws -> NSBitmapImageRep {
        let view = try XCTUnwrap(window.contentView)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// Pixels that changed, outside the field itself, where its text and caret are drawn.
    private func changed(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, around field: NSTextField) -> Int {
        let view = window.contentView!
        let inside = view.convert(field.bounds, from: field).insetBy(dx: -1, dy: -1)
        let scale = CGFloat(a.pixelsWide) / view.bounds.width
        var count = 0
        for y in 0..<a.pixelsHigh {
            for x in 0..<a.pixelsWide {
                var point = NSPoint(x: CGFloat(x) / scale, y: CGFloat(y) / scale)
                if !view.isFlipped { point.y = view.bounds.height - point.y }
                if inside.contains(point) { continue }
                if a.colorAt(x: x, y: y) != b.colorAt(x: x, y: y) { count += 1 }
            }
        }
        return count
    }

    /// The field for Python's `input()` shows it has the keyboard as soon as it takes it, before a key is typed.
    func testAnswerFieldShowsTheKeyboardBeforeTyping() async throws {
        try await show()
        notebook.cells[0].input = Cell.InputRequest(prompt: "Name?", password: false)
        try await settle()
        let field = try XCTUnwrap(views(NSTextField.self).first { $0.isEditable && $0.accessibilityLabel() == "Name?" })
        window.makeFirstResponder(nil)
        try await settle()
        let none = try picture()
        window.makeFirstResponder(field)
        try await settle()
        XCTAssertTrue(window.firstResponder === field.currentEditor())
        XCTAssertGreaterThan(changed(none, try picture(), around: field), 20, "Nothing shows that the field has the keyboard")
    }

    /// With AppKit's focus ring gone, the field with the keyboard has to show it some other way.
    func testFieldWithTheKeyboardShowsIt() async throws {
        finder.showsReplace = true
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: FindBar(finder: finder).frame(width: 600, height: 200))
        try await settle()
        let fields = views(NSTextField.self).filter { $0.isEditable }
        let find = try XCTUnwrap(fields.first { $0.placeholderString == "Find in Notebook" })
        let replace = try XCTUnwrap(fields.first { $0.placeholderString == "Replace in Code" })

        window.makeFirstResponder(nil)
        try await settle()
        let none = try picture()
        window.makeFirstResponder(find)
        try await settle()
        let onFind = try picture()
        XCTAssertGreaterThan(changed(none, onFind, around: find), 20, "Nothing shows that Find has the keyboard")
        window.makeFirstResponder(replace)
        try await settle()
        let onReplace = try picture()
        XCTAssertGreaterThan(changed(onFind, onReplace, around: replace), 20, "Nothing shows that Replace took the keyboard")
    }

    func testFieldTakesTheKeyboardAndReturnsIt() async throws {
        notebook.setSource("x x x", of: notebook.cells[0])
        try await show()
        notebook.edit(notebook.cells[0])
        try await settle()
        XCTAssertTrue(window.firstResponder is CellTextView)
        finder.open()
        try await settle()
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertTrue(field.isFieldEditor)
        field.insertText("x", replacementRange: field.selectedRange())
        try await settle()
        XCTAssertEqual(finder.summary, "1 of 3")
        XCTAssertTrue(window.firstResponder === field)
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(finder.summary, "2 of 3")
        // Asking again selects the query, to be typed over.
        finder.open()
        try await settle()
        XCTAssertEqual((window.firstResponder as? NSTextView)?.selectedRange(), NSRange(location: 0, length: 1))
        (window.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await settle()
        XCTAssertFalse(finder.isOpen)
        XCTAssertFalse(window.firstResponder is NSTextView)
        XCTAssertNil(notebook.editing)
    }
}
