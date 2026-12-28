import NotebookKit
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Bindable var state: AppState
    @State private var folderName = ""
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch state.phase {
            case .loading:
                ProgressView("Starting Python…").controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message, let log):
                FailureView(message: message, log: log) { state.start() }
            case .setup:
                SetupView(state: state)
            case .ready:
                NavigationSplitView {
                    Sidebar(state: state)
                        .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 340)
                } detail: {
                    if let folder = state.selectedFolder {
                        FolderGallery(state: state, folder: folder).id(folder.url)
                    } else if let notebook = state.current {
                        NotebookView(notebook: notebook, zoom: state.zoom).id(notebook.id)
                    } else if let elsewhere = state.selectedElsewhere {
                        ContentUnavailableView {
                            Label("\(elsewhere.name) Is in Its Own Window", systemImage: "macwindow.on.rectangle")
                        } description: {
                            Text("A notebook is shown in one place at a time.")
                        } actions: {
                            Button("Show Its Window") { openWindow(id: NotebookWindow.id, value: elsewhere.id) }
                                .buttonStyle(.glassProminent).buttonBorderShape(.capsule).tint(Theme.accent)
                            Button("Show It Here") { dismissWindow(id: NotebookWindow.id, value: elsewhere.id) }
                        }
                    } else if state.loading != nil, state.loading == state.selection {
                        // Being read, which is quick but for a big one.
                        Color.clear
                    } else {
                        ContentUnavailableView {
                            Label("No Notebook Open", systemImage: "book.closed")
                        } description: {
                            Text("Choose one in the sidebar.")
                        } actions: {
                            Button("New Notebook") { state.newNotebook() }.buttonStyle(.glassProminent).buttonBorderShape(.capsule).tint(Theme.accent)
                        }
                    }
                }
            }
        }
        // What the tutor made shows in the sidebar at once.
        .onReceive(NotificationCenter.default.publisher(for: Tutor.created).receive(on: RunLoop.main)) { _ in state.refreshNow() }
        .sheet(item: $state.practice) { place in PracticeSheet(folder: place.folder, root: state.root) { state.finishPractice($0) }.tint(Theme.accent) }
        .overlay(alignment: .bottom) {
            // At the bottom, where the notebook's own notices, at its top, are not covered.
            VStack(spacing: 8) {
                if let problem = state.problem {
                    NoticeBar(kind: .problem, text: problem) { state.problem = nil }
                        .transition(Motion(reduced: reduceMotion).slide(from: .bottom))
                }
                if let notice = state.notice {
                    NoticeBar(kind: .done, text: notice, fadesAfter: 6) { state.notice = nil }
                        .transition(Motion(reduced: reduceMotion).slide(from: .bottom))
                }
            }
            .padding(.bottom, 14)
        }
        .animation(.snappy(duration: 0.2), value: state.problem)
        .animation(.snappy(duration: 0.2), value: state.notice)
        .alert(state.deleting.count == 1 ? "Move “\(Self.name(state.deleting[0]))” to the Trash?" : "Move \(state.deleting.count) items to the Trash?",
               isPresented: Binding(get: { !state.deleting.isEmpty }, set: { if !$0 { state.deleting = [] } }),
               presenting: state.deleting) { urls in
            Button("Move to Trash", role: .destructive) { state.delete(urls) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(message($0)) }
        .alert("New Folder", isPresented: Binding(get: { state.folderPlace != nil }, set: { if !$0 { state.folderPlace = nil } }),
               presenting: state.folderPlace) { place in
            TextField("Name", text: $folderName)
            Button("Create") {
                // The alert may have closed before this runs.
                state.folderPlace = place
                state.makeFolder(folderName)
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("In “\($0.lastPathComponent)”") }
        .onChange(of: state.folderPlace) { _, place in if place != nil { folderName = "" } }
    }

    private static func name(_ url: URL) -> String {
        url.pathExtension == "ipynb" ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
    }

    private func message(_ urls: [URL]) -> String {
        let busy = urls.contains { url in state.open.contains { $0.value.isBusy && $0.key.path.hasPrefix(url.path) } }
        if urls.count == 1 {
            if busy { return "Code that is running will be stopped." }
            return AppState.isFolder(urls[0]) ? "Everything in the folder goes with it. You can put it back from the Trash."
                : "You can put it back from the Trash."
        }
        var names = urls.prefix(8).map(Self.name).joined(separator: ", ")
        if urls.count > 8 { names += " and \(urls.count - 8) more" }
        return names + (busy ? ".\n\nCode that is running will be stopped." : ".\n\nYou can put them back from the Trash.")
    }
}

/// The first start: one button makes what is missing, so that nobody needs the Terminal before the first cell.
private struct SetupView: View {
    let state: AppState
    @Environment(\.openSettings) private var openSettings

    private static func short(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

    var body: some View {
        ContentUnavailableView {
            // The book in the accent, as the notebooks in the sidebar: without it the screen is all grey while
            // the button is off during the setup.
            Label { Text("Welcome to Pytoplasm") } icon: {
                Image(systemName: "book.closed").foregroundStyle(Theme.accent)
            }
        } description: {
            VStack(spacing: 8) {
                Text("Pytoplasm runs your notebooks with Python. It can set that up for you: a notebooks folder at \(Self.short(state.root)), and a Python of its own with the libraries a first notebook needs.")
                if let step = state.setupStep {
                    Text(step).padding(.top, 6)
                    // A bar in the accent that keeps moving. It shows no amount: the installer gives none.
                    ProgressView().progressViewStyle(.linear).tint(Theme.accent).frame(width: 240)
                    Text("This downloads a few hundred megabytes and takes a few minutes.").font(.callout)
                } else if let problem = state.setupProblem {
                    Text(problem).foregroundStyle(.red).textSelection(.enabled).padding(.top, 6)
                }
            }
            .frame(maxWidth: 460)
        } actions: {
            Button(state.setupProblem == nil ? "Set Up Python" : "Try Again") { state.setUp() }
                .buttonStyle(.glassProminent).buttonBorderShape(.capsule).tint(Theme.accent)
                .keyboardShortcut(.defaultAction)
                .disabled(state.setupStep != nil)
            // For someone who has an environment already, or wants the notebooks elsewhere.
            Button("Choose in Settings…") { openSettings() }
                .disabled(state.setupStep != nil)
        }
    }
}

private struct FailureView: View {
    let message: String
    let log: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text(message).font(.title3).textSelection(.enabled)
            if !log.isEmpty {
                ScrollView {
                    Text(log).font(.system(size: Theme.size(11), design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }
                .frame(width: 560, height: 200)
                .background(Theme.fill, in: .rect(cornerRadius: Theme.Radius.well))
            }
            Button("Try Again", action: retry).buttonStyle(.glassProminent).tint(Theme.accent).keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The menu of a list's space without rows. SwiftUI's menu for rows does not open there.
private struct EmptySpaceMenu: NSViewRepresentable {
    let items: [(title: String, action: () -> Void)]

    func makeNSView(context: Context) -> MenuView { MenuView() }
    func updateNSView(_ view: MenuView, context: Context) { view.items = items }
    static func dismantleNSView(_ view: MenuView, coordinator: ()) { view.stop() }

    final class MenuView: NSView {
        var items: [(title: String, action: () -> Void)] = []
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
                guard let self, opens(event) else { return event }
                show(event)
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func opens(_ event: NSEvent) -> Bool {
            guard event.type == .rightMouseDown || event.modifierFlags.contains(.control),
                  let window, event.window === window, window.attachedSheet == nil,
                  bounds.contains(convert(event.locationInWindow, from: nil)), let content = window.contentView else { return false }
            let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
            var view = content.hitTest(point)
            while let here = view {
                if let table = here as? NSTableView ?? (here as? NSScrollView)?.documentView as? NSTableView {
                    return table.row(at: table.convert(event.locationInWindow, from: nil)) < 0
                }
                view = here.superview
            }
            return false
        }

        private func show(_ event: NSEvent) {
            let menu = NSMenu()
            for item in items { menu.addItem(Item(item.title, item.action)) }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        private final class Item: NSMenuItem {
            private let choose: () -> Void

            init(_ title: String, _ choose: @escaping () -> Void) {
                self.choose = choose
                super.init(title: title, action: #selector(run), keyEquivalent: "")
                target = self
            }

            required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

            @objc private func run() { choose() }
        }
    }
}

private struct Sidebar: View {
    @Bindable var state: AppState
    @State private var search = ""
    @State private var drop = SidebarDrop()
    @Environment(\.openWindow) private var openWindow
    /// Lines in the notebooks that have the searched text.
    @State private var hits: [NotebookSearch.Hit] = []
    /// What the hits are for. Until they come, the list is not said to be empty.
    @State private var searched = ""

    /// Neither a name nor a line has the text, now that the notebooks were looked through.
    private var nothingFound: Bool {
        !search.isEmpty && searched == search && hits.isEmpty
            && !flat(state.files).contains { $0.name.localizedStandardContains(search) }
    }

    private func flat(_ nodes: [FileNode]) -> [FileNode] { nodes.flatMap { $0.children.map(flat) ?? [$0] } }

    /// The folder a file is in, from the notebooks folder, to tell files of the same name apart.
    private func place(_ url: URL) -> String {
        let folder = url.deletingLastPathComponent().standardizedFileURL.path, top = state.root.standardizedFileURL.path
        return folder.hasPrefix(top) ? String(folder.dropFirst(top.count)).trimmingCharacters(in: ["/"]) : ""
    }

    var body: some View {
        List(selection: $state.selected) {
            if search.isEmpty {
                OutlineGroup(state.files, children: \.children) { row($0) }
            } else {
                let named = flat(state.files).filter { $0.name.localizedStandardContains(search) }
                if !named.isEmpty {
                    Section("Names") { ForEach(named) { row($0, place: place($0.url)) } }
                }
                if !hits.isEmpty {
                    Section("In Notebooks") {
                        // Rows of the list, so that the arrow keys reach them. Selecting one shows it.
                        ForEach(hits) { hit in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(hit.line).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.tail)
                                Text("\(hit.url.deletingPathExtension().lastPathComponent), cell \(hit.cell + 1)")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .tag(AppState.row(hit))
                        }
                    }
                }
            }
        }
        .overlay {
            if nothingFound { ContentUnavailableView.search(text: search) }
        }
        .onChange(of: state.selected) {
            guard state.selected.count == 1, let row = state.selected.first, row.fragment != nil,
                  let hit = hits.first(where: { AppState.row($0) == row }) else { return }
            state.show(hit, query: search.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // Reads the files only when typing pauses, and off the main thread.
        .task(id: search) {
            let query = search, files = flat(state.files).filter(\.isNotebook).map(\.url)
            guard query.trimmingCharacters(in: .whitespaces).count >= 2 else { hits = []; searched = query; return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) { NotebookSearch.search(query, in: files) }.value
            if !Task.isCancelled { (hits, searched) = (found, query) }
        }
        .background { SidebarDrop.PlaceAnchor(drop: drop) }
        .overlay { SidebarDrop.Highlight(drop: drop).allowsHitTesting(false) }
        .onDrop(of: [DraggedNotebook.type, .fileURL], delegate: drop)
        .onAppear { drop.state = state }
        // For the rows. The empty space has its own.
        .contextMenu(forSelectionType: URL.self) { rows in
            // A found line stands for its notebook.
            let urls = Set(rows.map(AppState.file))
            if urls.count == 1, let url = urls.first {
                Button("New Notebook") { state.newNotebook(at: url) }
                Button("New Practice Notebook…") { state.newPractice(at: url) }
                Button("New Folder…") { state.askForFolder(at: url) }
                Divider()
                Button("Rename") { state.renaming = url }
                if url.pathExtension == "ipynb" {
                    Button("Open in New Window") {
                        if let id = state.moveToWindow(url) { openWindow(id: NotebookWindow.id, value: id) }
                    }
                    Button("Print…") { state.print(url) }
                } else if !AppState.isFolder(url) {
                    Button("Open") { NSWorkspace.shared.open(url) }
                }
            }
            if !urls.isEmpty {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) }
                Divider()
                Button(urls.count == 1 ? "Move to Trash…" : "Move \(urls.count) Items to Trash…", role: .destructive) { state.askToDelete(urls) }
            }
        } primaryAction: { urls in
            // A double click. Notebooks are shown by one click already.
            for url in urls where url.pathExtension != "ipynb" && !AppState.isFolder(url) { NSWorkspace.shared.open(url) }
        }
        .background {
            EmptySpaceMenu(items: [
                ("New Notebook", { state.newNotebook(at: nil) }),
                ("New Practice Notebook…", { state.newPractice(at: nil) }),
                ("New Folder…", { state.askForFolder(at: nil) }),
            ])
        }
        .onDeleteCommand { state.askToDelete(Set(state.selected.map(AppState.file))) }
        // Searching hides rows, which must not stay selected unseen.
        .onChange(of: search) {
            if state.selected.count > 1 || state.selected.contains(where: { $0.fragment != nil }) {
                state.selected = state.selection.map { [$0] } ?? []
            }
        }
        // Larger or smaller with the Mac's text size. At its usual size, the sidebar's own font.
        .font(SystemText.shared.scale == 1 ? nil : .system(size: 13 * SystemText.shared.scale))
        .searchable(text: $search, placement: .sidebar, prompt: "Search Notebooks")
        .toolbar {
            ToolbarItem {
                Button("New Notebook", systemImage: "square.and.pencil") { state.newNotebook() }
            }
        }
    }

    private func row(_ node: FileNode, place: String = "") -> some View {
        SidebarRow(state: state, node: node, drop: drop, place: place)
            .tag(node.url)
            // The list's own dragging, which takes every selected row along. Folders go with all that is in them.
            .itemProvider { DraggedNotebook.provider(node.url) }
    }
}

/// A notebook on its way to a folder. Only for this app: dropped in the Finder, its file would be moved away while open.
private enum DraggedNotebook {
    /// Also in scripts/build.sh.
    static let type = UTType(exportedAs: "local.notebooks.native.notebook")

    static func provider(_ url: URL) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(url.dataRepresentation, nil)
            return nil
        }
        return provider
    }

    @MainActor static func drop(_ providers: [NSItemProvider], to place: URL?, _ state: AppState) -> Bool {
        let providers = providers.filter { $0.hasItemConformingToTypeIdentifier(type.identifier) }
        guard !providers.isEmpty else { return false }
        Task {
            var urls: [URL] = []
            for provider in providers {
                let data: Data? = await withCheckedContinuation { next in
                    _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in next.resume(returning: data) }
                }
                if let data, let url = URL(dataRepresentation: data, relativeTo: nil) { urls.append(url) }
            }
            state.move(urls, to: place)
        }
        return true
    }
}

/// The only drop area of the sidebar. With one for each row, the target would change all the time between them.
@MainActor @Observable
private final class SidebarDrop: DropDelegate {
    /// The row of the folder it would go to, in the sidebar. Only the highlight depends on it, so no row is updated.
    private(set) var highlight: CGRect?
    @ObservationIgnored let anchor = Anchor()
    @ObservationIgnored private let rows = NSHashTable<RowMarker>.weakObjects()
    @ObservationIgnored var state: AppState?

    final class Anchor: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// Lies behind a row, to tell where it is.
    final class RowMarker: NSView {
        var node: FileNode?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// The whole row, with the space around its content.
        var row: NSView {
            var view = superview
            while let here = view {
                if here is NSTableRowView { return here }
                view = here.superview
            }
            return self
        }
    }

    struct PlaceAnchor: NSViewRepresentable {
        let drop: SidebarDrop
        func makeNSView(context: Context) -> Anchor { drop.anchor }
        func updateNSView(_ view: Anchor, context: Context) {}
    }

    struct MarkRow: NSViewRepresentable {
        let drop: SidebarDrop
        let node: FileNode

        func makeNSView(context: Context) -> RowMarker {
            let view = RowMarker()
            drop.rows.add(view)
            return view
        }

        func updateNSView(_ view: RowMarker, context: Context) { view.node = node }
    }

    struct Highlight: View {
        let drop: SidebarDrop

        var body: some View {
            if let rect = drop.highlight {
                RoundedRectangle(cornerRadius: Theme.Radius.well)
                    .fill(Theme.accent.opacity(0.2))
                    .strokeBorder(Theme.accent, lineWidth: 1.5)
                    .frame(width: max(0, rect.width - 20), height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
            }
        }
    }

    private var shown: [RowMarker] { rows.allObjects.filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor } }

    /// What is under the pointer. Nil for the empty space.
    private var target: URL? {
        guard let window = anchor.window else { return nil }
        let point = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        return shown.first { $0.row.bounds.contains($0.row.convert(point, from: nil)) }?.node?.url
    }

    private var dragging: Bool { NSEvent.pressedMouseButtons & 1 != 0 }
    @ObservationIgnored private var watching = false

    /// The list can report the drag after its drop, or not report its end.
    private func clearAtEnd() {
        guard !watching else { return }
        watching = true
        Task {
            while dragging { try? await Task.sleep(for: .milliseconds(50)) }
            watching = false
            highlight = nil
        }
    }

    private func update() {
        guard dragging else {
            if highlight != nil { highlight = nil }
            return
        }
        clearAtEnd()
        // A notebook stands for its folder.
        let folder = target.map { $0.pathExtension == "ipynb" ? $0.deletingLastPathComponent() : $0 }
        let row = shown.first { $0.node?.children != nil && $0.node?.url.path == folder?.path }?.row
        let new = row.map { anchor.convert($0.bounds, from: $0) }
        if new != highlight { highlight = new }
    }

    nonisolated func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [DraggedNotebook.type, .fileURL]) }
    nonisolated func dropEntered(info: DropInfo) { MainActor.assumeIsolated { update() } }
    nonisolated func dropExited(info: DropInfo) { MainActor.assumeIsolated { highlight = nil } }

    nonisolated func dropUpdated(info: DropInfo) -> DropProposal? {
        MainActor.assumeIsolated { update() }
        return DropProposal(operation: .move)
    }

    nonisolated func performDrop(info: DropInfo) -> Bool {
        let providers = info.itemProviders(for: [DraggedNotebook.type])
        // From the Finder: notebooks to copy in.
        let files = providers.isEmpty ? info.itemProviders(for: [.fileURL]) : []
        return MainActor.assumeIsolated {
            highlight = nil
            guard let state else { return false }
            guard providers.isEmpty else { return DraggedNotebook.drop(providers, to: target, state) }
            guard !files.isEmpty else { return false }
            let place = target
            Task {
                var urls: [URL] = []
                for provider in files {
                    let url: URL? = await withCheckedContinuation { next in
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in next.resume(returning: url) }
                    }
                    if let url { urls.append(url) }
                }
                state.take(urls, into: place)
            }
            return true
        }
    }
}

/// The sidebar colors its icons with the accent the app was built with, so the chosen one is given here.
/// On a row that is selected and filled, it is left to the system, which makes it white.
private struct SidebarIcon: View {
    let symbol: String
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        if prominence == .increased { Image(systemName: symbol) }
        else if let drawn = Self.drawn(symbol) {
            // The symbol keeps its place and size, and the picture is laid over it.
            Image(systemName: symbol).hidden().overlay { Image(nsImage: drawn).resizable().scaledToFit() }
        } else { Image(systemName: symbol).foregroundStyle(Theme.accent) }
    }

    @MainActor private static var pictures: [String: NSImage] = [:]

    /// The symbol as a picture in the accent. The sidebar's material blends a symbol's color toward the grey
    /// behind it, so that it comes out paler than the accent elsewhere, but leaves a picture as it is.
    @MainActor private static func drawn(_ symbol: String) -> NSImage? {
        if let made = pictures[symbol] { return made }
        let look = NSImage.SymbolConfiguration(pointSize: 48, weight: .regular).applying(.init(paletteColors: [Theme.accentNS]))
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(look) else { return nil }
        let picture = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            return true
        }
        pictures[symbol] = picture
        return picture
    }
}

private struct SidebarRow: View {
    let state: AppState
    let node: FileNode
    let drop: SidebarDrop
    /// The folder it is in, shown with search results.
    var place = ""

    private var symbol: String { node.children != nil ? "book.closed.fill" : node.isNotebook ? "book.pages" : "doc" }

    /// The name being typed while this row is renamed, in place as in the Finder.
    @State private var newName = ""
    @FocusState private var typing: Bool
    private var renaming: Bool { state.renaming == node.url }

    var body: some View {
        HStack {
            Label {
                if renaming {
                    // A well with the accent's rim, as the app's other fields, not AppKit's grey bezel.
                    TextField("Name", text: $newName)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Theme.page, in: .rect(cornerRadius: Theme.Radius.chip))
                        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.chip).strokeBorder(Theme.accent.opacity(0.6), lineWidth: 2) }
                        .focused($typing)
                        .onSubmit { state.rename(node.url, to: newName) }
                        .onExitCommand { state.renaming = nil }
                        // A click elsewhere takes the name as it is, as in the Finder.
                        .onChange(of: typing) { _, has in if !has, renaming { state.rename(node.url, to: newName) } }
                        .onAppear {
                            newName = node.name
                            typing = true
                        }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(node.name).foregroundStyle(node.children != nil || node.isNotebook ? .primary : .secondary)
                        if !place.isEmpty { Text(place).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
                    }
                }
            } icon: { SidebarIcon(symbol: symbol) }
            Spacer(minLength: 4)
            if state.open[node.url]?.isBusy == true { ProgressView().controlSize(.mini) }
            else if state.open[node.url]?.dirty == true {
                Circle().fill(.secondary).frame(width: 6, height: 6).accessibilityLabel("Unsaved changes")
            }
        }
        .background { SidebarDrop.MarkRow(drop: drop, node: node) }
    }
}
