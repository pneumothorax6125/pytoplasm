import AppKit
import NotebookKit
import Observation
import ShellCore
import UniformTypeIdentifiers

struct FileNode: Identifiable, Hashable {
    let url: URL
    var children: [FileNode]?
    var id: URL { url }
    var isNotebook: Bool { children == nil && url.pathExtension == "ipynb" }
    /// Notebooks go without their ending. Other files, shown on request, keep theirs to tell them apart.
    var name: String { isNotebook ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent }
}

@MainActor @Observable
final class AppState {
    static let shared = AppState()

    enum Phase: Equatable {
        case loading, ready, failed(String, log: String)
        /// There is no Python to run yet, or no notebooks folder: the first start.
        case setup
    }

    private(set) var phase = Phase.loading
    private(set) var files: [FileNode] = []
    var open: [URL: Notebook] = [:]
    /// What is shown.
    var selection: URL? {
        didSet {
            guard selection != oldValue else { return }
            // A line found in it stays selected, as the sidebar's row for it.
            if selection.map({ shown in selected.contains { Self.file($0) == shown } }) != true { selected = selection.map { [$0] } ?? [] }
            openSelection()
        }
    }
    /// What is selected in the sidebar. What is shown changes only with a single notebook:
    /// not with several, a folder, or none.
    var selected: Set<URL> = [] {
        didSet {
            // A found line is shown by the sidebar, which knows what was searched.
            guard selected.count == 1, let url = selected.first, url.fragment == nil, url.pathExtension == "ipynb", selection != url else { return }
            selection = url
        }
    }
    /// Where new notebooks and folders go.
    var target: URL? { selected.count == 1 ? selected.first.map(Self.file) : selection }
    /// The folder selected alone in the sidebar, whose notebooks are shown as cards.
    var selectedFolder: FileNode? {
        guard selected.count == 1, let url = selected.first else { return nil }
        func find(_ nodes: [FileNode]) -> FileNode? {
            for node in nodes {
                if node.url == url { return node.children == nil ? nil : node }
                if let children = node.children, let found = find(children) { return found }
            }
            return nil
        }
        return find(files)
    }
    var problem: String?
    /// Something that was done and is worth a line, such as a notebook copied in.
    var notice: String?
    /// Whether the sidebar also lists files that are not notebooks, such as data and modules.
    var showsAllFiles = UserDefaults.standard.bool(forKey: "ShowAllFiles") {
        didSet {
            guard showsAllFiles != oldValue else { return }
            UserDefaults.standard.set(showsAllFiles, forKey: "ShowAllFiles")
            refreshNow()
        }
    }

    @ObservationIgnored let zoom: Zoom = {
        let zoom = Zoom()
        zoom.onStick = { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .drawCompleted) }
        return zoom
    }()
    @ObservationIgnored private(set) var server: JupyterServer?
    /// The notebooks folder. Chosen in Settings.
    private(set) var root: URL
    /// The Python environment whose Jupyter and packages are used.
    private(set) var venv = AppState.folder(AppState.environmentKey, default: "~/notebooks/.venv")
    /// A root given by a test stays.
    @ObservationIgnored private let fixedRoot: Bool
    static let folderKey = "NotebooksFolder", environmentKey = "PythonEnvironment"

    /// A test can give a server that is never started.
    init(root: URL? = nil, server: JupyterServer? = nil) {
        self.root = root ?? AppState.folder(AppState.folderKey, default: "~/notebooks")
        fixedRoot = root != nil
        self.server = server
    }

    /// From Settings: another notebooks folder, or another Python environment. Open notebooks are saved first.
    func use(folder: URL? = nil, environment: URL? = nil) {
        if let folder { UserDefaults.standard.set(folder.path, forKey: Self.folderKey) }
        if let environment { UserDefaults.standard.set(environment.path, forKey: Self.environmentKey) }
        Task { await reconnect() }
    }

    /// Whether there is a Python to run at the chosen environment.
    var hasPython: Bool { FileManager.default.isExecutableFile(atPath: python.path) }

    /// The notebook the main window shows. One that has a window of its own is shown only there:
    /// a notebook edited in two places at once would have two carets.
    var current: Notebook? { selection.flatMap { open[$0] }.flatMap { windowed.contains($0.id) ? nil : $0 } }

    // MARK: Windows of their own

    /// The notebooks that are shown in a window of their own, beside the main one.
    var windowed: Set<UUID> = []

    func notebook(_ id: UUID) -> Notebook? { open.values.first { $0.id == id } }

    /// The notebook selected in the sidebar, if it is in a window of its own.
    var selectedElsewhere: Notebook? { selection.flatMap { open[$0] }.flatMap { windowed.contains($0.id) ? $0 : nil } }

    /// Gets a notebook ready for its own window. Returns what the window is opened with, or nil if it cannot be read.
    func moveToWindow(_ url: URL) -> UUID? {
        guard url.pathExtension == "ipynb" else { return nil }
        if open[url] == nil {
            guard let server else { return nil }
            do { open[url] = try Notebook(url: url, root: root, server: server) } catch {
                problem = "Could not open \(url.lastPathComponent). \(error.localizedDescription)"
                return nil
            }
        }
        guard let notebook = open[url] else { return nil }
        notebook.editing = nil
        windowed.insert(notebook.id)
        return notebook.id
    }

    /// The Python of the notebooks' environment, for checking and formatting code and for its packages.
    var python: URL { venv.appendingPathComponent("bin/python") }

    private static func folder(_ key: String, default path: String) -> URL {
        let value = UserDefaults.standard.string(forKey: key) ?? path
        return URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
    }

    // MARK: The first start

    /// Whether the app's own Jupyter cannot start for want of a Python environment or of the notebooks folder.
    /// A server elsewhere brings its own Python.
    private var needsSetup: Bool {
        RemoteServer.address == nil && (!hasPython || !Self.isFolder(root))
    }

    /// What setting up is doing now, for the window to say. Nil when it is not running.
    private(set) var setupStep: String?
    /// Why setting up did not work.
    private(set) var setupProblem: String?

    /// Makes the notebooks folder and the Python environment, whichever is missing, then starts.
    func setUp() {
        guard setupStep == nil else { return }
        setupProblem = nil
        setupStep = "Getting ready…"
        let root = root, venv = venv
        Task {
            var failed: String?
            do { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) } catch {
                failed = "Could not make the notebooks folder. \(error.localizedDescription)"
            }
            if failed == nil, !hasPython {
                failed = await PythonEnvironment.create(at: venv) { [weak self] step in self?.setupStep = step }
            }
            setupStep = nil
            setupProblem = failed
            if failed == nil { start() }
        }
    }

    static let welcomeKey = "WelcomeNotebookMade"

    /// A notebooks folder without a single notebook gets the welcome notebook. Looked at once, at the first start:
    /// someone who has notebooks, or who deleted this one, is not given it again.
    private func makeWelcome() -> URL? {
        guard !fixedRoot, !UserDefaults.standard.bool(forKey: Self.welcomeKey), Self.isFolder(root) else { return nil }
        UserDefaults.standard.set(true, forKey: Self.welcomeKey)
        guard !Welcome.hasNotebooks(root) else { return nil }
        return try? Welcome.write(in: root)
    }

    /// Help > Welcome Notebook: a new copy of it, as the first may have been changed or deleted.
    func openWelcome() {
        do {
            let url = try Welcome.write(in: root)
            refreshNow()
            selection = url
        } catch { problem = "Could not make the welcome notebook. \(error.localizedDescription)" }
    }

    func start() {
        guard server == nil else { return }
        guard !needsSetup else {
            phase = .setup
            return
        }
        let welcome = makeWelcome()
        // The tutor writes into other notebooks through the app when they are open.
        Tutor.opened = { [weak self] in self?.opened($0) }
        phase = .loading
        refresh()
        Task {
            var starting: JupyterServer?
            do {
                let server = try RemoteServer.address.map {
                    try JupyterServer(remote: $0, token: RemoteServer.token(for: $0) ?? "", root: root, venv: venv)
                } ?? JupyterServer(root: root, venv: venv, kernelsOnly: true)
                starting = server
                self.server = server
                server.onUnexpectedExit = { [weak self = self, weak server] in
                    MainActor.assumeIsolated {
                        guard let self, let server, self.server === server else { return }
                        self.stopped(server)
                    }
                }
                // Notebooks can be read and edited while the server starts. Running code waits for it.
                phase = .ready
                // One opened from the Finder before there was a server.
                if selection != nil { openSelection() }
                if selection == nil, let welcome { selection = welcome }
                if selection == nil, let last = UserDefaults.standard.url(forKey: "LastNotebook"),
                   FileManager.default.fileExists(atPath: last.path) {
                    selection = last
                    // This one is most likely used, so its Python does not wait.
                    Task {
                        await reading?.value
                        await open[last]?.warmUp()
                    }
                }
                try await server.start()
            } catch {
                // An exit while starting is also reported by onUnexpectedExit.
                if starting == nil || self.server === starting { fail(error.localizedDescription, starting) }
            }
        }
    }

    /// After the server was changed in Settings: open notebooks are saved and opened again, on the new one.
    func reconnect() async {
        let unsaved = open.values.filter { !$0.save() }
        guard unsaved.isEmpty else {
            problem = "\(unsaved.map(\.name).joined(separator: ", ")) could not be saved, so Pytoplasm still uses the old server."
            return
        }
        let old = server, notebooks = Array(open.values), shown = selection
        server = nil
        open = [:]
        selection = nil
        for notebook in notebooks { await notebook.shutDownKernel() }
        if let old { await Task.detached { old.stop() }.value }
        // What Settings chose since.
        let folder = fixedRoot ? root : Self.folder(Self.folderKey, default: "~/notebooks")
        let moved = folder.standardizedFileURL != root.standardizedFileURL
        if moved {
            root = folder
            files = []
            selected = []
        }
        venv = Self.folder(Self.environmentKey, default: "~/notebooks/.venv")
        start()
        if !moved, let shown, selection == nil, FileManager.default.fileExists(atPath: shown.path) { selection = shown }
    }

    @ObservationIgnored private var lastStop: Date?

    /// The app's Jupyter stopped by itself. It is started again once, and the notebooks stay open.
    /// If it stops again soon after, something is wrong that starting again does not mend.
    private func stopped(_ server: JupyterServer) {
        let now = Date()
        defer { lastStop = now }
        if let lastStop, now.timeIntervalSince(lastStop) < 60 { return fail("Jupyter stopped running.", server) }
        guard open.values.allSatisfy({ $0.save() }) else { return fail("Jupyter stopped running.", server) }
        Task {
            await reconnect()
            notice = "Jupyter stopped and was started again. Python has forgotten its variables, so run the cells again."
        }
    }

    /// Kernels on a remote server would outlive the app. The app's own server takes its kernels with it.
    func shutDownRemoteKernels() async {
        guard server?.remote != nil else { return }
        for notebook in open.values { await notebook.shutDownKernel() }
    }

    private func fail(_ message: String, _ server: JupyterServer?) {
        // Open notebooks belong to the stopped server, so keep their edits on disk first.
        let unsaved = open.values.filter { !$0.save() }
        self.server = nil
        guard unsaved.isEmpty else {
            problem = "Jupyter stopped, and \(unsaved.map(\.name).joined(separator: ", ")) could not be saved. Save it, then reopen the app."
            return
        }
        open = [:]
        selection = nil
        phase = .failed(message, log: server?.recentLog ?? "")
    }

    // MARK: Files

    @ObservationIgnored private var scans = 0

    /// Reads the folder without blocking. A later scan wins over an earlier one.
    func refresh() {
        scans += 1
        let number = scans, root = root, all = showsAllFiles
        Task {
            let found = await Task.detached(priority: .userInitiated) { Self.scan(root, depth: 0, all: all) }.value
            if number == scans, found != files { files = found }
        }
    }

    func refreshNow() {
        scans += 1
        files = Self.scan(root, depth: 0, all: showsAllFiles)
    }

    /// Lowercased once, not for every comparison.
    private nonisolated static func named(_ node: FileNode) -> (node: FileNode, name: String) { (node, node.name.lowercased()) }

    /// With `all`, also the files that are not notebooks.
    nonisolated static func scan(_ folder: URL, depth: Int, all: Bool = false) -> [FileNode] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
        return items.compactMap { url -> (node: FileNode, name: String)? in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isDirectory == true {
                guard depth < Tutor.folderDepth, values?.isSymbolicLink != true, url.lastPathComponent != "node_modules",
                      !FileManager.default.fileExists(atPath: url.appendingPathComponent("pyvenv.cfg").path) else { return nil }
                guard !all || url.lastPathComponent != "__pycache__" else { return nil }
                let children = scan(url, depth: depth + 1, all: all)
                // An empty folder waits for its first notebook. Others without notebooks are for something else.
                return children.isEmpty && !isEmpty(url) ? nil : named(FileNode(url: url, children: children))
            }
            return all || url.pathExtension == "ipynb" ? named(FileNode(url: url, children: nil)) : nil
        }
        .sorted { ($0.node.children != nil ? 0 : 1, $0.name) < ($1.node.children != nil ? 0 : 1, $1.name) }
        .map(\.node)
    }

    private nonisolated static func isEmpty(_ folder: URL) -> Bool {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))?.isEmpty == true
    }

    /// The notebook being read, to be shown when it is.
    private(set) var loading: URL?
    @ObservationIgnored private var reading: Task<Void, Never>?

    private func openSelection() {
        guard let url = selection, url.pathExtension == "ipynb" else { return }
        UserDefaults.standard.set(url, forKey: "LastNotebook")
        if let notebook = open[url] {
            warmUp(url)
            letGo(keeping: url)
            return notebook.checkDisk()
        }
        guard let server else { return }
        loading = url
        let root = root
        // A big notebook takes a while to read, so the window does not wait for it.
        reading = Task {
            let file = await Task.detached(priority: .userInitiated) { Result { try Notebook.read(url) } }.value
            if loading == url { loading = nil }
            // Passed over meanwhile, or opened another way.
            guard selection == url, open[url] == nil, self.server === server else { return }
            do { open[url] = try Notebook(url: url, root: root, server: server, file: file.get()) } catch {
                problem = "Could not open \(url.lastPathComponent). \(error.localizedDescription)"
                return
            }
            warmUp(url)
            letGo(keeping: url)
        }
    }

    /// The notebooks shown, the latest last.
    @ObservationIgnored private var shown: [URL] = []
    /// How many of the notebooks shown last stay open.
    static let kept = 8

    /// Older ones are let go when nothing would be lost, to free their memory. They are read again when shown.
    private func letGo(keeping url: URL) {
        shown.removeAll { $0 == url }
        shown.append(url)
        for old in shown.dropLast(Self.kept) {
            guard let notebook = open[old] else {
                shown.removeAll { $0 == old }
                continue
            }
            guard notebook.isIdle, !windowed.contains(notebook.id) else { continue }
            notebook.close()
            open[old] = nil
            shown.removeAll { $0 == old }
        }
    }

    /// Starts Python for a notebook that stays selected, but not for ones passed over in the sidebar.
    private func warmUp(_ url: URL) {
        Task {
            try? await Task.sleep(for: .seconds(1))
            if selection == url { await open[url]?.warmUp() }
        }
    }

    /// Beside a notebook, or in a folder.
    private func place(at url: URL?) -> URL {
        url.map { $0.pathExtension == "ipynb" ? $0.deletingLastPathComponent() : $0 } ?? root
    }

    func newNotebook() { newNotebook(at: target) }

    func newNotebook(at url: URL?) {
        do {
            let url = try Notebook.createFile(in: place(at: url))
            refreshNow()
            selection = url
        } catch { problem = "Could not create a notebook. \(error.localizedDescription)" }
    }

    // MARK: Opening from elsewhere

    /// File > Open.
    func askToOpen() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ipynb") ?? .json]
        panel.allowsMultipleSelection = true
        panel.message = "Notebooks from outside your notebooks folder are copied into it."
        guard panel.runModal() == .OK else { return }
        take(panel.urls, into: nil)
    }

    /// Opens notebooks from the Finder, a drop or File > Open. One that is in the notebooks folder is shown.
    /// One from elsewhere is copied in, as Python can only run where the notebooks are. The original stays.
    func take(_ urls: [URL], into place: URL?) {
        let top = root.standardizedFileURL.path + "/"
        let folder = self.place(at: place ?? target)
        var shown: URL?, copied: [String] = [], problems: [String] = []
        for url in urls where url.pathExtension.lowercased() == "ipynb" {
            if url.standardizedFileURL.path.hasPrefix(top) {
                shown = url.standardizedFileURL
                continue
            }
            let name = url.deletingPathExtension().lastPathComponent
            var new = folder.appendingPathComponent(name + ".ipynb"), number = 2
            while FileManager.default.fileExists(atPath: new.path) {
                new = folder.appendingPathComponent("\(name) \(number).ipynb")
                number += 1
            }
            do {
                try FileManager.default.copyItem(at: url, to: new)
                copied.append(new.deletingPathExtension().lastPathComponent)
                shown = new
            } catch { problems.append("Could not copy \(name). \(error.localizedDescription)") }
        }
        if urls.contains(where: { $0.pathExtension.lowercased() != "ipynb" }), shown == nil, problems.isEmpty {
            problems.append("Only notebooks, which end in .ipynb, can be opened.")
        }
        if !copied.isEmpty {
            refreshNow()
            notice = "Copied \(copied.joined(separator: ", ")) into “\(folder.lastPathComponent)”"
        }
        if let shown { selection = shown }
        if !problems.isEmpty { problem = problems.joined(separator: "\n") }
    }

    // MARK: Earlier versions

    /// File > Revert To: puts an earlier state of the shown notebook back. Its state now is kept, to go back to in turn.
    func revert(_ notebook: Notebook, to version: Versions.Version) {
        let url = notebook.url
        guard open[url] === notebook else { return }
        guard !notebook.isBusy, !notebook.tutorIsBusy else {
            problem = "Wait until the notebook has finished, then go back to the earlier version."
            return
        }
        // The notebook says what is wrong.
        guard notebook.save() else { return }
        do { try Versions.restore(version, to: url) } catch {
            problem = "Could not go back to that version. \(error.localizedDescription)"
            return
        }
        // Read again from the file. Its Python keeps running, with what it has.
        notebook.reload()
        notice = "This is \(notebook.name) as it was \(version.date.formatted(.relative(presentation: .named))). File > Revert To also has how it was just now."
    }

    // MARK: Search in notebooks

    /// A line a search found, as a row of the sidebar: its notebook, with the line after the #.
    static func row(_ hit: NotebookSearch.Hit) -> URL {
        var parts = URLComponents(url: hit.url, resolvingAgainstBaseURL: false)
        parts?.fragment = "\(hit.cell):\(hit.line)"
        return parts?.url ?? hit.url
    }

    /// The file a sidebar row is for: itself, or the notebook of a found line.
    static func file(_ row: URL) -> URL {
        guard row.fragment != nil, var parts = URLComponents(url: row, resolvingAgainstBaseURL: false) else { return row }
        parts.fragment = nil
        return parts.url ?? row
    }

    /// Shows the cell a search found, with the text marked.
    func show(_ hit: NotebookSearch.Hit, query: String) {
        selection = hit.url
        func reveal(_ notebook: Notebook) {
            if notebook.cells.indices.contains(hit.cell) { notebook.selection = notebook.cells[hit.cell].id }
            notebook.finder.use(query)
        }
        if let notebook = open[hit.url] { return reveal(notebook) }
        // One that is not open yet is being read.
        Task {
            await reading?.value
            if selection == hit.url, let notebook = open[hit.url] { reveal(notebook) }
        }
    }

    // MARK: Folders

    /// Set while asking for the name of a folder to make in it.
    var folderPlace: URL?

    func askForFolder(at url: URL?) { folderPlace = place(at: url) }

    func makeFolder(_ name: String) {
        guard let place = folderPlace else { return }
        folderPlace = nil
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        // The sidebar does not show these as folders.
        guard !name.hasPrefix("."), !name.contains(where: { "/:".contains($0) }), name.lowercased() != "node_modules",
              !name.lowercased().hasSuffix(".ipynb") else {
            problem = "“\(name)” cannot be the name of a folder."
            return
        }
        do {
            try FileManager.default.createDirectory(at: place.appendingPathComponent(name), withIntermediateDirectories: false)
            refreshNow()
        } catch { problem = "Could not create the folder. \(error.localizedDescription)" }
    }

    // MARK: Rename

    /// Set while asking for the notebook's new name.
    var renaming: URL?

    static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    /// The open notebooks that are this file, or in this folder.
    private func opened(at url: URL) -> [URL] {
        let inside = url.standardizedFileURL.path + "/"
        return open.keys.filter { $0 == url || $0.standardizedFileURL.path.hasPrefix(inside) }
    }

    /// Before a file or folder is moved away: its open notebooks must be saved and their tutor quiet.
    /// Returns what stands in the way, with the notebook that says more selected.
    private func readyToMove(_ url: URL, to verb: String) -> String? {
        for key in opened(at: url) {
            guard let notebook = open[key] else { continue }
            if notebook.tutorIsBusy { return "Wait until the tutor has answered, then \(verb) \(notebook.name)." }
            // The notebook says what is wrong.
            if !notebook.save() {
                selected = [key]
                return ""
            }
        }
        return nil
    }

    /// Renames a notebook, a folder, or another file.
    func rename(_ url: URL, to name: String) {
        renaming = nil
        let folder = Self.isFolder(url), notebook = !folder && url.pathExtension == "ipynb"
        var name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if notebook, name.lowercased().hasSuffix(".ipynb") { name = String(name.dropLast(6)) }
        let old = notebook ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
        let kind = folder ? "folder" : notebook ? "notebook" : "file"
        guard !name.isEmpty, name != old else { return }
        guard !name.hasPrefix("."), !name.contains(where: { "/:".contains($0) }),
              !folder || (name.lowercased() != "node_modules" && !name.lowercased().hasSuffix(".ipynb")) else {
            problem = "“\(name)” cannot be the name of a \(kind)."
            return
        }
        if let waiting = readyToMove(url, to: "rename") {
            if !waiting.isEmpty { problem = waiting }
            return
        }
        let new = url.deletingLastPathComponent().appendingPathComponent(notebook ? name + ".ipynb" : name)
        // Never over another file. The same name in other case is the same file.
        let failed = name.lowercased() == old.lowercased() ? Darwin.rename(url.path, new.path) : renamex_np(url.path, new.path, UInt32(RENAME_EXCL))
        guard failed == 0 else {
            problem = errno == EEXIST ? "There is already a \(kind) named “\(name)” here."
                : "Could not rename \(old). \(String(cString: strerror(errno)))"
            return
        }
        refreshNow()
        follow(url, to: new)
    }

    /// After a file was moved, or a folder with all that is in it.
    private func follow(_ url: URL, to new: URL) {
        let from = url.standardizedFileURL.path, to = new.standardizedFileURL.path
        func moved(_ old: URL) -> URL? {
            let path = old.standardizedFileURL.path
            if path == from { return new }
            return path.hasPrefix(from + "/") ? URL(fileURLWithPath: to + path.dropFirst(from.count)) : nil
        }
        for key in opened(at: url) {
            guard let there = moved(key) else { continue }
            open[key]?.moved(to: there)
            open[there] = open[key]
            open[key] = nil
        }
        if let last = UserDefaults.standard.url(forKey: "LastNotebook"), let there = moved(last) {
            UserDefaults.standard.set(there, forKey: "LastNotebook")
        }
        let shown = selection.flatMap(moved)
        if selected.contains(where: { moved($0) != nil }) { selected = Set(selected.map { moved($0) ?? $0 }) }
        if let shown { selection = shown }
    }

    // MARK: Print

    /// One that is not open is only read.
    func print(_ url: URL) {
        do { Printing.print(try open[url] ?? Notebook(url: url, root: root, server: nil)) } catch {
            problem = "Could not print \(url.lastPathComponent). \(error.localizedDescription)"
        }
    }

    // MARK: Move

    /// Moves notebooks to a folder, or beside a notebook. Without a place, to the top.
    func move(_ urls: [URL], to place: URL?) {
        let folder = self.place(at: place)
        var moved: [(old: URL, new: URL)] = [], problems: [String] = []
        let into = folder.standardizedFileURL.path
        for url in urls where url.deletingLastPathComponent().standardizedFileURL.path != into {
            let name = url.pathExtension == "ipynb" ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
            // Not a folder into itself.
            let own = url.standardizedFileURL.path
            guard into != own, !into.hasPrefix(own + "/") else { continue }
            if let waiting = readyToMove(url, to: "move") {
                if !waiting.isEmpty { problems.append(waiting) }
                continue
            }
            let new = folder.appendingPathComponent(url.lastPathComponent)
            // Never over another file.
            guard renamex_np(url.path, new.path, UInt32(RENAME_EXCL)) == 0 else {
                problems.append(errno == EEXIST ? "There is already “\(name)” in “\(folder.lastPathComponent)”."
                    : "Could not move \(name). \(String(cString: strerror(errno)))")
                continue
            }
            moved.append((url, new))
        }
        if !moved.isEmpty {
            refreshNow()
            for (old, new) in moved { follow(old, to: new) }
        }
        if !problems.isEmpty { problem = problems.joined(separator: "\n") }
    }

    // MARK: Delete

    /// Set while asking whether to delete them.
    var deleting: [URL] = []

    /// Notebooks, folders and other files. Never the notebooks folder itself, and not what is in a folder that goes anyway.
    func askToDelete(_ urls: Set<URL>) {
        let top = root.standardizedFileURL.path
        let paths = urls.map(\.standardizedFileURL.path).filter { $0 != top }
        deleting = urls.filter { url in
            let path = url.standardizedFileURL.path
            return path != top && !paths.contains { path.hasPrefix($0 + "/") }
        }.sorted { $0.path < $1.path }
    }

    /// Moves notebooks, folders and files to the Trash.
    func delete(_ urls: [URL], trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        // What cannot be saved would be lost. The notebook says what is wrong.
        for url in urls.flatMap(opened(at:)) {
            guard let notebook = open[url], !notebook.save() else { continue }
            selected = [url]
            return
        }
        var gone: Set<URL> = [], problems: [String] = []
        for url in urls {
            let inside = opened(at: url)
            do { try trash(url) } catch {
                let name = url.pathExtension == "ipynb" ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
                problems.append("Could not delete \(name). \(error.localizedDescription)")
                continue
            }
            gone.insert(url)
            for key in inside {
                gone.insert(key)
                open[key]?.close()
            }
        }
        if let selection, gone.contains(selection) { self.selection = nil } else { selected.subtract(gone) }
        for url in gone {
            open[url] = nil
            if UserDefaults.standard.url(forKey: "LastNotebook") == url { UserDefaults.standard.removeObject(forKey: "LastNotebook") }
        }
        if !problems.isEmpty { problem = problems.joined(separator: "\n") }
        refreshNow()
    }

    // MARK: Practice notebooks

    struct PracticePlace: Identifiable {
        let folder: URL
        var id: URL { folder }
    }

    /// Set while the prompt for a practice notebook is shown.
    var practice: PracticePlace?

    func newPractice(at url: URL?) { practice = PracticePlace(folder: place(at: url)) }

    func finishPractice(_ made: Practice?) {
        practice = nil
        guard let made else { return }
        refreshNow()
        selection = made.url
        if made.cutOff { notice = "The practice notebook got too long and stops early. Ask the tutor to go on with it." }
    }

    // MARK: What the tutor made

    /// The notebook at a file if it is open, for the tutor to write into what is not saved yet.
    func opened(_ url: URL) -> Notebook? {
        let path = url.standardizedFileURL.path
        return open.first { $0.key.standardizedFileURL.path == path }?.value
    }

    /// Shows a notebook or a folder that the tutor made or wrote into.
    func show(_ made: Tutor.Made) {
        let url = made.url(in: root)
        guard FileManager.default.fileExists(atPath: url.path) else {
            problem = "\(made.name) is no longer there."
            return
        }
        refreshNow()
        // As the sidebar has it, so that an open notebook is found again.
        selection = Self.find(url, in: files) ?? url
    }

    /// Asks before it goes to the Trash.
    func remove(_ made: Tutor.Made) {
        let url = made.url(in: root)
        guard FileManager.default.fileExists(atPath: url.path) else {
            problem = "\(made.name) is no longer there."
            return
        }
        refreshNow()
        askToDelete([Self.find(url, in: files) ?? url])
    }

    private static func find(_ url: URL, in nodes: [FileNode]) -> URL? {
        let path = url.standardizedFileURL.path
        for node in nodes {
            if node.url.standardizedFileURL.path == path { return node.url }
            if let children = node.children, let found = find(url, in: children) { return found }
        }
        return nil
    }

    func becameActive() {
        guard phase == .ready else { return }
        refresh()
        open.values.forEach { $0.checkDisk() }
    }

    // MARK: Quit

    /// Returns false to keep the app open.
    func prepareToQuit() -> Bool {
        for notebook in open.values where !notebook.save() {
            selection = notebook.url
            return false
        }
        let busy = open.values.filter(\.isBusy)
        guard !busy.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "\(busy.map(\.name).joined(separator: ", ")) is still running code."
        alert.informativeText = "Quitting stops it and clears its variables."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
