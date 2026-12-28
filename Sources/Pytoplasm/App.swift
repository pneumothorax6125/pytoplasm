import NotebookKit
import SwiftUI

final class NativeAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Appearance.apply()
        SystemText.shared.refresh()
        let library = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let support = library?.appendingPathComponent("Pytoplasm", isDirectory: true)
        // The app was called Jupy. Its versions and trusted notebooks come along.
        if let library, let support, !FileManager.default.fileExists(atPath: support.path) {
            try? FileManager.default.moveItem(at: library.appendingPathComponent("Jupy", isDirectory: true), to: support)
        }
        // Earlier versions of notebooks, for File > Revert To.
        Versions.folder = support?.appendingPathComponent("Versions", isDirectory: true)
        // The notebook files the app wrote itself, whose saved scripts may run.
        Trust.file = support?.appendingPathComponent("Trusted Notebooks.txt")
        AppState.shared.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        SystemText.shared.refresh()
        AppState.shared.becameActive()
    }

    /// Notebooks opened from the Finder, or dropped on the app's icon.
    func application(_ application: NSApplication, open urls: [URL]) { AppState.shared.take(urls, into: nil) }

    /// Closing the window keeps the kernels running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard AppState.shared.prepareToQuit() else { return .terminateCancel }
        guard let server = AppState.shared.server else { return .terminateNow }
        Task {
            await AppState.shared.shutDownRemoteKernels()
            await Task.detached { server.stop() }.value
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct NativeApp: App {
    @NSApplicationDelegateAdaptor(NativeAppDelegate.self) private var delegate
    private let state = AppState.shared

    /// Before anything is drawn: the system reads its accent once, as the app starts.
    init() { Accent.forgetEarlierChoice() }

    var body: some Scene {
        Window("Pytoplasm", id: "main") {
            RootView(state: state)
                .tint(Theme.accent)
                // Narrow enough for half a laptop's screen. What of the toolbar does not fit goes into its menu.
                .frame(minWidth: 720, minHeight: 460)
        }
        .defaultSize(width: 1180, height: 800)
        .windowToolbarStyle(.unified)
        .commands { NotebookCommands(state: state) }
        // A notebook in a window of its own. Not put back at the next start: the notebooks are opened anew then.
        WindowGroup("Notebook", id: NotebookWindow.id, for: UUID.self) { $id in
            NotebookWindow(state: state, id: id)
                .tint(Theme.accent)
                .frame(minWidth: 520, minHeight: 400)
        }
        .defaultSize(width: 900, height: 780)
        .windowToolbarStyle(.unified)
        .restorationBehavior(.disabled)
        Window("Keyboard Shortcuts", id: ShortcutsView.windowID) { ShortcutsView().tint(Theme.accent) }
            .windowResizability(.contentSize)
            .defaultPosition(.center)
        Settings { SettingsView().tint(Theme.accent) }
    }
}

extension FocusedValues {
    /// The notebook of a window, for the menus.
    @Entry var shownNotebook: Notebook?
}

/// One notebook in a window of its own, beside the main window.
struct NotebookWindow: View {
    static let id = "notebook"
    let state: AppState
    let id: UUID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let id, let notebook = state.notebook(id) {
                NotebookView(notebook: notebook, zoom: state.zoom)
            } else {
                // Deleted, or closed when Jupyter was started again.
                Color.clear.onAppear { dismiss() }
            }
        }
        .onAppear { if let id { state.windowed.insert(id) } }
        // The main window shows it again, if it is selected there.
        .onDisappear { if let id { state.windowed.remove(id) } }
    }
}

/// File > Revert To. A view of its own, so the copies on disk are listed again only when the notebook was saved
/// or read again, not each time the menus are made.
private struct RevertMenu: View {
    let state: AppState
    let notebook: Notebook?

    /// Copies made before saves, at most one every ten minutes.
    private var versions: [Versions.Version] {
        guard let notebook else { return [] }
        _ = notebook.saves
        return Array(Versions.list(for: notebook.url).prefix(20))
    }

    var body: some View {
        let versions = versions
        Menu("Revert To") {
            if versions.isEmpty { Text("No Earlier Versions Yet") }
            ForEach(versions) { version in
                Button(version.date.formatted(date: .abbreviated, time: .shortened)) {
                    if let notebook { state.revert(notebook, to: version) }
                }
            }
        }
        .disabled(notebook == nil)
    }
}

struct NotebookCommands: Commands {
    let state: AppState
    @AppStorage("PageView") private var pageView = false
    @AppStorage(TutorAsk.key) private var showsTutor = false
    @AppStorage(CodeAid.formatter.rawValue) private var formats = false
    @Environment(\.openWindow) private var openWindow
    /// The notebook of the window in front, which may be one in a window of its own.
    @FocusedValue(\.shownNotebook) private var focused
    private var notebook: Notebook? { focused ?? state.current }

    private func change(_ kind: Cell.Kind) { notebook?.setKindOfSelected(kind) }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Notebook") { state.newNotebook() }
                .keyboardShortcut("n")
                .disabled(state.phase != .ready)
            Button("New Practice Notebook…") { state.newPractice(at: state.target) }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(state.phase != .ready)
            Button("New Folder…") { state.askForFolder(at: state.target) }
                .disabled(state.phase != .ready)
            Button("Open…") { state.askToOpen() }
                .keyboardShortcut("o")
                .disabled(state.phase != .ready)
            // Beside the main window, to read one notebook while writing another.
            Button("Open in New Window") {
                if let notebook, let id = state.moveToWindow(notebook.url) { openWindow(id: NotebookWindow.id, value: id) }
            }
            .keyboardShortcut("o", modifiers: [.command, .option])
            .disabled(notebook == nil || notebook.map { state.windowed.contains($0.id) } == true)
            Divider()
            // What the tutor and the practice notebooks know about the student. Opens in their editor for Markdown.
            Button("Edit Learner Profile…") {
                if let url = try? Briefs.profileFile(in: state.root) { NSWorkspace.shared.open(url) }
            }        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { notebook?.saveSoon() }
                .keyboardShortcut("s")
                .disabled(notebook == nil)
            Button("Show in Finder") {
                if let notebook { NSWorkspace.shared.activateFileViewerSelecting([notebook.url]) }
            }
            .disabled(notebook == nil)
            Button("Trust Notebook") { notebook?.trust() }
                .disabled(notebook?.blocksScripts != true)
            RevertMenu(state: state, notebook: notebook)
            Menu("Export As") {
                ForEach(Export.Format.allCases, id: \.self) { format in
                    Button(format.title + "…") { if let notebook { Exporting.export(notebook, as: format) } }
                }
            }
            .disabled(notebook == nil)
        }
        CommandGroup(replacing: .printItem) {
            Button("Page Setup…") { Printing.pageSetup() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Print…") { if let notebook { Printing.print(notebook) } }
                .keyboardShortcut("p")
                .disabled(notebook == nil)
        }
        CommandGroup(replacing: .textEditing) {
            Group {
                Button("Find…") { notebook?.finder.open() }.keyboardShortcut("f")
                Button("Find and Replace…") { notebook?.finder.open(replacing: true) }
                    .keyboardShortcut("f", modifiers: [.command, .option])
                Button("Use Selection for Find") { if let notebook { FindSelection.use(in: notebook, window: NSApp.keyWindow) } }
                    .keyboardShortcut("e")
                Button("Find Next") { notebook?.finder.next() }.keyboardShortcut("g")
                Button("Find Previous") { notebook?.finder.previous() }.keyboardShortcut("g", modifiers: [.command, .shift])
            }
            .disabled(notebook == nil)
        }
        CommandGroup(before: .sidebar) {
            Toggle("Page View", isOn: $pageView)
                .keyboardShortcut("p", modifiers: [.command, .option])
            Toggle("Tutor", systemImage: "eyeglasses", isOn: $showsTutor)
                .keyboardShortcut(MenuKeys.tutor)
            Toggle("All Files in Sidebar", isOn: Binding(get: { state.showsAllFiles }, set: { state.showsAllFiles = $0 }))
            Divider()
            Button("Actual Size") { state.zoom.reset() }.keyboardShortcut("0")
            Button("Zoom In") { state.zoom.zoomIn() }.keyboardShortcut("+").disabled(!state.zoom.canZoomIn)
            Button("Zoom Out") { state.zoom.zoomOut() }.keyboardShortcut("-").disabled(!state.zoom.canZoomOut)
            Divider()
        }
        CommandMenu("Cell") {
            Group {
                // Single keys cannot be real menu shortcuts: they would be taken while typing.
                // Help > Keyboard Shortcuts lists them.
                Button(notebook?.undoName.map { "Undo \($0)" } ?? "Undo Cell Change") { notebook?.undo() }
                    .disabled(notebook?.canUndo != true)
                Button(notebook?.redoName.map { "Redo \($0)" } ?? "Redo Cell Change") { notebook?.redo() }
                    .disabled(notebook?.canRedo != true)
                Divider()
                Button("Insert Above") { notebook?.insert(below: false) }
                Button("Insert Below") { notebook?.insert(below: true) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Duplicate") { notebook?.duplicateSelected() }
                Divider()
                Button("Cut Cells") { notebook?.cutSelected() }
                Button("Copy Cells") { notebook?.copySelected() }
                Button("Paste Below") { notebook?.paste(below: true) }.disabled(notebook?.canPaste != true)
                Button("Paste Above") { notebook?.paste(below: false) }.disabled(notebook?.canPaste != true)
                Divider()
                Button("Split at Cursor") { if let notebook { CellActions.split(notebook) } }
                    .keyboardShortcut("-", modifiers: [.control, .shift])
                Button("Merge Cells") { notebook?.mergeSelected() }
                    .disabled(notebook?.canMerge != true)
                // Only if it is switched on under Settings > Code.
                if formats {
                    Button("Format Cell") { if let notebook { CellActions.format(notebook, state: state) } }
                        .keyboardShortcut("f", modifiers: [.control, .shift])
                }
                Button("Select All Cells") { notebook?.selectAll() }
                Divider()
                Button("Change to Code") { change(.code) }
                Button("Change to Markdown") { change(.markdown) }
                Button("Change to Raw") { change(.raw) }
                Menu("Change to Heading") {
                    ForEach(1..<7) { level in
                        Button("Heading \(level)") {
                            if let notebook, let cell = notebook.selectedCell { notebook.setHeading(level, of: cell) }
                        }
                    }
                }
                // Left and Right arrows do these too, as Help > Keyboard Shortcuts says.
                Button("Fold Section") { notebook?.foldSelected() }
                    .disabled(notebook?.foldableHeading == nil)
                Button("Show Section") { notebook?.unfoldSelected() }
                    .disabled(notebook?.selectedCell?.isCollapsed != true)
                Divider()
                Button("Move Up") { notebook?.moveSelected(by: -1) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .control])
                Button("Move Down") { notebook?.moveSelected(by: 1) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .control])
                Divider()
                Button("Delete Cells") { notebook?.deleteSelected() }
                Divider()
                Button("Ask Tutor…", systemImage: "eyeglasses") { if let notebook { TutorAsk.open(notebook) } }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Clear Tutor History…", systemImage: "eyeglasses") { if let notebook { notebook.asksToClearTutor = true } }
                    .disabled(notebook?.hasTutorHistory != true)
                Divider()
                Button("Clear Output") { notebook?.clearOutputs(all: false) }
                Button("Clear All Outputs") { notebook?.clearOutputs(all: true) }
            }
            .disabled(notebook == nil)
        }
        CommandMenu("Run") {
            Group {
                Button("Run Cell") { notebook?.runSelected(advance: false) }
                Button("Run and Select Next") { notebook?.runSelected(advance: true) }
                Button("Run and Insert Below") { notebook?.runSelectedAndInsert() }
                Divider()
                Button("Run All Above") { notebook?.runAbove() }
                Button("Run Cell and All Below") { notebook?.runBelow() }
                Button("Run All Cells") { notebook?.runAll() }
                Divider()
                Button("Show the Running Cell") { notebook?.showRunning() }
                    .disabled(notebook?.isBusy != true)
                Button("Interrupt") { notebook?.interrupt() }
                    .keyboardShortcut(".")
                    .disabled(notebook?.isBusy != true)
                Divider()
                Button("Restart Kernel") { notebook?.restart() }
                Button("Restart and Run All") { notebook?.restart(thenRunAll: true) }
                Button("Shut Down Kernel") { notebook?.shutDown() }
                    .disabled(notebook?.hasKernel != true)
            }
            .disabled(notebook == nil)
            // Every notebook whose Python is running, also those not shown, as each holds memory.
            let running = state.open.values.filter(\.hasKernel).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            Menu("Running Kernels") {
                if running.isEmpty { Text("None") }
                ForEach(running, id: \.id) { notebook in
                    Button("Shut Down “\(notebook.name)”" + (notebook.isBusy ? " (running)" : "")) { notebook.shutDown() }
                }
                if running.count > 1 {
                    Divider()
                    Button("Shut Down All") { for notebook in running { notebook.shutDown() } }
                }
            }
        }
        CommandGroup(replacing: .help) {
            // A short tour to run, for a first day or a reminder.
            Button("Welcome Notebook") { state.openWelcome() }
                .disabled(state.phase != .ready)
            Button("Keyboard Shortcuts") { openWindow(id: ShortcutsView.windowID) }
                .keyboardShortcut(MenuKeys.keyboardShortcuts)
        }
    }
}
