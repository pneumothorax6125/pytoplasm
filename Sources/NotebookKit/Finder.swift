import Foundation
import Observation

/// A piece of text on the page, drawn by one text view or one SwiftUI Text.
public struct FindPlace: Hashable, Sendable {
    public let cell: Cell.ID
    /// Nil for the cell's own text.
    public let output: CellOutput.ID?
    /// Which piece, for Markdown and tables.
    public var part = 0

    public init(cell: Cell.ID, output: CellOutput.ID? = nil, part: Int = 0) {
        self.cell = cell
        self.output = output
        self.part = part
    }

    public func part(_ index: Int) -> FindPlace { FindPlace(cell: cell, output: output, part: index) }
}

/// Ranges are UTF-16, in the text as it is shown.
public struct FindMatch: Hashable, Sendable {
    public let place: FindPlace
    public let range: NSRange

    public init(place: FindPlace, range: NSRange) {
        self.place = place
        self.range = range
    }
}

/// The matches to mark in one place.
public struct FindMarks: Equatable, Sendable {
    public var ranges: [NSRange] = []
    public var current: NSRange?
    /// Changes when the page should scroll to `current`.
    public var reveal = 0
    public init() {}
}

/// Find in one notebook: the cells and everything printed below them, as shown on the page.
@MainActor @Observable
public final class NotebookFinder {
    /// Marking more would be slow, and nobody steps through them.
    public nonisolated static let limit = 2_000

    public private(set) var isOpen = false
    public var query = "" { didSet { if query != oldValue { search(fromSelection: true) } } }
    public var matchCase = false { didSet { if matchCase != oldValue { search(fromSelection: true) } } }
    public var replacement = ""
    public var showsReplace = false
    /// What Replace All did, until something else happens.
    public private(set) var note: String?
    public private(set) var matches: [FindMatch] = []
    public private(set) var index: Int?
    /// There were more than `limit`.
    public private(set) var truncated = false
    /// Counts requests to put the keyboard in the field.
    public private(set) var focusRequests = 0
    /// Counts moves to a match.
    @ObservationIgnored private var reveals = 0
    @ObservationIgnored private var revealed = 0
    @ObservationIgnored private var focused = 0

    /// Each piece of text watches only its own marks.
    @MainActor @Observable
    final class PlaceMarks {
        var value = FindMarks()
    }
    @ObservationIgnored private var marks: [FindPlace: PlaceMarks] = [:]
    @ObservationIgnored private weak var notebook: Notebook?
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var listening: [StreamText] = []
    @ObservationIgnored private var generation = 0

    init() {}

    func attach(_ notebook: Notebook) { self.notebook = notebook }

    public var current: FindMatch? { index.flatMap { matches.indices.contains($0) ? matches[$0] : nil } }

    public func marks(in place: FindPlace) -> FindMarks { placeMarks(place).value }

    private func placeMarks(_ place: FindPlace) -> PlaceMarks {
        if let known = marks[place] { return known }
        let new = PlaceMarks()
        marks[place] = new
        return new
    }

    public var summary: String {
        if let note { return note }
        if query.isEmpty { return "" }
        guard let index else { return "Not found" }
        return "\(index + 1) of \(matches.count)\(truncated ? "+" : "")"
    }

    // MARK: Opening

    public func open(replacing: Bool = false) {
        focusRequests += 1
        if replacing { showsReplace = true }
        guard !isOpen else { return }
        isOpen = true
        search(fromSelection: true)
    }

    /// Finds the selected text. The keyboard stays where it is, and so does the page if the place is known.
    public func use(_ text: String, at match: FindMatch? = nil) {
        guard !text.isEmpty else { return }
        isOpen = true
        if query == text { search(fromSelection: true) } else { query = text }
        if let match, let found = matches.firstIndex(of: match) {
            show(matches, index: found, truncated: truncated)
            reveal()
        }
    }

    /// Keeps the query for next time.
    public func close() {
        guard isOpen else { return }
        isOpen = false
        note = nil
        refreshing?.cancel()
        refreshing = nil
        stopWatching()
        show([], index: nil, truncated: false)
        shownMarkdown = [:]
        shownTerminal = [:]
    }

    // MARK: Moving

    public func next() { move(by: 1) }
    public func previous() { move(by: -1) }

    private func move(by step: Int) {
        guard isOpen else { return open() }
        note = nil
        refresh()
        guard let index, !matches.isEmpty else { return }
        show(matches, index: (index + step + matches.count) % matches.count, truncated: truncated)
        reveal()
    }

    private func reveal() {
        guard let current else { return }
        reveals += 1
        placeMarks(current.place).value.reveal = reveals
        // Closing leaves the notebook at the match.
        notebook?.selection = current.place.cell
    }

    /// True once for each request, for the find field.
    public func claimFocus() -> Bool {
        guard focused != focusRequests else { return false }
        focused = focusRequests
        return true
    }

    /// True once for each move, for the view that shows the match.
    public func claimReveal() -> Bool {
        guard revealed != reveals else { return false }
        revealed = reveals
        return true
    }

    // MARK: Replacing

    /// Cells whose text Replace changed, until their editors have taken it over in a way that can be undone.
    @ObservationIgnored private var replaced: Set<Cell.ID> = []

    public func claimReplacement(in cell: Cell) -> Bool { replaced.remove(cell.id) != nil }
    func willReplace(in cell: Cell) { replaced.insert(cell.id) }

    /// Only code can be replaced, never output.
    private func code(at place: FindPlace) -> Cell? {
        guard place.output == nil else { return nil }
        return notebook?.cells.first { $0.id == place.cell && $0.kind == .code }
    }

    public var canReplace: Bool { current.flatMap { code(at: $0.place) } != nil }
    public var canReplaceAll: Bool { matches.contains { code(at: $0.place) != nil } }

    private func change(_ cell: Cell, to source: String) {
        guard let notebook, cell.source != source else { return }
        replaced.insert(cell.id)
        notebook.setSource(source, of: cell)
    }

    /// Replaces the current match and moves to the next.
    public func replace() {
        guard isOpen, let seen = current else { return }
        note = nil
        refresh()
        // The match must still be the one on screen.
        guard let notebook, current == seen, let cell = code(at: seen.place) else { return }
        change(cell, to: (cell.source as NSString).replacingCharacters(in: seen.range, with: replacement))
        let (found, more) = findAll()
        let end = seen.range.location + (replacement as NSString).length
        let order = Dictionary(uniqueKeysWithValues: notebook.cells.enumerated().map { ($1.id, $0) })
        let here = order[cell.id] ?? 0
        let next = found.firstIndex {
            let there = order[$0.place.cell] ?? 0
            return there > here || (there == here && ($0.place.output != nil || $0.range.location >= end))
        }
        show(found, index: found.isEmpty ? nil : next ?? 0, truncated: more)
        reveal()
        watch()
    }

    /// Replaces every match in code, also those past `limit`.
    public func replaceAll() {
        guard isOpen, !query.isEmpty, let notebook else { return }
        var count = 0
        for cell in notebook.cells where cell.kind == .code {
            let text = NSMutableString(string: cell.source)
            count += text.replaceOccurrences(of: query, with: replacement, options: options, range: NSRange(location: 0, length: text.length))
            change(cell, to: text as String)
        }
        refresh()
        note = "Replaced \(count)"
    }

    // MARK: Searching

    private var options: NSString.CompareOptions { matchCase ? [] : .caseInsensitive }

    private func search(fromSelection: Bool) {
        guard isOpen, let notebook else { return }
        note = nil
        let (found, more) = findAll()
        var start = 0
        if fromSelection, let selected = notebook.selectionIndex {
            let order = Dictionary(uniqueKeysWithValues: notebook.cells.enumerated().map { ($1.id, $0) })
            start = found.firstIndex { order[$0.place.cell] ?? 0 >= selected } ?? 0
        }
        show(found, index: found.isEmpty ? nil : start, truncated: more)
        reveal()
        watch()
    }

    /// Searches again after the notebook changed. The current match stays where it was, and nothing scrolls.
    public func refresh() {
        guard isOpen else { return }
        let old = current, oldIndex = index ?? 0
        let (found, more) = findAll()
        let index = old.flatMap { found.firstIndex(of: $0) } ?? min(oldIndex, found.count - 1)
        show(found, index: found.isEmpty ? nil : index, truncated: more)
        watch()
    }

    private func show(_ new: [FindMatch], index newIndex: Int?, truncated more: Bool) {
        var fresh: [FindPlace: FindMarks] = [:]
        // Matches in one place follow each other.
        var start = 0
        while start < new.count {
            let place = new[start].place
            var end = start
            var found = FindMarks()
            while end < new.count, new[end].place == place {
                found.ranges.append(new[end].range)
                end += 1
            }
            if let newIndex, (start..<end).contains(newIndex) {
                found.current = new[newIndex].range
                found.reveal = reveals
            }
            fresh[place] = found
            start = end
        }
        // Views read these, so they change only when they differ.
        if matches != new { matches = new }
        if index != newIndex { index = newIndex }
        if truncated != more { truncated = more }
        for (place, known) in marks {
            let value = fresh.removeValue(forKey: place) ?? FindMarks()
            if known.value != value { known.value = value }
        }
        for (place, value) in fresh { placeMarks(place).value = value }
    }

    private func findAll() -> ([FindMatch], Bool) {
        guard let notebook, !query.isEmpty else { return ([], false) }
        var found: [FindMatch] = []
        var batch: [(FindPlace, NSString)] = []
        var size = 0
        /// True if there were too many.
        func searchBatch() -> Bool {
            defer { batch = []; size = 0 }
            for (n, ranges) in Self.ranges(of: query, in: batch.map(\.1), size, options).enumerated() {
                for range in ranges {
                    if found.count == Self.limit { return true }
                    found.append(FindMatch(place: batch[n].0, range: range))
                }
            }
            return false
        }
        defer {
            shownMarkdown = usedMarkdown; usedMarkdown = [:]
            shownTerminal = usedTerminal; usedTerminal = [:]
        }
        for cell in notebook.cells {
            for text in texts(of: cell, in: notebook) {
                batch.append(text)
                size += text.1.length
                // Not all at once, as a common word soon reaches the limit.
                if size > 1_000_000, searchBatch() { return (found, true) }
            }
        }
        let more = searchBatch()
        return (found, more)
    }

    /// A lot of text is searched by all cores. The caller waits, so nothing changes meanwhile.
    private static func ranges(of query: String, in texts: [NSString], _ size: Int, _ options: NSString.CompareOptions) -> [[NSRange]] {
        nonisolated(unsafe) let texts = texts
        let search = { @Sendable (n: Int) -> [NSRange] in
            let text = texts[n]
            var ranges: [NSRange] = []
            var from = 0
            // One more than the limit, to know that there are more.
            while from < text.length, ranges.count <= limit {
                let range = text.range(of: query, options: options, range: NSRange(location: from, length: text.length - from))
                guard range.location != NSNotFound, range.length > 0 else { break }
                ranges.append(range)
                from = NSMaxRange(range)
            }
            return ranges
        }
        guard size > 50_000, texts.count > 1 else { return texts.indices.map(search) }
        var results = [[NSRange]](repeating: [], count: texts.count)
        results.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let buffer = buffer
            DispatchQueue.concurrentPerform(iterations: texts.count) { buffer[$0] = search($0) }
        }
        return results
    }

    private func texts(of cell: Cell, in notebook: Notebook) -> [(FindPlace, NSString)] {
        let own = FindPlace(cell: cell.id)
        let shown = cell.kind == .markdown && cell.rendered && notebook.editing != cell.id
        var out = shown ? markdown(cell.source, own) : [(own, cell.source as NSString)]
        guard cell.kind == .code else { return out }
        for item in cell.items {
            let place = FindPlace(cell: cell.id, output: item.id)
            switch item.shown {
            case .stream(let stream): out.append((place, stream.shownText))
            case .text(let text, _): out.append((place, terminal(text)))
            case .table(let table):
                out.append((place, table.shownText as NSString))
            case .markdown(let source): out += markdown(source, place)
            case .image, .svg, .html, .latex, .widget, .unsupported: break
            }
        }
        return out
    }

    /// How many texts were made as shown, for tests.
    @ObservationIgnored private(set) var made = 0
    /// Making them is slow, and the notebook is searched again whenever output streams in.
    /// Only those of the last search are kept.
    @ObservationIgnored private var shownMarkdown: [String: [NSString]] = [:]
    @ObservationIgnored private var usedMarkdown: [String: [NSString]] = [:]
    @ObservationIgnored private var shownTerminal: [String: NSString] = [:]
    @ObservationIgnored private var usedTerminal: [String: NSString] = [:]

    private func markdown(_ source: String, _ place: FindPlace) -> [(FindPlace, NSString)] {
        let texts = usedMarkdown[source] ?? shownMarkdown[source] ?? {
            made += 1
            return MarkdownBlock.parse(source).flatMap(\.shownTexts).map { $0 as NSString }
        }()
        usedMarkdown[source] = texts
        return texts.enumerated().map { (place.part($0), $1) }
    }

    private func terminal(_ source: String) -> NSString {
        let text = usedTerminal[source] ?? shownTerminal[source] ?? {
            made += 1
            return TerminalText.runs(source).map(\.text).joined() as NSString
        }()
        usedTerminal[source] = text
        return text
    }

    // MARK: Watching

    /// Searches again soon after anything that is searched changes.
    private func watch() {
        stopWatching()
        guard let notebook, !query.isEmpty else { return }
        if marks.count > 5_000 {
            // Those of outputs that are gone, and their views with them.
            let cells = Set(notebook.cells.map(\.id)), outputs = Set(notebook.cells.flatMap { $0.items.map(\.id) })
            marks = marks.filter { place, _ in cells.contains(place.cell) && place.output.map(outputs.contains) ?? true }
        }
        generation += 1
        let watched = generation
        withObservationTracking {
            _ = notebook.editing
            for cell in notebook.cells {
                _ = (cell.source, cell.kind, cell.rendered)
                for item in cell.items {
                    if let stream = item.stream { listening.append(stream) } else { _ = item.json }
                }
            }
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == watched else { return }
                self.scheduleRefresh()
            }
        }
        for stream in listening { stream.listen(self) { [weak self] in self?.scheduleRefresh() } }
    }

    private func stopWatching() {
        generation += 1
        listening.forEach { $0.stopListening(self) }
        listening = []
    }

    private func scheduleRefresh() {
        guard isOpen, refreshing == nil else { return }
        refreshing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            refreshing = nil
            refresh()
        }
    }
}
