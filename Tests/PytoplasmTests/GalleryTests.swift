import AppKit
import SwiftUI
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

/// A folder's gallery reads the notebooks whose cards are shown, and their pictures once, away from the main thread.
@MainActor
final class GalleryTests: XCTestCase {
    func testReadsOnlyTheCardsShownAndDecodesAwayFromTheMainThread() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = rep.representation(using: .png, properties: [:])!.base64EncodedString()
        for n in 0..<40 {
            let cell = JSON.dict(["cell_type": .string("code"), "execution_count": .int(1), "metadata": .dict([:]),
                                  "source": .string("plot(\(n))\nx = 'text'  # note"),
                                  "outputs": .array([.dict(["output_type": .string("display_data"), "metadata": .dict([:]),
                                                            "data": .dict(["image/png": .string(png)])])])])
            try JSON.dict(["cells": .array([cell]), "metadata": .dict([:]), "nbformat": .int(4), "nbformat_minor": .int(5)]).serialized()
                .write(to: folder.appendingPathComponent(String(format: "n%02d.ipynb", n)))
        }
        let node = FileNode(url: folder, children: AppState.scan(folder, depth: 0))
        XCTAssertEqual(node.children?.count, 40)

        GalleryReads.counts.withLock { $0 = .init() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: FolderGallery(state: AppState(root: folder), folder: node).frame(width: 520, height: 420))
        let end = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < end {
            window.contentView!.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        let counts = GalleryReads.counts.withLock { $0 }
        XCTAssertGreaterThan(counts.notebooks, 0, "The cards in sight")
        XCTAssertLessThan(counts.notebooks, 20, "Not the ones far below")
        XCTAssertGreaterThan(counts.decodes, 0)
        XCTAssertEqual(counts.decodesOnMain, 0)
        XCTAssertLessThanOrEqual(counts.decodes, counts.notebooks, "Once each")
    }

    /// Asked how wide it would be with all the room there is, the grid of cards answers, and does not crash.
    func testCardsTakeUnlimitedWidth() {
        let grid = Waterfall(minColumnWidth: 230, spacing: 14)
        XCTAssertEqual(grid.columns(.infinity).count, 1)
        XCTAssertEqual(grid.columns(.infinity).width, 230)
        XCTAssertEqual(grid.columns(500).count, 2)
        XCTAssertEqual(grid.columns(500).width, 243)
    }
}
