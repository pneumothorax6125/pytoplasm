import AppKit
import XCTest
@testable import Pytoplasm

/// Math is drawn whole: italic letters lean past their box, and must not be cut at the picture's edges.
@MainActor
final class MathEdgeTests: XCTestCase {
    /// Whether any ink touches the outermost column or row of pixels on each side.
    private func inkOnEdges(_ latex: String, display: Bool) throws -> (left: Bool, right: Bool, top: Bool, bottom: Bool) {
        let drawn = try XCTUnwrap(MathRenderer.draw(latex, size: 40, display: display))
        let image = drawn.image
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(image.size.width * 2), pixelsHigh: Int(image.size.height * 2),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
        NSGraphicsContext.restoreGraphicsState()
        func ink(_ x: Int, _ y: Int) -> Bool { (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 }
        let w = rep.pixelsWide, h = rep.pixelsHigh
        return ((0..<h).contains { ink(0, $0) }, (0..<h).contains { ink(w - 1, $0) },
                (0..<w).contains { ink($0, 0) }, (0..<w).contains { ink($0, h - 1) })
    }

    func testInlineItalicIsNotCut() throws {
        for latex in ["e", "f", "y", "\\int f(x)\\,dx", "p(x \\mid y)"] {
            let edges = try inkOnEdges(latex, display: false)
            XCTAssertFalse(edges.left || edges.right || edges.top || edges.bottom, "\(latex) is cut: \(edges)")
        }
    }

    func testDisplayMathIsNotCut() throws {
        for latex in ["f(x) = \\sum_{i=1}^{n} x_i^2", "\\hat{y} = \\int_0^1 f"] {
            let edges = try inkOnEdges(latex, display: true)
            XCTAssertFalse(edges.left || edges.right || edges.top || edges.bottom, "\(latex) is cut: \(edges)")
        }
    }
}
