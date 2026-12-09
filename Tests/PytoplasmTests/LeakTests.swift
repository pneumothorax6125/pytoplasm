import AppKit
import SwiftUI
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

/// A notebook that is left must free its views, or every next one opens slower.
@MainActor
final class LeakTests: XCTestCase {
    @MainActor @Observable final class Shown { var notebook: Notebook? }
    private struct Host: View {
        let shown: Shown
        let zoom: Zoom
        var body: some View {
            ZStack { if let notebook = shown.notebook { NotebookView(notebook: notebook, zoom: zoom) } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private final class Weak { weak var view: NSView?; init(_ view: NSView) { self.view = view } }

    func testViewsAreFreed() async throws {
        let cells = (0..<40).map { n in JSON.dict(["cell_type": .string("code"), "execution_count": .null, "id": .string("c\(n)"), "metadata": .dict([:]),
            "source": .string("x = \(n)"), "outputs": .array([.dict(["output_type": .string("stream"), "name": .string("stdout"), "text": .string("a\nb\n")])])]) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-\(UUID()).ipynb")
        defer { try? FileManager.default.removeItem(at: url) }
        try JSON.dict(["cells": .array(cells), "metadata": .dict([:]), "nbformat": .int(4), "nbformat_minor": .int(5)]).serialized().write(to: url)
        let notebook = try Notebook(url: url, root: url.deletingLastPathComponent(), server: nil)
        let name = "pytoplasm-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let shown = Shown()
        window.contentView = NSHostingView(rootView: Host(shown: shown, zoom: Zoom(defaults: defaults)).defaultAppStorage(defaults))
        func find(_ view: NSView) -> [NSView] {
            (view is CellTextView || view is OutputScrollView ? [view] : []) + view.subviews.flatMap(find)
        }
        var seen: [Weak] = []
        for _ in 0..<3 {
            shown.notebook = notebook
            let end = ContinuousClock.now + .seconds(5)
            while find(window.contentView!).count < 80, ContinuousClock.now < end {
                window.contentView!.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            autoreleasepool { seen += find(window.contentView!).map(Weak.init) }
            shown.notebook = nil
            for _ in 0..<20 {
                window.contentView!.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        XCTAssertEqual(seen.count, 240)
        // AppKit lets go of the last editors a moment later.
        let end = ContinuousClock.now + .seconds(5)
        while autoreleasepool(invoking: { seen.contains { $0.view != nil } }), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(20))
        }
        let alive = seen.compactMap(\.view)
        XCTAssertEqual(alive.count, 0, "\(alive.filter { $0 is CellTextView }.count) editors, \(alive.filter { $0 is OutputScrollView }.count) outputs of 120 each")
    }
}
