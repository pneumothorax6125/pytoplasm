import Foundation

/// Stops code at breakpoints and shows where it is and what its variables hold, through the kernel's debugpy,
/// as JupyterLab's debugger does. Lines are counted from 1, in a cell's own source.
@MainActor @Observable
public final class Debugger {
    public struct Frame: Identifiable, Hashable, Sendable {
        public let id: Int
        public let name: String
        public let line: Int
        /// The cell the frame is in. Nil for library code.
        public let cell: UUID?
        public let file: String
    }

    public struct Value: Identifiable, Hashable, Sendable {
        public let name: String
        public let value: String
        public let type: String
        /// Non-zero if it has members to open.
        public let reference: Int
        public var id: String { name }
    }

    public struct Stop: Equatable, Sendable {
        public let thread: Int
        public let frames: [Frame]
        public var top: Frame? { frames.first }
    }

    /// The debugger is attached. Runs stop at breakpoints.
    public private(set) var isOn = false
    public private(set) var isStarting = false
    /// Where the code waits, while it waits.
    public internal(set) var stopped: Stop?
    /// The frame whose variables are shown.
    public internal(set) var frame: Frame? {
        didSet {
            guard frame?.cell != oldValue?.cell || frame?.line != oldValue?.line else { return }
            if let old = oldValue?.cell { marks(old).stopped = nil }
            if let new = frame?.cell { marks(new).stopped = frame?.line }
        }
    }
    public private(set) var variables: [Value] = []
    public private(set) var problem: String?
    /// By cell, the lines to stop at. Watched through `lines(in:)`, cell by cell.
    @ObservationIgnored public private(set) var breakpoints: [UUID: Set<Int>] = [:] {
        didSet {
            for id in Set(breakpoints.keys).union(oldValue.keys) where breakpoints[id] != oldValue[id] {
                marks(id).lines = breakpoints[id] ?? []
            }
        }
    }

    /// A cell's breakpoints and the line stopped at in it, apart from the other cells',
    /// so that a breakpoint or a step redraws only the cells it is in.
    @MainActor @Observable final class Marks {
        var lines: Set<Int> = []
        var stopped: Int?
    }
    @ObservationIgnored private var byCell: [UUID: Marks] = [:]

    private func marks(_ id: UUID) -> Marks {
        if let marks = byCell[id] { return marks }
        let marks = Marks()
        byCell[id] = marks
        return marks
    }

    @ObservationIgnored weak var client: KernelClient?
    /// The file the kernel compiles each cell to, by cell.
    @ObservationIgnored private var files: [UUID: String] = [:]
    @ObservationIgnored private var cells: [String: UUID] = [:]

    init() {}

    func attach(_ client: KernelClient) {
        self.client = client
        client.onDebugEvent = { [weak self] event, body in self?.handle(event, body) }
    }

    /// The kernel went away: its debugger with it. Breakpoints stay, for the next.
    func reset() {
        isOn = false
        isStarting = false
        stopped = nil
        frame = nil
        variables = []
        files = [:]
        cells = [:]
    }

    // MARK: On and off

    public func start() async {
        guard !isOn, !isStarting, let client else { return }
        isStarting = true
        defer { isStarting = false }
        do {
            _ = try await client.debug("initialize", .dict([
                "clientID": .string("pytoplasm"), "clientName": .string("Pytoplasm"), "adapterID": .string("python"),
                "pathFormat": .string("path"), "linesStartAt1": .bool(true), "columnsStartAt1": .bool(true),
                "supportsVariableType": .bool(true), "supportsVariablePaging": .bool(true),
                "supportsRunInTerminalRequest": .bool(false), "locale": .string("en"),
            ]))
            _ = try await client.debug("attach")
            _ = try await client.debug("configurationDone")
            isOn = true
            problem = nil
        } catch {
            problem = "The debugger could not start: \(error.localizedDescription). It needs debugpy in the kernel's Python."
        }
    }

    public func stop() async {
        guard isOn, let client else { return }
        if stopped != nil { await resume("continue") }
        _ = try? await client.debug("disconnect", .dict(["restart": .bool(false), "terminateDebuggee": .bool(false)]))
        reset()
    }

    // MARK: Breakpoints

    public func toggle(line: Int, in cell: Cell) {
        var lines = breakpoints[cell.id] ?? []
        if lines.remove(line) == nil { lines.insert(line) }
        breakpoints[cell.id] = lines.isEmpty ? nil : lines
        // Sent at once, so that code that is running, or waiting here, stops there too.
        if isOn, files[cell.id] != nil {
            let before = sending
            sending = Task {
                await before?.value
                do { try await send(cell) } catch { problem = error.localizedDescription }
            }
        }
    }
    /// Breakpoints on their way to the kernel. Stepping waits for them.
    @ObservationIgnored private var sending: Task<Void, Never>?

    public func lines(in cell: Cell) -> Set<Int> { marks(cell.id).lines }

    /// The line the shown frame is at, if it is in this cell.
    public func stoppedLine(in cell: Cell) -> Int? { marks(cell.id).stopped }

    func clear(_ cell: Cell) { breakpoints[cell.id] = nil }

    /// Before the cell runs: its file, and the breakpoints in it.
    func prepare(_ cell: Cell) async {
        await sending?.value
        guard isOn else { return }
        do { try await send(cell) } catch { problem = error.localizedDescription }
    }

    private func send(_ cell: Cell) async throws {
        guard let client else { return }
        let dumped = try await client.debug("dumpCell", .dict(["code": .string(cell.source)]))
        guard let path = dumped["sourcePath"]?.string else { return }
        if let old = files[cell.id], old != path { cells[old] = nil }
        files[cell.id] = path
        cells[path] = cell.id
        let count = cell.source.components(separatedBy: "\n").count
        let lines = (breakpoints[cell.id] ?? []).filter { $0 <= count }.sorted()
        _ = try await client.debug("setBreakpoints", .dict([
            "source": .dict(["path": .string(path)]),
            "breakpoints": .array(lines.map { .dict(["line": .int($0)]) }),
            "sourceModified": .bool(false),
        ]))
    }

    // MARK: Stepping

    public func resume(_ how: String = "continue") async {
        guard let stop = stopped, let client else { return }
        await sending?.value
        stopped = nil
        frame = nil
        variables = []
        do { _ = try await client.debug(how, .dict(["threadId": .int(stop.thread)])) } catch { problem = error.localizedDescription }
    }

    public func stepOver() async { await resume("next") }
    public func stepIn() async { await resume("stepIn") }
    public func stepOut() async { await resume("stepOut") }

    // MARK: What is shown

    public func show(_ frame: Frame) async {
        guard let client else { return }
        self.frame = frame
        do {
            let scopes = try await client.debug("scopes", .dict(["frameId": .int(frame.id)]))["scopes"]?.array ?? []
            let locals = scopes.first { $0["name"]?.string == "Locals" } ?? scopes.first
            guard let reference = locals?["variablesReference"]?.int else { return variables = [] }
            let shown = try await children(reference)
            if self.frame == frame { variables = shown }
        } catch { problem = error.localizedDescription }
    }

    /// The members of a value, such as a list's items.
    public func children(_ reference: Int) async throws -> [Value] {
        guard let client, reference > 0 else { return [] }
        let found = try await client.debug("variables", .dict(["variablesReference": .int(reference)]))["variables"]?.array ?? []
        return found.compactMap { item in
            guard let name = item["name"]?.string else { return nil }
            return Value(name: name, value: item["value"]?.string ?? "", type: item["type"]?.string ?? "",
                         reference: item["variablesReference"]?.int ?? 0)
        }
        // debugpy groups dunder members and class members under these.
        .filter { !["special variables", "function variables", "class variables"].contains($0.name) }
    }

    private func handle(_ event: String, _ body: JSON) {
        switch event {
        case "stopped":
            guard let thread = body["threadId"]?.int else { return }
            Task { await stopped(thread) }
        case "continued":
            stopped = nil
            frame = nil
            variables = []
        case "terminated", "exited":
            reset()
        default:
            break
        }
    }

    private func stopped(_ thread: Int) async {
        guard let client else { return }
        do {
            let trace = try await client.debug("stackTrace", .dict(["threadId": .int(thread)]))
            let frames: [Frame] = (trace["stackFrames"]?.array ?? []).compactMap { item in
                guard let id = item["id"]?.int else { return nil }
                let file = item["source"]?["path"]?.string ?? ""
                return Frame(id: id, name: item["name"]?.string ?? "", line: item["line"]?.int ?? 0, cell: cells[file], file: file)
            }
            stopped = Stop(thread: thread, frames: frames)
            if let first = frames.first(where: { $0.cell != nil }) ?? frames.first { await show(first) }
        } catch { problem = error.localizedDescription }
    }
}
