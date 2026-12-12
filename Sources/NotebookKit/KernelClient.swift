import Foundation
import ShellCore

/// Talks to one Jupyter kernel through the server's WebSocket.
@MainActor
public final class KernelClient {
    public enum Event: Sendable {
        case started(Int)
        case output(JSON)                        // An nbformat output object.
        case update(displayID: String, JSON)     // Replaces outputs with the same display id.
        case clear(wait: Bool)
        case input(prompt: String, password: Bool)
    }

    public enum Outcome: String, Sendable { case ok, error, aborted, disconnected }

    /// idle, busy, starting, restarting, dead or disconnected.
    public private(set) var status = "starting" { didSet { onStatus?(status) } }
    public var onStatus: ((String) -> Void)?
    /// Connecting, until the kernel has answered and the setup has run. Its idle and busy do not count yet.
    private var settingUp = false

    private let server: JupyterServer
    private let session = UUID().uuidString
    private var kernelID: String?
    private var sessionID: String?
    private var socket: URLSessionWebSocketTask?

    private struct Execution {
        let handler: (Event) -> Void
        let continuation: CheckedContinuation<Outcome, Never>
        var outcome: Outcome?
        var idle = false
    }
    private var executions: [String: Execution] = [:]
    private var replies: [String: CheckedContinuation<JSON, Error>] = [:]
    private var inputParent: JSON?

    /// The kernel's ipywidgets.
    public let widgets: WidgetStore

    public init(server: JupyterServer, widgets: WidgetStore? = nil) {
        self.server = server
        let widgets = widgets ?? WidgetStore()
        self.widgets = widgets
        widgets.send = { [weak self] comm, data in
            self?.send("comm_msg", .dict(["comm_id": .string(comm), "data": data]), id: UUID().uuidString, channel: "shell")
        }
    }

    // MARK: Lifecycle

    public func start(path: String, kernelName: String) async throws {
        try await server.start()
        let body = JSON.dict([
            "path": .string(path), "name": .string(path), "type": .string("notebook"),
            "kernel": .dict(["name": .string(kernelName)]),
        ])
        let reply = try await rest("POST", "api/sessions", body)
        guard let id = reply["kernel"]?["id"]?.string else { throw KitError("Jupyter did not start a kernel.") }
        kernelID = id
        sessionID = reply["id"]?.string
        try await connect()
    }

    private func connect() async throws {
        guard let kernelID else { throw KitError("There is no kernel.") }
        disconnect()
        let url = server.channelsURL(kernel: kernelID, session: session)
        var request = URLRequest(url: url)
        request.setValue("token \(server.token)", forHTTPHeaderField: "Authorization")
        let socket = JupyterServer.session.webSocketTask(with: request)
        socket.maximumMessageSize = 512 << 20
        self.socket = socket
        settingUp = true
        defer { settingUp = false }
        socket.resume()
        receive(from: socket)
        let info = try await withTimeout(30) { try await self.request("kernel_info_request", .dict([:])) }
        if info["language_info"]?["name"]?.string == "python" { _ = await execute(Self.setup, silent: true) { _ in } }
        settingUp = false
        if status == "starting" || status == "disconnected" || status == "restarting" { status = "idle" }
    }

    public func interrupt() async throws {
        guard let kernelID else { return }
        _ = try await rest("POST", "api/kernels/\(kernelID)/interrupt", .dict([:]))
    }

    public func restart() async throws {
        guard let kernelID else { return }
        finishAll(.aborted)
        disconnect()  // The old kernel's last messages must not change the status.
        status = "restarting"
        widgets.reset()
        _ = try await rest("POST", "api/kernels/\(kernelID)/restart", .dict([:]))
        try await connect()
    }

    /// Ends the kernel and its session. Otherwise Jupyter would give the session's kernel to the next one
    /// started for the same notebook.
    public func shutDown() async {
        disconnect()
        if let sessionID { _ = try? await rest("DELETE", "api/sessions/\(sessionID)", .dict([:])) }
        // A kernel that died is being restarted by Jupyter, which refuses to end it until it is back. Asked again
        // until it is gone, or the next session would be given it, still restarting.
        if let kernelID {
            for _ in 0..<40 {
                do { _ = try await rest("DELETE", "api/kernels/\(kernelID)", .dict([:])); break } catch {
                    if (error as? KitError)?.message.contains("does not exist") ?? true { break }
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        kernelID = nil
        sessionID = nil
    }

    public func disconnect() {
        let old = socket
        socket = nil
        old?.cancel(with: .goingAway, reason: nil)
        finishAll(.disconnected)
    }

    // MARK: Requests

    /// Run before any cell. Plots come out sharp on Retina screens, and a notebook can still change it with `%config`.
    static let setup = """
    try:
        get_ipython().run_line_magic('config', "InlineBackend.figure_format = 'retina'")
    except Exception:
        pass
    """

    /// Runs code. Returns after the reply and all of its output have arrived.
    /// Silent code does not count as a run and is not in the history.
    public func execute(_ code: String, silent: Bool = false, handler: @escaping (Event) -> Void) async -> Outcome {
        let id = UUID().uuidString
        let content = JSON.dict([
            "code": .string(code), "silent": .bool(silent), "store_history": .bool(!silent),
            "user_expressions": .dict([:]), "allow_stdin": .bool(true), "stop_on_error": .bool(true),
        ])
        return await withCheckedContinuation { continuation in
            executions[id] = Execution(handler: handler, continuation: continuation)
            send("execute_request", content, id: id, channel: "shell") { [weak self] in
                self?.finish(id, .disconnected)
            }
        }
    }

    public struct Completions: Sendable {
        public let matches: [String]
        public let range: NSRange

        public init(matches: [String], range: NSRange) {
            self.matches = matches
            self.range = range
        }
    }

    /// `cursor` and the returned range are UTF-16 offsets. Jupyter counts Unicode scalars.
    public func complete(_ code: String, cursor: Int) async throws -> Completions {
        let prefix = (code as NSString).substring(to: cursor)
        let reply = try await withTimeout(5) {
            try await self.request("complete_request", .dict([
                "code": .string(code), "cursor_pos": .int(prefix.unicodeScalars.count),
            ]))
        }
        func utf16(_ scalars: Int) -> Int {
            String(String.UnicodeScalarView(code.unicodeScalars.prefix(max(0, scalars)))).utf16.count
        }
        let start = utf16(reply["cursor_start"]?.int ?? 0)
        let end = utf16(reply["cursor_end"]?.int ?? 0)
        return Completions(matches: reply["matches"]?.array?.compactMap(\.string) ?? [],
                           range: NSRange(location: start, length: max(0, end - start)))
    }

    /// What the kernel knows of the name at the cursor, such as a function's signature and docstring, with
    /// ANSI colors. Nil if it knows nothing. `cursor` is a UTF-16 offset.
    public func inspect(_ code: String, cursor: Int, detail: Int = 0) async throws -> String? {
        let prefix = (code as NSString).substring(to: min(cursor, (code as NSString).length))
        let reply = try await withTimeout(5) {
            try await self.request("inspect_request", .dict([
                "code": .string(code), "cursor_pos": .int(prefix.unicodeScalars.count), "detail_level": .int(detail),
            ]))
        }
        guard reply["status"]?.string == "ok", reply["found"]?.bool == true,
              let text = reply["data"]?["text/plain"]?.text, !text.isEmpty else { return nil }
        return text
    }

    /// A request of the Debug Adapter Protocol, which the kernel hands to debugpy. Goes on the control channel,
    /// which the kernel reads even while code runs or waits at a breakpoint. Returns the response's body.
    public func debug(_ command: String, _ arguments: JSON = .dict([:])) async throws -> JSON {
        debugSequence += 1
        let content = JSON.dict([
            "type": .string("request"), "seq": .int(debugSequence), "command": .string(command), "arguments": arguments,
        ])
        let reply = try await withTimeout(15) { try await self.request("debug_request", content, channel: "control") }
        guard reply["success"]?.bool == true else {
            throw KitError(reply["message"]?.string ?? "The debugger could not \(command).")
        }
        return reply["body"] ?? .dict([:])
    }
    private var debugSequence = 0

    /// Events of the debugger, such as `stopped` at a breakpoint.
    public var onDebugEvent: ((_ event: String, _ body: JSON) -> Void)?

    /// Answers Python's `input()`.
    public func reply(input: String) {
        guard let parent = inputParent else { return }
        inputParent = nil
        send("input_reply", .dict(["value": .string(input), "status": .string("ok")]),
             id: UUID().uuidString, channel: "stdin", parent: parent)
    }

    private func request(_ type: String, _ content: JSON, channel: String = "shell") async throws -> JSON {
        let id = UUID().uuidString
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                replies[id] = continuation
                send(type, content, id: id, channel: channel) { [weak self] in
                    self?.replies.removeValue(forKey: id)?.resume(throwing: KitError("The kernel is not connected."))
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.replies.removeValue(forKey: id)?.resume(throwing: KitError("The kernel did not answer."))
            }
        }
    }

    private func withTimeout<T: Sendable>(_ seconds: Double, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let task = Task { try await work() }
        let timer = Task {
            try await Task.sleep(for: .seconds(seconds))
            task.cancel()
        }
        defer { timer.cancel() }
        return try await task.value
    }

    private func send(_ type: String, _ content: JSON, id: String, channel: String,
                      parent: JSON = .dict([:]), onFailure: @escaping @MainActor () -> Void = {}) {
        let message = JSON.dict([
            "header": .dict([
                "msg_id": .string(id), "msg_type": .string(type), "username": .string("pytoplasm"),
                "session": .string(session), "version": .string("5.3"),
                "date": .string(Date().formatted(.iso8601)),
            ]),
            "parent_header": parent, "metadata": .dict([:]), "content": content,
            "buffers": .array([]), "channel": .string(channel),
        ])
        guard let socket else { return onFailure() }
        socket.send(.string(String(decoding: message.serialized(indent: false), as: UTF8.self))) { error in
            if error != nil { Task { @MainActor in onFailure() } }
        }
    }

    private func rest(_ method: String, _ path: String, _ body: JSON) async throws -> JSON {
        var request = URLRequest(url: server.baseURL.appendingPathComponent(path), timeoutInterval: 60)
        request.httpMethod = method
        request.setValue("token \(server.token)", forHTTPHeaderField: "Authorization")
        request.httpBody = body.serialized(indent: false)
        let (data, response) = try await JupyterServer.session.data(for: request)
        let reply = data.isEmpty ? JSON.null : try JSON.parse(data)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw KitError(reply["message"]?.string ?? "Jupyter answered with error \(code).")
        }
        return reply
    }

    // MARK: Messages

    private func receive(from socket: URLSessionWebSocketTask) {
        // Frames are read and parsed away from the window, so a large image or table does not hold it up.
        // Only what they say is handled on it, in order.
        Task.detached(priority: .userInitiated) { [weak self] in
            while true {
                do {
                    let message = try await socket.receive()
                    let json: JSON?
                    switch message {
                    case .string(let text): json = try? JSON.parse(Data(text.utf8))
                    case .data(let binary): json = try? JSON.parse(binary)
                    @unknown default: continue
                    }
                    guard await self?.take(json, from: socket) == true else { return }
                } catch {
                    await self?.lost(socket)
                    return
                }
            }
        }
    }

    /// Whether the socket is still the one in use.
    private func take(_ json: JSON?, from socket: URLSessionWebSocketTask) -> Bool {
        guard self.socket === socket else { return false }
        if let json { handle(json) }
        return true
    }

    private func lost(_ socket: URLSessionWebSocketTask) {
        guard self.socket === socket else { return }
        self.socket = nil
        status = "disconnected"
        finishAll(.disconnected)
    }

    private func handle(_ message: JSON) {
        let type = message["header"]?["msg_type"]?.string ?? ""
        let parent = message["parent_header"]?["msg_id"]?.string ?? ""
        let content = message["content"] ?? .dict([:])

        if type == "status" {
            let state = content["execution_state"]?.string ?? ""
            if state == "restarting" || state == "dead" { finishAll(.aborted) }
            // Not ready until its setup has run: a cell run before that would draw its plots at half the sharpness.
            if !(settingUp && (state == "idle" || state == "busy")) { status = state }
            if state == "idle", executions[parent] != nil {
                executions[parent]?.idle = true
                finishIfDone(parent)
            }
            return
        }
        if type == "execute_reply" {
            executions[parent]?.outcome = Outcome(rawValue: content["status"]?.string ?? "") ?? .error
            return finishIfDone(parent)
        }
        if type.hasSuffix("_reply"), let reply = replies.removeValue(forKey: parent) {
            return reply.resume(returning: content)
        }
        if type == "debug_event" {
            onDebugEvent?(content["event"]?.string ?? "", content["body"] ?? .dict([:]))
            return
        }
        if type.hasPrefix("comm_") {
            widgets.handle(type: type, content: content)
            return
        }
        // Inside `with output:`, and what `interact` shows.
        if let catcher = widgets.catcher(for: parent) {
            if type == "clear_output" {
                widgets.clear(catcher, wait: content["wait"]?.bool ?? false)
                return
            }
            if let output = Self.output(type, content) {
                widgets.catchOutput(output, in: catcher)
                return
            }
        }
        guard let handler = executions[parent]?.handler else { return }
        switch type {
        case "execute_input":
            if let count = content["execution_count"]?.int { handler(.started(count)) }
        case "stream":
            handler(.output(.dict([
                "output_type": .string("stream"), "name": content["name"] ?? .string("stdout"),
                "text": content["text"] ?? .string(""),
            ])))
        case "execute_result", "display_data", "update_display_data":
            let updating = type == "update_display_data"
            var output: [String: JSON] = [
                "output_type": .string(updating ? "display_data" : type),
                "data": content["data"] ?? .dict([:]), "metadata": content["metadata"] ?? .dict([:]),
            ]
            if type == "execute_result" { output["execution_count"] = content["execution_count"] ?? .null }
            let displayID = content["transient"]?["display_id"]?.string
            if updating {
                if let displayID { handler(.update(displayID: displayID, .dict(output))) }
            } else {
                if let displayID { output["transient"] = .dict(["display_id": .string(displayID)]) }
                handler(.output(.dict(output)))
            }
        case "error":
            handler(.output(.dict([
                "output_type": .string("error"), "ename": content["ename"] ?? .string("Error"),
                "evalue": content["evalue"] ?? .string(""), "traceback": content["traceback"] ?? .array([]),
            ])))
        case "clear_output":
            handler(.clear(wait: content["wait"]?.bool ?? false))
        case "input_request":
            inputParent = message["header"]
            handler(.input(prompt: content["prompt"]?.string ?? "", password: content["password"]?.bool ?? false))
        default: break
        }
    }

    /// An nbformat output for an output message, as an Output widget keeps it.
    private static func output(_ type: String, _ content: JSON) -> JSON? {
        switch type {
        case "stream":
            return .dict(["output_type": .string("stream"), "name": content["name"] ?? .string("stdout"),
                          "text": content["text"] ?? .string("")])
        case "execute_result", "display_data":
            return .dict(["output_type": .string("display_data"), "data": content["data"] ?? .dict([:]),
                          "metadata": content["metadata"] ?? .dict([:])])
        case "error":
            return .dict(["output_type": .string("error"), "ename": content["ename"] ?? .string("Error"),
                          "evalue": content["evalue"] ?? .string(""), "traceback": content["traceback"] ?? .array([])])
        default: return nil
        }
    }

    private func finishIfDone(_ id: String) {
        guard let execution = executions[id], execution.idle, let outcome = execution.outcome else { return }
        finish(id, outcome)
    }

    private func finish(_ id: String, _ outcome: Outcome) {
        executions.removeValue(forKey: id)?.continuation.resume(returning: outcome)
    }

    private func finishAll(_ outcome: Outcome) {
        inputParent = nil
        for id in Array(executions.keys) { finish(id, outcome) }
        for id in Array(replies.keys) {
            replies.removeValue(forKey: id)?.resume(throwing: KitError("The kernel connection closed."))
        }
    }
}
