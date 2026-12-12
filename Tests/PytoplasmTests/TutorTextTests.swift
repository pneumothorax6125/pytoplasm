import AppKit
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

@MainActor
final class TutorTextTests: XCTestCase {
    private let answer = """
    Good question, **ask** whether `count` must survive.

    - Lives across iterations
    - Starts fresh each pass, which is a longer line that needs to go on in the next line

    1. numbered

    > A quote.

    ```python
    total = 0
    for x in [1, 2]:
        total += x
    ```

    | Name | Meaning |
    |---|---|
    | a | one |
    | b | |

    ---

    ## End

    Last.

    ```python
    print(total)
    ```
    """

    private func text(_ answer: String) -> TutorTextView {
        let view = TutorTextView.make()
        view.show(question: "Where does it go?", answer: answer, zoom: 1.08, family: "a")
        return view
    }

    func testEverythingCanBeSelectedAndCopied() throws {
        let view = text(answer)
        view.selectAll(nil)
        let pasteboard = NSPasteboard(name: .init("pytoplasm-" + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(view.writeSelection(to: pasteboard, types: view.writablePasteboardTypes))
        let copied = try XCTUnwrap(pasteboard.string(forType: .string))
        for part in ["Where does it go?", "ask whether count must", "•\tLives", "A quote.", "for x in [1, 2]:\n    total += x", "one", "Last.", "print(total)"] {
            XCTAssertTrue(copied.contains(part), part)
        }
        XCTAssertEqual(pasteboard.types?.contains(.rtf), false)
    }

    /// An answer that arrives is parsed from its last finished block on, and what is not all of it stays out of the shared cache.
    func testAnArrivingAnswerIsParsedOnceAndNotCached() {
        let long = (1...100).map { "Step \($0) has *some* words.\n\n```python\nx = \($0)\n\ny = x\n```\n\n- item \($0)\n" }.joined(separator: "\n")
        let view = TutorTextView.make()
        let before = MarkdownBlock.parsedLength
        var cached = 0
        for end in stride(from: 0, through: long.utf8.count, by: 20) {
            let shown = String(long.utf8.prefix(end))!
            view.show(question: "Where does it go?", answer: shown, zoom: 1.08, family: "a")
            if MarkdownBlock.isCached(shown) { cached += 1 }
        }
        view.show(question: "Where does it go?", answer: long, zoom: 1.08, family: "a")
        XCTAssertEqual(cached, 0)
        XCTAssertLessThan(MarkdownBlock.parsedLength - before, 10 * long.utf8.count)
        XCTAssertEqual(view.textStorage?.string, text(long).textStorage?.string)
    }

    func testSelectionStaysWhileTheAnswerArrives() {
        let view = text("One paragraph.\n\nSecond")
        let selected = NSRange(location: 3, length: 30)
        view.setSelectedRange(selected)
        view.show(question: "Where does it go?", answer: "One paragraph.\n\nSecond one.\n\n```python\nx = 1", zoom: 1.08, family: "a")
        view.show(question: "Where does it go?", answer: "One paragraph.\n\nSecond one.\n\n```python\nx = 1\ny = 2\n```\n\nEnd", zoom: 1.08, family: "a")
        XCTAssertEqual(view.selectedRange(), selected)
        XCTAssertEqual(view.string, text("One paragraph.\n\nSecond one.\n\n```python\nx = 1\ny = 2\n```\n\nEnd").string)
    }

    func testTheGlassIsBehindTheQuestion() {
        let box = TutorTextBox()
        for width in [300.0, 500] {
            box.text.show(question: "Where does it go?", answer: answer, zoom: 1.08, family: "a")
            box.setFrameSize(NSSize(width: width, height: box.text.height(forWidth: width)))
            box.needsLayout = true
            box.layoutSubtreeIfNeeded()
            XCTAssertFalse(box.glass.isHidden)
            XCTAssertEqual(box.glass.frame.maxX, width, accuracy: 0.5)
            XCTAssertEqual(box.glass.frame.minY, 0, accuracy: 0.5)
            XCTAssertLessThan(box.glass.frame.width, 190)
            XCTAssertLessThan(box.glass.frame.height, 40)
            XCTAssertEqual(box.subviews, [box.glass, box.text])
        }
    }

    func testHeight() throws {
        let view = text(answer)
        let wide = view.height(forWidth: 800), narrow = view.height(forWidth: 260)
        XCTAssertGreaterThan(narrow, wide)
        let all = text("")
        XCTAssertGreaterThan(all.height(forWidth: 300), 10)
        XCTAssertLessThan(all.height(forWidth: 300), 40)
        // To look at.
        guard let folder = ProcessInfo.processInfo.environment["PYTOPLASM_PRINT_FOLDER"] else { return }
        for (name, appearance, long) in [("light", NSAppearance.Name.aqua, false), ("dark", .darkAqua, true)] {
            let view = text(answer)
            if long { view.show(question: "can you fill this with nested loop problems, and make them harder?\n\nThank you", answer: answer, zoom: 1.08, family: "a") }
            view.appearance = NSAppearance(named: appearance)
            view.setFrameSize(NSSize(width: 328, height: view.height(forWidth: 328)))
            view.setSelectedRange(NSRange(location: 5, length: 120))
            let page = NSBox(frame: view.bounds)
            page.boxType = .custom
            page.borderWidth = 0
            page.contentViewMargins = .zero
            page.fillColor = Theme.dynamic(0xEBEBED, 0x121213)
            page.appearance = view.appearance
            page.addSubview(view)
            let rep = try XCTUnwrap(page.bitmapImageRepForCachingDisplay(in: page.bounds))
            page.cacheDisplay(in: page.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("tutor-\(name).png"))
        }
    }
}
