import SwiftUI
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

/// What VoiceOver is told, read from views in a window that is never shown.
@MainActor
final class AccessibilityTests: XCTestCase {
    private var window: NSWindow!

    override func tearDown() async throws {
        window?.contentView = nil
    }

    private func host(_ view: some View, width: CGFloat = 700, height: CGFloat = 600) async throws {
        // SwiftUI makes its elements only for an app that something reads them in.
        NSApplication.shared.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: width, height: height, alignment: .topLeading))
        try await settle()
    }

    private func settle() async throws {
        for _ in 0..<5 {
            window.contentView!.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// One element. SwiftUI's own are not typed as NSAccessibility, so they are asked by name.
    struct Node {
        let object: AnyObject
        var role: String? { (object.accessibilityRole?())?.rawValue ?? old(.role) as? String }
        var label: String { object.accessibilityLabel?() ?? "" }
        var value: String { ((object as? NSObject)?.value(forKey: "accessibilityValue") as? String) ?? old(.value) as? String ?? "" }
        var selected: Bool { object.isAccessibilitySelected?() ?? old(.selected) as? Bool ?? false }
        var children: [Node] { (object.accessibilityChildren?() ?? old(.children) as? [Any] ?? []).map { Node(object: $0 as AnyObject) } }
        /// AppKit's own rows still answer only the old way.
        @available(macOS, deprecated: 10.10)
        private func old(_ attribute: NSAccessibility.Attribute) -> Any? { (object as? NSObject)?.accessibilityAttributeValue(attribute) }
        var actions: [String] {
            (object.accessibilityCustomActions?() ?? []).map(\.name)
        }
        var all: [Node] { [self] + children.flatMap(\.all) }
    }

    private var elements: [Node] { Node(object: window.contentView!).all }

    /// Text says what it is in its value, other elements in their label.
    private func node(_ label: String) -> Node? { elements.first { $0.label == label || $0.label.isEmpty && $0.value == label } }

    /// Markdown headings are headings to VoiceOver, so its rotor can move between them.
    func testMarkdownHeadingsAreHeadings() async throws {
        try await host(MarkdownView(source: "# Title\n\nSome text\n\n### Part", place: FindPlace(cell: UUID()), finder: NotebookFinder()))
        XCTAssertEqual(node("Title")?.role, "AXHeading")
        XCTAssertEqual(node("Part")?.role, "AXHeading")
        XCTAssertEqual(node("Some text")?.role, "AXStaticText")
    }

    /// A plot is named, and opens in Preview without the mouse.
    func testPlotsAreLabeledAndOpenInPreview() async throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 20, pixelsHigh: 10, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let plot = CellOutput(.dict(["output_type": .string("display_data"),
                                     "data": .dict(["image/png": .string(png.base64EncodedString()),
                                                    "text/plain": .string("<Figure size 640x480 with 1 Axes>")])]))
        try await host(OutputView(item: plot, click: {}, place: FindPlace(cell: UUID()), finder: NotebookFinder()))
        for _ in 0..<50 where node("Figure") == nil { try await settle() }
        let image = try XCTUnwrap(node("Figure"))
        XCTAssertEqual(image.role, "AXImage")
        XCTAssertTrue(image.actions.contains("Open in Preview"), "\(image.actions)")
    }

    /// A widget's control is named by its description, not left blank.
    func testWidgetControlsAreNamedByTheirDescription() async throws {
        let store = WidgetStore()
        func open(_ id: String, _ state: [String: JSON]) {
            store.handle(type: "comm_open", content: .dict(["comm_id": .string(id), "target_name": .string(WidgetStore.target),
                                                             "data": .dict(["state": .dict(state)])]))
        }
        let widgets: [(String, [String: JSON])] = [
            ("IntSliderModel", ["value": .int(3)]),
            ("IntRangeSliderModel", ["value": .array([.int(1), .int(5)])]),
            ("SelectionSliderModel", ["_options_labels": .array([.string("a"), .string("b")]), "index": .int(0)]),
            ("IntProgressModel", ["value": .int(30)]),
            ("TextModel", ["value": .string("x")]),
            ("TextareaModel", ["value": .string("x")]),
            ("IntTextModel", ["value": .int(2)]),
            ("CheckboxModel", ["value": .bool(true)]),
            ("DropdownModel", ["_options_labels": .array([.string("a"), .string("b")]), "index": .int(0)]),
            ("RadioButtonsModel", ["_options_labels": .array([.string("a"), .string("b")]), "index": .int(0)]),
            ("ToggleButtonsModel", ["_options_labels": .array([.string("a"), .string("b")]), "index": .int(0)]),
            ("SelectModel", ["_options_labels": .array([.string("a"), .string("b")]), "index": .int(0)]),
            ("ColorPickerModel", ["value": .string("#ff0000")]),
        ]
        for (index, (name, state)) in widgets.enumerated() {
            open("w\(index)", state.merging(["_model_name": .string(name), "description": .string("Knob \(index)")]) { $1 })
        }
        open("box", ["_model_name": .string("VBoxModel"), "children": .array(widgets.indices.map { .string("IPY_MODEL_w\($0)") })])
        try await host(WidgetView(id: "box", store: store, place: FindPlace(cell: UUID()), finder: NotebookFinder(), click: {}), height: 1400)
        let named = elements.filter { $0.role != "AXStaticText" }
        for (index, (name, _)) in widgets.enumerated() {
            XCTAssertTrue(named.contains { $0.label.hasPrefix("Knob \(index)") }, "\(name) has no name")
        }
    }

    /// A notice is read out when it comes, as VoiceOver would not find it otherwise.
    func testNoticesAreAnnounced() async throws {
        var said: [String] = []
        let post = Announcer.post
        Announcer.post = { said.append($0) }
        defer { Announcer.post = post }
        try await host(NoticeBar(kind: .problem, text: "Could not save.") {})
        XCTAssertEqual(said, ["Problem: Could not save."])
    }

    /// A notice that goes by itself waits while the pointer is on it, so that it can be read and its Undo clicked.
    func testNoticeWaitsWhileThePointerIsOnIt() async throws {
        let fade = NoticeFade()
        fade.hovering = true
        var done = false
        let waiting = Task { try await fade.wait(seconds: 0.2); done = true }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(done, "it went while the pointer was on it")
        fade.hovering = false
        try await waiting.value
        XCTAssertTrue(done)
    }

    private func makeNotebook() throws -> Notebook {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil)
    }

    /// While Python is asked, the popover says so, and not that there is no kernel.
    func testVariablesSayTheyAreLoading() async throws {
        let notebook = try makeNotebook()
        try await host(VariablesView(notebook: notebook, load: {
            try? await Task.sleep(for: .seconds(30))
            return nil
        }))
        XCTAssertNil(node("No Kernel"), "said there is no kernel while asking")
        XCTAssertNotNil(node("Loading Variables"))

        try await host(VariablesView(notebook: notebook, load: { nil }))
        XCTAssertNotNil(node("No Kernel"))
    }

    /// The rows are a list the arrow keys move through.
    func testVariableRowsAreAList() async throws {
        let notebook = try makeNotebook()
        let variables = [Variable(name: "x", type: "int", size: "", value: "1"), Variable(name: "y", type: "str", size: "", value: "'a'")]
        try await host(VariablesView(notebook: notebook, load: { variables }))
        let lists = elements.filter { ["AXTable", "AXOutline", "AXList"].contains($0.role) }
        XCTAssertTrue(lists.contains { $0.all.contains { $0.label == "x, int" } }, "\(elements.map { "\($0.role ?? "") \($0.label)" })")
    }

    /// The lists keep AppKit's keys but not its grey or system-blue selection: the rows draw the app's accent.
    func testListsDrawTheAppsSelection() async throws {
        func tables() -> [NSTableView] {
            func find(_ view: NSView) -> [NSTableView] { ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(find) }
            return find(window.contentView!)
        }
        let notebook = try makeNotebook()
        let variables = [Variable(name: "x", type: "int", size: "", value: "1"), Variable(name: "y", type: "str", size: "", value: "'a'")]
        try await host(VariablesView(notebook: notebook, load: { variables }))
        try await settle()
        XCTAssertFalse(tables().isEmpty)
        XCTAssertTrue(tables().allSatisfy { $0.selectionHighlightStyle == .none }, "Variables")

        notebook.setSource("# Intro", of: notebook.cells[0])
        notebook.setHeading(1, of: notebook.cells[0])
        try await host(OutlineView(notebook: notebook) {})
        try await settle()
        XCTAssertFalse(tables().isEmpty)
        XCTAssertTrue(tables().allSatisfy { $0.selectionHighlightStyle == .none }, "Outline")

        // The debugger's call stack, which always has a frame selected.
        let frames = [Debugger.Frame(id: 1, name: "area", line: 2, cell: nil, file: "/a/shapes.py"),
                      Debugger.Frame(id: 2, name: "<module>", line: 9, cell: nil, file: "/a/main.py")]
        notebook.debugger.stopped = Debugger.Stop(thread: 1, frames: frames)
        notebook.debugger.frame = frames[0]
        try await host(DebugPanel(notebook: notebook))
        try await settle()
        let stack = tables().filter { $0.selectedRow >= 0 }
        XCTAssertFalse(stack.isEmpty)
        XCTAssertTrue(stack.allSatisfy { $0.selectionHighlightStyle == .none }, "Call stack")
    }

    /// The filter is a search field to VoiceOver, not a plain text field.
    func testVariablesFilterIsASearchField() async throws {
        let notebook = try makeNotebook()
        let variables = (0..<8).map { Variable(name: "v\($0)", type: "int", size: "", value: "\($0)") }
        try await host(VariablesView(notebook: notebook, load: { variables }))
        let subroles = elements.compactMap { ($0.object.accessibilitySubrole?())?.rawValue }
        XCTAssertTrue(subroles.contains("AXSearchField"), "\(elements.map { "\($0.role ?? "") \($0.label)" })")
    }

    /// The headings too, so that the arrow keys and Return go to one, as in the Variables.
    func testOutlineHeadingsAreAList() async throws {
        let notebook = try makeNotebook()
        notebook.setSource("# Intro", of: notebook.cells[0])
        notebook.setHeading(1, of: notebook.cells[0])
        try await host(OutlineView(notebook: notebook) {})
        XCTAssertFalse(notebook.outline.isEmpty)
        let lists = elements.filter { ["AXTable", "AXOutline", "AXList"].contains($0.role) }
        XCTAssertTrue(lists.contains { $0.all.contains { $0.label.hasPrefix("Intro") } }, "\(elements.map { "\($0.role ?? "") \($0.label)" })")
    }

    private func hostNotebook(_ notebook: Notebook) async throws {
        let defaults = UserDefaults(suiteName: "pytoplasm-" + UUID().uuidString)!
        try await host(NotebookView(notebook: notebook, zoom: Zoom(defaults: defaults)).defaultAppStorage(defaults), width: 1000, height: 700)
        try await settle()
    }

    /// The fold button of a heading is there for VoiceOver also when the pointer is not over it.
    func testFoldButtonIsThereWithoutThePointer() async throws {
        let notebook = try makeNotebook()
        notebook.setHeading(1, of: notebook.cells[0])
        notebook.insert(at: 1, source: "x = 1")
        try await hostNotebook(notebook)
        let fold = try XCTUnwrap(node("Fold section"))
        XCTAssertEqual(fold.role, "AXButton")
    }

    /// A cell says what it is, where, whether it is selected, how it ran, and what can be done to it.
    func testCellsSayWhatTheyAre() async throws {
        let notebook = try makeNotebook()
        notebook.setSource("print(1)", of: notebook.cells[0])
        notebook.insert(at: 1, source: "# Results")
        notebook.setKind(.markdown, of: notebook.cells[1])
        notebook.selection = notebook.cells[0].id
        try await hostNotebook(notebook)
        let cells = elements.filter { $0.label.contains("cell") && $0.label.first?.isNumber == false }
        let first = try XCTUnwrap(cells.first { $0.label.hasPrefix("Code cell 1") }, "\(cells.map(\.label))")
        XCTAssertTrue(first.selected, "the selected cell is said to be selected")
        XCTAssertEqual(first.label, "Code cell 1, Not run")
        XCTAssertTrue(first.actions.contains("Run Cell"), "\(first.actions)")
        XCTAssertTrue(first.actions.contains("Edit Cell"))
        let second = try XCTUnwrap(cells.first { $0.label.hasPrefix("Markdown cell 2") }, "\(cells.map(\.label))")
        XCTAssertFalse(second.selected)
        // The editor says whose text it is.
        XCTAssertNotNil(elements.first { $0.label == "Code of cell 1" })
    }

    /// An error is said to be one, and not only tinted red.
    func testErrorOutputIsLabeled() async throws {
        let error = CellOutput(.dict(["output_type": .string("error"), "ename": .string("NameError"), "evalue": .string("x"),
                                      "traceback": .array([.string("NameError: name 'x' is not defined")])]))
        let printed = CellOutput(.dict(["output_type": .string("stream"), "name": .string("stderr"), "text": .string("warning\n")]))
        let plain = CellOutput(.dict(["output_type": .string("stream"), "name": .string("stdout"), "text": .string("fine\n")]))
        let finder = NotebookFinder()
        try await host(VStack {
            ForEach([error, printed, plain]) { OutputView(item: $0, click: {}, place: FindPlace(cell: UUID()), finder: finder) }
        })
        let errors = elements.filter { $0.label == "Error output" }
        XCTAssertEqual(errors.count, 2, "the traceback and stderr")
        for group in errors { XCTAssertTrue(group.all.contains { $0.label == "Output" }, "the text is inside it") }
    }

    /// Match Case is a toggle that says whether it is on, not a button.
    func testMatchCaseIsAToggle() async throws {
        try await host(FindBar(finder: NotebookFinder()))
        let toggle = try XCTUnwrap(node("Match Case"), "\(elements.map { "\($0.role ?? "") \($0.label)" })")
        XCTAssertTrue(["AXCheckBox", "AXToggle"].contains(toggle.role), toggle.role ?? "")
    }

    /// The frames of the call stack are a list with the shown one selected, not a column of buttons.
    func testDebuggerFramesAreASelectableList() async throws {
        let notebook = try makeNotebook()
        let frames = [Debugger.Frame(id: 1, name: "area", line: 2, cell: nil, file: "/a/shapes.py"),
                      Debugger.Frame(id: 2, name: "<module>", line: 9, cell: nil, file: "/a/main.py")]
        notebook.debugger.stopped = Debugger.Stop(thread: 1, frames: frames)
        notebook.debugger.frame = frames[0]
        try await host(DebugPanel(notebook: notebook))
        // Text says what it is in its value, other elements in their label. Not the value of every element: some throw.
        let rows = elements.filter { row in row.role == "AXRow" && row.all.contains { $0.label.hasPrefix("area") || $0.label.isEmpty && $0.role == "AXStaticText" && $0.value.hasPrefix("area") } }
        XCTAssertTrue(rows.contains { $0.selected }, "\(elements.map { "\($0.role ?? "") \($0.label) \($0.selected)" })")
    }

    /// The controls in the toolbar are buttons VoiceOver can press, with no blank element beside them.
    func testRunBarControlsAreButtons() async throws {
        let notebook = try makeNotebook()
        try await host(RunBar(notebook: notebook))
        for name in ["Run", "Run All", "Move Up", "Move Down", "Delete Cell"] {
            XCTAssertEqual(node(name)?.role, "AXButton", "\(name): \(elements.map { "\($0.role ?? "") \($0.label)" })")
        }
        XCTAssertFalse(elements.contains { $0.role == "AXStaticText" && $0.value.trimmingCharacters(in: .whitespaces).isEmpty && $0.label.isEmpty })
    }

    /// A notice grows with the text size chosen for the whole Mac, as the page does.
    func testNoticeFollowsTheMacTextSize() async throws {
        let before = SystemText.shared.scale
        defer { SystemText.shared.scale = before }
        func height(_ scale: CGFloat) async throws -> CGFloat {
            SystemText.shared.scale = scale
            let view = NSHostingView(rootView: NoticeBar(kind: .problem, text: "Could not save.") {}.fixedSize())
            view.layoutSubtreeIfNeeded()
            return view.fittingSize.height
        }
        let small = try await height(1), large = try await height(1.6)
        // The text grows by 1.6, its padding not.
        XCTAssertGreaterThan(large, small * 1.2)
    }

    /// The find field's text follows the Mac's text size while the bar is open, as the bar around it does.
    func testFindFieldFollowsTheMacTextSize() async throws {
        let before = SystemText.shared.scale
        defer { SystemText.shared.scale = before }
        SystemText.shared.scale = 1
        try await host(FindBar(finder: NotebookFinder()))
        func fields(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
        }
        let field = try XCTUnwrap(fields(window.contentView!).first { $0.placeholderString == "Find in Notebook" })
        XCTAssertEqual(field.font?.pointSize, 13)
        SystemText.shared.scale = 1.5
        try await settle()
        XCTAssertEqual(field.font?.pointSize, 19.5)
    }

    /// Under Reduce Motion, what slides in fades instead, and scrolling jumps.
    func testReduceMotionFadesAndJumps() {
        XCTAssertTrue(Motion(reduced: false).slides)
        XCTAssertNotNil(Motion(reduced: false).scroll)
        XCTAssertFalse(Motion(reduced: true).slides)
        XCTAssertNil(Motion(reduced: true).scroll)
    }

    /// Percent is written as the language writes it, not always with a space.
    func testZoomPercentFollowsTheLanguage() {
        XCTAssertEqual(Zoom.label(1.25, locale: Locale(identifier: "en_US")), "125%")
        XCTAssertEqual(Zoom.label(0.5, locale: Locale(identifier: "en_US")), "50%")    }
}
