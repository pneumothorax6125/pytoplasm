import NotebookKit
import ShellCore
import SwiftUI

struct NotebookView: View {
    @Bindable var notebook: Notebook
    @State private var position = ScrollPosition()
    @State private var offset = Offset()
    /// How many cells have their views.
    @State private var built = 24
    @AppStorage("PageView") private var pageView = false
    @AppStorage(TutorAsk.key) private var showsTutor = false
    @State private var edge = PageEdge()
    @State private var kernelSpecs: [JupyterServer.KernelSpec] = []
    @State private var showsVariables = false
    @State private var showsOutline = false
    /// The notice about held-back scripts was closed. File > Trust Notebook still does it.
    @State private var hidesTrust = false
    /// How much of the page's bottom the debugger is over.
    @State private var debugHeight: CGFloat = 0
    /// The cell VoiceOver is on. It follows the selection, and the selection follows it.
    @AccessibilityFocusState private var voiceOver: Cell.ID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let zoom: Zoom

    private var motion: Motion { Motion(reduced: reduceMotion) }

    /// Where the page is scrolled to. A class, so that scrolling does not update the view.
    private final class Offset { var point = CGPoint.zero }

    /// The notebook's own zoom, and the text size chosen for the whole Mac.
    private var scale: CGFloat { zoom.value * SystemText.shared.scale }
    private var margin: CGFloat { pageView ? 24 : 0 }

    /// In Page View the sheet itself grows and shrinks. Otherwise the text reflows to the window.
    private func pageWidth(_ viewport: CGSize) -> CGFloat {
        pageView ? max(200, min(980, viewport.width - margin * 2)) * scale : min(980 * scale, max(200, viewport.width))
    }

    /// Zooms around the middle of what is on screen.
    private func keepCenter(_ ratio: CGFloat, _ viewport: CGSize) {
        let pageWidth = pageWidth(viewport)
        func moved(_ start: CGFloat, _ length: CGFloat) -> CGFloat { max(0, (start + length / 2) * ratio - length / 2) }
        let y = offset.point.y <= 1 ? 0 : moved(offset.point.y, viewport.height)
        let x = pageWidth + margin * 2 > viewport.width
            ? min(moved(offset.point.x, viewport.width), pageWidth + margin * 2 - viewport.width) : 0
        position.scrollTo(point: CGPoint(x: x, y: y))
    }

    var body: some View {
        // The size comes from the container, never from the scroll view. The page can widen the scroll view,
        // so measuring that would make layout repeat until AppKit stops the app.
        GeometryReader { container in page(container.size) }
        .background { PageEdge.Place(edge: edge) }
        .overlay(alignment: .topTrailing) {
            if notebook.finder.isOpen {
                FindBar(finder: notebook.finder).padding(.top, 10).padding(.trailing, 20)
                    .transition(motion.slide(from: .top))
            }
        }
        .animation(.snappy(duration: 0.2), value: notebook.finder.isOpen)
        .overlay(alignment: .bottom) {
            if notebook.debugger.isOn {
                DebugPanel(notebook: notebook)
                    // The page ends above it, so that its last cells can be scrolled into view.
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { debugHeight = $0 + 24 }
                    .padding(.horizontal, 20).padding(.bottom, 16)
                    .transition(motion.slide(from: .bottom))
                    .onDisappear { debugHeight = 0 }
            }
        }
        .animation(.snappy(duration: 0.2), value: notebook.debugger.isOn)
        .overlay(alignment: .top) { notices.padding(.top, 10) }
        .animation(.snappy(duration: 0.2), value: notebook.problem)
        .animation(.snappy(duration: 0.2), value: notebook.undoNotice)
        .animation(.snappy(duration: 0.2), value: notebook.blocksScripts && !hidesTrust)
        .background(pageView ? Theme.desk : Theme.page)
        // Keys reach the notebook without it holding the focus, which it would take from other fields.
        .background { KeyCatcher(notebook: notebook, zoom: zoom) }
        // The system's own column: it takes its room from the page, and is dragged wider at its edge.
        .inspector(isPresented: $showsTutor) {
            TutorPanel(notebook: notebook).inspectorColumnWidth(min: 280, ideal: 360, max: 720)
        }
        // The menus act on the notebook of the window in front.
        .focusedSceneValue(\.shownNotebook, notebook)
        .navigationTitle(notebook.name)
        .navigationSubtitle(subtitle)
        .navigationDocument(notebook.url)
        .toolbar {
            // One item, so it stays whole. It brings its own glass.
            ToolbarItem(placement: .principal) { RunBar(notebook: notebook) }
                .sharedBackgroundVisibility(.hidden)
                .visibilityPriority(.high)
            ToolbarItem {
                let on = notebook.debugger.isOn
                Button { Task { await notebook.setDebugging(!on) } } label: {
                    Label("Debugger", systemImage: on ? "ant.fill" : "ant")
                        .foregroundStyle(on ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary))
                }
                .help(on ? "Turn the debugger off" : "Turn the debugger on")
            }
            ToolbarSpacer(.fixed)
            ToolbarItem {
                MenuButton(title: kernelTitle, logo: AnyView(PythonLogo()), dot: KernelState(notebook.status).color,
                           help: "Kernel: \(KernelState(notebook.status).text)", items: kernelItems)
                    .task { kernelSpecs = await notebook.kernelSpecs() }
            }
            // Beside the name, as it is the notebook's contents.
            ToolbarItem(placement: .navigation) {
                Button("Outline", systemImage: "list.bullet.indent") { showsOutline.toggle() }
                    .help("Show the notebook's headings")
                    .popover(isPresented: $showsOutline, arrowEdge: .bottom) {
                        OutlineView(notebook: notebook) { showsOutline = false }
                    }
            }
            // Spacers between them, so each has its own glass.
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Button("Variables", systemImage: "equal") { showsVariables.toggle() }
                    .help("Show the notebook's variables")
                    .popover(isPresented: $showsVariables, arrowEdge: .bottom) { VariablesView(notebook: notebook) }
            }
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Button { showsTutor.toggle() } label: {
                    Label {
                        Text("Tutor")
                    } icon: {
                        // Twice as wide as high: in a square as the other symbols, so that its glass is a circle and not a capsule.
                        // Drawn at a font size, not resized, so its lines keep the weight of the other symbols.
                        Image(systemName: "eyeglasses").font(.system(size: 13, weight: .medium)).frame(width: 20, height: 20)
                    }
                }
                    .help(showsTutor ? "Hide the tutor" : "Show the tutor")
            }
        }
        .alert("\(notebook.name) changed on disk", isPresented: $notebook.conflict) {
            Button("Keep My Version") { notebook.save(overwrite: true) }
            Button("Use Version on Disk", role: .destructive) { notebook.reload() }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Another program saved this notebook while you had unsaved changes here.")
        }
        .alert("Clear the tutor history of “\(notebook.name)”?", isPresented: $notebook.asksToClearTutor) {
            Button("Clear History", role: .destructive) { notebook.clearTutorHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All questions and answers in this notebook are deleted. This cannot be undone.")
        }
    }

    /// What went wrong, and what can be taken back. Not alerts: the notebook stays usable below them.
    private var notices: some View {
        VStack(spacing: 8) {
            if notebook.blocksScripts, !hidesTrust {
                NoticeBar(kind: .problem, text: "Output saved in this notebook has scripts. They are not run, as the notebook may be someone else’s.",
                          actionTitle: "Trust Notebook", action: { notebook.trust() }) { hidesTrust = true }
                    .transition(motion.slide(from: .top))
            }
            if let problem = notebook.problem {
                // When Python stopped, starting it again is one click away.
                NoticeBar(kind: .problem, text: problem, actionTitle: notebook.problemOffersRestart ? "Restart" : nil,
                          action: { notebook.restartAfterProblem() }) { notebook.problem = nil }
                    .transition(motion.slide(from: .top))
            }
            if let notice = notebook.undoNotice {
                NoticeBar(kind: .done, text: notice, actionTitle: "Undo", action: { notebook.undo() }, fadesAfter: 7) { notebook.undoNotice = nil }
                    .transition(motion.slide(from: .top))
            }
        }
    }

    private func page(_ viewport: CGSize) -> some View {
        let pageWidth = pageWidth(viewport)
        return ScrollViewReader { scroll in
            ScrollView(pageWidth + margin * 2 > viewport.width ? [.horizontal, .vertical] : .vertical) {
                // Not lazy: editors must keep their undo history and focus while off screen.
                VStack(spacing: 6 * scale) {
                    // Counted once here, and not by each cell.
                    let numbers = Dictionary(uniqueKeysWithValues: notebook.cells.enumerated().map { ($1.id, $0 + 1) })
                    ForEach(notebook.visibleCells.prefix(built)) { cell in
                        CellView(notebook: notebook, cell: cell, number: numbers[cell.id] ?? 0, voiceOver: $voiceOver).id(cell.id)
                    }
                    if notebook.cells.isEmpty {
                        Button { notebook.insert(below: true) } label: {
                            Label("Add Cell", systemImage: "plus").font(.system(size: 13, weight: .medium))
                                .padding(.horizontal, 14).frame(height: 34).contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .padding(.top, 20 * scale)
                    }
                }
                .task {
                    // What is on screen comes first, the rest right after it.
                    // In one step: views added in many stay slower to lay out.
                    try? await Task.sleep(for: .milliseconds(16))
                    if !Task.isCancelled { built = .max }
                }
                .padding(.horizontal, 20 * scale).padding(.vertical, (pageView ? 24 : 16) * scale)
                .frame(width: pageWidth)
                .frame(minHeight: pageView ? max(0, viewport.height - margin * 2) : nil, alignment: .top)
                .background { sheet }
                .padding(margin)
                .frame(minWidth: viewport.width)
                // Room to scroll the last cell up from the bottom edge, where it is easier to work in.
                .padding(.bottom, debugHeight + (notebook.cells.isEmpty ? 0 : (viewport.height * 0.4).rounded()))
                .background { PageGuard(fits: pageWidth + margin * 2 <= viewport.width, edge: edge) }
            }
            // Not .hidden, which still shows them with a mouse.
            .scrollIndicators(.never)
            .environment(\.zoom, scale)
            .environment(\.restingZoom, zoom.stop * SystemText.shared.scale)
            .environment(\.runsSavedScripts, notebook.trusted)
            .environment(\.widgets, notebook.widgets)
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGPoint.self) {
                CGPoint(x: $0.contentOffset.x + $0.contentInsets.leading, y: $0.contentOffset.y + $0.contentInsets.top)
            } action: {
                offset.point = $1
            }
            .onChange(of: zoom.value) { old, new in keepCenter(new / old, viewport) }
            // The system's progressive blur where cells pass under the toolbar.
            .scrollEdgeEffectStyle(.soft, for: .top)
            .modifier(ScrollToSelection(notebook: notebook, scroll: scroll))
            .onChange(of: notebook.selection) { _, id in if voiceOver != id { voiceOver = id } }
            .onChange(of: voiceOver) { _, id in
                if let id, id != notebook.selection, notebook.editing == nil { notebook.selection = id }
            }
        }
    }

    /// Apart, so that selecting a cell does not update the whole page.
    private struct ScrollToSelection: ViewModifier {
        let notebook: Notebook
        let scroll: ScrollViewProxy
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func body(content: Content) -> some View {
            content.onChange(of: notebook.selection) { _, id in
                // Find scrolls to the match itself, not to the top of its cell.
                if let id, id != notebook.finder.current?.place.cell { withAnimation(Motion(reduced: reduceMotion).scroll) { scroll.scrollTo(id) } }
            }
        }
    }

    /// The paper in Page View.
    @ViewBuilder private var sheet: some View {
        if pageView {
            RoundedRectangle(cornerRadius: 4)
                .fill(Theme.page)
                .shadow(color: .black.opacity(0.16), radius: 8, y: 2)
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line) }
        }
    }

    private var subtitle: String {
        let state = KernelState(notebook.status)
        switch state {
        case .stopped: return notebook.dirty ? "Edited" : ""
        case .ready: return notebook.dirty ? "Ready, Edited" : "Ready"
        default: return state.text
        }
    }

    /// The kernel's own name, such as "Python 3".
    private var kernelTitle: String {
        kernelSpecs.first { $0.name == notebook.kernelName }?.displayName ?? "Kernel"
    }

    private func kernelItems() -> [NSMenuItem] {
        let change = NSMenuItem(title: "Change Kernel", action: nil, keyEquivalent: "")
        let kernels = NSMenu()
        kernels.autoenablesItems = false
        for spec in kernelSpecs {
            kernels.addItem(ChoiceItem(spec.displayName, on: notebook.kernelName == spec.name) { notebook.change(kernel: spec) })
        }
        if kernelSpecs.isEmpty { kernels.addItem(ChoiceItem("No other kernels found", enabled: false) {}) }
        change.submenu = kernels
        let debugging = notebook.debugger.isOn
        return [
            ChoiceItem("Restart") { notebook.restart() },
            ChoiceItem("Restart and Run All") { notebook.restart(thenRunAll: true) },
            ChoiceItem("Interrupt", enabled: notebook.isBusy) { notebook.interrupt() },
            ChoiceItem("Shut Down", enabled: notebook.hasKernel) { notebook.shutDown() },
            .separator(),
            ChoiceItem("Debugger", on: debugging) { Task { await notebook.setDebugging(!debugging) } },
            .separator(),
            change,
            .separator(),
            ChoiceItem("Clear All Outputs") { notebook.clearOutputs(all: true) },
        ]
    }
}

/// What Python is doing for a notebook, as the toolbar and the title show it.
enum KernelState {
    case stopped, starting, ready, running, gone

    /// From Jupyter's own word for it.
    init(_ status: String) {
        switch status {
        case "not started": self = .stopped
        case "idle": self = .ready
        case "busy": self = .running
        case "dead", "disconnected": self = .gone
        default: self = .starting
        }
    }

    var text: String {
        switch self {
        case .stopped: "Not Running"
        case .starting: "Starting"
        case .ready: "Ready"
        case .running: "Running"
        case .gone: "Stopped"
        }
    }

    @MainActor var color: Color {
        switch self {
        case .stopped: Color.secondary.opacity(0.5)
        case .starting: .yellow
        case .ready: .green
        case .running: Theme.accent
        case .gone: .red
        }
    }
}

/// The logos of the libraries the notebook imports. A new one comes after the others, so none moves.
private struct ImportedLibraries: View {
    let notebook: Notebook
    @State private var shown: [Library] = []
    @State private var scanner = ImportScanner()

    private var imported: [Library] {
        scanner.libraries(in: notebook.cells.filter { $0.kind == .code }.map { ($0.id, $0.source) })
    }

    var body: some View {
        LibraryLogos(libraries: shown)
            .onChange(of: imported, initial: true) { _, now in shown = Library.arrange(shown, now: now) }
    }
}

/// The glass controls in the middle of the window toolbar, after the logos of the imported libraries.
struct RunBar: View {
    let notebook: Notebook

    var body: some View {
        ZStack {
            // The first help in a toolbar item becomes the tooltip of the whole item, over every button in it.
            Text(verbatim: " ").help("").accessibilityHidden(true)
            controls
        }
        // Left of Run, as the system's title has no room beside it. Laid over, growing to the left,
        // so that the controls stay where they are however many there are.
        .overlay(alignment: .leading) {
            ImportedLibraries(notebook: notebook)
                .fixedSize()
                .alignmentGuide(.leading) { $0.width + 16 }
        }
    }

    private var controls: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button { notebook.runSelected(advance: true) } label: {
                    Label("Run", systemImage: "play.fill").labelStyle(.titleAndIcon).padding(.horizontal, 4)
                }
                .buttonStyle(.glassProminent)
                .help("Run the cell and select the next (Shift-Return)")

                HStack(spacing: 2) {
                    icon("Stop", "stop.fill", enabled: notebook.isBusy) { notebook.interrupt() }
                    icon("Run All", "forward.fill") { notebook.runAll() }
                    if notebook.isBusy { icon("Show the Running Cell", "scope") { notebook.showRunning() } }
                    Divider().frame(height: 16)
                    icon("Move Up", "arrow.up") { notebook.moveSelected(by: -1) }
                    icon("Move Down", "arrow.down") { notebook.moveSelected(by: 1) }
                    // Clear All Outputs is in the menus, away from Delete.
                    icon("Clear Output", "eraser", enabled: notebook.selectedCells.contains { !$0.items.isEmpty }) { notebook.clearOutputs(all: false) }
                    icon(notebook.marked.count > 1 ? "Delete Cells" : "Delete Cell", "trash") { notebook.deleteSelected() }
                }
                .padding(.horizontal, 6).padding(.vertical, 3)
                .glassEffect(.regular.interactive(), in: .capsule)

                CellTypeButton(notebook: notebook)
            }
            .controlSize(.large)
            .fixedSize()
        }
    }

    private func icon(_ title: String, _ symbol: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        RunBarIcon(title: title, symbol: symbol, enabled: enabled, action: action)
    }
}

/// A symbol in the run bar: clear at rest, a circle under the pointer, so that each shows it is its own button.
private struct RunBarIcon: View {
    let title: String
    let symbol: String
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            // The toolbar would otherwise draw these white.
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.accent.opacity(enabled ? 1 : 0.35))
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(hovering && enabled ? 0.08 : 0), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// A + in a circle of glass that adds a cell below.
private struct AddCellButton: View {
    static let size: CGFloat = 28
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.primary)
                .frame(width: Self.size, height: Self.size).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .help("Insert a cell below")
        .accessibilityLabel("Insert a cell below")
    }
}

/// Shows the cell type by name.
private struct CellTypeButton: View {
    let notebook: Notebook

    private var name: String { notebook.selectedCell?.kind.rawValue.capitalized ?? "Cell" }

    var body: some View {
        MenuButton(title: name, help: "Cell type") {
            Cell.Kind.allCases.map { kind in
                ChoiceItem(kind.rawValue.capitalized, on: notebook.selectedCell?.kind == kind, enabled: notebook.selectedCell != nil) {
                    notebook.setKindOfSelected(kind)
                }
            }
        }
    }
}

/// A symbol, a title and an arrow, in glass, that opens a menu.
/// Not a SwiftUI Menu: in the toolbar that shows only its symbol and arrow.
struct MenuButton: View {
    let title: String
    var symbol: String?
    /// In place of a symbol, such as the language's logo.
    var logo: AnyView?
    /// A small light before the title, such as the kernel's state.
    var dot: Color?
    let help: String
    /// Made when the menu opens, so that ticks are current.
    let items: () -> [NSMenuItem]
    @State private var anchor = NSView()

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                if let logo { logo }
                if let symbol { Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.primary) }
                if let dot { Circle().fill(dot).frame(width: 7, height: 7).accessibilityHidden(true) }
                Text(verbatim: title).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.primary).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
            }
            .fixedSize()
            .padding(.horizontal, 14)
            .frame(height: 34)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .background { Anchor(view: anchor) }
        .glassEffect(.regular.interactive(), in: .capsule)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityValue(title)
    }

    private func open() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        items().forEach(menu.addItem)
        let below = anchor.isFlipped ? anchor.bounds.maxY + 6 : -6
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: below), in: anchor)
    }

    private struct Anchor: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}

final class ChoiceItem: NSMenuItem {
    private let choose: () -> Void

    init(_ title: String, on: Bool = false, enabled: Bool = true, choose: @escaping () -> Void) {
        self.choose = choose
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        state = on ? .on : .off
        isEnabled = enabled
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() { choose() }
}

private struct CellView: View {
    let notebook: Notebook
    let cell: Cell
    /// Its place in the notebook, from 1, as VoiceOver says it.
    let number: Int
    var voiceOver: AccessibilityFocusState<Cell.ID?>.Binding
    @State private var hovering = false
    /// The add button reaches below the cell, where the cell's own hover ends.
    @State private var hoveringAdd = false
    @Environment(\.zoom) private var zoom
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(CodeAid.lineNumbers.rawValue) private var lineNumbers = false
    @AppStorage(CodeAid.errors.rawValue) private var marksErrors = false

    /// Where a dragged cell would go: above this one, or below.
    @State private var dropAbove: Bool?
    @State private var height = CellHeight()

    private var selected: Bool { cell.isSelected || cell.isMarked }
    private var editing: Bool { cell.isEditing }
    private var showsMarkdown: Bool { cell.kind == .markdown && cell.rendered && !editing }

    var body: some View {
        HStack(alignment: .top, spacing: 8 * zoom) {
            VStack(alignment: .trailing, spacing: 6 * zoom) {
                CellGutter(cell: cell, hovering: hovering) { notebook.run([cell]) }
                if cell.heading != nil {
                    // Seen with the pointer over the cell, but always there for VoiceOver.
                    let shown = hovering || cell.isCollapsed
                    Button { notebook.toggleCollapsed(cell) } label: {
                        Image(systemName: cell.isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 10 * zoom, weight: .semibold))
                            // Not opacity, which takes it from VoiceOver too.
                            .foregroundStyle(shown ? AnyShapeStyle(.secondary) : AnyShapeStyle(.clear))
                            .frame(width: 20 * zoom, height: 18 * zoom).contentShape(.rect)
                    }
                    .buttonStyle(.borderless)
                    .allowsHitTesting(shown)
                    .help(cell.isCollapsed ? "Show the cells under this heading" : "Fold the cells under this heading away")
                    .accessibilityLabel(cell.isCollapsed ? "Show section" : "Fold section")
                }
            }
            .padding(.top, 10 * zoom)
            // The column beside the cell is its handle. Text in the cell is still selected by dragging.
            .contentShape(.rect)
            .onDrag { CellDrag.provider(cell) } preview: {
                Text(CellDrag.count(cell, in: notebook) > 1 ? "\(CellDrag.count(cell, in: notebook)) cells" : "1 cell")
                    .font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Theme.fill, in: .capsule)
            }
            VStack(alignment: .leading, spacing: 8 * zoom) {
                if showsMarkdown { markdown } else { editor }
                if cell.kind == .code { results }
                if cell.isCollapsed, cell.heading != nil {
                    let count = notebook.hiddenCount(under: cell)
                    Button { notebook.toggleCollapsed(cell) } label: {
                        Label(count == 1 ? "1 cell folded away" : "\(count) cells folded away", systemImage: "ellipsis")
                            .font(.system(size: 12 * zoom)).foregroundStyle(.secondary)
                            .padding(.horizontal, 8 * zoom).padding(.vertical, 3 * zoom)
                            .background(Theme.fill, in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .help("Show them")
                }
            }
        }
        .padding(8 * zoom)
        .background(background, in: .rect(cornerRadius: Theme.Radius.card * zoom))
        .background { if cell.isSelected { SelectedCellMark() } }
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card * zoom)
                .strokeBorder(Theme.accent.opacity(selected && !editing ? strength.selectedBorder : 0))
        }
        .contentShape(.rect)
        .onTapGesture(perform: select)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height.value = $0 }
        .onDrop(of: [CellDrag.type], delegate: CellDrop(notebook: notebook, cell: cell, height: height, above: $dropAbove))
        .overlay(alignment: dropAbove == true ? .top : .bottom) {
            if dropAbove != nil {
                Capsule().fill(Theme.accent).frame(height: 3).offset(y: dropAbove == true ? -4.5 * zoom : 4.5 * zoom)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            // In the middle of the bottom edge, half below it, so that it is between this cell and the next.
            if (hovering || hoveringAdd), dropAbove == nil {
                AddCellButton { insertBelow() }
                    .onHover { hoveringAdd = $0 }
                    .offset(y: AddCellButton.size / 2)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.12), value: hoveringAdd)
        // Above the next cell, which the button reaches into.
        .zIndex(hovering || hoveringAdd ? 1 : 0)
        .animation(.easeOut(duration: 0.12), value: selected)
        .contextMenu {
            let several = cell.isMarked && notebook.marked.count > 1
            Button("Ask Tutor…", systemImage: "eyeglasses") {
                notebook.selection = cell.id
                TutorAsk.openCell(notebook, cell)
            }
            Divider()
            Button(several ? "Run Cells" : "Run Cell") { act { notebook.run(notebook.selectedCells) } }
            Button("Run All Above") { act { notebook.runAbove() } }
            Button("Run Cell and All Below") { act { notebook.runBelow() } }
            Divider()
            Button("Cut") { act { notebook.cutSelected() } }
            Button("Copy") { act { notebook.copySelected() } }
            Button("Paste Below") { act { notebook.paste(below: true) } }.disabled(!notebook.canPaste)
            Button("Duplicate") { act { notebook.duplicateSelected() } }
            Divider()
            Button("Insert Cell Above") { act { notebook.insert(below: false) } }
            Button("Insert Cell Below") { act { notebook.insert(below: true) } }
            Menu("Change To") {
                ForEach(Cell.Kind.allCases, id: \.self) { kind in
                    Button(kind.rawValue.capitalized) { act { notebook.setKindOfSelected(kind) } }
                }
            }
            Button(several ? "Merge Cells" : "Merge with Cell Below") { act { notebook.mergeSelected() } }
            if cell.heading != nil {
                Button(cell.isCollapsed ? "Show Section" : "Fold Section") { notebook.toggleCollapsed(cell) }
            }
            Divider()
            Button("Move Up") { act { notebook.moveSelected(by: -1) } }
            Button("Move Down") { act { notebook.moveSelected(by: 1) } }
            Divider()
            Button("Clear Output") { act { notebook.clearOutputs(all: false) } }
            Button(several ? "Delete Cells" : "Delete Cell", role: .destructive) { act { notebook.deleteSelected() } }
        }
        .accessibilityElement(children: .contain)
        // The state is in the label, as a group of views has no value that VoiceOver reads.
        .accessibilityLabel([accessibilityName, accessibilityState].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityActions {
            // What the gutter, the menu and the keys do, for VoiceOver.
            if cell.kind == .code { Button("Run Cell") { notebook.run([cell]) } }
            Button("Edit Cell") { notebook.edit(cell) }
            if cell.heading != nil {
                Button(cell.isCollapsed ? "Show Section" : "Fold Section") { notebook.toggleCollapsed(cell) }
            }
            Button("Move Up") { act { notebook.moveSelected(by: -1) } }
            Button("Move Down") { act { notebook.moveSelected(by: 1) } }
            Button("Delete Cell") { act { notebook.deleteSelected() } }
        }
        .accessibilityFocused(voiceOver, equals: cell.id)
    }

    /// Such as "Markdown cell 3, Results".
    private var accessibilityName: String {
        let name = "\(cell.kind.rawValue.capitalized) cell \(number)"
        return cell.heading != nil ? "\(name), \(cell.headingTitle)" : name
    }

    /// How it ran, and what is folded under it.
    private var accessibilityState: String {
        var parts: [String] = []
        if cell.kind == .code {
            switch cell.run {
            case .running: parts.append("Running")
            case .queued: parts.append("Waiting to run")
            case .none: parts.append(cell.executionCount.map { "Ran as number \($0)" } ?? "Not run")
            }
            if let stale = CellGutter.Stale(cell) { parts.append(stale.name) }
        }
        if cell.isCollapsed, cell.heading != nil {
            let count = notebook.hiddenCount(under: cell)
            parts.append(count == 1 ? "1 cell folded away" : "\(count) cells folded away")
        }
        return parts.joined(separator: ", ")
    }

    private func insertBelow() {
        notebook.editing = nil
        notebook.selection = cell.id
        notebook.insert(below: true)
        hoveringAdd = false
    }

    /// For the menu of a cell: on all selected cells if this is one of them, and else on this one.
    private func act(_ change: () -> Void) {
        if !(cell.isMarked && notebook.marked.count > 1), notebook.selection != cell.id {
            notebook.editing = nil
            notebook.selection = cell.id
        }
        change()
    }

    private func select() {
        notebook.editing = nil
        // Shift-click selects every cell from the selected one to this.
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { notebook.extendSelection(to: cell) }
        else { notebook.selection = cell.id }
        // Takes the arrow keys back from the sidebar.
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    /// Stronger under Increase Contrast.
    private var strength: Theme.Strength { Theme.Strength(contrast) }

    private var background: Color {
        if selected, !editing { return Theme.accent.opacity(strength.selectedFill) }
        return hovering && !editing ? Color.primary.opacity(strength.hoverFill) : .clear
    }

    private var editor: some View {
        CodeEditor(notebook: notebook, cell: cell, source: cell.source, python: cell.kind == .code, editing: editing, zoom: zoom,
                   family: CodeFont.shared.family,
                   marks: notebook.finder.marks(in: FindPlace(cell: cell.id)),
                   breakpoints: notebook.debugger.lines(in: cell),
                   stoppedLine: notebook.debugger.stoppedLine(in: cell),
                   lineNumbers: lineNumbers, marksErrors: marksErrors, showsMagic: cell.showsMagic,
                   label: "\(cell.kind == .code ? "Code" : "Text") of cell \(number)")
            .background(Theme.fill, in: .rect(cornerRadius: Theme.Radius.well * zoom))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.well * zoom)
                    .strokeBorder(editing ? Theme.accent.opacity(0.6) : Color.primary.opacity(strength.line), lineWidth: editing ? 2 : 1)
            }
            .overlay(alignment: .topTrailing) {
                if cell.kind == .code, SQL.isSQLCell(cell.source) { sqlBadge.padding(5 * zoom) }
            }
    }

    /// Says that the cell is SQL, in place of its `%%sql` line where that says nothing more.
    private var sqlBadge: some View {
        Menu {
            if SQL.magicLine(cell.source) > 0 {
                Toggle("Show %%sql Line", isOn: Bindable(cell).showsMagic)
            }
            Button("Make Python Cell") { notebook.rewrite(cell, as: SQL.withoutMagicLine(cell.source), name: "Make Python Cell") }
        } label: {
            Label("SQL", systemImage: "cylinder.split.1x2")
                .font(.system(size: 9 * zoom, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.sql)
                .padding(.horizontal, 5 * zoom).padding(.vertical, 2 * zoom)
                .background(Theme.sql.opacity(0.1), in: .capsule)
                .contentShape(.capsule)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize()
        .help("This cell is SQL. It runs as %%sql.")
        .accessibilityLabel("SQL cell")
    }

    private var markdown: some View {
        Group {
            if cell.source.allSatisfy(\.isWhitespace) {
                Text("Empty text cell").font(.system(size: 13 * zoom)).foregroundStyle(.tertiary)
            } else {
                MarkdownView(source: cell.source, place: FindPlace(cell: cell.id), finder: notebook.finder)
                    .environment(\.markdownImages, MarkdownImages(folder: notebook.url.deletingLastPathComponent(), attachments: cell.attachments))
                    .modifier(AtRestZoom())
            }
        }
        .padding(.vertical, 6 * zoom)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .onTapGesture(count: 2) { notebook.edit(cell) }
    }

    @ViewBuilder private var results: some View {
        ForEach(cell.items) { item in
            OutputView(item: item, click: select, place: FindPlace(cell: cell.id, output: item.id), finder: notebook.finder)
                .modifier(AtRestZoom()).padding(.horizontal, 6 * zoom)
        }
        .environment(\.cell, cell.id)
        if let input = cell.input { InputField(request: input) { notebook.answer(cell, $0) } }
        if cell.run == .none, cell.failure != nil || cell.checkIsOpen { CellHelp(notebook: notebook, cell: cell) }
    }
}

/// Output and text take their sizes from the zoom the page comes to rest at, and are scaled on the way there:
/// styling all of them again at each step of a pinch was too slow. At rest they are as they would be without this.
private struct AtRestZoom: ViewModifier {
    @Environment(\.zoom) private var zoom
    @Environment(\.restingZoom) private var resting

    func body(content: Content) -> some View {
        let rest = resting ?? zoom
        // The same views whatever the scale, so that web pages and editors are kept.
        Scaled(scale: zoom / rest) {
            content.environment(\.zoom, rest).scaleEffect(zoom / rest, anchor: .topLeading)
        }
    }

    /// Lays its content out smaller by the scale, and takes the room it takes scaled.
    private struct Scaled: Layout {
        let scale: CGFloat

        private func inner(_ proposal: ProposedViewSize) -> ProposedViewSize {
            ProposedViewSize(width: proposal.width.map { $0 / scale }, height: proposal.height.map { $0 / scale })
        }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let view = subviews.first else { return .zero }
            let size = view.sizeThatFits(inner(proposal))
            return CGSize(width: size.width * scale, height: size.height * scale)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: inner(proposal))
        }
    }
}

/// The column left of a cell. Every kind of cell has it, so their content lines up.
struct CellGutter: View {
    static let width: CGFloat = 44
    let cell: Cell
    let hovering: Bool
    let run: () -> Void
    @Environment(\.zoom) private var zoom

    var body: some View {
        // The stack keeps the column there when the content is empty.
        ZStack { content }.frame(width: Self.width * zoom, alignment: .trailing)
    }

    @ViewBuilder private var content: some View {
        switch cell.run {
        case .running:
            VStack(alignment: .trailing, spacing: 2) {
                ProgressView().controlSize(.mini)
                // How long it has run, once that is worth knowing.
                if let started = cell.started {
                    TimelineView(.periodic(from: started, by: 1)) { time in
                        let seconds = time.date.timeIntervalSince(started)
                        if seconds >= 2 {
                            Text(Self.clock(seconds)).font(.system(size: 9 * zoom).monospacedDigit()).foregroundStyle(.secondary)
                                .accessibilityLabel("Running for \(Self.clock(seconds))")
                        }
                    }
                }
            }
        case .queued: Image(systemName: "clock").font(.system(size: 11 * zoom)).foregroundStyle(.secondary).help("Waiting to run")
        case .none:
            if cell.kind == .code {
                VStack(alignment: .trailing, spacing: 1) {
                    if hovering {
                        Button(action: run) {
                            Image(systemName: "play.fill").font(.system(size: 10 * zoom)).frame(width: 20 * zoom, height: 18 * zoom).contentShape(.circle)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Run this cell")
                    } else {
                        Text(cell.executionCount.map { "\($0)" } ?? "")
                            .font(Font(Theme.code(zoom * 11 / 13))).foregroundStyle(.secondary)
                        if cell.executionCount != nil, let duration = cell.duration {
                            Text(Self.time(duration))
                                .font(.system(size: 9 * zoom).monospacedDigit()).foregroundStyle(.tertiary)
                                .help(cell.started.map { "Ran \($0.formatted(date: .abbreviated, time: .standard)), for \(Self.time(duration))" } ?? "")
                        }
                    }
                    // Stays under the pointer too, which is where its explanation is read.
                    if let stale = Stale(cell) {
                        Image(systemName: stale.symbol)
                            .font(.system(size: 9 * zoom, weight: .semibold)).foregroundStyle(.orange)
                            .frame(width: 20 * zoom, height: 12 * zoom).contentShape(.rect)
                            .help(stale.help)
                            .accessibilityLabel(stale.name)
                    }
                }
            }
        }
    }

    /// Why a cell's output may not be what its code gives now: the trap of a notebook, where what Python knows
    /// depends on what was run and when, not on what the page shows.
    enum Stale {
        case edited, order

        @MainActor init?(_ cell: Cell) {
            if cell.editedSinceRun { self = .edited } else if cell.ranBeforeAbove { self = .order } else { return nil }
        }

        var symbol: String { self == .edited ? "pencil" : "arrow.up.arrow.down" }
        var name: String { self == .edited ? "Changed since it ran" : "Ran before a cell above it" }
        var help: String {
            switch self {
            case .edited: "This code was changed after it ran. Its output, and what Python remembers, are from the code as it was. Run it again to bring them up to date."
            case .order: "A cell above ran after this one. This output may be from what was there before. Run it again, or use Run > Run All Cells, to be sure."
            }
        }
    }

    /// While it runs, in whole seconds: 7s, 2m 05s, 1h 04m.
    static func clock(_ seconds: TimeInterval) -> String { seconds < 60 ? "\(Int(seconds))s" : time(seconds) }

    /// Short enough for the column: 42ms, 1.3s, 2m 05s, 1h 04m.
    static func time(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<1: "\(Int((seconds * 1000).rounded()))ms"
        case ..<60: String(format: "%.1fs", seconds)
        case ..<3600: String(format: "%dm %02ds", Int(seconds) / 60, Int(seconds) % 60)
        default: String(format: "%dh %02dm", Int(seconds) / 3600, Int(seconds) % 3600 / 60)
        }
    }
}

/// Answers Python's `input()`.
private struct InputField: View {
    let request: Cell.InputRequest
    let submit: (String) -> Void
    @State private var focused = false
    @Environment(\.zoom) private var zoom
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 8 * zoom) {
            if !request.prompt.isEmpty { Text(request.prompt) }
            AnswerField(request: request, zoom: zoom, family: CodeFont.shared.family, focused: $focused, submit: submit)
        }
        .font(Font(Theme.code(zoom)))
        .padding(.horizontal, 10 * zoom).padding(.vertical, 8 * zoom)
        .background(Theme.fill, in: .rect(cornerRadius: Theme.Radius.well))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.well)
                .strokeBorder(focused ? Theme.accent.opacity(0.6) : Color.primary.opacity(Theme.Strength(contrast).line), lineWidth: focused ? 2 : 1)
        }
        // A click beside the text must not select the cell behind it.
        .contentShape(.rect)
        .onTapGesture {}
    }
}

/// An AppKit field, so that taking the keyboard from the cell below is certain.
private struct AnswerField: NSViewRepresentable {
    let request: Cell.InputRequest
    let zoom: CGFloat
    let family: String
    @Binding var focused: Bool
    let submit: (String) -> Void

    func makeNSView(context: Context) -> NSTextField {
        // Fields that say when they take the keyboard: controlTextDidBeginEditing comes only with the first key typed.
        let report: (Bool) -> Void = { [weak coordinator = context.coordinator] has in
            DispatchQueue.main.async { coordinator?.parent.focused = has }
        }
        let field: NSTextField
        if request.password {
            let secure = FocusReportingSecureField()
            secure.focusChanged = report
            field = secure
        } else {
            let plain = FocusReportingField()
            plain.focusChanged = report
            field = plain
        }
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setAccessibilityLabel(request.prompt.isEmpty ? "Input" : request.prompt)
        // After the notebook has finished moving the focus for Run.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak field] in
            guard let field, let window = field.window else { return }
            window.makeFirstResponder(field)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.font != Theme.code(zoom) { field.font = Theme.code(zoom) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AnswerField
        init(_ parent: AnswerField) { self.parent = parent }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            parent.submit(textView.string)
            return true
        }
    }
}
