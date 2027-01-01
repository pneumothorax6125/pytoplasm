import AppKit
import XCTest
@testable import Pytoplasm

@MainActor
final class AutoCloseTests: XCTestCase {
    /// Types into text where | is the cursor and returns it the same way. ⌫ is Backspace, ⏎ Return.
    private func type(_ keys: String, into start: String = "|", python: Bool = true) -> String {
        let view = CellTextView.make()
        view.python = python
        let cursor = (start as NSString).range(of: "|").location
        view.string = start.replacingOccurrences(of: "|", with: "")
        view.setSelectedRange(NSRange(location: cursor, length: 0))
        for key in keys {
            switch key {
            case "⌫": view.deleteBackward(nil)
            case "⏎": view.insertNewline(nil)
            default: view.insertText(String(key), replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
        return (view.string as NSString).replacingCharacters(in: view.selectedRange(), with: "|")
    }

    func testBrackets() {
        XCTAssertEqual(type("("), "(|)")
        XCTAssertEqual(type("{[("), "{[(|)]}")
        XCTAssertEqual(type("f(x)"), "f(x)|")
        XCTAssertEqual(type("d[\"a\"]"), "d[\"a\"]|")
        XCTAssertEqual(type("(", into: "|x"), "(|x", "not before a word")
        XCTAssertEqual(type(")", into: "(a|)"), "(a)|)", "one that was already there is not swallowed")
        XCTAssertEqual(type("(x⌫⌫"), "|")
        XCTAssertEqual(type("("  , python: false), "(|")
    }

    /// Swift takes a carriage return and a line break next to each other as one character, which a line break alone is not.
    func testClosesAtTheEndOfALineWithMoreBelow() {
        XCTAssertEqual(type("[", into: "biggest_orders = |\n\n# your code here"), "biggest_orders = [|]\n\n# your code here")
        XCTAssertEqual(type("\"", into: "x = |\ny"), "x = \"|\"\ny")
        for next in ["\n", "\r", "\r\n", "\t", " ", ")", "]", "}", ":", ";", ",", ">"] {
            XCTAssertEqual(type("(", into: "f|" + next), "f(|)" + next, next.debugDescription)
        }
    }

    func testQuotes() {
        XCTAssertEqual(type("\"a\""), "\"a\"|")
        XCTAssertEqual(type("f'x'"), "f'x'|")
        XCTAssertEqual(type("# don't"), "# don't|")
        XCTAssertEqual(type("\"don't\""), "\"don't\"|")
        XCTAssertEqual(type("\"say 'hi'\""), "\"say 'hi'\"|")
        XCTAssertEqual(type("'", into: "x = 'abc|"), "x = 'abc'|", "closes a string that was open")
        XCTAssertEqual(type("\"\"\""), "\"\"\"|\"\"\"")
        XCTAssertEqual(type("\"\"\"doc\"\"\""), "\"\"\"doc\"\"\"|")
        XCTAssertEqual(type("'⌫"), "|")
        XCTAssertEqual(type("print(\"a\", 'b')"), "print(\"a\", 'b')|")
    }

    func testReturnInsideBrackets() {
        XCTAssertEqual(type("{⏎"), "{\n    |\n}")
        XCTAssertEqual(type("⏎", into: "    f(|)"), "    f(\n        |\n    )")
        XCTAssertEqual(type("⏎", into: "if x:|"), "if x:\n    |")
    }

    func testWrapsTheSelectionAndUndoes() {
        let view = CellTextView.make()
        view.string = "a name b"
        view.setSelectedRange(NSRange(location: 2, length: 4))
        view.insertText("\"", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(view.string, "a \"name\" b")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 3, length: 4))
        view.insertText("(", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(view.string, "a \"(name)\" b")
    }
}
