import ShellCore
import SwiftUI
import WebKit
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

/// Printed output in the whole notebook view, in a window that is never shown.
@MainActor
final class OutputTests: XCTestCase {
    private var folder: URL!
    private var notebook: Notebook!
    private var window: NSWindow!
    private var zoom: Zoom!
    private let clock = ContinuousClock()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        window?.contentView = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func open(cells: Int = 13, server: JupyterServer? = nil) throws {
        notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: server)
        for index in 1..<cells { notebook.insert(at: index, source: "x = \(index)") }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let defaults = UserDefaults(suiteName: folder.lastPathComponent)!
        zoom = Zoom(defaults: defaults)
        window.contentView = NSHostingView(rootView: NotebookView(notebook: notebook, zoom: zoom).defaultAppStorage(defaults))
        window.contentView!.layoutSubtreeIfNeeded()
    }

    private func settle(_ count: Int = 15) async throws {
        for _ in 0..<count {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func stream(_ text: String, _ name: String = "stdout") -> KernelClient.Event {
        .output(.dict(["output_type": .string("stream"), "name": .string(name), "text": .string(text)]))
    }

    private var views: [OutputScrollView] {
        func find(_ view: NSView) -> [OutputScrollView] { (view as? OutputScrollView).map { [$0] } ?? view.subviews.flatMap(find) }
        return find(window.contentView!)
    }

    private func milliseconds(_ duration: Duration) -> Double { duration / .milliseconds(1) }

    /// Was 219 seconds.
    func testRealPrinting() async throws {
        let venv = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("notebooks/.venv")
        let server = try JupyterServer(root: folder, venv: venv)
        try await server.start()
        defer { server.stop() }
        try open(server: server)
        await notebook.warmUp()
        let cell = notebook.cells[0]
        notebook.setSource("for i in range(3000): print(i, flush=True)", of: cell)
        let start = clock.now
        notebook.run([cell])
        while cell.run != .none {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
        let time = milliseconds(start.duration(to: clock.now))
        print("SPEED real 3000 lines \(Int(time)) ms")
        XCTAssertLessThan(time, 2000)
        try await settle()
        // Jupyter's server drops output above 1000 messages a second, and says so.
        XCTAssertTrue(views[0].text.string.hasPrefix("0\n1\n2\n"))
        if cell.outputs.count > 1 {
            XCTAssertEqual(cell.outputs[1]["text"]?.text?.contains("IOPub message rate exceeded"), true)
        }
        print("SPEED lines received \(views[0].text.string.split(separator: "\n").count)")

        // Below that rate every line arrives, and Pytoplasm finishes when Python does.
        notebook.setSource("import time\nt=time.time()\nfor i in range(3000): print(i, flush=True); time.sleep(0.0015)\nprint('took', time.time()-t)", of: cell)
        let paced = clock.now
        notebook.run([cell])
        while cell.run != .none {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
        let whole = milliseconds(paced.duration(to: clock.now))
        try await settle()
        let lines = views[0].text.string.split(separator: "\n").map(String.init)
        XCTAssertEqual(Array(lines.dropLast()), (0..<3000).map(String.init))
        let python = (Double(lines.last?.split(separator: " ").last ?? "") ?? 0) * 1000
        print("SPEED paced: Python \(Int(python)) ms, Pytoplasm \(Int(whole)) ms")
        XCTAssertLessThan(whole, python + 500)
    }

    func testAlternatingStreams() async throws {
        try open()
        let start = clock.now
        for index in 0..<400 { notebook.cells[0].apply(stream("\(index)\n", index.isMultiple(of: 2) ? "stdout" : "stderr")) }
        try await settle(3)
        let time = milliseconds(start.duration(to: clock.now))
        print("SPEED alternating 400 \(Int(time)) ms, views \(views.count)")
        XCTAssertLessThan(time, 3000)
    }

    /// Ten times the output may take about ten times as long, not a hundred times.
    func testTimeGrowsWithTheOutputOnly() async throws {
        func time(_ lines: Int) async throws -> Double {
            try open()
            notebook.cells[0].apply(stream("start\n"))
            try await settle()
            let start = clock.now
            for index in 0..<lines {
                notebook.cells[0].apply(stream("line \(index) of some ordinary length\n"))
                if index.isMultiple(of: 20) {
                    window.contentView?.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(1))
                }
            }
            while !views[0].text.string.hasSuffix("line \(lines - 1) of some ordinary length") {
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(5))
            }
            return milliseconds(start.duration(to: clock.now))
        }
        let small = try await time(3_000), large = try await time(30_000)
        print("SPEED growth \(Int(small)) ms, \(Int(large)) ms, flushes \(views[0].flushes)")
        XCTAssertLessThan(large, small * 20)
        XCTAssertNotNil(views[0].text.textLayoutManager, "must stay on TextKit 2")
        // Saving does not depend on what was shown.
        XCTAssertEqual(notebook.cells[0].outputs.count, 1)
        // Its start and its end, with what is left out between.
        let saved = notebook.cells[0].outputs[0]["text"]?.array?.compactMap(\.string) ?? []
        XCTAssertEqual(saved.first, "start\n")
        XCTAssertEqual(saved.last, "line 29999 of some ordinary length\n")
        XCTAssertTrue(saved.contains { $0.contains("lines not kept") })
    }

    func testOneBurstIsOneUpdate() async throws {
        try open()
        notebook.cells[0].apply(stream("a"))
        try await settle()
        let before = views[0].flushes
        for _ in 0..<5_000 { notebook.cells[0].apply(stream("b\n")) }
        try await settle()
        XCTAssertEqual(views[0].flushes, before + 1)
    }

    func testBoxFollowsTheEndUntilScrolledAway() async throws {
        try open()
        let cell = notebook.cells[0]
        cell.apply(stream("one\n"))
        try await settle()
        let view = views[0]
        let short = view.frame.height
        XCTAssertFalse(view.isLong)
        cell.apply(stream("two\nthree\n"))
        try await settle()
        XCTAssertEqual(view.frame.height, short * 3, accuracy: 4)

        for index in 0..<500 { cell.apply(stream("line \(index)\n")) }
        try await settle()
        XCTAssertTrue(view.isLong)
        let box = view.frame.height
        XCTAssertGreaterThan(box, 300)
        XCTAssertLessThan(box, 700)
        XCTAssertGreaterThan(view.contentView.bounds.maxY, view.text.frame.height - 60, "not at the end")

        // More text does not move the cells below.
        for index in 0..<500 { cell.apply(stream("more \(index)\n")) }
        try await settle()
        XCTAssertEqual(view.frame.height, box)
        XCTAssertGreaterThan(view.contentView.bounds.maxY, view.text.frame.height - 60, "did not follow")

        view.contentView.scroll(to: .zero)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: view)
        for index in 0..<100 { cell.apply(stream("later \(index)\n")) }
        try await settle()
        XCTAssertLessThan(view.contentView.bounds.minY, 5, "jumped while reading")
    }

    func testSelectionStaysWhileOutputArrives() async throws {
        try open()
        let cell = notebook.cells[0]
        cell.apply(stream("keep this\nprogress 1%"))
        try await settle()
        let text = views[0].text
        text.setSelectedRange(NSRange(location: 0, length: 4))
        cell.apply(stream("\rprogress 50%\rprogress 99%\nnext\n"))
        try await settle()
        XCTAssertEqual(text.selectedRange(), NSRange(location: 0, length: 4))
        XCTAssertEqual(text.string, "keep this\nprogress 99%\nnext")
    }

    func testProgressBarsAndTwoCells() async throws {
        try open()
        let a = notebook.cells[0], b = notebook.cells[1]
        for step in 0...2_000 {
            a.apply(stream("\rstep \(step)", "stderr"))
            b.apply(stream("b\(step)\n"))
            if step.isMultiple(of: 200) { try await settle(1) }
        }
        try await settle()
        XCTAssertEqual(Set(views.map { $0.text.string.suffix(9).description }), ["step 2000", "999\nb2000"])
        XCTAssertFalse(try XCTUnwrap(views.first { $0.text.string == "step 2000" }).isLong)
        a.clearOutputs()
        try await settle()
        XCTAssertEqual(views.count, 1)
    }

    func testZoomExpandAndLongLines() async throws {
        try open()
        notebook.cells[0].apply(stream("\u{1B}[1;31mred\u{1B}[0m plain"))
        try await settle()
        let view = views[0]
        let height = view.height(forWidth: 600)
        view.setZoom(2)
        XCTAssertEqual(view.height(forWidth: 600), height * 2, accuracy: 4)
        let first = view.text.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        let last = view.text.textStorage?.attribute(.font, at: 6, effectiveRange: nil) as? NSFont
        XCTAssertEqual(first?.pointSize, 26)
        XCTAssertNotEqual(first, last, "bold was lost")

        let long = OutputScrollView()
        long.show(String(repeating: "x", count: 50_000))
        XCTAssertTrue(long.isLong)
        let box = long.height(forWidth: 600)
        long.setMaxLines(OutputScrollView.expandedLines)
        XCTAssertGreaterThan(long.height(forWidth: 600), box * 5)
        long.show("short")
        XCTAssertFalse(long.isLong)
        XCTAssertLessThan(long.height(forWidth: 600), 40)
    }

    /// A pinch scales output as it is drawn. It is styled for the new size once, where the pinch comes to rest.
    func testPinchStylesOutputOnlyWhereItComesToRest() async throws {
        try open(cells: 2)
        let cell = notebook.cells[0]
        func display(_ html: String) -> KernelClient.Event {
            .output(.dict(["output_type": .string("display_data"), "data": .dict(["text/html": .string(html)])]))
        }
        cell.apply(stream("printed\n"))
        cell.apply(display("<table><tr><th>a</th></tr><tr><td>1</td></tr></table>"))
        cell.apply(display("<div style=\"height: 40px\">page</div>"))
        try await settle()
        func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) } }
        func sizes() throws -> [CGFloat] {
            let stream = try XCTUnwrap(views.first?.text.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            let table = try XCTUnwrap(all(TableTextView.self, in: window.contentView!).first?.text.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            let page = try XCTUnwrap(all(WKWebView.self, in: window.contentView!).first)
            return [stream.pointSize, table.pointSize, page.pageZoom]
        }
        let before = try sizes()
        let tall = try XCTUnwrap(views.first).convert(views[0].bounds, to: nil).height

        zoom.beginPinch()
        for _ in 0..<9 {
            zoom.changePinch(by: 0.03)
            try await settle(1)
        }
        XCTAssertGreaterThan(zoom.value, 1.2)
        XCTAssertEqual(try sizes(), before, "styled again at each step of the pinch")
        // Still shown at the size of the pinch.
        XCTAssertEqual(views[0].convert(views[0].bounds, to: nil).height, tall * zoom.value, accuracy: tall * 0.1)

        zoom.endPinch()
        let end = clock.now + .seconds(2)
        while zoom.value != zoom.stop, clock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        try await settle()
        XCTAssertEqual(zoom.stop, 1.25)
        for (after, size) in zip(try sizes(), before) { XCTAssertEqual(after, size * 1.25, accuracy: 0.01) }
        XCTAssertEqual(views[0].convert(views[0].bounds, to: nil).height, tall * 1.25, accuracy: 3)
    }

    /// Very long output is cut short on screen just as in what Find reads, while it is shown and growing.
    func testCutOutputShowsAsFound() {
        let stream = StreamText(.dict(["output_type": .string("stream"), "name": .string("stdout"), "text": .string("")]))
        let view = OutputScrollView()
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        view.show(stream)
        for n in 0..<30_000 {
            stream.append("line \(n)\n")
            if n % 1_000 == 0 { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03)) }
        }
        let end = Date(timeIntervalSinceNow: 3)
        while view.text.string != stream.shownText as String, Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        XCTAssertEqual(view.text.string, stream.shownText as String)
        XCTAssertTrue(view.text.string.contains("lines not kept"))
        XCTAssertTrue(view.text.string.hasSuffix("line 29999"))
        XCTAssertLessThan(stream.chunks.count, 10)
    }

    /// Short output uses TextKit 1, long output TextKit 2. Growing from one to the other loses nothing.
    func testGrowingLongKeepsEverything() throws {
        let stream = StreamText(.dict([:])), view = OutputScrollView()
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        stream.append("\u{1B}[1;31mred\u{1B}[0m plain\n")
        view.show(stream)
        XCTAssertNil(view.text.textLayoutManager)
        let found = NSRange(location: 4, length: 5)
        var marks = FindMarks()
        marks.ranges = [found]
        marks.current = found
        view.setMarks(marks)
        XCTAssertNotNil(view.text.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: 4, effectiveRange: nil))
        XCTAssertNotNil(view.frame(of: found))
        view.text.setSelectedRange(NSRange(location: 0, length: 3))
        let red = view.text.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor

        stream.append((0..<100).map { "line \($0)\n" }.joined())
        let end = Date(timeIntervalSinceNow: 3)
        while !view.isLong, Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        XCTAssertTrue(view.isLong)
        XCTAssertNotNil(view.text.textLayoutManager)
        XCTAssertTrue(view.documentView === view.text)
        XCTAssertTrue(view.text.string.hasPrefix("red plain\nline 0\n"))
        XCTAssertTrue(view.text.string.hasSuffix("line 99"))
        XCTAssertEqual(view.text.selectedRange(), NSRange(location: 0, length: 3))
        XCTAssertEqual(view.text.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, red)
        XCTAssertEqual(view.text.textStorage?.attribute(.backgroundColor, at: 4, effectiveRange: nil) as? NSColor, Theme.currentMatch)
        XCTAssertNotNil(view.frame(of: found))
        view.setMarks(FindMarks())
        XCTAssertNil(view.text.textStorage?.attribute(.backgroundColor, at: 4, effectiveRange: nil))

        view.show("short again")
        XCTAssertFalse(view.isLong)
        XCTAssertNil(view.text.textLayoutManager)
        XCTAssertEqual(view.text.string, "short again")
        XCTAssertTrue(view.documentView === view.text)
    }

    func testSavesWhilePrinting() async throws {
        try open()
        let cell = notebook.cells[0]
        for index in 0..<50 { cell.apply(stream("\(index)\n")) }
        XCTAssertTrue(notebook.save(overwrite: true))
        cell.apply(stream("end\r\n\u{1B}[3"))
        cell.apply(stream("1mred"))
        XCTAssertTrue(notebook.save(overwrite: true))
        let again = try Notebook(url: notebook.url, root: folder, server: nil)
        XCTAssertEqual(again.cells[0].outputs, cell.outputs)
        XCTAssertEqual(again.cells[0].outputs[0]["text"]?.text?.hasSuffix("49\nend\n\u{1B}[31mred"), true)
    }
}
