import SwiftUI
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

/// Real key events, sent to a window that is never shown.
@MainActor
final class KeyTests: XCTestCase {
    private var notebook: Notebook!
    private var window: NSWindow!
    private let catcher = KeyCatcher.CatcherView()
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil)
        notebook.setSource("x = 1", of: notebook.cells[0])
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView!.addSubview(catcher)
        catcher.notebook = notebook
    }

    override func tearDown() async throws {
        catcher.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func press(_ key: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = [], held: Bool = false) -> Bool {
        catcher.handle(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil, characters: key,
                                        charactersIgnoringModifiers: key, isARepeat: held, keyCode: code)!, in: window)
    }

    private var sources: [String] { notebook.cells.map(\.source) }

    func testCellTypes() {
        press("m"); XCTAssertEqual(notebook.cells[0].kind, .markdown)
        press("2"); XCTAssertEqual(sources, ["## x = 1"])
        press("3"); XCTAssertEqual(sources, ["### x = 1"])
        press("r"); XCTAssertEqual(notebook.cells[0].kind, .raw)
        press("Y"); XCTAssertEqual(notebook.cells[0].kind, .code)
        XCTAssertFalse(press("q"))
        XCTAssertFalse(press("c", .command))
    }

    func testInsertCopyPasteDelete() {
        press("b"); XCTAssertEqual(sources, ["x = 1", ""])
        press("k"); press("c"); press("j"); press("v")
        XCTAssertEqual(sources, ["x = 1", "", "x = 1"])
        press("V", .shift)
        XCTAssertEqual(sources, ["x = 1", "", "x = 1", "x = 1"])
        XCTAssertEqual(Set(notebook.cells.compactMap { $0.json["id"]?.string }).count, 4)
        press("x"); XCTAssertEqual(notebook.cells.count, 3)
        press("d"); XCTAssertEqual(notebook.cells.count, 3)
        press("d"); XCTAssertEqual(notebook.cells.count, 2)
        press("z"); XCTAssertEqual(notebook.cells.count, 3)
    }

    /// Left folds the section the selected cell is in, Right shows it again, as in JupyterLab.
    func testArrowsFoldAndShowSections() {
        press("1")
        press("b"); press("b")
        XCTAssertEqual(notebook.selection, notebook.cells[2].id)
        let left = "\u{F702}", right = "\u{F703}", arrow: NSEvent.ModifierFlags = [.function, .numericPad]
        XCTAssertTrue(press(left, code: 123, arrow))
        XCTAssertTrue(notebook.cells[0].isCollapsed, "the heading above is folded")
        XCTAssertEqual(notebook.selection, notebook.cells[0].id)
        XCTAssertEqual(notebook.visibleCells.count, 1)
        XCTAssertTrue(press(right, code: 124, arrow))
        XCTAssertFalse(notebook.cells[0].isCollapsed)
        XCTAssertEqual(notebook.visibleCells.count, 3)
        // On the heading itself, and nothing to show on a section that is open.
        XCTAssertFalse(press(right, code: 124, arrow))
        XCTAssertTrue(press(left, code: 123, arrow))
        XCTAssertTrue(notebook.cells[0].isCollapsed)
    }

    func testHoldingDDeletesNothing() {
        press("b"); press("b")
        press("d"); for _ in 0..<6 { press("d", held: true) }
        XCTAssertEqual(notebook.cells.count, 3)
    }

    func testTypingIsLeftAlone() {
        let text = NSTextView(frame: .zero)
        window.contentView!.addSubview(text)
        XCTAssertTrue(window.makeFirstResponder(text))
        XCTAssertFalse(press("m"))
        XCTAssertTrue(window.makeFirstResponder(nil))
        notebook.edit(notebook.cells[0])
        XCTAssertFalse(press("m"))
        XCTAssertEqual(notebook.cells[0].kind, .code)
    }

    /// Choosing a notebook leaves the focus in the sidebar's list. Letters still work, its arrow keys stay its own.
    func testSidebarFocus() {
        let list = NSTableView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        list.addTableColumn(NSTableColumn())
        window.contentView!.addSubview(list)
        XCTAssertTrue(window.makeFirstResponder(list))
        XCTAssertTrue(window.firstResponder === list)
        XCTAssertFalse(press("\u{F701}", code: 125, [.function, .numericPad]), "\(String(describing: window.firstResponder))")
        XCTAssertTrue(press("m"))
        XCTAssertEqual(notebook.cells[0].kind, .markdown)
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertTrue(press("\r", code: 36))
        XCTAssertEqual(notebook.editing, notebook.cells[0].id)
    }

    /// Command-B adds and removes a breakpoint at the caret's line. Command-\ cannot be pressed on every layout
    /// (Turkish, for one), and F9 is often a media key.
    func testCommandBTogglesABreakpoint() {
        let editor = CellTextView.make()
        editor.notebook = notebook
        editor.cell = notebook.cells[0]
        editor.string = "x = 1\ny = 2"
        window.contentView!.addSubview(editor)
        XCTAssertTrue(window.makeFirstResponder(editor))
        editor.setSelectedRange(NSRange(location: 7, length: 0))
        func commandB() -> Bool {
            editor.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                                                              windowNumber: window.windowNumber, context: nil, characters: "b",
                                                              charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11)!)
        }
        XCTAssertTrue(commandB())
        XCTAssertEqual(notebook.debugger.lines(in: notebook.cells[0]), [2])
        XCTAssertTrue(commandB())
        XCTAssertEqual(notebook.debugger.lines(in: notebook.cells[0]), [])
    }

    /// Command and a slash comments the line, also where the slash needs Shift, as Shift-7 on a Turkish keyboard.
    func testCommandSlashWithShiftComments() {
        let editor = CellTextView.make()
        editor.string = "x = 1"
        window.contentView!.addSubview(editor)
        XCTAssertTrue(window.makeFirstResponder(editor))
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: "/",
                                     charactersIgnoringModifiers: "/", isARepeat: false, keyCode: 26)!
        XCTAssertTrue(editor.performKeyEquivalent(with: event))
        XCTAssertEqual(editor.string, "# x = 1")
    }

    /// Command-= zooms in, as Command-Plus does: on most keyboards Plus needs Shift. Also while a cell is edited.
    func testCommandEqualsZoomsIn() {
        let name = "pytoplasm-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let zoom = Zoom(defaults: defaults)
        catcher.zoom = zoom
        XCTAssertTrue(press("=", code: 24, .command))
        XCTAssertEqual(zoom.stop, 1.25)
        notebook.edit(notebook.cells[0])
        XCTAssertTrue(press("=", code: 24, .command))
        XCTAssertEqual(zoom.stop, 1.5)
        XCTAssertFalse(press("=", code: 24, [.command, .option]), "another key")
    }

    /// The menus' keys are not ones macOS gives every app: Help's search (Shift-Command-/) and Show Toolbar (Option-Command-T).
    func testMenuShortcutsLeaveTheSystemsOwn() {
        let systems: [(KeyEquivalent, EventModifiers)] = [("/", [.command, .shift]), ("?", .command), ("t", [.command, .option])]
        for shortcut in [MenuKeys.tutor, MenuKeys.keyboardShortcuts] {
            XCTAssertFalse(systems.contains { $0.0 == shortcut.key && $0.1 == shortcut.modifiers }, "\(shortcut)")
        }
        // Help > Keyboard Shortcuts says the tutor's key as it is now.
        let rows = ShortcutsView.groups.flatMap(\.rows)
        XCTAssertEqual(rows.first { $0.what == "Show or hide the tutor" }?.keys, "⌘ T")
        XCTAssertEqual(MenuKeys.tutor.key, "t")
        XCTAssertEqual(MenuKeys.tutor.modifiers, .command)
    }
}

/// The whole notebook view in a window that is never shown.
@MainActor
final class InputTests: XCTestCase {
    func testInputTakesTheKeyboardFromTheNextCell() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil)
        notebook.insert(at: 1)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NotebookView(notebook: notebook, zoom: Zoom(defaults: UserDefaults(suiteName: folder.lastPathComponent)!)))
        func settle() async throws {
            for _ in 0..<40 {
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        // Shift-Return moves on to the next cell, then Python asks for input.
        try await settle()
        notebook.edit(notebook.cells[1])
        try await settle()
        XCTAssertTrue(window.firstResponder is CellTextView, "\(String(describing: window.firstResponder))")
        notebook.cells[0].apply(.input(prompt: "Name? ", password: false))
        try await settle()

        let field = try XCTUnwrap(window.firstResponder as? NSTextView, "\(String(describing: window.firstResponder))")
        XCTAssertTrue(field.isFieldEditor)
        field.insertText("Gabi", replacementRange: field.selectedRange())
        try await settle()
        XCTAssertTrue(window.firstResponder === field)
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await settle()
        XCTAssertNil(notebook.cells[0].input)
        XCTAssertEqual(notebook.cells[0].outputs.last?["text"]?.text, "Gabi\n")
    }
}

@MainActor
final class ZoomTests: XCTestCase {
    private func make() throws -> (Zoom, UserDefaults, String) {
        let name = "pytoplasm-test-" + UUID().uuidString
        return (Zoom(defaults: try XCTUnwrap(UserDefaults(suiteName: name))), UserDefaults(suiteName: name)!, name)
    }

    func testPinchSticksAndComesToRestOnAStop() async throws {
        let (zoom, defaults, name) = try make()
        defer { defaults.removePersistentDomain(forName: name) }
        var sticks = 0
        zoom.onStick = { sticks += 1 }
        zoom.beginPinch()
        zoom.changePinch(by: 0.12); XCTAssertEqual(zoom.value, 1.12, accuracy: 0.001)
        zoom.changePinch(by: 0.10); XCTAssertEqual(zoom.value, 1.25); XCTAssertEqual(sticks, 1)
        zoom.changePinch(by: 0.12); XCTAssertEqual(zoom.value, 1.38, accuracy: 0.011)
        zoom.endPinch()
        // AppKit may still be freeing the windows of earlier tests.
        let end = ContinuousClock.now + .seconds(10)
        while zoom.value != zoom.stop, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(Zoom.stops.contains(zoom.value))
        XCTAssertEqual(zoom.value, zoom.stop)
        XCTAssertEqual(Zoom(defaults: defaults).value, zoom.value)
        for _ in 0..<60 { zoom.changePinch(by: 0.5) }
        zoom.endPinch(); XCTAssertEqual(zoom.stop, 3)
    }

    /// A notebook that takes long to lay out goes straight there, and animates again once it is fast.
    func testSlowNotebooksDoNotAnimate() async throws {
        let (zoom, defaults, name) = try make()
        defer { defaults.removePersistentDomain(forName: name) }
        zoom.slow = true
        zoom.zoomIn()
        XCTAssertEqual(zoom.value, 1.25)
        let end = ContinuousClock.now + .seconds(5)
        while zoom.slow, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)); zoom.zoomIn(); zoom.zoomOut() }
        zoom.slow = false
        zoom.zoomIn()
        XCTAssertNotEqual(zoom.value, zoom.stop)
    }

    func testSteps() throws {
        let (zoom, defaults, name) = try make()
        defer { defaults.removePersistentDomain(forName: name) }
        zoom.zoomIn(); zoom.zoomIn(); XCTAssertEqual(zoom.stop, 1.5)
        for _ in 0..<20 { zoom.zoomOut() }
        XCTAssertEqual(zoom.stop, 0.5); XCTAssertFalse(zoom.canZoomOut)
        zoom.reset(); XCTAssertEqual(zoom.stop, 1)
    }

    /// The `%%sql` line stays in the cell and is not shown, and nothing typed can reach it.
    func testThePlainSQLLineIsOutOfSight() {
        let plain = CellTextView.make()
        plain.string = "SELECT 1\nFROM t"
        let view = CellTextView.make()
        view.string = "%%sql\nSELECT 1\nFROM t"
        view.setShowsMagic(false)
        XCTAssertEqual(view.height(forWidth: 600), plain.height(forWidth: 600))
        XCTAssertEqual(view.layOut(600), plain.layOut(600))
        // The caret and the selection stay in what is shown.
        view.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 0))
        view.selectAll(nil)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 15))
        // Deleting at the start does not take the line away, and typing goes after it.
        view.setSelectedRange(NSRange(location: 6, length: 0))
        view.deleteBackward(nil)
        XCTAssertEqual(view.string, "%%sql\nSELECT 1\nFROM t")
        view.insertText("-- all\n", replacementRange: view.selectedRange())
        XCTAssertEqual(view.string, "%%sql\n-- all\nSELECT 1\nFROM t")
        view.selectAll(nil)
        view.delete(nil)
        XCTAssertEqual(view.string, "%%sql\n")
        XCTAssertEqual(view.height(forWidth: 600), CellTextView.make().height(forWidth: 600))
        // A change of the whole text, as the tutor's or an undo, goes through.
        view.replaceAllText(with: "x = 1")
        XCTAssertEqual(view.string, "x = 1")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertEqual(view.selectedRange().location, 0)

        // Shown when asked for, and always with more on it than the magic.
        let shown = CellTextView.make()
        shown.string = "%%sql\nSELECT 1\nFROM t"
        shown.setShowsMagic(true)
        XCTAssertGreaterThan(shown.height(forWidth: 600), plain.height(forWidth: 600))
        shown.setShowsMagic(false)
        XCTAssertEqual(shown.height(forWidth: 600), plain.height(forWidth: 600))
        let named = CellTextView.make()
        named.string = "%%sql rows <<\nSELECT 1\nFROM t"
        named.setShowsMagic(false)
        XCTAssertGreaterThan(named.layOut(600), plain.layOut(600))
        named.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertEqual(named.selectedRange().location, 0)
    }

    /// Typed, it goes out of sight when its line is ended.
    func testTheSQLLineGoesAsItIsTyped() {
        let view = CellTextView.make()
        view.setShowsMagic(false)
        let empty = view.layOut(600)
        view.insertText("%%sql", replacementRange: view.selectedRange())
        XCTAssertEqual(view.layOut(600), empty)
        view.insertText("\n", replacementRange: view.selectedRange())
        XCTAssertEqual(view.string, "%%sql\n")
        XCTAssertEqual(view.layOut(600), empty)
        view.insertText("SELECT 1", replacementRange: view.selectedRange())
        XCTAssertEqual(view.string, "%%sql\nSELECT 1")
        XCTAssertEqual(view.layOut(600), empty)
    }

    func testEditorGrowsWithZoom() {
        let view = CellTextView.make()
        view.string = "a = 1\nb = 2"
        let height = view.height(forWidth: 600)
        view.setZoom(2)
        XCTAssertEqual(view.height(forWidth: 1200), height * 2, accuracy: 4)
        XCTAssertEqual((view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize, 26)
        view.setZoom(1)
        XCTAssertEqual(view.height(forWidth: 600), height)
    }
}

@MainActor
final class LayoutTests: XCTestCase {
    /// The page is sized from the scroll view, so it must never size the scroll view in turn:
    /// that repeats until AppKit stops the app.
    func testLayoutSettles() async throws {
        for bars in ["Always", "WhenScrolling"] {
            UserDefaults.standard.setVolatileDomain(["AppleShowScrollBars": bars], forName: UserDefaults.argumentDomain)
            NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
            for page in [false, true] {
                for stop in [0.5, 1, 3] as [CGFloat] {
                    for width in [760, 960, 1400] as [CGFloat] { try await settles(page: page, stop: stop, width: width, bars: bars) }
                }
            }
        }
        UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
    }

    /// Zoomed in, the page is wider than the window. Zoomed out again, it must be back in the middle.
    func testPageIsCenteredAgainAfterZooming() async throws {
        for bars in ["Always", "WhenScrolling"] {
            UserDefaults.standard.setVolatileDomain(["AppleShowScrollBars": bars], forName: UserDefaults.argumentDomain)
            NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
            for page in [true, false] {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let defaults = UserDefaults(suiteName: folder.lastPathComponent)!
                defer {
                    try? FileManager.default.removeItem(at: folder)
                    defaults.removePersistentDomain(forName: folder.lastPathComponent)
                }
                defaults.set(page, forKey: "PageView")
                let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil)
                for index in 1..<4 { notebook.insert(at: index) }
                let zoom = Zoom(defaults: defaults)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 660),
                                      styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                let host = NSHostingView(rootView: NotebookView(notebook: notebook, zoom: zoom).defaultAppStorage(defaults))
                host.sizingOptions = []
                host.frame = NSRect(x: 0, y: 0, width: 850, height: 660)
                window.contentView = host
                func settle() async throws {
                    for _ in 0..<40 {
                        host.layoutSubtreeIfNeeded()
                        try await Task.sleep(for: .milliseconds(10))
                    }
                }
                func editor() throws -> NSRect {
                    func find(_ view: NSView) -> NSView? { view is CellTextView ? view : view.subviews.lazy.compactMap(find).first }
                    let view = try XCTUnwrap(find(host))
                    return view.convert(view.bounds, to: nil)
                }
                try await settle()
                let before = try editor()
                for stop in [1.5, 3, 1.25] {
                    while zoom.stop < stop { zoom.zoomIn() }
                    try await settle()
                    zoom.reset()
                    try await settle()
                    let after = try editor()
                    XCTAssertEqual(after.minX, before.minX, accuracy: 1, "from \(stop), page \(page), bars \(bars)")
                    XCTAssertEqual(after.width, before.width, accuracy: 1, "from \(stop), page \(page), bars \(bars)")
                }
                window.contentView = nil
            }
        }
        UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
    }

    /// Beside the sidebar, the page must stay in the middle whatever was done.
    func testPageStaysCenteredInTheWholeWindow() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: folder.lastPathComponent)!
        defer {
            try? FileManager.default.removeItem(at: folder)
            defaults.removePersistentDomain(forName: folder.lastPathComponent)
            UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        }
        for bars in ["Always", "WhenScrolling"] {
            UserDefaults.standard.setVolatileDomain(["AppleShowScrollBars": bars], forName: UserDefaults.argumentDomain)
            NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
            for page in [true, false] {
                defaults.set(page, forKey: "PageView")
                let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil)
                notebook.setSource("import time\nfor i in range(500):\n    print(\"step\", i, flush=True)", of: notebook.cells[0])
                for index in 1..<4 { notebook.insert(at: index) }
                let zoom = Zoom(defaults: defaults)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1048, height: 710),
                                      styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                let host = NSHostingView(rootView: NavigationSplitView {
                    List { Text("Notebook") }.navigationSplitViewColumnWidth(min: 180, ideal: 195, max: 340)
                } detail: {
                    NotebookView(notebook: notebook, zoom: zoom)
                }.frame(minWidth: 1000, minHeight: 460).defaultAppStorage(defaults))
                host.sceneBridgingOptions = .all
                window.contentView = host
                func settle() async throws {
                    for _ in 0..<30 {
                        window.updateConstraintsIfNeeded()
                        window.layoutIfNeeded()
                        try await Task.sleep(for: .milliseconds(10))
                    }
                }
                func editor() throws -> NSRect {
                    func find(_ view: NSView) -> NSView? { view is CellTextView ? view : view.subviews.lazy.compactMap(find).first }
                    let view = try XCTUnwrap(find(host))
                    return view.convert(view.bounds, to: nil)
                }
                try await settle()
                let before = try editor()
                func check(_ what: String) async throws {
                    try await settle()
                    let after = try editor()
                    XCTAssertEqual(after.minX, before.minX, accuracy: 1, "\(what), page \(page), bars \(bars)")
                    XCTAssertEqual(after.width, before.width, accuracy: 1, "\(what), page \(page), bars \(bars)")
                }
                for query in ["500", "step", "time", "flush=True"] {
                    notebook.finder.open()
                    notebook.finder.query = query
                    try await check("find \(query)")
                    notebook.finder.next()
                    try await check("next \(query)")
                }
                notebook.finder.close()
                try await check("close find")
                for width in [1640, 1300] as [CGFloat] {
                    window.setContentSize(NSSize(width: width, height: 900))
                    try await settle()
                    window.setContentSize(NSSize(width: 1048, height: 710))
                    try await check("resized from \(width)")
                }
                zoom.zoomIn(); zoom.zoomIn()
                try await settle()
                notebook.finder.open()
                notebook.finder.query = "500"
                try await settle()
                zoom.reset()
                try await check("zoomed in, found, zoomed out")
                notebook.finder.close()

                func find(_ view: NSView) -> CellTextView? { (view as? CellTextView) ?? view.subviews.lazy.compactMap(find).first }
                func outer() throws -> NSScrollView {
                    var view = try XCTUnwrap(find(host)?.enclosingScrollView)
                    while let next = view.enclosingScrollView { view = next }
                    return view
                }
                // A match at the far left, from the far right.
                while zoom.canZoomIn { zoom.zoomIn() }
                try await settle()
                let clip = try outer().contentView
                let left = clip.bounds.minX
                clip.scroll(to: NSPoint(x: 600, y: clip.bounds.minY))
                try await settle()
                notebook.finder.open()
                notebook.finder.query = "import"
                try await settle()
                XCTAssertGreaterThanOrEqual(clip.bounds.minX, min(left, 0) - 1, "past the left edge, page \(page), bars \(bars)")
                zoom.reset()
                try await check("found far left, zoomed out")
                notebook.finder.close()

                // However it got there, a page that fits does not stay to the side.
                try outer().contentView.scroll(to: NSPoint(x: -193, y: try outer().contentView.bounds.minY))
                try await check("pushed aside")
                for (index, x) in [-317, -317, -193, 120, -317].enumerated() as EnumeratedSequence<[CGFloat]> {
                    try outer().contentView.scroll(to: NSPoint(x: x, y: try outer().contentView.bounds.minY))
                    if index == 3 { try outer().contentView.scroll(to: NSPoint(x: -100, y: try outer().contentView.bounds.minY)) }
                    try await check("pushed aside again \(index)")
                }
                // While the window, and so the page, changes.
                for width in [1640, 1048, 1300, 1048] as [CGFloat] {
                    window.setContentSize(NSSize(width: width, height: 710))
                    try outer().contentView.scroll(to: NSPoint(x: -317, y: try outer().contentView.bounds.minY))
                    try await settle()
                }
                try await check("pushed aside while resized")
                // And while a cell is scrolled to.
                for (step, cell) in [3, 0, 3, 0].enumerated() {
                    notebook.selection = notebook.cells[cell].id
                    window.layoutIfNeeded()
                    try await Task.sleep(for: .milliseconds(60))
                    try outer().contentView.scroll(to: NSPoint(x: -317, y: try outer().contentView.bounds.minY))
                    try await check("pushed aside while scrolling \(step)")
                }
                window.contentView = nil
            }
        }
    }

    /// Opening and closing the tutor, with cells selected and the window resized meanwhile, leaves the page in the middle.
    func testPageStaysCenteredAroundTheTutor() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: folder.lastPathComponent)!
        defer {
            try? FileManager.default.removeItem(at: folder)
            defaults.removePersistentDomain(forName: folder.lastPathComponent)
            UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        }
        for bars in ["Always", "WhenScrolling"] {
            UserDefaults.standard.setVolatileDomain(["AppleShowScrollBars": bars], forName: UserDefaults.argumentDomain)
            NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
            for page in [true, false] {
                defaults.set(page, forKey: "PageView")
                for startsOpen in [false, true] {
                    defaults.set(startsOpen, forKey: TutorAsk.key)
                    let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil)
                    notebook.setSource("# Conditional Statements", of: notebook.cells[0])
                    notebook.setKind(.markdown, of: notebook.cells[0])
                    notebook.run([notebook.cells[0]])
                    for index in 1..<30 { notebook.insert(at: index, source: "x = \(index)\ny = 2") }
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1048, height: 710),
                                          styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
                    window.isReleasedWhenClosed = false
                    let host = NSHostingView(rootView: NavigationSplitView {
                        List { Text("Notebook") }.navigationSplitViewColumnWidth(min: 180, ideal: 195, max: 340)
                    } detail: {
                        NotebookView(notebook: notebook, zoom: Zoom(defaults: defaults))
                    }.frame(minWidth: 1000, minHeight: 460).defaultAppStorage(defaults))
                    host.sceneBridgingOptions = .all
                    window.contentView = host
                    func settle(_ steps: Int = 60) async throws {
                        for _ in 0..<steps {
                            window.updateConstraintsIfNeeded()
                            window.layoutIfNeeded()
                            try await Task.sleep(for: .milliseconds(10))
                        }
                    }
                    func editor() throws -> NSRect {
                        func find(_ view: NSView) -> NSView? { view is CellTextView ? view : view.subviews.lazy.compactMap(find).first }
                        let view = try XCTUnwrap(find(host))
                        return view.convert(view.bounds, to: nil)
                    }
                    var known: [Bool: NSRect] = [:]
                    func check(_ what: String) async throws {
                        try await settle()
                        let open = defaults.bool(forKey: TutorAsk.key), now = try editor()
                        if let before = known[open] {
                            XCTAssertEqual(now.minX, before.minX, accuracy: 1, "\(what), page \(page), bars \(bars), starts \(startsOpen)")
                            XCTAssertEqual(now.width, before.width, accuracy: 1, "\(what), page \(page), bars \(bars), starts \(startsOpen)")
                        } else {
                            known[open] = now
                            XCTAssertLessThan(now.minX, 400, "\(what), page \(page), bars \(bars), starts \(startsOpen)")
                        }
                    }
                    func toggle() { defaults.set(!defaults.bool(forKey: TutorAsk.key), forKey: TutorAsk.key) }
                    try await check("start")
                    for round in 0..<3 {
                        toggle()
                        try await check("toggled \(round)")
                        notebook.selection = notebook.cells[[25, 3, 0][round]].id
                        try await check("selected \(round)")
                        toggle()
                        notebook.selection = notebook.cells[[0, 29, 12][round]].id
                        try await check("toggled and selected \(round)")
                        toggle()
                        try await settle(4)
                        toggle()
                        try await check("toggled quickly \(round)")
                    }
                    notebook.selection = notebook.cells[0].id
                    try await check("top")
                    toggle()
                    window.setContentSize(NSSize(width: 1500, height: 900))
                    try await settle()
                    toggle()
                    window.setContentSize(NSSize(width: 1048, height: 710))
                    try await check("resized")
                    window.contentView = nil
                }
            }
        }
    }

    /// The same, beside the sidebar and under the real toolbar.
    func testWholeWindowSettles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = UserDefaults(suiteName: folder.lastPathComponent)!
        let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil)
        for index in 1..<30 { notebook.insert(at: index) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: NavigationSplitView {
            List { Text("Notebook") }.navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 340)
        } detail: {
            NotebookView(notebook: notebook, zoom: Zoom(defaults: defaults))
        }.frame(minWidth: 1000, minHeight: 460))
        host.sceneBridgingOptions = .all
        window.contentView = host
        for width in [1180, 1000, 1600] as [CGFloat] {
            window.setContentSize(NSSize(width: width, height: 800))
            for _ in 0..<30 {
                window.updateConstraintsIfNeeded()
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(window.frame.width, width, accuracy: 1)
        }
        XCTAssertGreaterThan(window.toolbar?.items.count ?? 0, 3)
        // The run buttons share one item. Its tooltip would show over all of them, before their own.
        let tips = (window.toolbar?.items ?? []).compactMap(\.toolTip)
        XCTAssertTrue(tips.contains { $0.hasPrefix("Show the tutor") }, "\(tips)")
        XCTAssertFalse(tips.contains { $0.hasPrefix("Run the cell") }, "\(tips)")
    }

    private func settles(page: Bool, stop: CGFloat, width: CGFloat, bars: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = folder.lastPathComponent
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: folder)
            defaults.removePersistentDomain(forName: suite)
        }
        defaults.set(page, forKey: "PageView")
        defaults.set(Double(stop), forKey: "Zoom")
        let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil)
        for index in 1..<30 { notebook.insert(at: index) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: NotebookView(notebook: notebook, zoom: Zoom(defaults: defaults)).defaultAppStorage(defaults))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        window.contentView = host
        for _ in 0..<15 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        func find(_ view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap(find).first
        }
        let scroll = try XCTUnwrap(find(host))
        XCTAssertEqual(scroll.frame.width, width, accuracy: 1,
                       "scroll view, page \(page), zoom \(stop), bars \(bars), style \(scroll.scrollerStyle.rawValue)")
        XCTAssertEqual(host.fittingSize.width < width + 1, true, "fitting \(host.fittingSize.width) in \(width), page \(page), zoom \(stop), bars \(bars)")
    }

    /// Markdown has nothing in the column beside it, but must start where code boxes start.
    func testMarkdownStartsWhereCodeStarts() throws {
        func start(_ kind: String) throws -> CGFloat {
            let cell = try Cell(try JSON.parse(Data("""
            {"cell_type": "\(kind)", "id": "a", "metadata": {}, "source": ["x"]\(kind == "code" ? ", \"outputs\": [], \"execution_count\": 3" : "")}
            """.utf8)))
            let row = HStack(spacing: 8) {
                CellGutter(cell: cell, hovering: false) {}
                Color.clear.frame(width: 100, height: 20)
            }
            return NSHostingView(rootView: row).fittingSize.width - 100
        }
        XCTAssertEqual(try start("code"), 52)
        XCTAssertEqual(try start("markdown"), 52)
    }
}
