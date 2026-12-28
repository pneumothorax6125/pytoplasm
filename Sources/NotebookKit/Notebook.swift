import Foundation
import Observation
import ShellCore

@MainActor @Observable
public final class Cell: Identifiable {
    public enum Kind: String, CaseIterable, Sendable { case code, markdown, raw }
    public enum RunState: Sendable { case none, queued, running }
    public struct InputRequest: Equatable, Sendable {
        public let prompt: String
        public let password: Bool
    }

    public let id = UUID()
    public internal(set) var kind: Kind { didSet { updateHeading() } }
    public internal(set) var source: String { didSet { updateHeading(); updateEdited() } }
    /// The level of the heading a Markdown cell begins with, from 1. Nil for all other cells.
    /// Kept apart from the source, so that what depends on it is not updated with every typed letter.
    public private(set) var heading: Int?
    /// Whether a plain `%%sql` line is shown in the editor, rather than a badge in its place. Not kept in the file.
    public var showsMagic = false
    /// Whether the cells under this heading are folded away.
    public internal(set) var isCollapsed = false {
        didSet { if isCollapsed != oldValue { collapseChanged = true } }
    }
    @ObservationIgnored private var collapseChanged = false
    /// Where JupyterLab keeps it in a cell's metadata.
    static let collapsedKey = "jp-MarkdownHeadingCollapsed"

    private func updateHeading() {
        let level = kind == .markdown ? Self.headingLevel(source) : nil
        if level != heading { heading = level }
    }

    /// The number of `#` the first line with text begins with, if they are followed by a space.
    static func headingLevel(_ source: String) -> Int? {
        guard let line = source.split(separator: "\n").first(where: { !$0.allSatisfy(\.isWhitespace) }) else { return nil }
        let text = line.drop { $0 == " " }
        let marks = text.prefix { $0 == "#" }.count
        guard (1...6).contains(marks), text.dropFirst(marks).first == " " else { return nil }
        return marks
    }

    /// The heading's words, without the `#`.
    public var headingTitle: String {
        guard heading != nil, let line = source.split(separator: "\n").first(where: { !$0.allSatisfy(\.isWhitespace) }) else { return "" }
        return line.drop { $0 == " " || $0 == "#" }.trimmingCharacters(in: .whitespaces)
    }

    public private(set) var items: [CellOutput]
    /// The outputs as they are saved.
    public var outputs: [JSON] { items.map(\.json) }
    public internal(set) var executionCount: Int?
    /// When the last run began, and how long it took once it ended. Saved as JupyterLab records it.
    public internal(set) var started: Date?
    public internal(set) var duration: TimeInterval?
    public internal(set) var run = RunState.none

    /// The code as it last ran in the Python that runs now. Nil if it has not run there. Not kept in the file.
    @ObservationIgnored private var ranSource: String?
    /// Whether the code was changed since it ran, so that its output, and what Python knows, are of other code.
    /// Kept apart from the source, like the heading, so that the mark is not updated with every typed letter.
    public private(set) var editedSinceRun = false
    /// Whether a cell above ran after this one did, so that this one's output may be of what was there before.
    public internal(set) var ranBeforeAbove = false
    /// Whether it ran in the Python that runs now.
    var hasRun: Bool { ranSource != nil }

    private func updateEdited() {
        let edited = kind == .code && ranSource != nil && ranSource != source
        if edited != editedSinceRun { editedSinceRun = edited }
    }

    /// It ran, as `code`. Typing while it ran counts as a change since.
    func noteRan(_ code: String) {
        ranSource = code
        updateEdited()
    }

    /// The error its last run ended with, for the help offered under it. Nil while it runs.
    public private(set) var failure: CellError?
    /// Whether it is the check of a practice exercise that ran and did not pass yet, so that a hint is offered.
    public private(set) var checkIsOpen = false

    /// Read from the outputs once they are whole, not each time the cell is drawn.
    func updateHelp() {
        let saved: [JSON] = kind == .code ? outputs : []
        let error = CellError(outputs: saved)
        if error != failure { failure = error }
        let open = practiceTopic != nil && !saved.isEmpty && PracticeRecord.outcome(saved).map { $0.solved < $0.of } == true
        if open != checkIsOpen { checkIsOpen = open }
    }

    /// Python has started anew, and knows nothing of this cell.
    func forgetRun() {
        ranSource = nil
        updateEdited()
        if ranBeforeAbove { ranBeforeAbove = false }
    }
    public internal(set) var input: InputRequest?
    /// The notebook's selection and editing, so that a cell's view watches nothing but its own cell.
    public internal(set) var isSelected = false
    public internal(set) var isEditing = false
    /// One of several selected cells.
    public internal(set) var isMarked = false
    /// Markdown shows its rendered form until it is edited.
    public var rendered = true

    /// Conversations with the tutor that were kept in this cell, as they used to be. The notebook takes them.
    @ObservationIgnored let oldTutorHistory: [JSON]

    /// Everything in the file that this app does not model, kept as it was.
    @ObservationIgnored private var raw: JSON
    @ObservationIgnored private let originalSource: String

    /// The pictures kept in a Markdown cell, as the file has them.
    public var attachments: JSON? { raw["attachments"] }
    @ObservationIgnored private var clearOnNext = false

    /// The topic of a practice notebook's check cell, whose runs the app notes quietly in the practice record.
    /// Kept in the cell's metadata, where the tutor puts it when it writes the cell.
    public var practiceTopic: String? {
        raw["metadata"]?[Self.appKey]?["check"]?.string.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    }
    static let appKey = "pytoplasm"

    func setPracticeTopic(_ topic: String) {
        var metadata = raw["metadata"] ?? .dict([:])
        var own = metadata[Self.appKey] ?? .dict([:])
        own["check"] = .string(topic.trimmingCharacters(in: .whitespacesAndNewlines))
        metadata[Self.appKey] = own
        raw["metadata"] = metadata
    }

    /// The cell's id in the file, from nbformat 4.5 on.
    var fileID: String? { raw["id"]?.string }

    init(_ raw: JSON) throws {
        guard let kind = Kind(rawValue: raw["cell_type"]?.string ?? ""), let source = raw["source"]?.text else {
            throw KitError("The notebook has a cell this app does not understand.")
        }
        self.raw = raw
        self.kind = kind
        self.source = source
        originalSource = source
        oldTutorHistory = raw.tutorHistory
        items = (raw["outputs"]?.array ?? []).map { CellOutput($0, saved: true) }
        executionCount = raw["execution_count"]?.int
        if let timing = raw["metadata"]?["execution"],
           let start = timing["iopub.execute_input"]?.string.flatMap(Self.time),
           let end = timing["shell.execute_reply"]?.string.flatMap(Self.time), end >= start {
            started = start
            duration = end.timeIntervalSince(start)
        }
        updateHeading()
        if raw["metadata"]?[Self.collapsedKey]?.bool == true {
            isCollapsed = true
            collapseChanged = false
        }
        updateHelp()
    }

    static func new(_ kind: Kind, source: String = "", withID: Bool) -> Cell {
        var raw: [String: JSON] = ["cell_type": .string("code"), "metadata": .dict([:]), "source": .array([])]
        if withID { raw["id"] = .string(newID()) }
        let cell = try! Cell(.dict(raw))
        cell.kind = kind
        cell.source = source
        cell.rendered = false
        return cell
    }

    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format
    }()

    static func time(_ text: String) -> Date? {
        iso.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// A run began: the kernel took the code.
    func began(at date: Date = Date()) {
        started = date
        duration = nil
    }

    /// The run ended. The times go in the cell's metadata, under `execution`.
    func ended(at date: Date = Date()) {
        guard let started else { return }
        duration = max(0, date.timeIntervalSince(started))
        var metadata = raw["metadata"] ?? .dict([:])
        var timing = metadata["execution"] ?? .dict([:])
        timing["iopub.execute_input"] = .string(Self.iso.string(from: started))
        timing["shell.execute_reply"] = .string(Self.iso.string(from: date))
        metadata["execution"] = timing
        raw["metadata"] = metadata
    }

    static func newID() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased() }

    /// Without the conversations it kept, which are the notebook's now.
    var json: JSON { json(withOldTutor: false) }

    /// With `withOldTutor`, as the file had it, for a notebook that has not taken the cells' conversations yet.
    func json(withOldTutor: Bool) -> JSON {
        var out = raw
        out["cell_type"] = .string(kind.rawValue)
        if source != originalSource || out["source"] == nil { out["source"] = JSON.lines(source) }
        if kind == .code {
            out["outputs"] = .array(outputs.map { $0.members?.contains { $0.key == "transient" } == true ? Self.stripped($0) : $0 })
            out["execution_count"] = executionCount.map { .int($0) } ?? .null
        } else {
            out["outputs"] = nil
            out["execution_count"] = nil
        }
        if !withOldTutor { out.removeTutorHistory() }
        if collapseChanged {
            var metadata = out["metadata"] ?? .dict([:])
            metadata[Self.collapsedKey] = isCollapsed && heading != nil ? .bool(true) : nil
            out["metadata"] = metadata
        }
        return out
    }

    private static func stripped(_ output: JSON) -> JSON {
        var output = output
        output["transient"] = nil
        return output
    }

    // MARK: Undo

    /// A cell as it was before a change to the notebook, to put it back.
    struct Memo {
        let kind: Kind
        let items: [CellOutput]
        let executionCount: Int?
        let started: Date?
        let duration: TimeInterval?
        let rendered: Bool
        let source: String
        /// The source after the change. Typing since then is kept, so the source is put back only if it is still this.
        var sourceAfter: String
    }

    var memo: Memo {
        // Most changes leave the source alone.
        Memo(kind: kind, items: items, executionCount: executionCount, started: started, duration: duration,
             rendered: rendered, source: source, sourceAfter: source)
    }

    func restore(_ memo: Memo) {
        guard run == .none else { return }
        kind = memo.kind
        items = memo.items
        executionCount = memo.executionCount
        started = memo.started
        duration = memo.duration
        rendered = memo.rendered
        if memo.sourceAfter == source { source = memo.source }
        clearOnNext = false
        updateHelp()
    }

    // MARK: Output

    func clearOutputs() {
        if !items.isEmpty { items = [] }
        clearOnNext = false
        if failure != nil { failure = nil }
        if checkIsOpen { checkIsOpen = false }
    }

    func apply(_ event: KernelClient.Event) {
        switch event {
        case .started(let count):
            executionCount = count
            began()
        case .output(let output):
            if clearOnNext { clearOutputs() }
            append(output)
        case .clear(let wait):
            if wait { clearOnNext = true } else { clearOutputs() }
        case .update(let id, let output): update(id, output)
        case .input(let prompt, let password): input = InputRequest(prompt: prompt, password: password)
        }
    }

    func update(_ id: String, _ output: JSON) {
        for item in items where item.stream == nil && item.json["transient"]?["display_id"]?.string == id {
            item.replace(data: Self.split(output)["data"], metadata: output["metadata"])
        }
    }

    private func append(_ output: JSON) {
        if output["output_type"]?.string == "stream", let last = items.last?.stream, last.name == output["name"] {
            last.append(output["text"]?.text ?? "")
        } else {
            items.append(CellOutput(Self.split(output)))
        }
    }

    /// Stores text as lists of lines, as Jupyter does.
    private static func split(_ output: JSON) -> JSON {
        var output = output
        if let text = output["text"]?.string { output["text"] = JSON.lines(text) }
        if case .object(let members)? = output["data"] {
            output["data"] = .object(members.map {
                guard !$0.key.hasSuffix("json"), let text = $0.value.string else { return $0 }
                return .init(key: $0.key, value: JSON.lines(text))
            })
        }
        return output
    }
}

@MainActor @Observable
public final class Notebook: Identifiable {
    public private(set) var url: URL
    public let root: URL
    public private(set) var cells: [Cell]
    public var selection: Cell.ID? {
        didSet {
            for cell in cells where cell.isSelected != (cell.id == selection) { cell.isSelected.toggle() }
            // What is selected is shown, also under a heading that was folded.
            if let selection { unfold(around: selection) }
            // Selecting one cell ends a selection of several.
            guard !extending else { return }
            anchor = selection
            mark([])
        }
    }
    /// Where a selection of several cells began. It reaches from there to `selection`.
    @ObservationIgnored private var anchor: Cell.ID?
    @ObservationIgnored private var extending = false
    /// The selected cells when there are several, the one in `selection` among them. Empty for one.
    public private(set) var marked: Set<Cell.ID> = []

    private func mark(_ ids: Set<Cell.ID>) {
        if marked != ids { marked = ids }
        for cell in cells where cell.isMarked != ids.contains(cell.id) { cell.isMarked.toggle() }
    }

    // MARK: Headings

    /// For each cell under a folded heading, that heading.
    private var folded: [Cell.ID: Cell] {
        var out: [Cell.ID: Cell] = [:]
        var under: (cell: Cell, level: Int)?
        for cell in cells {
            if let top = under {
                if let level = cell.heading, level <= top.level { under = nil } else { out[cell.id] = top.cell; continue }
            }
            if cell.isCollapsed, let level = cell.heading { under = (cell, level) }
        }
        return out
    }

    /// The cells that are shown: all but those under a folded heading.
    public var visibleCells: [Cell] {
        guard cells.contains(where: \.isCollapsed) else { return cells }
        let hidden = folded
        return cells.filter { hidden[$0.id] == nil }
    }

    /// How many cells a folded heading hides.
    public func hiddenCount(under cell: Cell) -> Int { folded.values.filter { $0 === cell }.count }

    /// Folds the cells under a heading away, or shows them again.
    public func toggleCollapsed(_ cell: Cell) {
        guard cell.heading != nil else { return }
        cell.isCollapsed.toggle()
        // The selection does not stay on a cell that is no longer shown.
        if cell.isCollapsed, let selection, folded[selection] != nil {
            editing = nil
            self.selection = cell.id
        }
        touch()
    }

    /// The heading whose section the selected cell is in: itself if it is an open heading, else the nearest above it
    /// of a higher level. Left arrow and Cell > Fold Section.
    public var foldableHeading: Cell? {
        guard let cell = selectedCell, let index = cells.firstIndex(where: { $0 === cell }) else { return nil }
        if cell.heading != nil, !cell.isCollapsed { return cell }
        let level = cell.heading ?? 7
        return cells[..<index].last { ($0.heading ?? 7) < level }
    }

    /// Folds the section the selected cell is in. Returns false if it is in none.
    @discardableResult public func foldSelected() -> Bool {
        guard let heading = foldableHeading else { return false }
        if !heading.isCollapsed { toggleCollapsed(heading) }
        selection = heading.id
        return true
    }

    /// Shows the cells under the selected heading again. Returns false if it is not folded.
    @discardableResult public func unfoldSelected() -> Bool {
        guard let cell = selectedCell, cell.isCollapsed, cell.heading != nil else { return false }
        toggleCollapsed(cell)
        return true
    }

    private func unfold(around id: Cell.ID) {
        guard cells.contains(where: \.isCollapsed) else { return }
        while let heading = folded[id] { heading.isCollapsed = false }
    }

    public struct OutlineItem: Identifiable, Equatable, Sendable {
        public let id: Cell.ID
        public let level: Int
        public let title: String
    }

    /// The notebook's headings, in order.
    public var outline: [OutlineItem] {
        cells.compactMap { cell in cell.heading.map { OutlineItem(id: cell.id, level: $0, title: cell.headingTitle) } }
    }

    /// Selects a cell, which scrolls to it.
    public func show(_ id: Cell.ID) {
        editing = nil
        selection = id
    }

    /// All selected cells, from the top.
    public var selectedCells: [Cell] {
        marked.isEmpty ? [selectedCell].compactMap { $0 } : cells.filter { marked.contains($0.id) }
    }

    /// Selects every cell from where the selection began to this one, as Shift-click does.
    public func extendSelection(to cell: Cell) {
        guard let from = cells.firstIndex(where: { $0.id == (anchor ?? selection) }),
              let to = cells.firstIndex(where: { $0 === cell }) else { return selection = cell.id }
        let start = anchor ?? selection
        extending = true
        selection = cell.id
        extending = false
        anchor = start
        mark(from == to ? [] : Set(cells[min(from, to)...max(from, to)].map(\.id)))
    }

    /// Shift-J and Shift-K.
    @discardableResult
    public func extendSelection(offset: Int) -> Bool {
        guard let index = selectionIndex, cells.indices.contains(index + offset) else { return false }
        editing = nil
        extendSelection(to: cells[index + offset])
        return true
    }

    public func selectAll() {
        guard let first = cells.first, let last = cells.last else { return }
        editing = nil
        selection = first.id
        extendSelection(to: last)
    }

    /// Selects these cells, which lie together, the last of them shown as the selection.
    private func select(_ list: [Cell]) {
        guard let first = list.first, let last = list.last else { return }
        selection = first.id
        if list.count > 1 { extendSelection(to: last) }
    }
    /// The cell whose editor should take the keyboard. Cleared when editing ends.
    public var editing: Cell.ID? {
        didSet { for cell in cells where cell.isEditing != (cell.id == editing) { cell.isEditing.toggle() } }
    }
    public private(set) var dirty = false
    public private(set) var status = "not started"
    public var problem: String?
    /// Set when another program changed the file after it was opened.
    public var conflict = false
    /// Whether to ask before forgetting the tutor's conversations.
    public var asksToClearTutor = false
    /// The question being typed, whichever cell it will be about.
    public var question = ""
    public let finder = NotebookFinder()
    /// ipywidgets shown in outputs.
    public let widgets = WidgetStore()
    public let debugger = Debugger()
    /// The tables of the database SQL cells use, as `name(column TYPE, …)`, after the last cell that ran SQL. For the tutor.
    public private(set) var sqlTables: [String] = []

    /// Turns the debugger on, starting Python first if needed, or off.
    public func setDebugging(_ on: Bool) async {
        if on {
            guard await startKernel() else { return }
            await debugger.start()
        } else {
            await debugger.stop()
        }
    }
    let claude: ClaudeCode

    /// The conversations with the tutor, about what is selected or about the notebook as a whole.
    /// They are kept in the notebook's metadata.
    public let tutor = Tutor()

    /// Takes the conversations from the file. Those that older versions kept in the cells come along.
    private func loadTutor() {
        oldTutorHistory = cells.flatMap(\.oldTutorHistory)
        tutor.load(raw.tutorHistory + oldTutorHistory, mixed: !oldTutorHistory.isEmpty)
    }

    /// What the cells kept when the file was read.
    @ObservationIgnored private var oldTutorHistory: [JSON] = []

    /// Whether the file gets all conversations in the notebook's own place, and none in a cell. Not as long as nothing
    /// about them changed, so that a notebook that is only opened, or edited and put back, is written byte for byte.
    /// A cell that was deleted or moved counts: what it kept would be lost with it, or come out of order.
    private var takesOldTutorHistory: Bool { tutor.changed || cells.flatMap(\.oldTutorHistory) != oldTutorHistory }
    // MARK: Trust

    /// Whether scripts in output that was saved in the file may run: the app wrote the file, or the student said so.
    public private(set) var trusted = true

    private var hasSavedScripts: Bool { cells.contains { $0.items.contains { $0.saved && $0.hasScript } } }

    /// Whether there is saved output whose scripts are held back.
    public var blocksScripts: Bool { !trusted && hasSavedScripts }

    /// The student trusts where the notebook came from.
    public func trust() {
        guard !trusted else { return }
        trusted = true
        // Also if nothing is changed and saved after this.
        if !dirty { Trust.remember(lastSaved) }
    }

    /// Whether the file as it is written now holds only what was made here or trusted.
    private var canBeKnown: Bool { trusted || !hasSavedScripts }

    /// Whether the tutor is answering, about the notebook or any cell.
    public var tutorIsBusy: Bool { tutor.isBusy }

    @ObservationIgnored private var raw: JSON
    @ObservationIgnored private var lastSaved: Data
    @ObservationIgnored private var kernel: KernelClient?
    @ObservationIgnored private let server: JupyterServer?
    /// The Python environment the notebook's server runs in.
    public var venv: URL? { server?.venv }
    @ObservationIgnored private var starting: Task<Bool, Never>?
    @ObservationIgnored private var queue: [Cell] = []
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var autosave: Task<Void, Never>?

    /// Not the URL, which changes when the notebook is renamed.
    public nonisolated let id = UUID()
    public var name: String { url.deletingPathExtension().lastPathComponent }
    public var isBusy: Bool { cells.contains { $0.run != .none } }
    public var selectedCell: Cell? { cells.first { $0.id == selection } }

    // MARK: Undo

    /// The notebook's cells before a change: which there were, in what order, and how the changed ones were.
    private struct Step {
        let name: String
        let cells: [Cell]
        var memos: [Cell.ID: Cell.Memo]
        let selection: Cell.ID?
        let marked: Set<Cell.ID>
    }

    private var undone: [Step] = []
    private var redone: [Step] = []
    /// What Undo would take back, such as "Delete Cell". Nil if nothing.
    public var undoName: String? { undone.last?.name }
    public var redoName: String? { redone.last?.name }
    public var canUndo: Bool { !undone.isEmpty }
    public var canRedo: Bool { !redone.isEmpty }
    public var canUndoDelete: Bool { canUndo }
    /// Set for a moment after cells were deleted, for the page to offer to bring them back.
    public var undoNotice: String?

    private func step(_ name: String, changing changed: [Cell]) -> Step {
        Step(name: name, cells: cells, memos: Dictionary(uniqueKeysWithValues: changed.map { ($0.id, $0.memo) }),
             selection: selection, marked: marked)
    }

    /// Call before changing which cells there are, their order, or the kind, outputs or source of `changed`.
    private func willChange(_ name: String, _ changed: [Cell] = []) {
        undone.append(step(name, changing: changed))
        if undone.count > 100 { undone.removeFirst() }
        redone = []
    }

    /// Call after a change that wrote the source of cells, so that typing after it survives an undo.
    private func didChangeSources() {
        guard var last = undone.popLast() else { return }
        for cell in cells where last.memos[cell.id] != nil { last.memos[cell.id]?.sourceAfter = cell.source }
        undone.append(last)
    }

    public func undo() {
        guard let step = undone.last, let back = apply(step) else { return }
        undone.removeLast()
        redone.append(back)
    }

    public func redo() {
        guard let step = redone.last, let back = apply(step) else { return }
        redone.removeLast()
        undone.append(back)
    }

    public func undoDelete() { undo() }

    /// Puts the cells back as they were. Returns the step that takes this back in turn.
    private func apply(_ step: Step) -> Step? {
        // A cell that runs stays where it is.
        let kept = Set(step.cells.map(\.id)), here = Set(cells.map(\.id))
        guard !cells.contains(where: { $0.run != .none && (!kept.contains($0.id) || step.memos[$0.id] != nil) }) else {
            problem = "Wait until the code has run, then undo."
            return nil
        }
        let changed = (cells + step.cells.filter { !here.contains($0.id) }).filter { step.memos[$0.id] != nil }
        var back = self.step(step.name, changing: changed)
        editing = nil
        cells = step.cells
        for cell in cells { if let memo = step.memos[cell.id] { cell.restore(memo) } }
        for cell in changed { back.memos[cell.id]?.sourceAfter = cell.source }
        selection = step.selection.flatMap { id in cells.contains { $0.id == id } ? id : nil } ?? cells.first?.id
        let group = cells.filter { step.marked.contains($0.id) }
        if group.count > 1 { select(group) }
        undoNotice = nil
        touch()
        return back
    }

    /// A notebook's file, read and checked. A big one takes a while, so opening does this off the main thread.
    public struct File: Sendable {
        let data: Data
        let json: JSON
        let trusted: Bool
        fileprivate let stamp: Stamp?
    }

    public nonisolated static func read(_ url: URL) throws -> File {
        // Taken before reading, so a change in between is seen the next time.
        let stamp = stamp(url)
        let data = try Data(contentsOf: url)
        let json = try JSON.parse(data)
        guard json["nbformat"]?.int == 4, json["cells"]?.array != nil else {
            throw KitError("This notebook uses an older format that this app cannot edit.")
        }
        return File(data: data, json: json, trusted: Trust.isKnown(data), stamp: stamp)
    }

    public convenience init(url: URL, root: URL, server: JupyterServer?, claude: ClaudeCode = ClaudeCode()) throws {
        try self.init(url: url, root: root, server: server, claude: claude, file: Self.read(url))
    }

    public init(url: URL, root: URL, server: JupyterServer?, claude: ClaudeCode = ClaudeCode(), file: File) throws {
        self.claude = claude
        self.url = url
        self.root = root
        self.server = server
        lastSaved = file.data
        raw = file.json
        cells = try (file.json["cells"]?.array ?? []).map { try Cell($0) }
        trusted = file.trusted
        // So the first look at the file does not read it all.
        seen = file.stamp
        loadTutor()
        kernelName = raw["metadata"]?["kernelspec"]?["name"]?.string ?? "python3"
        selection = cells.first?.id
        cells.first?.isSelected = true
        finder.attach(self)
    }

    public static func createFile(in folder: URL) throws -> URL {
        try createFile(in: folder, name: "Untitled", numbered: { "\($0)\($1)" }, cells: [(.code, "")])
    }

    static func createFile(in folder: URL, name: String, numbered: (String, Int) -> String,
                           cells: [(Cell.Kind, String)]) throws -> URL {
        var url = folder.appendingPathComponent(name + ".ipynb")
        var n = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(numbered(name, n) + ".ipynb")
            n += 1
        }
        let json = JSON.dict([
            "cells": .array(cells.map { Cell.new($0.0, source: $0.1, withID: true).json }),
            "metadata": .dict(["kernelspec": .dict([
                "display_name": .string("Python 3 (ipykernel)"), "language": .string("python"), "name": .string("python3"),
            ])]),
            "nbformat": .int(4), "nbformat_minor": .int(5),
        ])
        try (json.serialized() + Data("\n".utf8)).write(to: url, options: .withoutOverwriting)
        return url
    }

    // MARK: Saving

    public var data: Data { file.serialized() + Data("\n".utf8) }

    /// The notebook as its file has it.
    private var file: JSON {
        var out = raw
        let taken = takesOldTutorHistory
        out["cells"] = .array(cells.map { $0.json(withOldTutor: !taken) })
        if taken { out.setTutorHistory(tutor.saved) }
        return out
    }

    /// Counts the changes, to tell whether a save that took a while still wrote the latest.
    @ObservationIgnored private var edits = 0

    private func touch() {
        updateRunOrder()
        edits += 1
        if !dirty { dirty = true }
        autosave?.cancel()
        scheduleSave(after: 2)
    }

    /// Marks the code cells that ran before a cell above them did, in the Python that runs now. Run from the top,
    /// none is marked. Cheap enough for every change: it reads no text.
    private func updateRunOrder() {
        var latest = 0
        for cell in cells where cell.kind == .code {
            guard cell.hasRun, let count = cell.executionCount else {
                if cell.ranBeforeAbove { cell.ranBeforeAbove = false }
                continue
            }
            if cell.ranBeforeAbove != (count < latest) { cell.ranBeforeAbove = count < latest }
            latest = max(latest, count)
        }
    }

    /// Python stopped or started anew: nothing has run in it.
    private func forgetRuns() { for cell in cells { cell.forgetRun() } }

    func tutorChanged() { touch() }

    public var hasTutorHistory: Bool { tutor.hasHistory }

    /// Forgets the conversations.
    public func clearTutorHistory() {
        tutor.clear()
        touch()
    }

    /// For output while code runs. Unlike typing, it does not put the save off again and again.
    private func touchOutput() {
        edits += 1
        if !dirty { dirty = true }
        if autosave == nil { scheduleSave(after: 10) }
    }

    private func scheduleSave(after seconds: Double) {
        autosave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            autosave = nil
            // With a conflict, the question is already on screen.
            if !conflict { saveInBackground() }
        }
    }

    /// Writes files one after another, off the main thread, and keeps what came of it until the notebook takes it.
    private final class Disk: @unchecked Sendable {
        struct Outcome {
            let edits: Int
            var data: Data?
            var stamp: Stamp?
            var conflict = false
            var problem: String?
        }

        let queue = DispatchQueue(label: "pytoplasm.save", qos: .utility)
        private let lock = NSLock()
        private var outcomes: [Outcome] = []

        func put(_ outcome: Outcome) { lock.withLock { outcomes.append(outcome) } }
        func take() -> [Outcome] { lock.withLock { defer { outcomes = [] }; return outcomes } }
    }

    @ObservationIgnored private let disk = Disk()
    @ObservationIgnored private var writing = false
    /// Counts the writes and reloads, for what shows the earlier versions kept on disk.
    public private(set) var saves = 0
    /// Cmd-S asked while a write was on its way, so the next follows at once.
    @ObservationIgnored private var again = false
    /// For tests, to hold the writes up.
    var saveQueue: DispatchQueue { disk.queue }

    /// Cmd-S. Writes off the main thread, like the autosave, so a notebook with many plots does not freeze.
    /// Quitting, moving and the like use `save()`, which waits for the file to be written.
    public func saveSoon() {
        guard !closed, dirty, !conflict else { return }
        autosave?.cancel()
        autosave = nil
        if writing { again = true } else { saveInBackground() }
    }

    /// The autosave. A notebook with many plots takes a while to turn into text and to write, so only gathering
    /// the cells happens here, and the rest where it does not hold up typing.
    private func saveInBackground() {
        guard !closed, dirty, !conflict else { return }
        // One at a time. The one that is on its way saves again if there were changes since.
        guard !writing else { return }
        writing = true
        let json = file, known = canBeKnown
        let url = url, lastSaved = lastSaved, seen = seen, edits = edits, disk = disk
        disk.queue.async { [weak self] in
            var outcome = Disk.Outcome(edits: edits)
            if Self.changed(url, since: lastSaved, seen: seen) {
                outcome.conflict = true
            } else {
                do {
                    // What is saved over can be gone back to, under File > Revert To.
                    Versions.keep(url)
                    let data = json.serialized() + Data("\n".utf8)
                    try data.write(to: url, options: .atomic)
                    if known { Trust.remember(data) }
                    outcome.data = data
                    outcome.stamp = Self.stamp(url)
                } catch {
                    outcome.problem = "Could not save. \(error.localizedDescription)"
                }
            }
            disk.put(outcome)
            Task { @MainActor in self?.finishWrites() }
        }
    }

    /// Takes what the background saves did.
    private func finishWrites() {
        for outcome in disk.take() {
            writing = false
            if let problem = outcome.problem { self.problem = problem }
            if outcome.conflict { conflict = true }
            guard let data = outcome.data else { continue }
            lastSaved = data
            seen = outcome.stamp
            saves += 1
            if outcome.edits == edits { dirty = false } else if autosave == nil, !closed { scheduleSave(after: again ? 0 : 2) }
            again = false
        }
    }

    /// Whether another program wrote the file. An unchanged file is not read: its time, size and number tell.
    private nonisolated static func changed(_ url: URL, since lastSaved: Data, seen: Stamp?) -> Bool {
        if let seen, stamp(url) == seen { return false }
        // A missing file is written again.
        guard let onDisk = try? Data(contentsOf: url) else { return false }
        return onDisk != lastSaved
    }

    /// Its file was moved there. Python keeps running.
    public func moved(to new: URL) {
        Versions.moved(from: url, to: new)
        url = new
        seen = nil
        // The next question starts Claude Code again, told not to edit the file at its new place.
        if !tutor.isBusy { tutor.cancel() }
    }

    // MARK: Kinds of kernel

    /// The kernelspec in the notebook's metadata, such as `python3`.
    public private(set) var kernelName = "python3"

    /// The kernels that can run this notebook.
    public func kernelSpecs() async -> [JupyterServer.KernelSpec] {
        guard let server, (try? await server.start()) != nil else { return [] }
        return (try? await server.kernelSpecs()) ?? []
    }

    /// Runs the notebook with another kernel from now on. The old one stops, and with it what it knew.
    public func change(kernel spec: JupyterServer.KernelSpec) {
        guard spec.name != kernelName else { return }
        stopExpected = true
        cancelQueue()
        var metadata = raw["metadata"] ?? .dict([:])
        metadata["kernelspec"] = .dict([
            "display_name": .string(spec.displayName), "language": .string(spec.language), "name": .string(spec.name),
        ])
        raw["metadata"] = metadata
        kernelName = spec.name
        touch()
        let old = kernel
        kernel = nil
        sqlTables = []
        widgets.reset()
        debugger.reset()
        status = "not started"
        for cell in cells where cell.kind == .code { cell.executionCount = nil }
        forgetRuns()
        let before = starting
        old?.onStatus = nil
        stopping = Task {
            _ = await before?.value
            await old?.shutDown()
        }
    }
    /// The kernel that is being replaced. The next starts after it has gone.
    @ObservationIgnored private var stopping: Task<Void, Never>?

    /// For a notebook whose file was deleted. Stops its Python, and never writes the file again.
    public func close() {
        closed = true
        stopExpected = true
        autosave?.cancel()
        cancelQueue()
        tutor.cancel()
        Task {
            _ = await starting?.value
            await kernel?.shutDown()
        }
    }
    @ObservationIgnored private var closed = false

    /// Ends the kernel, if there is one, and waits for it.
    public func shutDownKernel() async {
        stopExpected = true
        cancelQueue()
        _ = await starting?.value
        await kernel?.shutDown()
    }

    /// Returns false if the file was not written.
    @discardableResult
    public func save(overwrite: Bool = false) -> Bool {
        // A save that is on its way finishes first, so that it cannot write older cells over these.
        disk.queue.sync {}
        finishWrites()
        guard !closed, dirty || overwrite else { return true }
        do {
            // A missing file is written again. A changed one is never overwritten without asking.
            if !overwrite, Self.changed(url, since: lastSaved, seen: seen) {
                conflict = true
                return false
            }
            let data = data
            Versions.keep(url)
            try data.write(to: url, options: .atomic)
            if canBeKnown { Trust.remember(data) }
            lastSaved = data
            seen = Self.stamp(url)
            saves += 1
            dirty = false
            conflict = false
            return true
        } catch {
            problem = "Could not save. \(error.localizedDescription)"
            return false
        }
    }

    fileprivate struct Stamp: Equatable, Sendable {
        let seconds: Int, nanoseconds: Int, size: Int64, inode: UInt64
    }
    /// The file as it was when last found to be `lastSaved`, so an unchanged file is not read again.
    @ObservationIgnored private var seen: Stamp?

    private nonisolated static func stamp(_ url: URL) -> Stamp? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return Stamp(seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec, size: info.st_size, inode: info.st_ino)
    }

    /// Picks up changes made by another program since the last load or save.
    public func checkDisk() {
        guard !isBusy, !tutorIsBusy else { return }
        // Taken before reading, so a change in between is seen the next time.
        let stamp = Self.stamp(url)
        if let stamp, stamp == seen { return }
        guard let onDisk = try? Data(contentsOf: url) else { return }
        guard onDisk != lastSaved else { seen = stamp; return }
        if dirty { conflict = true } else { reload() }
    }

    /// Drops local edits and reads the file again.
    public func reload() {
        do {
            let file = try Self.read(url)
            let fresh = try (file.json["cells"]?.array ?? []).map { try Cell($0) }
            queue = []
            raw = file.json
            lastSaved = file.data
            trusted = file.trusted
            seen = file.stamp
            saves += 1
            cells = fresh
            // The conversations are the file's too.
            loadTutor()
            selection = fresh.first?.id
            editing = nil
            undone = []
            redone = []
            undoNotice = nil
            dirty = false
            conflict = false
        } catch { problem = "Could not reload. \(error.localizedDescription)" }
    }

    // MARK: Editing

    public func setSource(_ text: String, of cell: Cell) {
        guard cell.source != text else { return }
        cell.source = text
        touch()
    }

    /// A change to a cell's whole text that was not typed, such as formatting it. It can be undone.
    public func rewrite(_ cell: Cell, as text: String, name: String) {
        guard cell.source != text, cell.run == .none else { return }
        willChange(name, [cell])
        replaceSource(text, of: cell)
        didChangeSources()
    }

    /// Not typed. Its editor can undo it, and Markdown shows its rendered form.
    func replaceSource(_ text: String, of cell: Cell) {
        if cell.source != text { finder.willReplace(in: cell) }
        setSource(text, of: cell)
        if cell.kind == .markdown, editing != cell.id { cell.rendered = true }
    }

    /// Marks a cell the tutor wrote as the check of a practice exercise.
    func markCheck(_ cell: Cell, topic: String?) {
        guard let topic, !topic.allSatisfy(\.isWhitespace), cell.kind == .code else { return }
        cell.setPracticeTopic(topic)
        touch()
    }

    /// Notes how a check cell's run went, quietly: only the latest run of each check is kept.
    private func notePractice(_ cell: Cell) {
        guard let topic = cell.practiceTopic, let outcome = PracticeRecord.outcome(cell.outputs) else { return }
        let base = root.standardizedFileURL.path + "/", path = url.standardizedFileURL.path
        let notebook = path.hasPrefix(base) ? String(path.dropFirst(base.count)) : url.lastPathComponent
        let place = cell.fileID ?? "check \(cells.filter { $0.practiceTopic != nil }.firstIndex { $0 === cell } ?? 0)"
        let entry = PracticeRecord.Entry(notebook: notebook, topic: topic, solved: outcome.solved, of: outcome.of, date: Date())
        try? PracticeRecord.note(entry, as: "\(notebook)#\(place)", in: root)
    }

    /// Unlike `insert`, leaves the selection where it is.
    func add(_ kind: Cell.Kind, at index: Int, source: String) -> Cell {
        let cell = Cell.new(kind, source: source, withID: hasCellIDs)
        cell.rendered = kind == .markdown
        // The solutions of a practice notebook wait folded away, to be opened on purpose and not scrolled into.
        if cell.heading != nil, cell.headingTitle.lowercased() == "solutions" { cell.isCollapsed = true }
        cells.insert(cell, at: min(max(index, 0), cells.count))
        touch()
        return cell
    }

    /// Deletes it, so that it can be restored.
    func remove(_ cell: Cell) {
        if selection == cell.id, marked.isEmpty { return deleteSelected() }
        guard let index = cells.firstIndex(where: { $0 === cell }), cell.run == .none else { return }
        if editing == cell.id { editing = nil }
        willChange("Delete Cell")
        cells.remove(at: index)
        if marked.contains(cell.id) { select(selectedCells) }
        touch()
    }

    /// Changes every selected cell.
    public func setKindOfSelected(_ kind: Cell.Kind) {
        let list = selectedCells.filter { $0.kind != kind && $0.run == .none }
        guard !list.isEmpty else { return }
        willChange("Change Cell Type", list)
        for cell in list { change(cell, to: kind) }
        touch()
    }

    public func setKind(_ kind: Cell.Kind, of cell: Cell) {
        guard cell.kind != kind, cell.run == .none else { return }
        willChange("Change Cell Type", [cell])
        change(cell, to: kind)
        touch()
    }

    private func change(_ cell: Cell, to kind: Cell.Kind) {
        cell.kind = kind
        cell.rendered = false
        if kind != .code {
            cell.clearOutputs()
            cell.executionCount = nil
        }
    }

    private var hasCellIDs: Bool { (raw["nbformat_minor"]?.int ?? 0) >= 5 }

    @discardableResult
    public func insert(_ kind: Cell.Kind = .code, at index: Int, source: String = "") -> Cell {
        willChange("Insert Cell")
        let cell = Cell.new(kind, source: source, withID: hasCellIDs)
        cells.insert(cell, at: min(max(index, 0), cells.count))
        selection = cell.id
        touch()
        return cell
    }

    /// The A and B keys leave the new cell selected, not being typed in, as in Jupyter.
    public func insert(below: Bool, edit: Bool = true) {
        let index = (below ? selectedCells.last : selectedCells.first).flatMap { cell in cells.firstIndex { $0 === cell } }
        let cell = insert(at: index.map { below ? self.below($0) : $0 } ?? cells.count)
        if edit { editing = cell.id }
    }

    /// Deletes every selected cell. They can be brought back.
    public func deleteSelected() {
        let gone = selectedCells
        guard let first = gone.first, let index = cells.firstIndex(where: { $0 === first }),
              !gone.contains(where: { $0.run != .none }) else { return }
        editing = nil
        willChange(gone.count == 1 ? "Delete Cell" : "Delete Cells")
        let ids = Set(gone.map(\.id))
        cells.removeAll { ids.contains($0.id) }
        if cells.isEmpty { cells.append(Cell.new(.code, withID: hasCellIDs)) }
        selection = cells[min(index, cells.count - 1)].id
        undoNotice = gone.count == 1 ? "Cell deleted" : "\(gone.count) cells deleted"
        touch()
    }

    /// The last copied cells, shared by all open notebooks.
    private static var copied: [JSON] = []

    public func copySelected() {
        let list = selectedCells.map(\.json)
        if !list.isEmpty { Self.copied = list }
    }

    public func cutSelected() {
        let list = selectedCells
        guard !list.isEmpty, !list.contains(where: { $0.run != .none }) else { return }
        deleteSelected()
        Self.copied = list.map(\.json)
    }

    public var canPaste: Bool { !Self.copied.isEmpty }

    public func paste(below: Bool) {
        let list = Self.copied.compactMap { json -> Cell? in
            var json = json
            json["id"] = hasCellIDs ? .string(Cell.newID()) : nil
            return try? Cell(json)
        }
        guard !list.isEmpty else { return }
        let place = (below ? selectedCells.last : selectedCells.first).flatMap { cell in cells.firstIndex { $0 === cell } }
        willChange(list.count == 1 ? "Paste Cell" : "Paste Cells")
        cells.insert(contentsOf: list, at: place.map { below ? $0 + 1 : $0 } ?? cells.count)
        select(list)
        touch()
    }

    /// Makes the cell Markdown whose first line is a heading.
    public func setHeading(_ level: Int, of cell: Cell) {
        guard cell.run == .none else { return }
        willChange("Change to Heading", [cell])
        if cell.kind != .markdown { change(cell, to: .markdown) }
        cell.rendered = false
        cell.source = String(repeating: "#", count: level) + " " + cell.source.replacing(#/^\s*(?:#+[ \t]*)?/#, with: "", maxReplacements: 1)
        didChangeSources()
        touch()
    }

    public func duplicateSelected() {
        let list = selectedCells
        guard let last = list.last, let index = cells.firstIndex(where: { $0 === last }) else { return }
        willChange(list.count == 1 ? "Duplicate Cell" : "Duplicate Cells")
        let copies = list.map { Cell.new($0.kind, source: $0.source, withID: hasCellIDs) }
        for copy in copies where copy.kind == .markdown { copy.rendered = true }
        cells.insert(contentsOf: copies, at: index + 1)
        select(copies)
        touch()
    }

    /// Moves the selected cells together, past the cell above or below them.
    public func moveSelected(by offset: Int) {
        let list = selectedCells
        guard let first = list.first, let last = list.last, let top = cells.firstIndex(where: { $0 === first }),
              let bottom = cells.firstIndex(where: { $0 === last }), offset != 0 else { return }
        let target = offset < 0 ? top + offset : bottom + offset
        guard cells.indices.contains(target) else { return }
        move(list, to: offset < 0 ? target : target + 1)
    }

    /// Moves cells to before the cell that is at `index` now, as dragging does. `index` may be the count, for the end.
    public func move(_ list: [Cell], to index: Int) {
        let ids = Set(list.map(\.id))
        let moving = cells.filter { ids.contains($0.id) }
        guard !moving.isEmpty, (0...cells.count).contains(index) else { return }
        let before = cells[..<index].filter { !ids.contains($0.id) }.count
        var rest = cells.filter { !ids.contains($0.id) }
        rest.insert(contentsOf: moving, at: before)
        guard rest.map(\.id) != cells.map(\.id) else { return }
        let primary = selection, group = marked
        willChange(moving.count == 1 ? "Move Cell" : "Move Cells")
        cells = rest
        // The selection stays on the same cells.
        if group.count > 1 { select(cells.filter { group.contains($0.id) }) } else { selection = primary }
        touch()
    }

    /// Makes two cells of one, at the caret: what is before it stays, what is after it goes into a new cell below.
    public func split(_ cell: Cell, at offset: Int) {
        let text = cell.source as NSString
        guard cell.run == .none, let index = cells.firstIndex(where: { $0 === cell }), offset > 0, offset < text.length else { return }
        var head = text.substring(to: offset), tail = text.substring(from: offset)
        if head.hasSuffix("\n") { head.removeLast() }
        if tail.hasPrefix("\n") { tail.removeFirst() }
        willChange("Split Cell", [cell])
        finder.willReplace(in: cell)
        cell.source = head
        let new = Cell.new(cell.kind, source: tail, withID: hasCellIDs)
        cells.insert(new, at: index + 1)
        didChangeSources()
        selection = new.id
        editing = new.id
        touch()
    }

    /// Whether Merge would do something: several cells are selected, or there is one below.
    public var canMerge: Bool {
        let list = mergeList
        return list.count > 1 && !list.contains { $0.run != .none }
    }

    /// The selected cells, or the selected one and the one below it.
    private var mergeList: [Cell] {
        let list = selectedCells
        guard list.count == 1, let index = selectionIndex, index + 1 < cells.count else { return list }
        return [cells[index], cells[index + 1]]
    }

    /// Makes one cell of the selected ones, or of the selected one and the one below. It keeps the first's kind and output.
    public func mergeSelected() {
        let list = mergeList
        guard canMerge, let first = list.first else { return }
        willChange("Merge Cells", [first])
        editing = nil
        finder.willReplace(in: first)
        first.source = list.map(\.source).joined(separator: "\n")
        if first.kind == .markdown { first.rendered = true }
        let gone = Set(list.dropFirst().map(\.id))
        cells.removeAll { gone.contains($0.id) }
        didChangeSources()
        selection = first.id
        touch()
    }

    public var selectionIndex: Int? { cells.firstIndex { $0.id == selection } }

    /// Returns false at the first or last cell.
    @discardableResult
    public func select(offset: Int, edit: Bool = false) -> Bool {
        // Past the cells under a folded heading.
        let shown = visibleCells
        guard let index = shown.firstIndex(where: { $0.id == selection }), shown.indices.contains(index + offset) else { return false }
        selection = shown[index + offset].id
        if edit { self.edit(shown[index + offset]) }
        return true
    }

    /// The place below the cell at `index`, and below what its heading has folded away.
    private func below(_ index: Int) -> Int {
        guard cells.indices.contains(index), cells[index].isCollapsed else { return index + 1 }
        let hidden = folded
        var next = index + 1
        while next < cells.count, hidden[cells[next].id] != nil { next += 1 }
        return next
    }

    public func edit(_ cell: Cell) {
        selection = cell.id
        cell.rendered = false
        editing = cell.id
    }

    public func clearOutputs(all: Bool) {
        let list = (all ? cells : selectedCells).filter {
            $0.run == .none && $0.kind == .code && (!$0.items.isEmpty || $0.executionCount != nil)
        }
        guard !list.isEmpty else { return }
        willChange(all ? "Clear All Outputs" : "Clear Output", list)
        for cell in list {
            cell.clearOutputs()
            cell.executionCount = nil
        }
        if all { undoNotice = "All outputs cleared" }
        touch()
    }

    /// Selects the cell that runs now, which scrolls to it.
    public func showRunning() {
        guard let cell = runningCell else { return }
        editing = nil
        selection = cell.id
    }

    // MARK: Running

    /// Runs the selected cells, then selects the next one, adding it at the end of the notebook.
    public func runSelected(advance: Bool) {
        let list = selectedCells
        guard let last = list.last, let index = cells.firstIndex(where: { $0 === last }) else { return }
        run(list)
        guard advance else { return }
        let wasEditing = editing != nil
        let next = below(index)
        if next >= cells.count {
            editing = insert(at: next).id
        } else {
            selection = cells[next].id
            editing = wasEditing && cells[next].kind == .code ? cells[next].id : nil
        }
    }

    public func runSelectedAndInsert() {
        guard let cell = selectedCell, let index = selectionIndex else { return }
        run([cell])
        editing = insert(at: index + 1).id
    }

    public func runAll() { run(cells) }

    /// Every cell above the selected one, to bring back what it builds on.
    public func runAbove() {
        guard let first = selectedCells.first, let index = cells.firstIndex(where: { $0 === first }) else { return }
        run(Array(cells[..<index]))
    }

    /// The selected cell and every cell below it.
    public func runBelow() {
        guard let first = selectedCells.first, let index = cells.firstIndex(where: { $0 === first }) else { return }
        run(Array(cells[index...]))
    }

    /// The cell that runs now, to show it.
    public var runningCell: Cell? { cells.first { $0.run == .running } }

    public func run(_ list: [Cell]) {
        for cell in list {
            if cell.kind == .markdown {
                cell.rendered = true
                if editing == cell.id { editing = nil }
            } else if cell.kind == .code, cell.run == .none, !cell.source.allSatisfy(\.isWhitespace) {
                cell.run = .queued
                queue.append(cell)
            }
        }
        guard runner == nil, !queue.isEmpty else { return }
        runner = Task { await drain() }
    }

    private func drain() async {
        defer { runner = nil }
        guard await startKernel(), let kernel else { return cancelQueue() }
        while !queue.isEmpty {
            let cell = queue.removeFirst()
            guard cells.contains(where: { $0 === cell }) else { cell.run = .none; continue }
            cell.run = .running
            cell.clearOutputs()
            cell.executionCount = nil
            cell.started = nil
            cell.duration = nil
            await debugger.prepare(cell)
            if SQL.uses(cell.source), case .missing(let install) = await kernel.prepareSQL() {
                cell.apply(.output(SQL.missingOutput(install: install)))
                cell.run = .none
                touch()
                cancelQueue()
                break
            }
            stopExpected = false
            let code = cell.source
            let outcome = await kernel.execute(SQL.showingResult(cell.source)) { [weak self] event in
                if case .update(let id, let output) = event {
                    self?.cells.forEach { $0.update(id, output) }
                } else {
                    cell.apply(event)
                }
                self?.touchOutput()
            }
            cell.ended()
            cell.updateHelp()
            if outcome == .ok || outcome == .error {
                cell.noteRan(code)
                notePractice(cell)
            } else if outcome == .aborted || outcome == .disconnected {
                // Python is gone, or may be another one when it is back.
                forgetRuns()
            }
            if SQL.uses(cell.source) { sqlTables = await kernel.sqlTables() }
            cell.run = .none
            cell.input = nil
            touch()
            if outcome != .ok { cancelQueue() }
            if outcome == .aborted || outcome == .disconnected, !stopExpected, !closed {
                problem = outcome == .aborted ? Self.died : Self.lost
                break
            }
        }
    }

    /// Set when the app itself stops or restarts the kernel, so that this is not taken for Python dying.
    @ObservationIgnored private var stopExpected = false

    static let died = """
    Python stopped while this cell ran, most often because it ran out of memory. Its variables are gone. \
    Run the earlier cells again to bring them back.
    """
    static let lost = "The connection to Python was lost while this cell ran. Run it again to connect."

    static let couldNotStartAgain = "Python stopped and could not start again. Its variables are gone. Run a cell to start it."

    /// The problem is that Python stopped, so the notice offers Restart.
    public var problemOffersRestart: Bool { [Self.died, Self.lost, Self.couldNotStartAgain].contains(problem) }

    /// The notice's Restart: a new Python in place of the one that stopped. Not `restart()`: Jupyter is still
    /// restarting a kernel that died by itself, and refuses that.
    public func restartAfterProblem() {
        problem = nil
        shutDown()
        Task { await startKernel() }
    }

    private func cancelQueue() {
        queue.forEach { $0.run = .none }
        queue = []
    }

    public func answer(_ cell: Cell, _ text: String) {
        cell.input = nil
        cell.apply(.output(.dict([
            "output_type": .string("stream"), "name": .string("stdout"), "text": .string(text + "\n"),
        ])))
        kernel?.reply(input: text)
    }

    // MARK: Kernel

    /// Starts Python ahead of the first run, if it never ran.
    public func warmUp() async {
        if kernel == nil, !stayStopped { await startKernel() }
    }

    /// After Shut Down, Python starts again only when a cell is run, not just because the notebook is shown.
    @ObservationIgnored private var stayStopped = false
    /// Whether Python runs for this notebook, or is starting.
    public var hasKernel: Bool { status != "not started" }

    /// Nothing would be lost in letting it go: no edits, no Python, nothing running.
    public var isIdle: Bool { !dirty && !conflict && !isBusy && !tutorIsBusy && !hasKernel }

    /// Ends Python for this notebook and frees its memory. The outputs stay. Running a cell starts it again.
    public func shutDown() {
        guard hasKernel else { return }
        stopExpected = true
        stayStopped = true
        cancelQueue()
        let old = kernel, before = starting, earlier = stopping
        kernel = nil
        sqlTables = []
        widgets.reset()
        debugger.reset()
        status = "not started"
        forgetRuns()
        old?.onStatus = nil
        stopping = Task {
            await earlier?.value
            _ = await before?.value
            // One that was still starting is there only now.
            guard old == nil, let late = self.kernel else { return await old?.shutDown() ?? () }
            late.onStatus = nil
            self.kernel = nil
            self.status = "not started"
            await late.shutDown()
        }
    }

    /// Starts the kernel if needed. Returns whether it is usable.
    @discardableResult
    public func startKernel() async -> Bool {
        if let kernel, kernel.status != "disconnected", kernel.status != "dead" { return true }
        if let starting { return await starting.value }
        guard let server, !closed else { return false }
        stayStopped = false
        status = "starting"
        let task = Task { () -> Bool in
            await stopping?.value
            let client = KernelClient(server: server, widgets: widgets)
            client.onStatus = { [weak self = self] state in
                guard let self else { return }
                // While a cell runs, the run tells it.
                if state == "dead", status != "dead", !stopExpected, !isBusy {
                    problem = Self.couldNotStartAgain
                }
                // It starts anew, by itself or because it was asked to, and has forgotten everything.
                if state == "dead" || state == "restarting" { forgetRuns() }
                status = state
            }
            do {
                let rootPath = root.standardizedFileURL.path + "/"
                let path = url.standardizedFileURL.path
                let relative = path.hasPrefix(rootPath) ? String(path.dropFirst(rootPath.count)) : url.lastPathComponent
                try await client.start(path: relative, kernelName: kernelName)
                kernel = client
                debugger.reset()
                debugger.attach(client)
                return true
            } catch {
                status = "not started"
                problem = "The Python kernel did not start. \(error.localizedDescription)"
                return false
            }
        }
        starting = task
        defer { starting = nil }
        return await task.value
    }

    public func interrupt() {
        cancelQueue()
        Task { try? await kernel?.interrupt() }
    }

    public func restart(thenRunAll: Bool = false) {
        stopExpected = true
        cancelQueue()
        let debugging = debugger.isOn
        debugger.reset()
        Task {
            do {
                try await kernel?.restart()
                sqlTables = []
                if debugging { await debugger.start() }
                for cell in cells where cell.kind == .code && cell.run == .none { cell.executionCount = nil }
                forgetRuns()
                if thenRunAll { runAll() }
            } catch { problem = "Could not restart. \(error.localizedDescription)" }
        }
    }

    /// Help for the name at the cursor, as Shift-Tab shows it in Jupyter.
    public func inspect(_ code: String, cursor: Int) async -> String? {
        guard !isBusy, await startKernel() else { return nil }
        return try? await kernel?.inspect(code, cursor: cursor)
    }

    public func complete(_ code: String, cursor: Int) async -> KernelClient.Completions? {
        guard !isBusy, await startKernel() else { return nil }
        return try? await kernel?.complete(code, cursor: cursor)
    }

    /// One variable's value in full, for the inspector. Nil while cells run or without a kernel.
    public func detail(of name: String) async -> String? {
        guard !isBusy, starting == nil, let kernel else { return nil }
        return await kernel.detail(of: name)
    }

    /// The names the code defined. Nil while cells run, or before the kernel has started: asking does not start it.
    public func variables() async -> [Variable]? {
        guard !isBusy, starting == nil, let kernel else { return nil }
        return await kernel.variables()
    }
}
