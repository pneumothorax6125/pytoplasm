import Foundation

/// A running `claude`, which talks in lines of JSON.
public protocol ClaudeProcess: AnyObject, Sendable {
    /// What it says, until it ends.
    var lines: AsyncThrowingStream<String, Error> { get }
    /// What it complained about, for when it ended.
    var complaint: String { get }
    func send(_ line: String)
    /// Lets it finish what it is saving. With `now`, also stops what it is doing.
    func end(now: Bool)
}

/// The Claude Code that is installed on this Mac, with the user's own login.
public struct ClaudeCode: Sendable {
    public static let model = "claude-sonnet-5"
    static let effort = "medium"

    public typealias Launch = @Sendable (_ arguments: [String], _ folder: URL) throws -> ClaudeProcess
    private let launch: Launch

    public init(launch: @escaping Launch = { try LiveClaude(arguments: $0, folder: $1) }) { self.launch = launch }

    /// What it says when asked to resume a session that is not on this Mac.
    static let missing = "No conversation found"

    private static let wire = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                               "--include-partial-messages", "--model", model, "--effort", effort]

    /// The whole Claude Code with its tools, and the tutor's own skills. None of the user's CLAUDE.md, skills, settings or
    /// servers: those are for their own work, not for teaching.
    /// `notebook` is the one the student has open, if the conversation is held in one. Without `kept`, it leaves no
    /// record to resume.
    static func conversation(id: String, resuming: Bool, system: String, root: URL, notebook: URL? = nil, profile: URL,
                             kept: Bool = true) -> [String] {
        // The app holds the notebooks, maybe with changes that are not saved: they are written with its tools only.
        let denied = rules(root, inside: "/**/*.ipynb") + (notebook.map { rules($0) } ?? [])
        return wire + [
            resuming ? "--resume" : "--session-id", id,
            "--setting-sources", "", "--strict-mcp-config", "--plugin-dir", Briefs.plugin.path,
            // Claude Code decides what is safe. What it would ask about is refused, as there is nobody to ask.
            "--permission-mode", "auto", "--permission-prompts", "none",
            "--disallowedTools", "AskUserQuestion,EnterPlanMode,ExitPlanMode",
            "--mcp-config", #"{"mcpServers":{"pytoplasm":{"type":"sdk","name":"pytoplasm"}}}"#, "--allowedTools", tools.map { "mcp__pytoplasm__" + $0 }.joined(separator: ","),
            // The tutor keeps the student's profile.
            "--settings", text(.dict(["permissions": .dict(["deny": .array(denied.map { .string($0) }),
                                                            "allow": .array(rules(profile).map { .string($0) })])])),
            "--append-system-prompt", system,
        ] + (kept ? [] : ["--no-session-persistence"])
    }

    /// The app's own tools, which need no permission.
    static let tools = ["write_cell", "new_notebook", "new_folder", "read_notebook", "practice_record"]

    /// Edit rules for a file, or for what is `inside` a folder, which cover every tool that changes files.
    private static func rules(_ url: URL, inside: String = "") -> [String] {
        var paths = [url.path]
        let real = url.resolvingSymlinksInPath().path
        if real != url.path { paths.append(real) }
        return paths.map { path in
            "Edit(/" + path.map { #"\*?[]!"#.contains($0) ? "\\\($0)" : String($0) }.joined() + inside + ")"
        }
    }

    static func text(_ json: JSON) -> String { String(decoding: json.serialized(indent: false), as: UTF8.self).trimmingCharacters(in: .newlines) }

    @MainActor func session(_ arguments: [String], in folder: URL, tools: [ClaudeSession.Tool] = []) throws -> ClaudeSession {
        ClaudeSession(try launch(arguments, folder), tools: tools)
    }
}

/// One conversation with a running Claude Code.
@MainActor
public final class ClaudeSession {
    public struct Answer: Sendable {
        public var text = ""
        public var stopReason: String?
    }

    struct Tool {
        let name: String
        let definition: JSON
        /// Gives the result, and whether it failed. Claude waits for it, so what it says next is read after.
        let call: @MainActor (JSON) async -> (String, failed: Bool)
    }

    private let process: ClaudeProcess
    private let tools: [Tool]
    private var waiter: CheckedContinuation<Answer, Error>?
    private var onText: ((String) -> Void)?
    private var onActivity: ((String?) -> Void)?
    private var settled: [CheckedContinuation<Void, Never>] = []
    private var streamed = ""
    private var breaks = false
    private var turn = 0
    private(set) var isOpen = true
    /// A question is being answered, even if nobody waits for it any more.
    private(set) var isAnswering = false

    init(_ process: ClaudeProcess, tools: [Tool] = []) {
        self.process = process
        self.tools = tools
        if !tools.isEmpty {
            send(.dict(["type": .string("control_request"), "request_id": .string("start"),
                        "request": .dict(["subtype": .string("initialize"), "sdkMcpServers": .array([.string("pytoplasm")])])]))
        }
        let lines = process.lines
        Task.detached { [weak self] in
            var problem: Error?
            do {
                for try await line in lines {
                    // Lines can be long, so they are read here.
                    guard !Self.ignored(line), let json = try? JSON.parse(Data(line.utf8)), Self.matters(json) else { continue }
                    await self?.take(json)
                }
            } catch { problem = error }
            await self?.ended(problem)
        }
    }

    deinit { process.end(now: isAnswering) }

    func close() {
        guard isOpen else { return }
        isOpen = false
        process.end(now: isAnswering)
        isAnswering = false
        finish(.failure(CancellationError()))
        settle()
    }

    func ask(_ texts: [String], onText: @escaping (String) -> Void = { _ in }, onActivity: @escaping (String?) -> Void = { _ in }) async throws -> Answer {
        try Task.checkCancellation()
        guard isOpen, !isAnswering else { throw KitError("Claude Code is not ready. Try again.") }
        isAnswering = true
        turn += 1
        let turn = turn
        streamed = ""
        breaks = false
        self.onText = onText
        self.onActivity = onActivity
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                self.waiter = waiter
                send(.dict(["type": .string("user"), "parent_tool_use_id": .null, "session_id": .string(""), "message": .dict([
                    "role": .string("user"),
                    "content": .array(texts.map { .dict(["type": .string("text"), "text": .string($0)]) }),
                ])]))
                // Cancelled before there was a question to interrupt.
                if Task.isCancelled { interrupt() }
            }
        } onCancel: {
            // Not a later question.
            Task { @MainActor in if turn == self.turn { self.interrupt() } }
        }
    }

    /// Stops the answer. The conversation can go on.
    func interrupt() {
        guard isOpen, isAnswering, waiter != nil else { return }
        send(.dict(["type": .string("control_request"), "request_id": .string(UUID().uuidString), "request": .dict(["subtype": .string("interrupt")])]))
        finish(.failure(CancellationError()))
    }

    /// Waits until an interrupted answer has ended. Closes if it does not.
    func settleDown(within time: Duration = .seconds(5)) async {
        guard isOpen, isAnswering else { return }
        let limit = Task { [weak self] in
            try await Task.sleep(for: time)
            self?.close()
        }
        await withCheckedContinuation { settled.append($0) }
        limit.cancel()
    }

    // MARK: What it says

    private nonisolated static func matters(_ json: JSON) -> Bool {
        switch json["type"]?.string {
        // Text of agents it started is not part of the answer.
        case "stream_event": json["parent_tool_use_id"]?.string == nil
        case "result", "control_request": true
        default: false
        }
    }

    /// Whole messages and tool results can be long, and are not needed. Claude Code writes the type first;
    /// a line that starts any other way is read to find out.
    private nonisolated static func ignored(_ line: String) -> Bool {
        guard line.hasPrefix("{\"type\":\"") else { return false }
        let type = String(decoding: line.utf8.dropFirst(9).prefix { $0 != 0x22 }, as: UTF8.self)
        return !["stream_event", "result", "control_request"].contains(type)
    }

    private func take(_ json: JSON) async {
        guard isOpen else { return }
        switch json["type"]?.string {
        case "stream_event": if let event = json["event"] { take(event: event) }
        case "control_request": await reply(to: json)
        case "result": end(json)
        default: break
        }
    }

    private func take(event: JSON) {
        guard waiter != nil else { return }
        switch event["type"]?.string {
        case "content_block_start":
            let block = event["content_block"]
            switch block?["type"]?.string {
            case "text": breaks = breaks || !streamed.isEmpty
            case "tool_use": if let name = block?["name"]?.string { onActivity?(name) }
            default: break
            }
        case "content_block_delta":
            guard let piece = event["delta"]?["text"]?.string, !piece.isEmpty else { return }
            let text = (breaks ? "\n\n" : "") + piece
            breaks = false
            streamed += text
            onActivity?(nil)
            onText?(text)
        default: break
        }
    }

    private func end(_ json: JSON) {
        guard isAnswering else { return }
        isAnswering = false
        defer { settle() }
        guard waiter != nil else { return }
        let text = json["result"]?.string ?? ""
        let reason = json["stop_reason"]?.string
        if json["is_error"]?.bool == true || json["subtype"]?.string != "success" {
            let errors = (json["errors"]?.array ?? []).compactMap(\.string).joined(separator: "\n")
            return finish(.failure(Self.problem(text.isEmpty ? errors : text)))
        }
        if reason == "refusal" { return finish(.failure(KitError("Claude declined to answer this."))) }
        // Not everything is streamed.
        if streamed.isEmpty, !text.isEmpty {
            streamed = text
            onText?(text)
        }
        finish(.success(Answer(text: streamed, stopReason: reason)))
    }

    static func problem(_ message: String) -> KitError {
        let lower = message.lowercased()
        if lower.contains("/login") || lower.contains("not logged in") || lower.contains("authentication") {
            return KitError("Claude Code is not logged in. Run this in Terminal, log in, then try again:\nclaude")
        }
        return KitError(message.isEmpty ? "Claude Code stopped with an error. Try again." : message)
    }

    private func ended(_ problem: Error?) {
        guard isOpen else { return }
        isOpen = false
        isAnswering = false
        process.end(now: true)
        let complaint = process.complaint.trimmingCharacters(in: .whitespacesAndNewlines)
        finish(.failure(problem ?? Self.problem(complaint.isEmpty ? "Claude Code stopped unexpectedly. Try again." : String(complaint.suffix(600)))))
        settle()
    }

    private func finish(_ result: Result<Answer, Error>) {
        let waiter = waiter
        self.waiter = nil
        onText = nil
        onActivity = nil
        waiter?.resume(with: result)
    }

    private func settle() {
        let waiting = settled
        settled = []
        waiting.forEach { $0.resume() }
    }

    private func send(_ json: JSON) { process.send(ClaudeCode.text(json)) }

    // MARK: The app's own tools

    private func reply(to json: JSON) async {
        guard let id = json["request_id"], let request = json["request"] else { return }
        var response: [String: JSON] = ["request_id": id]
        if request["subtype"]?.string == "mcp_message", let message = request["message"] {
            response["subtype"] = .string("success")
            response["response"] = .dict(["mcp_response": await answer(message)])
        } else {
            // Without an answer it would wait forever.
            response["subtype"] = .string("error")
            response["error"] = .string("The app cannot do this.")
        }
        guard isOpen else { return }
        send(.dict(["type": .string("control_response"), "response": .dict(response)]))
    }

    private func answer(_ message: JSON) async -> JSON {
        var result: JSON = .dict([:])
        switch message["method"]?.string {
        case "initialize":
            result = .dict(["protocolVersion": message["params"]?["protocolVersion"] ?? .string("2025-06-18"),
                            "capabilities": .dict(["tools": .dict([:])]),
                            "serverInfo": .dict(["name": .string("pytoplasm"), "version": .string("1")])])
        case "tools/list": result = .dict(["tools": .array(tools.map(\.definition))])
        case "tools/call":
            var text = "There is no such tool.", failed = true
            // After a stop, nothing more is written.
            if waiter == nil { text = "The student stopped you." }
            else if let tool = tools.first(where: { $0.name == message["params"]?["name"]?.string }) {
                (text, failed) = await tool.call(message["params"]?["arguments"] ?? .dict([:]))
                breaks = true
            }
            result = .dict(["content": .array([.dict(["type": .string("text"), "text": .string(text)])]), "isError": .bool(failed)])
        default: break
        }
        return .dict(["jsonrpc": .string("2.0"), "id": message["id"] ?? .int(0), "result": result])
    }
}

/// Cuts what Claude Code prints into lines. Not at other separators, which JSON text may hold.
/// Each read costs its own length, however many lines it holds.
struct LineSplitter {
    private var rest = Data()

    mutating func feed(_ data: Data) -> [String] {
        var lines: [String] = []
        // Only the new bytes are searched: the rest holds no line break.
        var start = rest.endIndex
        rest += data
        var lineStart = rest.startIndex
        while let end = rest[start...].firstIndex(of: 0x0A) {
            lines.append(String(decoding: rest[lineStart..<end], as: UTF8.self))
            lineStart = end + 1
            start = lineStart
        }
        if lineStart > rest.startIndex { rest = Data(rest[lineStart...]) }
        return lines
    }

    /// What came after the last line break.
    mutating func finish() -> String? {
        defer { rest = Data() }
        return rest.isEmpty ? nil : String(decoding: rest, as: UTF8.self)
    }
}

/// The real one.
public final class LiveClaude: ClaudeProcess, @unchecked Sendable {
    public let lines: AsyncThrowingStream<String, Error>
    private let process = Process()
    private let input: FileHandle
    private let queue = DispatchQueue(label: "claude")
    private let lock = NSLock()
    private var errors = Data()

    static var places: [String] {
        [NSHomeDirectory() + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
    }

    /// An API key would be used instead of the login. The rest is from a Claude Code that the app was started in.
    static func environment(_ old: [String: String]) -> [String: String] {
        var new = old.filter { name, _ in
            !["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDECODE"].contains(name) && !name.hasPrefix("CLAUDE_CODE_")
        }
        // Apps do not get the paths of the shell, which hooks and tools need.
        let own = [NSHomeDirectory() + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        let given = (old["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        new["PATH"] = (own.filter { !given.contains($0) } + given).joined(separator: ":")
        // Work that goes on after an answer would be taken for the next one.
        new["CLAUDE_CODE_DISABLE_BACKGROUND_TASKS"] = "1"
        return new
    }

    public convenience init(arguments: [String], folder: URL) throws {
        try self.init(tool: Self.places.first { FileManager.default.isExecutableFile(atPath: $0) }, arguments: arguments, folder: folder)
    }

    init(tool: String?, arguments: [String], folder: URL) throws {
        guard let tool else {
            throw KitError("Claude Code is not installed. Install it in Terminal with:\ncurl -fsSL https://claude.ai/install.sh | bash\nThen log in with:\nclaude")
        }
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        input = stdin.fileHandleForWriting
        // Writing to one that has ended must not end the app.
        _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.environment = Self.environment(ProcessInfo.processInfo.environment)
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        let (stream, out) = AsyncThrowingStream<String, Error>.makeStream()
        lines = stream
        try process.run()
        let reader = stdout.fileHandleForReading, complaints = stderr.fileHandleForReading
        Thread.detachNewThread {
            var splitter = LineSplitter()
            while true {
                let data = reader.availableData
                if data.isEmpty { break }
                splitter.feed(data).forEach { out.yield($0) }
            }
            if let last = splitter.finish() { out.yield(last) }
            out.finish()
        }
        Thread.detachNewThread { [weak self] in
            while true {
                let data = complaints.availableData
                guard !data.isEmpty, let self else { break }
                lock.withLock { if self.errors.count < 100_000 { self.errors += data } }
            }
        }
    }

    public var complaint: String { lock.withLock { String(decoding: errors, as: UTF8.self) } }

    /// Not here, as a full pipe would block.
    public func send(_ line: String) {
        queue.async { [input] in try? input.write(contentsOf: Data((line + "\n").utf8)) }
    }

    public func end(now: Bool) {
        if now, process.isRunning { process.terminate() }
        queue.async { [input] in try? input.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [process] in
            if process.isRunning { process.terminate() }
        }
    }
}
