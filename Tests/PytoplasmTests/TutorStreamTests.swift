import AppKit
import SwiftUI
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

/// An answer that arrives in pieces must be shown whole while it arrives, in a box as tall as its text,
/// with its question scrolled to the top of the panel.
@MainActor
final class TutorStreamTests: XCTestCase {
    /// Claude Code that says what the test lets it say, when it lets it.
    final class Stream: ClaudeProcess, @unchecked Sendable {
        let lines: AsyncThrowingStream<String, Error>
        let complaint = ""
        private let out: AsyncThrowingStream<String, Error>.Continuation
        private(set) var questions = 0

        init() { (lines, out) = AsyncThrowingStream.makeStream() }

        func send(_ line: String) { if line.contains(#""type":"user""#) { questions += 1 } }
        func end(now: Bool) { out.finish() }
        func say(_ line: String) { out.yield(line) }

        static func event(_ json: JSON) -> String {
            ClaudeCode.text(.dict(["type": .string("stream_event"), "event": json, "parent_tool_use_id": .null]))
        }
        static func block(_ type: String) -> String {
            event(.dict(["type": .string("content_block_start"), "content_block": .dict(["type": .string(type), "name": .string("")])]))
        }
        static func text(_ piece: String) -> String {
            event(.dict(["type": .string("content_block_delta"), "delta": .dict(["type": .string("text_delta"), "text": .string(piece)])]))
        }
        static func result(_ text: String) -> String {
            ClaudeCode.text(.dict(["type": .string("result"), "subtype": .string("success"), "is_error": .bool(false),
                                   "result": .string(text), "stop_reason": .string("end_turn")]))
        }
        static func failure(_ error: String) -> String {
            ClaudeCode.text(.dict(["type": .string("result"), "subtype": .string("error_during_execution"), "is_error": .bool(true), "errors": .array([.string(error)])]))
        }
        static let begins = [#"{"type":"system","subtype":"init","session_id":"s"}"#, block("thinking"), block("text")]
        /// Claude writing a new cell at the top of the notebook.
        static func write(_ source: String) -> String {
            let call: JSON = .dict(["jsonrpc": .string("2.0"), "method": .string("tools/call"), "id": .int(7), "params": .dict([
                "name": .string("write_cell"),
                "arguments": .dict(["kind": .string("code"), "source": .string(source), "after": .int(0)])])])
            return ClaudeCode.text(.dict(["type": .string("control_request"), "request_id": .string("c"), "request": .dict([
                "subtype": .string("mcp_message"), "server_name": .string("pytoplasm"), "message": call])]))
        }
    }

    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func all<T: NSView>(_ view: NSView, _ type: T.Type) -> [T] { (view as? T).map { [$0] } ?? view.subviews.flatMap { all($0, type) } }

    private func settle(_ window: NSWindow, _ times: Int = 10) async throws {
        for _ in 0..<times {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func answer(_ count: Int, _ word: String) -> String {
        (1...count).map { "Paragraph \($0) says that the \(word) stops when `i` reaches the end of the list, so the last item is never read." }
            .joined(separator: "\n\n") + "\n\nThe end."
    }

    /// What is wrong with the box of the last answer: shorter than its text, or its text laid out for another width.
    private func cut(_ box: TutorTextBox) -> String? {
        let text = box.text, width = text.frame.width
        guard width > 0, let container = text.textContainer else { return nil }
        if abs(container.size.width - width) > 0.5 { return "laid out \(container.size.width) wide in a view \(width) wide" }
        let needed = text.height(forWidth: width)
        return box.bounds.height + 1 < needed ? "box \(box.bounds.height) high for \(needed)" : nil
    }

    /// How far below the top of the panel the question is.
    private func fromTop(_ box: TutorTextBox, _ window: NSWindow) -> CGFloat { window.contentLayoutRect.maxY - box.convert(NSPoint.zero, to: nil).y }

    private func ask(_ question: String, _ window: NSWindow) async throws {
        window.makeFirstResponder(try XCTUnwrap(all(window.contentView!, NSTextField.self).first { $0.isEditable }))
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        field.insertText(question, replacementRange: field.selectedRange())
        try await settle(window, 2)
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    private func stream(_ answer: String, to claude: Stream, _ window: NSWindow, check: () -> Void) async throws {
        Stream.begins.forEach(claude.say)
        var rest = Substring(answer), size = 7
        while !rest.isEmpty {
            claude.say(Stream.text(String(rest.prefix(size))))
            rest = rest.dropFirst(size)
            size = size % 97 + 13
            try await settle(window, 1)
            check()
        }
        claude.say(Stream.result(answer))
    }

    /// The end of a short answer comes after what came before was all shown, in the middle of a word.
    func testTheLastPieceOfAnAnswerIsShown() async throws {
        let claude = Stream()
        let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil, claude: ClaudeCode { _, _ in claude })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 520), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TutorPanel(notebook: notebook).frame(width: 380, height: 520))
        defer { window.contentView = nil }
        try await settle(window)
        try await ask("Never mind, I will not note this.", window)
        try await settle(window, 3)
        let first = "Sounds good — no changes made. If you want a simpler ph", full = first + "rasing later, just ask."
        Stream.begins.forEach(claude.say)
        claude.say(Stream.text(first))
        for _ in 0..<50 { window.layoutIfNeeded(); window.displayIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
        let box = try XCTUnwrap(all(window.contentView!, TutorTextBox.self).last)
        XCTAssertTrue(box.text.string.hasSuffix("simpler ph\n"), "shown: …\(box.text.string.suffix(30))")
        claude.say(Stream.text("rasing later, just ask."))
        claude.say(Stream.result(full))
        for _ in 0..<50 { window.layoutIfNeeded(); window.displayIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(notebook.tutor.isBusy)
        XCTAssertTrue(box.text.string.hasSuffix("just ask.\n"), "shown: …\(box.text.string.suffix(30))")
        XCTAssertFalse(box.text.needsDisplay, "drawn since")
    }

    @Observable final class Growing {
        var exchange = Tutor.Exchange(question: "so this is correct?", code: nil, asked: .now)
        var waiting = true
    }

    /// Several pieces can come within one frame. SwiftUI then leaves out calls of `onChange`, often the last one.
    /// It does so only while the app runs its own events, and not when the window is laid out after each piece.
    func testTheEndIsShownWhenPiecesComeInOneFrame() throws {
        Task { @MainActor in
            do { try await growInOneFrame() } catch { XCTFail("\(error)") }
            NSApplication.shared.stop(nil)
            // It stops only after an event.
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                              context: nil, subtype: 0, data1: 0, data2: 0) { NSApplication.shared.postEvent(event, atStart: true) }
        }
        NSApplication.shared.run()
    }

    private func growInOneFrame() async throws {
        struct Host: View {
            let growing: Growing
            var body: some View { ExchangeView(exchange: growing.exchange, waiting: growing.waiting, activity: nil, retry: nil, undo: nil) }
        }
        let answer = "Yes, it works. That line does nothing, so you can delete the whole `else` block and the code behaves the same. Not a bug, just dead weight."
        let pieces = answer.split(separator: " ").enumerated().map { ($0 == 0 ? "" : " ") + $1 }
        var short: [String] = []
        for round in 3..<13 {
            let growing = Growing()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 520), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Host(growing: growing).frame(width: 380, height: 520))
            try await settle(window)
            for (index, piece) in pieces.enumerated() {
                // All before is shown by then, and the rest comes at once.
                if index == pieces.count - 1 - round { try await Task.sleep(for: .milliseconds(300)) }
                growing.exchange.answer += piece
                if round % 2 == 0 { try await Task.sleep(for: .microseconds(500)) } else { await Task.yield() }
            }
            try await Task.sleep(for: .milliseconds(500))
            let shown = all(window.contentView!, TutorTextBox.self).last?.text.string ?? ""
            if !shown.hasSuffix("dead weight.\n") { short.append("\(round): …\(shown.suffix(20))") }
            window.contentView = nil
        }
        XCTAssertEqual(short, [], "\(short.count) of 10 answers were not shown whole")
    }

    func testStreamedAnswerIsShownWholeWithItsQuestionAtTheTop() async throws {
        let claude = Stream()
        let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil, claude: ClaudeCode { _, _ in claude })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 520), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TutorPanel(notebook: notebook).frame(width: 380, height: 520))
        defer { window.contentView = nil }
        try await settle(window)

        // A long answer first, so that the next question starts low in the panel.
        try await ask("What is a loop?", window)
        try await settle(window, 3)
        try await stream(Self.answer(12, "for loop"), to: claude, window) {}
        try await settle(window, 100)
        XCTAssertFalse(notebook.tutor.isBusy)

        try await ask("Why does the loop stop early?", window)
        try await settle(window, 3)
        var cuts: [String] = []
        try await stream(Self.answer(30, "while loop"), to: claude, window) {
            if let box = all(window.contentView!, TutorTextBox.self).last, let cut = cut(box) { cuts.append(cut) }
        }
        try await settle(window, 150)
        XCTAssertFalse(notebook.tutor.isBusy)
        XCTAssertEqual(cuts, [], "\(cuts.count) of the steps were cut")

        let box = try XCTUnwrap(all(window.contentView!, TutorTextBox.self).last)
        XCTAssertTrue(box.text.string.hasSuffix("The end.\n"), "shown: …\(box.text.string.suffix(40))")
        XCTAssertNil(cut(box))
        XCTAssertLessThan(fromTop(box, window), 80, "the question is not at the top of the panel")
    }

    /// An answer with every kind of block, in pieces of any size and with a tool used in the middle,
    /// is shown whole in a box as tall as its text, while it arrives and after.
    func testRichAnswerIsNeverCut() async throws {
        let rich = """
        ## Why the loop stops

        The loop reads `items[i]` while **i** is less than the length:

        - first, it checks the condition
        - then it reads the item, and adds one to $i$

        ```python
        for i in range(len(items) - 1):
            print(items[i])
        ```

        | Step | i | Read |
        |------|---|------|
        | 1 | 0 | yes |
        | 2 | 1 | yes |
        | 3 | 2 | no |

        > The last index is $n - 1$, so the range must reach it.

        $$\\sum_{i=0}^{n-1} 1 = n$$

        So change the range to `range(len(items))`, and every item is read. The end.
        """
        var cuts: [String] = []
        for (size, step, pauseAt) in [(3, 5, 200), (40, 61, 120), (400, 1, 0), (9, 29, 330), (rich.count, 1, 0)] {
            let claude = Stream()
            let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil, claude: ClaudeCode { _, _ in claude })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 520), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: TutorPanel(notebook: notebook).frame(width: 380, height: 520))
            try await settle(window)
            try await ask("Why does my loop skip the last item?", window)
            try await settle(window, 3)
            Stream.begins.forEach(claude.say)
            var rest = Substring(rich), sent = 0, size = size, paused = false
            while !rest.isEmpty {
                // A tool in the middle, then a new block of text.
                if !paused, pauseAt > 0, sent >= pauseAt {
                    paused = true
                    claude.say(Stream.block("tool_use"))
                    try await settle(window, 3)
                    claude.say(Stream.block("text"))
                }
                let piece = String(rest.prefix(size))
                claude.say(Stream.text(piece))
                rest = rest.dropFirst(size)
                sent += piece.count
                size = size % 97 + step
                try await settle(window, 1)
                if let box = all(window.contentView!, TutorTextBox.self).last, let cut = cut(box) { cuts.append("\(size)/\(step): \(cut)") }
            }
            claude.say(Stream.result(rich))
            for _ in 0..<80 { window.layoutIfNeeded(); window.displayIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(notebook.tutor.isBusy)
            let box = try XCTUnwrap(all(window.contentView!, TutorTextBox.self).last)
            XCTAssertTrue(box.text.string.hasSuffix("The end.\n"), "pieces of \(size): shown …\(box.text.string.suffix(40))")
            if let cut = cut(box) { cuts.append("pieces of \(size), at the end: \(cut)") }
            window.contentView = nil
        }
        XCTAssertEqual(cuts, [], "\(cuts.count) cuts")
    }

    /// After a short answer or a long one, and with a pause before the first word, an asked question goes to the top and stays there.
    func testQuestionGoesToTheTopAfterAnyAnswer() async throws {
        var misses: [String] = []
        for (before, after, pause) in [(1, 1, 0), (3, 1, 0), (3, 30, 0), (12, 2, 0), (12, 30, 40), (1, 30, 40), (40, 30, 0)] {
            let claude = Stream()
            let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil, claude: ClaudeCode { _, _ in claude })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 520), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: TutorPanel(notebook: notebook).frame(width: 380, height: 520))
            try await settle(window)
            try await ask("What is a loop?", window)
            try await settle(window, 3)
            try await stream(Self.answer(before, "for loop"), to: claude, window) {}
            try await settle(window, 100)

            try await ask("Why does the loop stop early?", window)
            try await settle(window, pause + 3)
            var steps = 0, worst: CGFloat = 0
            try await stream(Self.answer(after, "while loop"), to: claude, window) {
                steps += 1
                // Once the scroll has had its time.
                if steps > 40, let box = all(window.contentView!, TutorTextBox.self).last { worst = max(worst, fromTop(box, window)) }
            }
            try await settle(window, 100)
            if let box = all(window.contentView!, TutorTextBox.self).last { worst = max(worst, fromTop(box, window)) }
            if worst > 80 { misses.append("after \(before), answering \(after), pause \(pause): \(worst) from the top") }
            window.contentView = nil
        }
        XCTAssertEqual(misses, [])
    }

    /// Earlier answers that wrote into the notebook have Undo, which can't be used while the tutor answers. Hidden then,
    /// it came back when the answer ended and pushed the question down by its height for each of them.
    /// Asked at the bottom or scrolled up, after a short answer or a long one, and with no writes for comparison.
    func testQuestionStaysAtTheTopWhenEarlierAnswersGetUndoBack() async throws {
        var misses: [String] = []
        for (wrote, scrolled, length) in [(true, false, 2), (true, true, 2), (true, false, 20), (true, true, 20), (false, true, 20), (false, false, 20)] {
            let claude = Stream()
            let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil, claude: ClaudeCode { _, _ in claude })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 520), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: TutorPanel(notebook: notebook).frame(width: 380, height: 520))
            try await settle(window)
            for n in 0..<3 {
                try await ask("Write exercise \(n)", window)
                try await settle(window, 3)
                if wrote {
                    claude.say(Stream.begins[0])
                    claude.say(Stream.block("tool_use"))
                    claude.say(Stream.write("# Exercise \(n)"))
                    try await settle(window, 3)
                }
                try await stream(Self.answer(n == 1 ? 6 : 1, "for loop"), to: claude, window) {}
                try await settle(window, 60)
            }
            if wrote { XCTAssertEqual(notebook.tutor.exchanges.map(\.canUndo), [true, true, true], "the earlier answers did not write") }
            if scrolled, let up = all(window.contentView!, TutorTextBox.self).last?.enclosingScrollView {
                for _ in 0..<10 {
                    let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 300, wheel2: 0, wheel3: 0))
                    up.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
                    try await settle(window, 3)
                }
                try await settle(window, 20)
            }
            try await ask("Why does the loop stop early?", window)
            try await settle(window, 40)
            var low: CGFloat = .infinity, high: CGFloat = -.infinity
            func measure() {
                if let box = all(window.contentView!, TutorTextBox.self).last { let y = fromTop(box, window); low = min(low, y); high = max(high, y) }
            }
            measure()
            try await stream(Self.answer(length, "while loop"), to: claude, window) { measure() }
            for _ in 0..<10 { try await settle(window, 10); measure() }
            XCTAssertFalse(notebook.tutor.isBusy)
            if low < 30 || high > 60 { misses.append("wrote \(wrote), scrolled \(scrolled), \(length) paragraphs: from \(low) to \(high) below the top") }
            window.contentView = nil
        }
        XCTAssertEqual(misses, [])
    }

    /// Asked after scrolling up to read, with code along, or at once while the last answer is still being let out.
    func testQuestionGoesToTheTopHoweverItIsAsked() async throws {
        var misses: [String] = []
        for way in ["scrolled up", "with code", "at once"] {
            let claude = Stream()
            let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil, claude: ClaudeCode { _, _ in claude })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 520), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: TutorPanel(notebook: notebook).frame(width: 380, height: 520))
            try await settle(window)
            try await ask("What is a loop?", window)
            try await settle(window, 3)
            try await stream(Self.answer(20, "for loop"), to: claude, window) {}
            try await settle(window, way == "at once" ? 1 : 100)
            if way == "scrolled up", let scroll = all(window.contentView!, TutorTextBox.self).last?.enclosingScrollView {
                for _ in 0..<10 {
                    let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 300, wheel2: 0, wheel3: 0))
                    scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
                    try await settle(window, 3)
                }
            }
            if way == "with code" { notebook.tutor.begin("for i in range(10):\n    print(i)\n    total += i") }
            try await settle(window, 5)
            try await ask("Why does the loop stop early?", window)
            try await settle(window, 3)
            var steps = 0, worst: CGFloat = 0
            try await stream(Self.answer(10, "while loop"), to: claude, window) {
                steps += 1
                if steps > 40, let box = all(window.contentView!, TutorTextBox.self).last { worst = max(worst, fromTop(box, window)) }
            }
            try await settle(window, 100)
            if let box = all(window.contentView!, TutorTextBox.self).last { worst = max(worst, fromTop(box, window)) }
            // At the top it is 44 below the panel's top, under its header. With code along, the code is above the question.
            if worst > (way == "with code" ? 200 : 60) { misses.append("\(way): \(worst) from the top") }
            window.contentView = nil
        }
        XCTAssertEqual(misses, [])
    }

    /// A question asked again is brought back to the top, also when they had scrolled away from it.
    func testTriedAgainQuestionGoesToTheTop() async throws {
        let claude = Stream()
        let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil, claude: ClaudeCode { _, _ in claude })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 520), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TutorPanel(notebook: notebook).frame(width: 380, height: 520))
        defer { window.contentView = nil }
        try await settle(window)

        try await ask("What is a loop?", window)
        try await settle(window, 3)
        try await stream(Self.answer(12, "for loop"), to: claude, window) {}
        try await settle(window, 100)

        try await ask("Why does the loop stop early?", window)
        try await settle(window, 3)
        claude.say(Stream.failure("Overloaded"))
        try await settle(window, 60)
        XCTAssertEqual(notebook.tutor.exchanges.last?.problem, "Overloaded")

        // Back up to the first answer.
        let scroll = try XCTUnwrap(all(window.contentView!, TutorTextBox.self).last?.enclosingScrollView)
        for _ in 0..<10 {
            let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 300, wheel2: 0, wheel3: 0))
            scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
            try await settle(window, 3)
        }
        try await settle(window, 30)
        let before = try XCTUnwrap(all(window.contentView!, TutorTextBox.self).last)
        XCTAssertGreaterThan(fromTop(before, window), 300, "the question was not scrolled away from")

        // What Try Again does.
        notebook.tutor.retry(in: notebook)
        try await settle(window, 3)
        XCTAssertTrue(notebook.tutor.isBusy)
        try await stream(Self.answer(8, "while loop"), to: claude, window) {}
        try await settle(window, 150)

        let box = try XCTUnwrap(all(window.contentView!, TutorTextBox.self).last)
        XCTAssertTrue(box.text.string.hasSuffix("The end.\n"))
        XCTAssertLessThan(fromTop(box, window), 80, "the question asked again is not at the top of the panel")
    }
}
