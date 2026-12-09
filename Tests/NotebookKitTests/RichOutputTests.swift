import XCTest
@testable import NotebookKit

/// Which form an output is shown in.
@MainActor
final class RichOutputTests: XCTestCase {
    private func output(_ data: [String: String], type: String = "display_data") -> CellOutput {
        CellOutput(.dict([
            "output_type": .string(type), "metadata": .dict([:]),
            "data": .dict(data.mapValues { .string($0) }),
        ]))
    }

    func testHTMLThatIsNotATableIsShownAsHTML() {
        let html = "<div style='color: red'><b>Hello</b></div>"
        guard case .html(let shown) = output(["text/html": html, "text/plain": "<IPython.core.display.HTML object>"]).shown else {
            return XCTFail("\(output(["text/html": html]).shown)")
        }
        XCTAssertEqual(shown, html)
    }

    func testTablesStayNative() {
        let html = "<table><tr><th>a</th></tr><tr><td>1</td></tr></table>"
        guard case .table = output(["text/html": html]).shown else { return XCTFail() }
    }

    func testJavaScriptIsShownInAScript() {
        guard case .html(let shown) = output(["application/javascript": "document.body.append('hi')"]).shown else {
            return XCTFail()
        }
        XCTAssertEqual(shown, "<script>document.body.append('hi')</script>")
    }

    // MARK: Math

    func testLaTeXOutputIsMath() {
        guard case .latex(let math) = output(["text/latex": "$\\displaystyle x^{2} + 1$", "text/plain": "x**2 + 1"]).shown else {
            return XCTFail()
        }
        XCTAssertEqual(math, "\\displaystyle x^{2} + 1")
        // LaTeX that is not math stays text.
        guard case .text = output(["text/latex": "\\textbf{hi}", "text/plain": "hi"]).shown else { return XCTFail() }
    }

    func testInlineMath() {
        XCTAssertEqual(MathText.segments("Area is $\\pi r^2$, see $x_1$."),
                       [.text("Area is "), .math("\\pi r^2"), .text(", see "), .math("x_1"), .text(".")])
        XCTAssertEqual(MathText.segments("It costs $5 and $10."), [.text("It costs $5 and $10.")])
        XCTAssertEqual(MathText.segments("Not \\$x\\$ here"), [.text("Not \\$x\\$ here")])
        XCTAssertEqual(MathText.segments("Code `$x$` stays"), [.text("Code `$x$` stays")])
        XCTAssertEqual(MathText.segments("Inline \\(a+b\\) too"), [.text("Inline "), .math("a+b"), .text(" too")])
        XCTAssertEqual(MathText.segments("$ x $ is not math"), [.text("$ x $ is not math")])
        // Underscores in math are not emphasis.
        XCTAssertEqual(MarkdownBlock.plain("a $x_1 + y_1$ b"), "a x_1 + y_1 b")
    }

    func testDisplayMathBlocks() {
        XCTAssertEqual(MarkdownBlock.parse("Before\n\n$$\nE = mc^2\n$$\n\nAfter"),
                       [.paragraph("Before"), .math("E = mc^2"), .paragraph("After")])
        XCTAssertEqual(MarkdownBlock.parse("$$a^2 + b^2 = c^2$$"), [.math("a^2 + b^2 = c^2")])
        XCTAssertEqual(MarkdownBlock.parse("\\[\n\\int_0^1 x\\,dx\n\\]"), [.math("\\int_0^1 x\\,dx")])
        XCTAssertEqual(MarkdownBlock.parse("\\begin{align}\na &= 1 \\\\\nb &= 2\n\\end{align}"),
                       [.math("\\begin{align}\na &= 1 \\\\\nb &= 2\n\\end{align}")])
        // Unclosed: text.
        XCTAssertEqual(MarkdownBlock.parse("$$ x\n\ny"), [.paragraph("$$ x"), .paragraph("y")])
        XCTAssertEqual(MarkdownBlock.math("x").shownTexts, [])
    }

    func testImagesWinOverHTML() {
        guard case .image = output(["image/png": "iVBORw0KGgo=", "text/html": "<img>"]).shown else { return XCTFail() }
    }
}
