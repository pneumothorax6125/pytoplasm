import ShellCore
import SwiftUI
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

/// Times every part of the app. Off unless asked for:
/// PYTOPLASM_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter BenchTests
@MainActor
final class BenchTests: XCTestCase {
    private var folder: URL!
    private var window: NSWindow!

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PYTOPLASM_BENCH"] == "1", "only on request")
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        window?.contentView = nil
        window = nil
        // For a second after many windows came and went, every update waits for the window server.
        try await Task.sleep(for: .seconds(2))
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// The median of several runs, so one slow run does not count.
    private func bench(_ name: String, runs: Int = 7, pause: TimeInterval = 0, _ work: () throws -> Void) rethrows {
        var times: [Double] = []
        for _ in 0..<runs {
            if pause > 0 { RunLoop.main.run(until: Date().addingTimeInterval(pause)) }
            let start = ContinuousClock.now
            // Otherwise all earlier windows live until the test ends.
            try autoreleasepool { try work() }
            times.append((ContinuousClock.now - start) / .milliseconds(1))
        }
        if ProcessInfo.processInfo.environment["PYTOPLASM_RUNS"] != nil { print("RUNS \(name): \(times.map { String(format: "%.1f", $0) })") }
        times.sort()
        print("BENCH \(name)\t\(String(format: "%.3f", times[runs / 2])) ms\t(best \(String(format: "%.3f", times[0])))")
    }

    private func stream(_ text: String) -> KernelClient.Event {
        .output(.dict(["output_type": .string("stream"), "name": .string("stdout"), "text": .string(text)]))
    }

    private func html(_ rows: Int, _ columns: Int) -> String {
        "<table>" + (0..<rows).map { r in "<tr>" + (0..<columns).map { "<td>v\(r)-\($0)</td>" }.joined() + "</tr>" }.joined() + "</table>"
    }

    private let python = (0..<60).map { n in
        "def f\(n)(a, b=\(n)):\n    \"\"\"doc é\"\"\"\n    for i in range(a): # loop\n        print(f'{i} {b}', 1.5 + self.x)\n    return True\n"
    }.joined()

    private func data(cells: Int, lines: Int) -> Data {
        let list = (0..<cells).map { n in JSON.dict([
            "cell_type": .string("code"), "execution_count": .int(n), "id": .string("c\(n)"), "metadata": .dict([:]),
            "source": JSON.lines("x = \(n)\nfor i in range(x):\n    print(i, 'text')"),
            "outputs": .array([.dict(["output_type": .string("stream"), "name": .string("stdout"),
                                      "text": JSON.lines((0..<lines).map { "line \($0) of \"some\" é text\n" }.joined())])]),
        ]) }
        return JSON.dict(["cells": .array(list), "metadata": .dict([:]), "nbformat": .int(4), "nbformat_minor": .int(5)]).serialized()
    }

    // MARK: Without a window

    func testModel() throws {
        let file = data(cells: 200, lines: 1_000)
        let json = try JSON.parse(file)
        print("BENCH file \(file.count / 1024) KB")
        try bench("json parse") { _ = try JSON.parse(file) }
        bench("json serialize") { _ = json.serialized() }
        let image = JSON.dict(["data": .string(String(repeating: "iVBORw0KGgoAAAANSUhEUg", count: 200_000))])
        let imageData = image.serialized()
        try bench("json parse 4 MB image") { _ = try JSON.parse(imageData) }
        bench("json serialize 4 MB image") { _ = image.serialized() }
        let text = (0..<100_000).map { "line \($0) of some text\n" }.joined()
        bench("json lines 100k") { _ = JSON.lines(text) }
        let message = Data(#"{"header": {"msg_id": "a-b-c", "msg_type": "stream", "username": "u", "session": "s", "date": "2026-01-01T00:00:00Z", "version": "5.3"}, "msg_id": "a", "msg_type": "stream", "parent_header": {"msg_id": "p", "msg_type": "execute_request", "username": "u", "session": "s"}, "metadata": {}, "content": {"name": "stdout", "text": "12345\n"}, "buffers": [], "channel": "iopub"}"#.utf8)
        try bench("kernel message x10k") { for _ in 0..<10_000 { _ = try JSON.parse(message) } }
        bench("terminal 2.4 MB plain") { var b = TerminalBuffer(); _ = b.feed(text) }
        bench("terminal 20k small feeds") { var b = TerminalBuffer(); for i in 0..<20_000 { _ = b.feed("line \(i)\n") } }
        let colored = (0..<20_000).map { "\u{1B}[3\($0 % 8)mword\u{1B}[0m rest\n" }.joined()
        bench("terminal 20k colored") { var b = TerminalBuffer(); _ = b.feed(colored) }
        var buffer = TerminalBuffer()
        let runs = buffer.feed(colored).runs
        bench("style 40k runs") { _ = Theme.terminal(runs, zoom: 1) }
        bench("highlight 300 lines") { _ = PythonHighlighter.tokens(python) }
        let table = html(300, 20)
        bench("html table 300x20") { _ = HTMLTable(table) }
        let markdown = (0..<200).map { "# T\($0)\n\nSome **bold** text `x`\n\n- item\n- two\n\n| a | b |\n|---|---|\n| 1 | 2 |\n" }.joined()
        bench("markdown parse 200 sections") { _ = MarkdownBlock.parse(markdown) }
        bench("markdown inline x400") { for i in 0..<400 { _ = MarkdownBlock.inline("Some **bold** text `x` \(i)") } }

        let url = folder.appendingPathComponent("a.ipynb")
        try file.write(to: url)
        try bench("notebook open") { _ = try Notebook(url: url, root: folder, server: nil) }
        let notebook = try Notebook(url: url, root: folder, server: nil)
        bench("notebook save") { _ = notebook.save(overwrite: true) }
        bench("notebook check disk") { notebook.checkDisk() }
        var letters = 0
        bench("find keystroke, 200k lines") {
            letters += 1
            notebook.finder.open()
            notebook.finder.query = letters.isMultiple(of: 2) ? "line 99" : "zzz absent"
        }
        notebook.finder.close()
        let cell = notebook.cells[0]
        cell.clearOutputs()
        bench("stream append x20k") { for i in 0..<20_000 { cell.apply(stream("line \(i)\n")) } }
        bench("save while printing 140k lines") {
            cell.apply(stream("x\n"))
            _ = cell.json
        }
        let many = try Notebook(url: url, root: folder, server: nil)
        bench("display updates x1k, 200 cells") { for _ in 0..<1_000 { for c in many.cells { c.update("id", .dict([:])) } } }
    }

    func testFiles() throws {
        for d in 0..<100 {
            let sub = folder.appendingPathComponent("d\(d)")
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            for f in 0..<20 { try Data("{}".utf8).write(to: sub.appendingPathComponent("n\(f).ipynb")) }
        }
        bench("scan 2000 files") { _ = AppState.scan(folder, depth: 0) }
    }

    // MARK: In a window that is never shown

    private func show(_ notebook: Notebook, height: CGFloat = 800) {
        window?.contentView = nil
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: height), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let defaults = UserDefaults(suiteName: folder.lastPathComponent)!
        zoom = Zoom(defaults: defaults)
        // As in the app, where the window is there before the notebook.
        let shown = Shown()
        window.contentView = NSHostingView(rootView: Host(shown: shown, zoom: zoom).defaultAppStorage(defaults))
        window.contentView!.layoutSubtreeIfNeeded()
        shown.notebook = notebook
        // Until the first cells are there, not longer.
        let end = Date().addingTimeInterval(5)
        repeat {
            window.contentView!.layoutSubtreeIfNeeded()
            if !views(CellTextView.self).isEmpty { break }
            RunLoop.main.run(mode: .default, before: Date())
        } while Date() < end
    }

    @MainActor @Observable final class Shown { var notebook: Notebook? }
    private struct Host: View {
        let shown: Shown
        let zoom: Zoom
        var body: some View {
            ZStack { if let notebook = shown.notebook { NotebookView(notebook: notebook, zoom: zoom) } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    private var zoom: Zoom!

    private func settle() {
        for _ in 0..<15 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    /// Runs what is pending and lays out, without idle waiting.
    private func update() {
        for _ in 0..<3 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(mode: .default, before: Date())
        }
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func views<V: NSView>(_ type: V.Type) -> [V] {
        func find(_ view: NSView) -> [V] { ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap(find) }
        return find(window.contentView!)
    }

    private func open(cells: Int, lines: Int) throws -> Notebook {
        let url = folder.appendingPathComponent("\(UUID().uuidString).ipynb")
        try data(cells: cells, lines: lines).write(to: url)
        return try Notebook(url: url, root: folder, server: nil)
    }

    func testOpening() throws {
        let notebook = try open(cells: 200, lines: 10)
        bench("open window, 200 cells, first screen", runs: 7) { show(notebook) }
        bench("open window, 200 cells, all built", runs: 7, pause: 2) {
            show(notebook)
            let end = Date().addingTimeInterval(5)
            while views(CellTextView.self).count < 200, Date() < end { update() }
        }
        let long = try open(cells: 20, lines: 5_000)
        bench("open window, 20 long outputs", runs: 3) { show(long); update() }
        let table = try open(cells: 1, lines: 1)
        table.cells[0].apply(.output(.dict(["output_type": .string("display_data"), "metadata": .dict([:]),
                                            "data": .dict(["text/html": .string(html(300, 20))])])))
        bench("open window, table 300x20", runs: 3) { show(table); update() }
    }

    func testInteraction() throws {
        let notebook = try open(cells: 200, lines: 10)
        notebook.setSource(python, of: notebook.cells[0])
        show(notebook)
        settle()
        let editor = try XCTUnwrap(views(CellTextView.self).first { $0.string == python })
        editor.setSelectedRange(NSRange(location: 40, length: 0))
        bench("type a letter, 300-line cell", runs: 21) {
            editor.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
            update()
        }
        let small = try XCTUnwrap(views(CellTextView.self).first { $0.string.hasPrefix("x = 5\n") })
        bench("type a letter, 3-line cell", runs: 21) {
            small.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
            update()
        }
        bench("type a quote, 300-line cell", runs: 11) {
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            editor.insertText("\"", replacementRange: NSRange(location: NSNotFound, length: 0))
            update()
        }
        var n = 0
        bench("select next cell", runs: 21) { n += 1; notebook.selection = notebook.cells[n].id; update() }
        bench("zoom step", runs: 7) { n += 1; zoom.changePinch(by: n.isMultiple(of: 2) ? 0.06 : -0.06); update() }
        bench("insert cell", runs: 11) { notebook.insert(at: 5); update() }
        notebook.finder.open()
        bench("find keystroke on screen", runs: 11) {
            n += 1
            notebook.finder.query = n.isMultiple(of: 2) ? "line 9" : "line"
            update()
        }
        bench("find next on screen", runs: 21) { notebook.finder.next(); update() }
        notebook.finder.close()
        // Until the find bar has moved away.
        for _ in 0..<4 { settle() }
        bench("one line of output", runs: 21) { notebook.cells[3].apply(stream("more\n")); update() }
    }

    /// Repeats one thing for a profiler: PYTOPLASM_PROFILE=open, zoom, find, insert or type.
    func testProfile() throws {
        guard let what = ProcessInfo.processInfo.environment["PYTOPLASM_PROFILE"] else { throw XCTSkip("only on request") }
        let notebook = try open(cells: 200, lines: 10)
        notebook.setSource(python, of: notebook.cells[0])
        show(notebook)
        settle()
        let editor = try XCTUnwrap(views(CellTextView.self).first { $0.string == python })
        let end = Date().addingTimeInterval(8)
        let sampler = Process()
        sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sampler.arguments = ["\(getpid())", "5", "2", "-file", NSTemporaryDirectory() + "pytoplasm-\(what).txt"]
        try sampler.run()
        var n = 0
        while Date() < end {
            n += 1
            switch what {
            case "open": show(notebook)
            case "zoom": zoom.changePinch(by: n.isMultiple(of: 2) ? 0.06 : -0.06)
            case "find":
                if n == 1 { notebook.finder.open() }
                notebook.finder.query = n.isMultiple(of: 2) ? "line 9" : "line"
            case "insert": notebook.insert(at: 5)
            default: editor.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            update()
        }
        sampler.waitUntilExit()
        print("BENCH \(what) \(n) times in 8 s")
    }

    func testTableFind() throws {
        let table = try open(cells: 1, lines: 1)
        table.cells[0].apply(.output(.dict(["output_type": .string("display_data"), "metadata": .dict([:]),
                                            "data": .dict(["text/html": .string(html(300, 20))])])))
        show(table)
        settle()
        table.finder.open()
        var n = 0
        bench("find keystroke, table 300x20", runs: 5) {
            n += 1
            table.finder.query = n.isMultiple(of: 2) ? "v29" : "v1"
            update()
        }
        bench("find next, table 300x20", runs: 7) { table.finder.next(); update() }
    }

    func testPrinting() throws {
        let notebook = try open(cells: 10, lines: 1)
        show(notebook)
        settle()
        let cell = notebook.cells[2]
        bench("print 20k lines, 400 updates", runs: 3) {
            cell.clearOutputs()
            for step in 0..<400 {
                for i in 0..<50 { cell.apply(stream("line \(step * 50 + i) of some ordinary length\n")) }
                update()
            }
        }
    }

    func testServer() async throws {
        let venv = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("notebooks/.venv")
        var starts: [Double] = []
        for _ in 0..<5 {
            let server = try JupyterServer(root: folder, venv: venv, kernelsOnly: true)
            let start = ContinuousClock.now
            try await server.start()
            starts.append((ContinuousClock.now - start) / .milliseconds(1))
            await Task.detached { server.stop() }.value
        }
        starts.sort()
        print("BENCH server start\t\(Int(starts[2])) ms\t(best \(Int(starts[0])))")
        let server = try JupyterServer(root: folder, venv: venv, kernelsOnly: true)
        try await server.start()
        let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: server)
        let warm = ContinuousClock.now
        await notebook.warmUp()
        print("BENCH kernel start\t\(Int((ContinuousClock.now - warm) / .milliseconds(1))) ms")
        notebook.setSource("1", of: notebook.cells[0])
        var runs: [Double] = []
        for _ in 0..<30 {
            let start = ContinuousClock.now
            notebook.run([notebook.cells[0]])
            while notebook.cells[0].run != .none { try await Task.sleep(for: .microseconds(200)) }
            runs.append((ContinuousClock.now - start) / .milliseconds(1))
        }
        runs.sort()
        print("BENCH run a cell\t\(String(format: "%.2f", runs[15])) ms")
        let stop = ContinuousClock.now
        await Task.detached { server.stop() }.value
        print("BENCH server stop\t\(Int((ContinuousClock.now - stop) / .milliseconds(1))) ms")
    }
}
