import AppKit
import XCTest
@testable import Pytoplasm

/// On a line of 8 to 19 spaces, AppKit puts every space at the line's start with some fonts, such as Lilex and JetBrains Mono.
/// Tab then seemed to do nothing until the fifth one.
@MainActor
final class TabCaretTests: XCTestCase {
    private func caret(_ view: CellTextView) -> CGFloat {
        view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil).minX
    }

    func testEveryTabMovesTheCaret() {
        let before = CodeFont.shared.family
        defer { CodeFont.shared.family = before }
        // Never shown. Without one, the caret has no place.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let installed = Set(NSFontManager.shared.availableFontFamilies)
        for family in ["", "Menlo", "PT Mono", "Courier New", "Andale Mono", "JetBrains Mono", "Lilex Nerd Font Mono"] where family.isEmpty || installed.contains(family) {
            CodeFont.shared.family = family
            for zoom in [1, 1.25, 2] as [CGFloat] {
                for after in ["\n\n# your code here", ""] {
                    let view = CellTextView.make()
                    view.frame = NSRect(x: 0, y: 0, width: 1200, height: 400)
                    window.contentView = view
                    view.string = "for i in order:\n" + after
                    view.setZoom(zoom)
                    view.font = Theme.code(zoom)
                    view.setSelectedRange(NSRange(location: 16, length: 0))
                    let edge = NSPoint(x: view.textContainerOrigin.x + view.textContainer!.lineFragmentPadding, y: 0)
                    let start = window.convertPoint(toScreen: view.convert(edge, to: nil)).x
                    var wrong: [String] = []
                    for press in 1...6 {
                        view.insertTab(nil)
                        let columns = (caret(view) - start) / Theme.advance(zoom)
                        if abs(columns - CGFloat(press * 4)) > 0.1 { wrong.append("\(press * 4) drawn at \(columns)") }
                    }
                    // Back through the spaces, one at a time.
                    for column in (0..<24).reversed() {
                        view.moveLeft(nil)
                        let columns = (caret(view) - start) / Theme.advance(zoom)
                        if abs(columns - CGFloat(column)) > 0.1 { wrong.append("\(column) drawn at \(columns)") }
                    }
                    XCTAssertEqual(wrong, [], "\(family.isEmpty ? "system" : family) at \(zoom), \(after.isEmpty ? "last line" : "before other lines")")
                }
            }
        }
    }

    /// A long word after spaces still wraps to the start of the next row.
    func testWrappedWordStaysAtTheRowsStart() throws {
        let view = CellTextView.make()
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 400)
        view.string = String(repeating: " ", count: 12) + String(repeating: "a", count: 30)
        let layout = try XCTUnwrap(view.layoutManager)
        layout.ensureLayout(for: try XCTUnwrap(view.textContainer))
        XCTAssertGreaterThan(layout.lineFragmentRect(forGlyphAt: 12, effectiveRange: nil).minY, 0, "it did not wrap")
        XCTAssertEqual(layout.location(forGlyphAt: 12).x, 5, accuracy: 0.1)
    }
}
