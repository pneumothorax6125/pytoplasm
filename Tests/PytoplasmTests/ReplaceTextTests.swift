import AppKit
import XCTest
@testable import Pytoplasm

@MainActor
final class ReplaceTextTests: XCTestCase {
    /// The tutor writes into empty cells too, where there is no text to take the font from.
    func testReplacedTextHasTheCodeFont() throws {
        for old in ["", "x = 1"] {
            let view = CellTextView.make()
            view.allowsUndo = true
            view.string = old
            view.setZoom(1.5)
            view.replaceAllText(with: "def f():\n    return 1  # ğ")
            let storage = try XCTUnwrap(view.textStorage)
            XCTAssertEqual(view.string, "def f():\n    return 1  # ğ")
            storage.enumerateAttribute(.font, in: NSRange(location: 0, length: storage.length)) { font, _, _ in
                XCTAssertEqual((font as? NSFont)?.fontName, Theme.code(1.5).fontName, "\"\(old)\"")
                XCTAssertEqual((font as? NSFont)?.pointSize, Theme.code(1.5).pointSize, "\"\(old)\"")
            }
        }
    }
}
