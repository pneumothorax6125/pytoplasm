import SwiftUI
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

@MainActor
final class TutorTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var notebook: Notebook!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: folder.lastPathComponent)!
        notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil)
        notebook.setSource("a = 1\nb = a[0]", of: notebook.cells[0])
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: folder.lastPathComponent)
        try? FileManager.default.removeItem(at: folder)
    }

    private func window(_ width: CGFloat) -> (NSWindow, NSView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 700),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: NavigationSplitView {
            List { Text("Notebook") }.navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 340)
        } detail: {
            NotebookView(notebook: notebook, zoom: Zoom(defaults: defaults))
        }.frame(minWidth: 1000, minHeight: 460).defaultAppStorage(defaults))
        host.sceneBridgingOptions = .all
        window.contentView = host
        return (window, host)
    }

    private func settle(_ window: NSWindow) async throws {
        for _ in 0..<40 {
            window.updateConstraintsIfNeeded()
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func editor(_ view: NSView) -> CellTextView? { (view as? CellTextView) ?? view.subviews.lazy.compactMap(editor).first }

    func testSelectedCodeIsWhatIsAskedAbout() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        XCTAssertNil(TutorAsk.selection(in: window))
        let view = CellTextView.make()
        view.string = notebook.cells[0].source
        window.contentView!.addSubview(view)
        XCTAssertTrue(window.makeFirstResponder(view))
        view.setSelectedRange(NSRange(location: 6, length: 8))
        XCTAssertTrue(TutorAsk.selection(in: window) === view)
        // Not text elsewhere, as in an answer.
        let other = NSTextView()
        other.string = "answer"
        window.contentView!.addSubview(other)
        XCTAssertTrue(window.makeFirstResponder(other))
        other.setSelectedRange(NSRange(location: 0, length: 3))
        XCTAssertNil(TutorAsk.selection(in: window))
    }

    private func editors(_ view: NSView) -> [CellTextView] { (view as? CellTextView).map { [$0] } ?? view.subviews.flatMap(editors) }

    private func output(_ view: NSView) -> OutputTextView? { (view as? OutputTextView) ?? view.subviews.lazy.compactMap(output).first }

    /// Where the panel keeps whether it is open.
    private func openPanel() { defaults.set(true, forKey: TutorAsk.key) }

    func testPanelFollowsTheSelection() async throws {
        let first = notebook.cells[0], second = notebook.insert(at: 1, source: "c = 3")
        second.apply(.output(try JSON.parse(Data(#"{"output_type":"display_data","metadata":{},"data":{"text/plain":"plain"}}"#.utf8))))
        notebook.selection = first.id
        openPanel()
        let (window, host) = window(1200)
        try await settle(window)
        XCTAssertEqual(notebook.tutor.attached, "a = 1\nb = a[0]")
        // Selected code, then none.
        let view = try XCTUnwrap(editors(host).first { $0.cell === first })
        XCTAssertTrue(window.makeFirstResponder(view))
        view.setSelectedRange(NSRange(location: 6, length: 8))
        try await settle(window)
        XCTAssertEqual(notebook.tutor.attached, "b = a[0]")
        // Other text views that change on their own are not looked at.
        try XCTUnwrap(editors(host).first { $0.cell === second }).setSelectedRange(NSRange(location: 0, length: 1))
        try await settle(window)
        XCTAssertEqual(notebook.tutor.attached, "b = a[0]")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        try await settle(window)
        XCTAssertEqual(notebook.tutor.attached, "a = 1\nb = a[0]")
        // The cell as it is now.
        notebook.setSource("z", of: first)
        try await settle(window)
        XCTAssertEqual(notebook.tutor.attached, "z")
        // Output of a cell that is not selected.
        let text = try XCTUnwrap(output(host))
        XCTAssertTrue(window.makeFirstResponder(text))
        text.setSelectedRange(NSRange(location: 0, length: 3))
        try await settle(window)
        XCTAssertEqual(notebook.tutor.attached, "pla")
        XCTAssertEqual(notebook.selection, first.id)
        // Another cell.
        let third = notebook.insert(at: 2, source: "d")
        notebook.selection = third.id
        try await settle(window)
        XCTAssertEqual(notebook.tutor.attached, "d")
        window.contentView = nil
    }

    func testPanelTakesRoomFromThePage() async throws {
        let (window, host) = window(1200)
        try await settle(window)
        let before = try XCTUnwrap(editor(host)).frame.width
        openPanel()
        try await settle(window)
        let view = try XCTUnwrap(editor(host)), box = view.convert(view.bounds, to: host)
        XCTAssertLessThan(box.width, before)
        let field = try XCTUnwrap(fields(host).first)
        XCTAssertGreaterThan(field.convert(field.bounds, to: host).minX, box.maxX)
        XCTAssertLessThan(field.convert(field.bounds, to: host).maxX, host.bounds.maxX)
        defaults.set(false, forKey: TutorAsk.key)
        try await settle(window)
        XCTAssertEqual(try XCTUnwrap(editor(host)).frame.width, before, accuracy: 1)
        window.contentView = nil
    }

    private func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? view.subviews.flatMap(fields) }

    func testEditorMenuOffersTheTutor() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = CellTextView.make()
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        view.string = "x"
        window.contentView!.addSubview(view)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        for _ in 0..<2 {
            XCTAssertEqual(view.menu(for: click)?.items.filter { $0.title == "Ask Tutor…" }.count, 1)
        }
    }

    func testSelectedOutputBelongsToItsCell() async throws {
        let second = notebook.insert(at: 1, source: "df")
        for (index, data) in [#""text/plain": "plain""#, #""text/html": "<table><tr><td>1</td></tr></table>""#].enumerated() {
            let output = try JSON.parse(Data(#"{"output_type":"display_data","metadata":{},"data":{\#(data)}}"#.utf8))
            notebook.cells[index].apply(.output(output))
        }
        notebook.selection = notebook.cells[0].id
        let (window, host) = window(1200)
        try await settle(window)
        func outputs(_ view: NSView) -> [OutputTextView] { (view as? OutputTextView).map { [$0] } ?? view.subviews.flatMap(outputs) }
        let found = outputs(host)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(Set(found.compactMap { TutorAsk.cell(of: $0, in: notebook)?.id }), [notebook.cells[0].id, second.id])
        window.contentView = nil
    }

    func testReturnSendsTheQuestion() async throws {
        notebook = try Notebook(url: notebook.url, root: folder, server: nil, claude: ClaudeCode { _, _ in throw KitError("offline") })
        notebook.tutor.begin("x")
        openPanel()
        let (window, _) = window(1200)
        try await settle(window)
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        field.insertText("Why?", replacementRange: field.selectedRange())
        try await settle(window)
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await settle(window)
        XCTAssertEqual(notebook.tutor.exchanges.map(\.question), ["Why?"])
        XCTAssertEqual(notebook.tutor.exchanges.first?.problem, "offline")
        XCTAssertEqual(notebook.question, "")
        XCTAssertEqual((window.firstResponder as? NSTextView)?.isEditable, true)
        window.contentView = nil
    }

    /// VoiceOver hears when an answer is done, or could not be had.
    func testTheEndOfAnAnswerIsAnnounced() async throws {
        var said: [String] = []
        let post = Announcer.post
        Announcer.post = { said.append($0) }
        defer { Announcer.post = post }
        notebook = try Notebook(url: notebook.url, root: folder, server: nil, claude: ClaudeCode { _, _ in throw KitError("offline") })
        openPanel()
        let (window, _) = window(1200)
        try await settle(window)
        XCTAssertEqual(said, [])
        notebook.tutor.ask("Why?", in: notebook)
        try await settle(window)
        XCTAssertEqual(said, ["The tutor could not answer: offline"])
        window.contentView = nil
    }

    /// Saved first, so the Trash holds the latest text. Nothing may write the file again.
    func testDeletingANotebook() throws {
        let state = AppState(root: folder), trash = folder.appendingPathComponent("trashed")
        state.open[notebook.url] = notebook
        state.selection = notebook.url
        state.refreshNow()
        XCTAssertEqual(state.files.map(\.url.lastPathComponent), ["Untitled.ipynb"])
        state.delete([notebook.url]) { try FileManager.default.moveItem(at: $0, to: trash) }
        XCTAssertNil(state.problem)
        XCTAssertTrue(try String(contentsOf: trash, encoding: .utf8).contains("b = a[0]"))
        XCTAssertNil(state.selection)
        XCTAssertTrue(state.open.isEmpty)
        XCTAssertTrue(state.files.isEmpty)
        notebook.setSource("late", of: notebook.cells[0])
        notebook.save()
        notebook.save(overwrite: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: notebook.url.path))
    }

    func testFailedDeletionKeepsTheNotebookOpen() {
        let state = AppState(root: folder)
        state.open[notebook.url] = notebook
        state.selection = notebook.url
        state.delete([notebook.url]) { _ in throw KitError("no Trash") }
        XCTAssertEqual(state.problem?.contains("no Trash"), true)
        XCTAssertNotNil(state.current)
        notebook.setSource("still here", of: notebook.cells[0])
        XCTAssertTrue(notebook.save())
        XCTAssertEqual(try? String(contentsOf: notebook.url, encoding: .utf8).contains("still here"), true)
    }

    func testWhatTheTutorMadeThatIsGoneSaysSo() {
        let state = AppState.shared, before = state.selection
        let gone = Tutor.Made(path: "pytoplasm-test-\(UUID().uuidString)/Gone.ipynb", kind: .notebook)
        state.show(gone)
        XCTAssertEqual(state.problem, "\(gone.name) is no longer there.")
        state.problem = nil
        state.remove(gone)
        XCTAssertEqual(state.problem, "\(gone.name) is no longer there.")
        XCTAssertEqual(state.deleting, [])
        XCTAssertEqual(state.selection, before)
        state.problem = nil
        XCTAssertNil(state.opened(gone.url(in: state.root)))
    }

    func testPracticeGoesWhereItWasAskedFor() {
        let state = AppState.shared
        state.newPractice(at: URL(fileURLWithPath: "/tmp/lessons/a.ipynb"))
        XCTAssertEqual(state.practice?.folder.path, "/tmp/lessons")
        state.newPractice(at: URL(fileURLWithPath: "/tmp/lessons"))
        XCTAssertEqual(state.practice?.folder.path, "/tmp/lessons")
        state.newPractice(at: nil)
        XCTAssertEqual(state.practice?.folder, state.root)
        state.finishPractice(nil)
        XCTAssertNil(state.practice)
    }
}
