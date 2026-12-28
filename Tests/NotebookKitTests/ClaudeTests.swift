import XCTest
@testable import NotebookKit

/// Plays Claude Code from a list of answers, and keeps what was sent. Nothing is started.
final class FakeClaude: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var replies: [[String]]
    private var started: [[String]] = []
    private var received: [(text: String, launch: Int)] = []
    private var other: [JSON] = []
    private var processes: [Process] = []
    /// Why it cannot be started.
    var refuses: String?
    /// What was already on its way when it was interrupted.
    var afterInterrupt: [String] = []

    init(_ replies: [[String]]) { self.replies = replies }

    var launches: [[String]] { lock.withLock { started } }
    /// The questions, with everything that went along.
    var messages: [String] { lock.withLock { received.map(\.text) } }
    /// Which start each question went to.
    var places: [Int] { lock.withLock { received.map(\.launch) } }
    var controls: [JSON] { lock.withLock { other } }
    var ended: [Bool] { lock.withLock { processes.map(\.isOver) } }

    var client: ClaudeCode {
        ClaudeCode { [self] arguments, _ in
            if let refuses { throw KitError(refuses) }
            return lock.withLock {
                started.append(arguments)
                processes.append(Process(self, started.count - 1))
                return processes.last!
            }
        }
    }

    final class Process: ClaudeProcess, @unchecked Sendable {
        let lines: AsyncThrowingStream<String, Error>
        let complaint = "it broke"
        private let out: AsyncThrowingStream<String, Error>.Continuation
        private let fake: FakeClaude
        private let index: Int
        private(set) var isOver = false

        init(_ fake: FakeClaude, _ index: Int) {
            (self.fake, self.index) = (fake, index)
            (lines, out) = AsyncThrowingStream.makeStream()
        }

        func send(_ line: String) {
            guard let json = try? JSON.parse(Data(line.utf8)) else { return }
            fake.lock.withLock {
                guard json["type"]?.string == "user" else {
                    fake.other.append(json)
                    if json["request"]?["subtype"]?.string == "interrupt" { (fake.afterInterrupt + [FakeClaude.failure("")]).forEach { out.yield($0) } }
                    return
                }
                fake.received.append(((json["message"]?["content"]?.array ?? []).compactMap { $0["text"]?.string }.joined(separator: "\n"), index))
                for line in fake.replies.isEmpty ? [] : fake.replies.removeFirst() {
                    if line == FakeClaude.crash { out.finish() } else { out.yield(line) }
                }
            }
        }

        func end(now: Bool) {
            isOver = true
            out.finish()
        }
    }

    static let crash = "crash"
    static func line(_ json: JSON) -> String { ClaudeCode.text(json) }
    static func event(_ json: JSON, parent: String? = nil) -> String {
        line(.dict(["type": .string("stream_event"), "event": json, "parent_tool_use_id": parent.map { .string($0) } ?? .null]))
    }
    static func block(_ type: String, name: String = "") -> String {
        event(.dict(["type": .string("content_block_start"), "content_block": .dict(["type": .string(type), "name": .string(name)])]))
    }
    static func text(_ piece: String, parent: String? = nil) -> String {
        event(.dict(["type": .string("content_block_delta"), "delta": .dict(["type": .string("text_delta"), "text": .string(piece)])]), parent: parent)
    }
    static func result(_ text: String = "", stop: String = "end_turn") -> String {
        line(.dict(["type": .string("result"), "subtype": .string("success"), "is_error": .bool(false),
                    "result": .string(text), "stop_reason": .string(stop)]))
    }
    static func failure(_ error: String) -> String {
        line(.dict(["type": .string("result"), "subtype": .string("error_during_execution"), "is_error": .bool(true), "errors": .array([.string(error)])]))
    }
    static let begins = [#"{"type":"system","subtype":"init","session_id":"s"}"#, #"{"type":"rate_limit_event"}"#, "not json"]
    /// Begins to answer, and no more.
    static func half(_ piece: String) -> [String] { begins + [block("thinking"), block("text"), text(piece)] }
    static func answer(_ pieces: [String], stop: String = "end_turn") -> [String] {
        begins + [block("thinking"), block("text")] + pieces.map { text($0) } + [result(pieces.joined(), stop: stop)]
    }
    static func call(_ source: String, kind: String = "code", _ place: [String: Int] = [:]) -> String {
        var arguments: [String: JSON] = ["kind": .string(kind), "source": .string(source)]
        for (name, number) in place { arguments[name] = .int(number) }
        return rpc("tools/call", .dict(["name": .string("write_cell"), "arguments": .dict(arguments)]))
    }
    static func rpc(_ method: String, _ params: JSON = .dict([:]), id: JSON? = .int(7)) -> String {
        var message: JSON = .dict(["jsonrpc": .string("2.0"), "method": .string(method), "params": params])
        message["id"] = id
        return line(.dict(["type": .string("control_request"), "request_id": .string("c"),
                           "request": .dict(["subtype": .string("mcp_message"), "server_name": .string("pytoplasm"), "message": message])]))
    }
    static func write(_ source: String, kind: String = "code") -> [String] {
        begins + [block("tool_use", name: "mcp__pytoplasm__write_cell"), call(source, kind: kind), result()]
    }
}

@MainActor
final class ClaudeTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func notebook(_ source: String = "x = [1]\nx[3]") throws -> Notebook {
        let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil)
        notebook.setSource(source, of: notebook.cells[0])
        return notebook
    }

    private func until(_ done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !done(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done())
    }

    private func wait(_ tutor: Tutor) async throws { try await until { !tutor.isBusy } }

    private func session(_ fake: FakeClaude) throws -> ClaudeSession { try fake.client.session([], in: folder) }

    private func value(_ name: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: name).map { arguments[$0 + 1] }
    }

    // MARK: Claude Code

    /// Many lines in one read, and a line split between reads. Each byte is looked at about once.
    func testLineSplitter() {
        var splitter = LineSplitter()
        XCTAssertEqual(splitter.feed(Data("{\"a\":1}\n{\"b\"".utf8)), ["{\"a\":1}"])
        XCTAssertEqual(splitter.feed(Data(":2}\n\n{\"c\":\"\u{2028}é\"}\n{\"d".utf8)), ["{\"b\":2}", "", "{\"c\":\"\u{2028}é\"}"])
        XCTAssertEqual(splitter.finish(), "{\"d")
        XCTAssertNil(splitter.finish())

        let line = String(repeating: "x", count: 49) + "\n", count = 40_000
        let start = ContinuousClock.now
        let lines = splitter.feed(Data(String(repeating: line, count: count).utf8))
        let took = ContinuousClock.now - start
        XCTAssertEqual(lines.count, count)
        XCTAssertEqual(lines.last, String(line.dropLast()))
        XCTAssertLessThan(took, .milliseconds(300), "Two megabytes of lines took \(took)")
    }

    func testArguments() throws {
        let url = URL(fileURLWithPath: "/a/My [odd] (1).ipynb")
        let profile = URL(fileURLWithPath: "/a/Learner Profile.md")
        let root = URL(fileURLWithPath: "/a")
        let new = ClaudeCode.conversation(id: "i", resuming: false, system: "S", root: root, notebook: url, profile: profile)
        XCTAssertEqual(value("--session-id", in: new), "i")
        XCTAssertFalse(new.contains("--resume"))
        XCTAssertEqual(value("--model", in: new), "claude-sonnet-5")
        XCTAssertEqual(value("--permission-mode", in: new), "auto")
        XCTAssertEqual(value("--append-system-prompt", in: new), "S")
        // The user's own CLAUDE.md, skills, settings and servers are for their work, not for teaching: none are loaded.
        XCTAssertEqual(value("--setting-sources", in: new), "")
        XCTAssertTrue(new.contains("--strict-mcp-config"))
        // The tutor's own skills are.
        let plugin = URL(fileURLWithPath: try XCTUnwrap(value("--plugin-dir", in: new)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: plugin.appendingPathComponent("skills/math-practice/SKILL.md").path))
        // Claude Code's own prompt stays, with its tools.
        for option in ["--system-prompt", "--safe-mode", "--bare", "--dangerously-skip-permissions", "--no-session-persistence", "--disable-slash-commands"] {
            XCTAssertFalse(new.contains(option), option)
        }
        let settings = try JSON.parse(Data(XCTUnwrap(value("--settings", in: new)).utf8))
        // No notebook's file is edited behind the app, which may hold it open: neither the one asked in nor another.
        XCTAssertEqual(settings["permissions"]?["deny"]?.array, [.string("Edit(//a/**/*.ipynb)"), .string(#"Edit(//a/My \[odd\] (1).ipynb)"#)])
        // The tutor keeps the student's profile up to date.
        XCTAssertEqual(settings["permissions"]?["allow"]?.array, [.string("Edit(//a/Learner Profile.md)")])
        XCTAssertEqual(value("--allowedTools", in: new)?.contains("mcp__pytoplasm__read_notebook"), true)
        XCTAssertEqual(value("--resume", in: ClaudeCode.conversation(id: "i", resuming: true, system: "S", root: root, notebook: url, profile: profile)), "i")
        // The practice writer has no open notebook, and leaves no conversation to go back to.
        let writer = ClaudeCode.conversation(id: "i", resuming: false, system: "S", root: root, profile: profile, kept: false)
        XCTAssertTrue(writer.contains("--no-session-persistence"))
        let own = try JSON.parse(Data(XCTUnwrap(value("--settings", in: writer)).utf8))
        XCTAssertEqual(own["permissions"]?["deny"]?.array, [.string("Edit(//a/**/*.ipynb)")])
    }

    func testEnvironmentUsesTheLogin() {
        let new = LiveClaude.environment(["ANTHROPIC_API_KEY": "k", "ANTHROPIC_AUTH_TOKEN": "t", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "x",
                                          "HOME": "/h", "PATH": "/usr/bin:/opt/homebrew/bin"])
        XCTAssertEqual(new["HOME"], "/h")
        XCTAssertEqual(new["CLAUDE_CODE_DISABLE_BACKGROUND_TASKS"], "1")
        for name in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT"] { XCTAssertNil(new[name]) }
        XCTAssertEqual(new["PATH"], "\(NSHomeDirectory())/.local/bin:/usr/local/bin:/usr/bin:/opt/homebrew/bin")
    }

    private func tool(_ script: String) throws -> String {
        let url = folder.appendingPathComponent(UUID().uuidString)
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    func testRealProcess() async throws {
        // Says back the question, in a line with a separator that is none.
        let path = try tool(#"""
        read line
        printf '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"text":"a\342\200\250%s"}}}\n' "$1"
        printf '{"type":"result","subtype":"success","is_error":false,"result":"x","stop_reason":"end_turn"}\n'
        cat > ended
        """#)
        let session = ClaudeSession(try LiveClaude(tool: path, arguments: ["b"], folder: folder))
        let long = String(repeating: "ş", count: 300_000)
        do {
            let answer = try await session.ask([long])
            XCTAssertEqual(answer.text, "a\u{2028}b")
        }
        session.close()
    }

    func testRealProcessThatFails() async throws {
        let session = ClaudeSession(try LiveClaude(tool: try tool("echo 'no such option' >&2; exit 1"), arguments: [], folder: folder))
        do {
            _ = try await session.ask(["Q"])
            XCTFail()
        } catch { XCTAssertTrue(error is KitError, "\(error)") }
        XCTAssertThrowsError(try LiveClaude(tool: nil, arguments: [], folder: folder)) { XCTAssertTrue($0.localizedDescription.contains("claude.ai/install.sh")) }
    }

    /// The real Claude Code, which uses the plan.
    func testRealClaudeWritesCellByCell() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PYTOPLASM_CLAUDE_TESTS"] != nil, "Asks the real Claude.")
        let notebook = try notebook(""), cell = notebook.cells[0], tutor = notebook.tutor
        tutor.begin("", cell: cell.id)
        tutor.ask("can you fill this with nested loop problems", in: notebook)
        let end = ContinuousClock.now + .seconds(240)
        while tutor.isBusy, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
        tutor.cancel()
        print(notebook.cells.map { "--- \($0.kind.rawValue)\n\($0.source)" }.joined(separator: "\n"), "\n=== \(tutor.exchanges[0].answer)")
        XCTAssertNil(tutor.exchanges[0].problem)
        XCTAssertGreaterThan(notebook.cells.count, 3)
        XCTAssertTrue(notebook.cells.contains { $0.kind == .markdown })
        XCTAssertTrue(notebook.cells.allSatisfy { $0.source.components(separatedBy: "\ndef ").count <= 2 })
    }

    func testRealClaudeMakesANotebookCellByCell() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PYTOPLASM_CLAUDE_TESTS"] != nil, "Asks the real Claude.")
        let notebook = try notebook("x = 1"), tutor = notebook.tutor
        tutor.ask("Make a new notebook called Loops in a folder Drills, with two short practice problems on for loops.", in: notebook)
        let end = ContinuousClock.now + .seconds(300)
        while tutor.isBusy, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
        tutor.cancel()
        let made = try Notebook(url: folder.appendingPathComponent("Drills/Loops.ipynb"), root: folder, server: nil)
        print(made.cells.map { "--- \($0.kind.rawValue)\n\($0.source)" }.joined(separator: "\n"), "\n=== \(tutor.exchanges[0].answer)")
        XCTAssertNil(tutor.exchanges[0].problem)
        XCTAssertEqual(tutor.exchanges[0].made, [Tutor.Made(path: "Drills/Loops.ipynb", kind: .notebook)])
        XCTAssertGreaterThan(made.cells.count, 3)
        // Not all at once: the making, and then cells of their own.
        XCTAssertEqual(tutor.writes, made.cells.count)
        // New lines are new lines, not the two letters that stand for them in a list of cells.
        XCTAssertFalse(made.cells.contains { $0.source.contains("\\n") }, "\(made.cells.map(\.source))")
        XCTAssertTrue(made.cells.contains { $0.source.contains("\n") })
        XCTAssertEqual(notebook.cells.map(\.source), ["x = 1"])
    }

    func testRealClaude() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PYTOPLASM_CLAUDE_TESTS"] != nil, "Asks the real Claude.")
        let notebook = try notebook(""), cell = notebook.cells[0], tutor = notebook.tutor
        func done() async throws {
            let end = ContinuousClock.now + .seconds(120)
            while tutor.isBusy, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertFalse(tutor.isBusy)
            XCTAssertNil(tutor.exchanges.last?.problem)
        }
        tutor.begin("", cell: cell.id)
        tutor.ask("Put exactly print(\"kiwi\") in my cell.", in: notebook); try await done()
        XCTAssertEqual(cell.source.trimmingCharacters(in: .newlines), "print(\"kiwi\")")
        // Stopped, and goes on.
        tutor.ask("Write 300 words about lists in the chat.", in: notebook)
        let end = ContinuousClock.now + .seconds(60)
        while tutor.exchanges.last?.answer.isEmpty == true, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        tutor.stop()
        tutor.ask("Which fruit did you print in the cell? One word.", in: notebook); try await done()
        XCTAssertEqual(tutor.exchanges.last?.answer.lowercased().contains("kiwi"), true, tutor.exchanges.last?.answer ?? "")
        // Closed, and resumed.
        tutor.cancel()
        XCTAssertTrue(notebook.save())
        let again = try Notebook(url: notebook.url, root: folder, server: nil), next = again.tutor
        again.setSource("", of: again.cells[0])
        next.ask("Which fruit did we talk about earlier in this conversation? One word.", in: again)
        let late = ContinuousClock.now + .seconds(120)
        while next.isBusy, ContinuousClock.now < late { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(next.exchanges.last?.answer.lowercased().contains("kiwi"), true, next.exchanges.last?.problem ?? "")
        next.cancel()
        let practice = try await Practice.write("One exercise about list slices.", in: folder, root: folder) { _ in }
        XCTAssertGreaterThan(try Notebook(url: practice.url, root: folder, server: nil).cells.count, 2)
    }

    func testTextArrivesInPieces() async throws {
        // A step in between starts a new paragraph. What its agents say is not shown.
        let fake = FakeClaude([FakeClaude.half("a") + [FakeClaude.text("b\n"), FakeClaude.block("tool_use", name: "Bash"), FakeClaude.text("no", parent: "t1"),
                                                       FakeClaude.block("text"), FakeClaude.text("ü"), FakeClaude.result("ü")]])
        var pieces: [String] = [], activity: [String?] = []
        let answer = try await session(fake).ask(["Q"], onText: { pieces.append($0) }, onActivity: { activity.append($0) })
        XCTAssertEqual(pieces, ["a", "b\n", "\n\nü"])
        XCTAssertEqual(answer.text, "ab\n\n\nü")
        XCTAssertEqual(activity.compactMap { $0 }, ["Bash"])
        XCTAssertEqual(activity.last, .some(nil))
    }

    func testErrors() async throws {
        func problem(_ lines: [String]) async throws -> String {
            do {
                _ = try await session(FakeClaude([lines])).ask(["Q"])
                return "no error"
            } catch { return error.localizedDescription }
        }
        let login = try await problem([FakeClaude.failure("Not logged in · Please run /login")])
        XCTAssertTrue(login.contains("Terminal"), login)
        let limit = try await problem([FakeClaude.failure("You've hit your limit")])
        XCTAssertTrue(limit.contains("hit your limit"), limit)
        let refused = try await problem(FakeClaude.answer([], stop: "refusal"))
        XCTAssertTrue(refused.contains("declined"), refused)
        let crashed = try await problem(FakeClaude.half("half") + [FakeClaude.crash])
        XCTAssertTrue(crashed.contains("it broke"), crashed)
    }

    func testAnswersItsRequests() async throws {
        let fake = FakeClaude([[FakeClaude.rpc("initialize", .dict(["protocolVersion": .string("v9")])), FakeClaude.rpc("notifications/initialized", id: nil),
                                FakeClaude.rpc("tools/list"), #"{"type":"control_request","request_id":"p","request":{"subtype":"can_use_tool"}}"#,
                                FakeClaude.result("done")]])
        let tool = ClaudeSession.Tool(name: "write_cell", definition: Tutor.tool) { _ in ("", false) }
        _ = try await fake.client.session([], in: folder, tools: [tool]).ask(["Q"])
        XCTAssertEqual(fake.controls[0]["request"]?["sdkMcpServers"]?.array, [.string("pytoplasm")])
        func result(_ index: Int) -> JSON? { fake.controls[index]["response"]?["response"]?["mcp_response"]?["result"] }
        XCTAssertEqual(result(1)?["protocolVersion"]?.string, "v9")
        XCTAssertEqual(result(2), .dict([:]))
        XCTAssertEqual(result(3)?["tools"]?.array?.first?["name"]?.string, "write_cell")
        XCTAssertNotNil(result(3)?["tools"]?.array?.first?["inputSchema"])
        XCTAssertEqual(fake.controls[4]["response"]?["subtype"]?.string, "error")
        XCTAssertEqual(fake.controls[4]["response"]?["request_id"]?.string, "p")
    }

    func testTheTutorsSkillsShipWithTheApp() throws {
        let plugin = Briefs.plugin
        let manifest = try JSON.parse(Data(contentsOf: plugin.appendingPathComponent(".claude-plugin/plugin.json")))
        XCTAssertEqual(manifest["name"]?.string, "pytoplasm-tutor")
        for name in ["math-practice", "code-practice", "sql-practice", "explain-concept", "learner-profile", "give-hint"] {
            let text = try String(contentsOf: plugin.appendingPathComponent("skills/\(name)/SKILL.md"), encoding: .utf8)
            XCTAssertTrue(text.hasPrefix("---\nname: \(name)\ndescription: Use when "), name)
            XCTAssertTrue(text.contains("\n---\n\n# "), name)
        }
    }

    func testTheLearnerProfileGoesToTheTutorAndThePracticeWriter() async throws {
        // Nothing to add before it is written, or while it is only the template. The tutor still knows where it goes.
        XCTAssertNil(Briefs.profile(in: folder))
        let first = FakeClaude([FakeClaude.answer(["Hi"])])
        let fresh = Tutor(client: first.client)
        fresh.ask("Hello", in: try notebook())
        try await wait(fresh)
        let bare = try XCTUnwrap(value("--append-system-prompt", in: first.launches[0]))
        XCTAssertTrue(bare.contains(Briefs.profileName))
        XCTAssertTrue(bare.contains("has not written"))
        try Briefs.profileTemplate.write(to: folder.appendingPathComponent(Briefs.profileName), atomically: true, encoding: .utf8)
        XCTAssertNil(Briefs.profile(in: folder))
        try "I finished Python basics and start linear algebra next week.".write(to: folder.appendingPathComponent(Briefs.profileName),
                                                                                 atomically: true, encoding: .utf8)
        let about = try XCTUnwrap(Briefs.profile(in: folder))
        XCTAssertTrue(about.contains("start linear algebra next week"))

        let fake = FakeClaude([FakeClaude.answer(["Hi"])])
        let tutor = Tutor(client: fake.client)
        tutor.ask("Hello", in: try notebook())
        try await wait(tutor)
        let system = try XCTUnwrap(value("--append-system-prompt", in: fake.launches[0]))
        XCTAssertTrue(system.hasPrefix(Tutor.system))
        XCTAssertTrue(system.contains("start linear algebra next week"))

        let writer = FakeClaude([[tool("new_notebook", ["path": .string("Vectors"), "kind": .string("markdown"), "source": .string("# Warm-up")]), FakeClaude.result("Made.")]])
        _ = try await Practice.write("vectors", in: folder, root: folder, client: writer.client) { _ in }
        let prompt = try XCTUnwrap(value("--append-system-prompt", in: writer.launches[0]))
        XCTAssertTrue(prompt.hasPrefix(Practice.system))
        XCTAssertTrue(prompt.contains("start linear algebra next week"))
        // It loads the same skills as the tutor.
        XCTAssertEqual(value("--plugin-dir", in: writer.launches[0]), Briefs.plugin.path)
    }

    func testAnswersAreInEnglish() {
        for prompt in [Tutor.system, Practice.system] {
            XCTAssertTrue(prompt.contains("Always write in English"))
            XCTAssertFalse(prompt.contains("language of the"))
        }
    }

    // MARK: Tutor

    func testTutorSendsTheSelectedCodeAndTheNotebook() async throws {
        let fake = FakeClaude([FakeClaude.answer(["Index ", "error"])])
        let notebook = try notebook()
        notebook.cells[0].apply(.output(.dict(["output_type": .string("error"), "ename": .string("IndexError"), "evalue": .string("list index out of range"),
                                               "traceback": .array([.string("\u{1B}[31mIndexError\u{1B}[0m")])])))
        let tutor = Tutor(client: fake.client)
        tutor.attach("x[3]")
        tutor.ask("Why?", in: notebook)
        XCTAssertTrue(tutor.isBusy)
        XCTAssertNil(tutor.attached)
        try await wait(tutor)
        let sent = fake.messages[0]
        for part in ["x = [1]", "IndexError", "list index out of range", "x[3]", "Why?"] { XCTAssertTrue(sent.contains(part), part) }
        XCTAssertFalse(sent.contains("\u{1B}"))
        XCTAssertFalse(sent.contains(folder.path))
        XCTAssertEqual(tutor.exchanges.map(\.answer), ["Index error"])
        XCTAssertEqual(tutor.exchanges[0].code, "x[3]")
    }

    func testFollowUpKeepsTheConversationAndSendsTheNotebookOnlyWhenChanged() async throws {
        let fake = FakeClaude([FakeClaude.answer(["One"]), FakeClaude.answer(["Two"]), FakeClaude.answer(["Three"])])
        let notebook = try notebook("first_version")
        let tutor = Tutor(client: fake.client)
        tutor.ask("A", in: notebook); try await wait(tutor)
        tutor.ask("B", in: notebook); try await wait(tutor)
        XCTAssertEqual(fake.launches.count, 1)
        XCTAssertEqual(fake.messages[1], "B")
        notebook.setSource("second_version", of: notebook.cells[0])
        tutor.ask("C", in: notebook); try await wait(tutor)
        XCTAssertTrue(fake.messages[2].contains("second_version"))
        XCTAssertEqual(fake.launches.count, 1)
    }

    func testFailureCanBeRetried() async throws {
        let fake = FakeClaude([[FakeClaude.failure("Overloaded")], FakeClaude.answer(["Fine"])])
        let notebook = try notebook()
        let tutor = Tutor(client: fake.client)
        tutor.attach("x[3]")
        tutor.ask("Why?", in: notebook); try await wait(tutor)
        XCTAssertEqual(tutor.exchanges[0].problem, "Overloaded")
        tutor.retry(in: notebook); try await wait(tutor)
        XCTAssertEqual(tutor.exchanges.count, 1)
        XCTAssertEqual(tutor.exchanges[0].answer, "Fine")
        XCTAssertNil(tutor.exchanges[0].problem)
        XCTAssertTrue(fake.messages[1].contains("x[3]"))
    }

    func testGoesOnAfterACrash() async throws {
        let fake = FakeClaude([FakeClaude.answer(["One"]), FakeClaude.half("Tw") + [FakeClaude.crash], FakeClaude.answer(["Two"])])
        let notebook = try notebook(), tutor = Tutor(client: fake.client)
        tutor.ask("A", in: notebook); try await wait(tutor)
        tutor.ask("B", in: notebook); try await wait(tutor)
        XCTAssertEqual(tutor.exchanges[1].problem, "it broke")
        tutor.retry(in: notebook); try await wait(tutor)
        XCTAssertEqual(tutor.exchanges.map(\.answer), ["One", "Two"])
        XCTAssertEqual(value("--resume", in: fake.launches[1]), value("--session-id", in: fake.launches[0]))
    }

    func testStopKeepsWhatArrived() async throws {
        let fake = FakeClaude([FakeClaude.half("Half"), FakeClaude.answer(["Rest"])])
        let notebook = try notebook()
        let tutor = Tutor(client: fake.client)
        tutor.ask("A", in: notebook)
        try await until { !tutor.exchanges[0].answer.isEmpty }
        tutor.stop()
        XCTAssertFalse(tutor.isBusy)
        XCTAssertEqual(tutor.exchanges[0].answer, "Half")
        XCTAssertNil(tutor.exchanges[0].problem)
        // The end of the stopped answer is not taken for the end of this one.
        tutor.ask("B", in: notebook); try await wait(tutor)
        XCTAssertEqual(tutor.exchanges[1].answer, "Rest")
        XCTAssertNil(tutor.exchanges[1].problem)
        XCTAssertEqual(fake.places, [0, 0])
        XCTAssertEqual(fake.controls.compactMap { $0["request"]?["subtype"]?.string }, ["initialize", "interrupt"])
    }

    func testClosesOneThatDoesNotStop() async throws {
        let fake = FakeClaude([])
        let session = try session(fake)
        let task = Task { try await session.ask(["Q"]) }
        try await until { !fake.messages.isEmpty }
        // Nothing was interrupted, so nothing ends it.
        await session.settleDown(within: .milliseconds(20))
        XCTAssertFalse(session.isOpen)
        XCTAssertEqual(fake.ended, [true])
        do { _ = try await task.value; XCTFail() } catch {}
    }

    func testClosesWhenIdleAndResumes() async throws {
        let fake = FakeClaude([FakeClaude.answer(["One"]), FakeClaude.answer(["Two"])])
        let notebook = try notebook(), tutor = Tutor(client: fake.client)
        tutor.patience = .milliseconds(20)
        tutor.ask("A", in: notebook); try await wait(tutor)
        try await until { fake.ended == [true] }
        tutor.ask("B", in: notebook); try await wait(tutor)
        XCTAssertEqual(fake.messages[1], "B")
        XCTAssertEqual(value("--resume", in: fake.launches[1]), value("--session-id", in: fake.launches[0]))
    }

    func testCannotStart() async throws {
        let fake = FakeClaude([FakeClaude.answer(["One"])]), tutor = Tutor(client: fake.client), notebook = try notebook()
        fake.refuses = "not installed"
        tutor.ask("A", in: notebook); try await wait(tutor)
        XCTAssertEqual(tutor.exchanges[0].problem, "not installed")
        fake.refuses = nil
        tutor.retry(in: notebook); try await wait(tutor)
        XCTAssertEqual(tutor.exchanges[0].answer, "One")
        XCTAssertNotNil(value("--session-id", in: fake.launches[0]))
    }

    func testCutOffAnswerIsKeptAndSaidToBe() async throws {
        let fake = FakeClaude([FakeClaude.answer(["Long"], stop: "max_tokens")])
        let tutor = Tutor(client: fake.client)
        tutor.ask("A", in: try notebook()); try await wait(tutor)
        XCTAssertEqual(tutor.exchanges[0].answer, "Long")
        XCTAssertTrue(tutor.exchanges[0].cutOff)
        XCTAssertNil(tutor.exchanges[0].problem)
    }

    func testShowsWhatClaudeDoes() async throws {
        let fake = FakeClaude([FakeClaude.begins + [FakeClaude.block("tool_use", name: "ToolSearch"), FakeClaude.block("tool_use", name: "mcp__docs__search")]])
        let tutor = Tutor(client: fake.client)
        tutor.ask("A", in: try notebook())
        try await until { tutor.activity == .using("search") }
        XCTAssertEqual(tutor.activity?.text, "Using search…")
        tutor.stop()
        XCTAssertNil(tutor.activity)
        XCTAssertNotNil(tutor.exchanges[0].problem)
    }

    func testEachActivityIsItsOwnKind() {
        XCTAssertEqual(Tutor.Activity(tool: "mcp__pytoplasm__write_cell"), .writing)
        XCTAssertEqual(Tutor.Activity(tool: "WebSearch"), .searching)
        XCTAssertEqual(Tutor.Activity(tool: "WebFetch"), .reading)
        XCTAssertEqual(Tutor.Activity(tool: "Read"), .reading)
        XCTAssertEqual(Tutor.Activity(tool: "mcp__docs__search"), .using("search"))
        XCTAssertNil(Tutor.Activity(tool: "ToolSearch"))
        XCTAssertNil(Tutor.Activity(tool: nil))
        XCTAssertEqual(Tutor.Activity.thinking.text, "Thinking…")
        XCTAssertEqual(Tutor.Activity.writing.text, "Writing the cell…")
        // A whole notebook is not called a cell.
        XCTAssertEqual(Tutor.Activity(tool: "mcp__pytoplasm__new_notebook"), .making)
        XCTAssertEqual(Tutor.Activity.making.text, "Making the notebook…")
        XCTAssertEqual(Tutor.Activity(tool: "mcp__pytoplasm__read_notebook"), .reading)
        // Each has a symbol of its own, so that thinking does not look like writing.
        let all: [Tutor.Activity] = [.thinking, .writing, .making, .searching, .reading, .using("x")]
        XCTAssertEqual(Set(all.map(\.symbol)).count, all.count)
    }

    func testOtherCodeGoesOnWithTheConversation() async throws {
        let fake = FakeClaude([FakeClaude.answer(["One"])])
        let tutor = Tutor(client: fake.client)
        tutor.begin("x[3]")
        XCTAssertEqual(tutor.attached, "x[3]")
        tutor.ask("A", in: try notebook()); try await wait(tutor)
        tutor.begin("x[3]")
        XCTAssertEqual(tutor.exchanges.map(\.answer), ["One"])
        XCTAssertNil(tutor.attached)
        tutor.begin("x = [1]")
        XCTAssertEqual(tutor.exchanges.map(\.answer), ["One"])
        XCTAssertEqual(tutor.attached, "x = [1]")
    }

    func testWritesNewNotebooksAndFolders() async throws {
        func call(_ tool: String, _ path: String) -> String {
            var arguments: [String: JSON] = ["path": .string(path)]
            if tool == "new_notebook" { (arguments["kind"], arguments["source"]) = (.string("markdown"), .string("# Warm-up\n\nTwo lines.")) }
            return FakeClaude.rpc("tools/call", .dict(["name": .string(tool), "arguments": .dict(arguments)]))
        }
        let fake = FakeClaude([FakeClaude.begins + [
            FakeClaude.block("tool_use", name: "mcp__pytoplasm__new_notebook"), call("new_notebook", "ML math/Warm-up"),
            call("new_notebook", "../Outside"), call("new_folder", "ML math/Later"),
            FakeClaude.block("text"), FakeClaude.text("Done"), FakeClaude.result("Done"),
        ]])
        let notebook = try notebook(), tutor = Tutor(client: fake.client)
        var made: [URL] = []
        let watch = NotificationCenter.default.addObserver(forName: Tutor.created, object: nil, queue: nil) { note in
            if let url = note.object as? URL { made.append(url) }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        tutor.ask("Make me a warm-up notebook in a new folder", in: notebook); try await wait(tutor)

        XCTAssertTrue(fake.launches[0].joined(separator: " ").contains("mcp__pytoplasm__new_notebook"))
        let url = folder.appendingPathComponent("ML math/Warm-up.ipynb")
        let written = try Notebook(url: url, root: folder, server: nil)
        // With its first cell. The others come one by one.
        XCTAssertEqual(written.cells.map(\.kind), [.markdown])
        XCTAssertEqual(written.cells.map(\.source), ["# Warm-up\n\nTwo lines."])
        var isFolder: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("ML math/Later").path, isDirectory: &isFolder))
        XCTAssertTrue(isFolder.boolValue)
        XCTAssertEqual(made.map(\.lastPathComponent), ["Warm-up.ipynb", "Later"])
        // Nothing outside the notebooks folder, and the open notebook stays as it was.
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().appendingPathComponent("Outside.ipynb").path))
        XCTAssertEqual(notebook.cells.map(\.source), ["x = [1]\nx[3]"])
        XCTAssertEqual(tutor.exchanges.last?.answer, "Done")
        // The answer keeps what it made, for the chat to show and open.
        XCTAssertEqual(tutor.exchanges.last?.made, [Tutor.Made(path: "ML math/Warm-up.ipynb", kind: .notebook), Tutor.Made(path: "ML math/Later", kind: .folder)])
        XCTAssertEqual(tutor.exchanges.last?.made.first?.url(in: folder).path, url.path)
        XCTAssertEqual(tutor.exchanges.last?.wrote, false)
    }

    private func cell(_ source: String, in path: String, _ place: [String: Int], kind: String = "code") -> String {
        var arguments: [String: JSON] = ["notebook": .string(path), "kind": .string(kind), "source": .string(source)]
        for (name, number) in place { arguments[name] = .int(number) }
        return tool("write_cell", arguments)
    }

    private func sources(_ path: String) throws -> [String] {
        try Notebook(url: folder.appendingPathComponent(path + ".ipynb"), root: folder, server: nil).cells.map(\.source)
    }

    func testBuildsANewNotebookCellByCell() async throws {
        let fake = FakeClaude([FakeClaude.begins + [
            tool("new_notebook", ["path": .string("Sets/Warm-up"), "kind": .string("markdown"), "source": .string("# Warm-up")]),
            cell("## Problem 1", in: "Sets/Warm-up", ["after": 1], kind: "markdown"),
            cell("x = ...", in: "Sets/Warm-up", ["after": 2]),
            cell("# Warm-up, easier", in: "Sets/Warm-up.ipynb", ["cell": 1], kind: "markdown"),
            // Neither a cell that is not there, nor a notebook that is not, nor both places at once.
            cell("y", in: "Sets/Warm-up", ["after": 9]),
            cell("y", in: "Sets/Other", ["after": 0]),
            cell("y", in: "Sets/Warm-up", ["after": 1, "cell": 1]),
            FakeClaude.result(),
        ]])
        let notebook = try notebook(), tutor = Tutor(client: fake.client)
        tutor.ask("Make me a warm-up", in: notebook); try await wait(tutor)
        XCTAssertTrue(reply(fake, 1).text?.contains("after 1") == true, reply(fake, 1).text ?? "")
        XCTAssertEqual(try sources("Sets/Warm-up"), ["# Warm-up, easier", "## Problem 1", "x = ..."])
        XCTAssertEqual((2...4).map { reply(fake, $0).failed }, [false, false, false])
        XCTAssertEqual((5...7).map { reply(fake, $0).failed }, [true, true, true])
        // One notebook was made, however many cells went into it, and the open one is as it was.
        XCTAssertEqual(tutor.exchanges.last?.made, [Tutor.Made(path: "Sets/Warm-up.ipynb", kind: .notebook)])
        XCTAssertEqual(notebook.cells.map(\.source), ["x = [1]\nx[3]"])
        XCTAssertNil(tutor.exchanges.last?.problem)
    }

    func testChangesAnotherNotebookOnlyAsItKnowsIt() async throws {
        let other = try Notebook(url: Notebook.createFile(in: folder, name: "Old", numbered: { "\($0) \($1)" }, cells: [(.markdown, "# Old"), (.code, "a = 1")]),
                                 root: folder, server: nil)
        let fake = FakeClaude([
            FakeClaude.begins + [
                // Not before it was read.
                cell("a = 2", in: "Old", ["cell": 2]),
                tool("read_notebook", ["path": .string("Old")]),
                cell("a = 2", in: "Old", ["cell": 2]),
                // A cell's kind stays.
                cell("text", in: "Old", ["cell": 2], kind: "markdown"),
                FakeClaude.result("Changed."),
            ],
            FakeClaude.begins + [cell("a = 3", in: "Old", ["cell": 2]), FakeClaude.result("It was changed.")],
        ])
        let notebook = try notebook(), tutor = Tutor(client: fake.client)
        tutor.ask("Fix my old notebook", in: notebook); try await wait(tutor)
        XCTAssertEqual(reply(fake, 1).failed, true)
        XCTAssertTrue(reply(fake, 2).text?.contains("[Cell 2, code]\na = 1") == true, reply(fake, 2).text ?? "")
        XCTAssertEqual(reply(fake, 3).failed, false)
        XCTAssertEqual(reply(fake, 4).failed, true)
        XCTAssertEqual(try sources("Old"), ["# Old", "a = 2"])
        // It was theirs before, so it is said to be written into, not made.
        XCTAssertEqual(tutor.exchanges.last?.made, [Tutor.Made(path: "Old.ipynb", kind: .changed)])

        // The student goes on in it. What Claude knows is old then.
        other.reload()
        other.setSource("a = 2  # mine", of: other.cells[1])
        XCTAssertTrue(other.save())
        tutor.ask("And now three", in: notebook); try await wait(tutor)
        XCTAssertEqual(reply(fake, 5).failed, true)
        XCTAssertTrue(reply(fake, 5).text?.contains("read_notebook") == true)
        XCTAssertEqual(try sources("Old"), ["# Old", "a = 2  # mine"])
    }

    func testWritesIntoAnotherOpenNotebookThroughTheApp() async throws {
        // Open in the app, with a change that is not saved yet.
        let other = try Notebook(url: Notebook.createFile(in: folder, name: "Open", numbered: { "\($0) \($1)" }, cells: [(.code, "a = 1")]),
                                 root: folder, server: nil)
        other.setSource("a = 1  # not saved", of: other.cells[0])
        Tutor.opened = { $0.standardizedFileURL.path == other.url.standardizedFileURL.path ? other : nil }
        defer { Tutor.opened = { _ in nil } }
        let fake = FakeClaude([FakeClaude.begins + [
            tool("read_notebook", ["path": .string("Open")]), cell("b = 2", in: "Open", ["after": 1]), FakeClaude.result("Added."),
        ]])
        let tutor = Tutor(client: fake.client)
        tutor.ask("Add b to my other notebook", in: try notebook()); try await wait(tutor)
        XCTAssertTrue(reply(fake, 1).text?.contains("# not saved") == true)
        XCTAssertEqual(other.cells.map(\.source), ["a = 1  # not saved", "b = 2"])
        XCTAssertTrue(other.save())
        XCTAssertEqual(try sources("Open"), ["a = 1  # not saved", "b = 2"])
    }

    func testANotebookGivenAsTheOpenOneIsTheOpenOne() async throws {
        let notebook = try notebook()
        let fake = FakeClaude([FakeClaude.begins + [cell("y = 2", in: notebook.name, ["after": 1]), FakeClaude.result()]])
        let tutor = Tutor(client: fake.client)
        tutor.ask("Add y", in: notebook); try await wait(tutor)
        XCTAssertEqual(notebook.cells.map(\.source), ["x = [1]\nx[3]", "y = 2"])
        XCTAssertEqual(tutor.exchanges.last?.wrote, true)
        XCTAssertEqual(tutor.exchanges.last?.made, [])
    }

    func testWhatWasMadeIsNotMadeAgain() async throws {
        let fake = FakeClaude([
            FakeClaude.begins + [tool("new_notebook", ["path": .string("Warm-up"), "kind": .string("markdown"), "source": .string("# Warm-up")]), FakeClaude.failure("it broke")],
            FakeClaude.answer(["Finished it."]),
            FakeClaude.answer(["Yes."]),
        ])
        let notebook = try notebook(), tutor = Tutor(client: fake.client)
        tutor.ask("Make me a warm-up notebook", in: notebook); try await wait(tutor)
        XCTAssertNotNil(tutor.exchanges.last?.problem)
        XCTAssertEqual(tutor.exchanges.last?.made.map(\.name), ["Warm-up"])
        tutor.retry(in: notebook); try await wait(tutor)
        XCTAssertTrue(fake.messages[1].contains("I made the notebook Warm-up. Go on from that. Do not make it again."), fake.messages[1])
        XCTAssertEqual(tutor.exchanges.last?.made.map(\.name), ["Warm-up"])
        XCTAssertNil(tutor.exchanges.last?.problem)
        // A question that made nothing says nothing of it.
        tutor.ask("Is it there?", in: notebook); try await wait(tutor)
        XCTAssertFalse(fake.messages[2].contains("Do not make it again"))
    }

    func testStoppingKeepsWhatWasMade() async throws {
        let fake = FakeClaude([FakeClaude.begins + [tool("new_notebook", ["path": .string("Warm-up"), "kind": .string("markdown"), "source": .string("# Warm-up")])]])
        let tutor = Tutor(client: fake.client)
        tutor.ask("Make me a warm-up notebook", in: try notebook())
        try await until { tutor.exchanges.last?.made.isEmpty == false }
        tutor.stop()
        XCTAssertNil(tutor.exchanges.last?.problem)
        XCTAssertEqual(tutor.exchanges.last?.made.map(\.name), ["Warm-up"])
    }

    func testWhatWasMadeIsKeptInTheFile() throws {
        var exchange = Tutor.Exchange(question: "Q", code: nil, asked: .now)
        exchange.made = [Tutor.Made(path: "ML math/Warm-up.ipynb", kind: .notebook), Tutor.Made(path: "Old.ipynb", kind: .changed)]
        var json = exchange.json(busy: false)
        XCTAssertEqual(Tutor.Exchange(json)?.made, exchange.made)
        // A file changed by hand leads nowhere outside the notebooks folder.
        json["made"] = .array(["../Out.ipynb", "/etc/x", "a//b", "Fine/One.ipynb"].map { .dict(["path": .string($0), "kind": .string("notebook")]) })
        XCTAssertEqual(Tutor.Exchange(json)?.made.map(\.path), ["Fine/One.ipynb"])
        // An answer that only made something still has nothing to say for itself but that.
        XCTAssertEqual(exchange.deeds, "I made the notebook ML math/Warm-up. I wrote into the notebook Old.")
        XCTAssertTrue(exchange.isAnswered)
    }

    private func tool(_ name: String, _ arguments: [String: JSON]) -> String {
        FakeClaude.rpc("tools/call", .dict(["name": .string(name), "arguments": .dict(arguments)]))
    }

    private func reply(_ fake: FakeClaude, _ index: Int) -> (text: String?, failed: Bool?) {
        let result = fake.controls[index]["response"]?["response"]?["mcp_response"]?["result"]
        return (result?["content"]?.array?.first?["text"]?.string, result?["isError"]?.bool)
    }

    func testAMadeNotebookIsAnAnswer() async throws {
        // Claude makes the notebook and says nothing more.
        let fake = FakeClaude([FakeClaude.begins + [
            FakeClaude.block("tool_use", name: "mcp__pytoplasm__new_notebook"),
            tool("new_notebook", ["path": .string("Warm-up"), "kind": .string("markdown"), "source": .string("# Warm-up")]), FakeClaude.result(),
        ]])
        let tutor = Tutor(client: fake.client)
        tutor.ask("Make me a warm-up notebook", in: try notebook()); try await wait(tutor)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Warm-up.ipynb").path))
        XCTAssertNil(tutor.exchanges.last?.problem)
    }

    func testPathsStayInTheNotebooksFolder() async throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-out-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("Link"), withDestinationURL: outside)
        let fake = FakeClaude([FakeClaude.begins + [
            tool("new_notebook", ["path": .string("Link/Escaped"), "kind": .string("markdown"), "source": .string("# Warm-up")]),
            tool("new_folder", ["path": .string("A/.../B")]),
            tool("new_notebook", ["path": .string("1/2/3/4/5/6/Deep"), "kind": .string("markdown"), "source": .string("# Warm-up")]),
            tool("new_notebook", ["path": .string("1/2/3/4/5/Seen"), "kind": .string("markdown"), "source": .string("# Warm-up")]),
            FakeClaude.result("Done"),
        ]])
        let tutor = Tutor(client: fake.client)
        tutor.ask("Make them", in: try notebook()); try await wait(tutor)
        // Not through a link that leads out of the folder.
        XCTAssertEqual(reply(fake, 1).failed, true)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
        // Dots alone are not a name.
        XCTAssertEqual(reply(fake, 2).failed, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("A").path))
        // Not deeper than the sidebar shows.
        XCTAssertEqual(reply(fake, 3).failed, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("1/2/3/4/5/6").path))
        XCTAssertEqual(reply(fake, 4).failed, false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("1/2/3/4/5/Seen.ipynb").path))
    }

    func testFollowsTheSelection() async throws {
        let fake = FakeClaude([FakeClaude.answer(["One"]), FakeClaude.answer(["Two"]), FakeClaude.write("# Task")])
        let notebook = try notebook(), tutor = Tutor(client: fake.client)
        tutor.follow("a")
        XCTAssertEqual(tutor.attached, "a")
        XCTAssertFalse(tutor.wantsFocus)
        tutor.detach()
        tutor.follow("a")
        XCTAssertNil(tutor.attached)
        tutor.follow("b")
        XCTAssertEqual(tutor.attached, "b")
        tutor.ask("Q", in: notebook); try await wait(tutor)
        XCTAssertNil(tutor.attached)
        // An opened conversation, and a new one, stay.
        tutor.restart()
        tutor.follow("c")
        XCTAssertTrue(tutor.exchanges.isEmpty)
        tutor.ask("R", in: notebook); try await wait(tutor)
        tutor.open(tutor.earlier[0].id)
        tutor.follow("d")
        XCTAssertEqual(tutor.exchanges.map(\.question), ["Q"])
        // An empty cell can be written.
        let cell = notebook.cells[0]
        notebook.setSource("", of: cell)
        tutor.restart()
        tutor.follow("", cell: cell.id)
        XCTAssertNil(tutor.attached)
        tutor.ask("A problem", in: notebook); try await wait(tutor)
        XCTAssertEqual(cell.source, "# Task")
        tutor.follow(cell.source, cell: cell.id)
        XCTAssertNil(tutor.attached)
    }

    func testNewConversationAboutTheSameCode() async throws {
        let fake = FakeClaude([FakeClaude.answer(["One"]), FakeClaude.answer(["Two"])])
        let notebook = try notebook()
        let tutor = Tutor(client: fake.client)
        tutor.begin("x[3]")
        tutor.ask("A", in: notebook); try await wait(tutor)
        tutor.restart()
        XCTAssertTrue(tutor.exchanges.isEmpty)
        XCTAssertEqual(tutor.attached, "x[3]")
        XCTAssertEqual(fake.ended, [true])
        tutor.ask("B", in: notebook); try await wait(tutor)
        XCTAssertEqual(fake.places, [0, 1])
        XCTAssertNotNil(value("--session-id", in: fake.launches[1]))
        XCTAssertTrue(fake.messages[1].contains("x[3]"))
        XCTAssertFalse(fake.messages[1].contains("One"))
        // Asking at the same place goes on with the new one.
        tutor.begin("x[3]")
        XCTAssertEqual(tutor.exchanges.map(\.answer), ["Two"])
    }

    private func toolResult(_ fake: FakeClaude) -> JSON? { fake.controls.last?["response"]?["response"]?["mcp_response"]?["result"] }

    func testWritesIntoAnEmptyCell() async throws {
        let fake = FakeClaude([FakeClaude.write("# Task\n"), FakeClaude.write("# Harder\n", kind: "markdown"), FakeClaude.answer(["Why not"])])
        let notebook = try notebook(" \n")
        let cell = notebook.cells[0], tutor = Tutor(client: fake.client)
        tutor.begin(cell.source, cell: cell.id)
        tutor.ask("A problem", in: notebook); try await wait(tutor)
        XCTAssertEqual(cell.source, "# Task\n")
        XCTAssertEqual(tutor.exchanges[0].wrote, true)
        XCTAssertNil(tutor.exchanges[0].problem)
        XCTAssertEqual(tutor.writes, 1)
        XCTAssertEqual(toolResult(fake)?["isError"]?.bool, false)
        // Goes on at the cell it wrote, and may replace its own text.
        tutor.begin(cell.source, cell: cell.id)
        XCTAssertEqual(tutor.exchanges.count, 1)
        tutor.ask("Harder", in: notebook); try await wait(tutor)
        XCTAssertEqual(cell.source, "# Harder\n")
        XCTAssertEqual(cell.kind, .markdown)
        // A plain question leaves the cell alone.
        tutor.ask("Why?", in: notebook); try await wait(tutor)
        XCTAssertEqual(cell.source, "# Harder\n")
        XCTAssertEqual(tutor.exchanges[2].answer, "Why not")
        // Once the student changed it, it is code to ask about.
        notebook.setSource("mine", of: cell)
        tutor.begin(cell.source, cell: cell.id)
        XCTAssertEqual(tutor.exchanges.count, 3)
        XCTAssertEqual(tutor.attached, "mine")
    }

    func testDoesNotWriteOverTheStudent() async throws {
        let fake = FakeClaude([FakeClaude.begins + [FakeClaude.call("theirs"), FakeClaude.block("text"), FakeClaude.text("Done."), FakeClaude.result()]])
        let notebook = try notebook("")
        let cell = notebook.cells[0], tutor = Tutor(client: fake.client)
        tutor.begin("", cell: cell.id)
        tutor.ask("A problem", in: notebook)
        notebook.setSource("mine", of: cell)
        try await wait(tutor)
        XCTAssertEqual(cell.source, "mine")
        XCTAssertFalse(tutor.exchanges[0].wrote)
        XCTAssertTrue(tutor.exchanges[0].answer.contains("theirs"))
        XCTAssertTrue(tutor.exchanges[0].answer.hasSuffix("```\n\nDone."), tutor.exchanges[0].answer)
        XCTAssertEqual(toolResult(fake)?["isError"]?.bool, true)
    }

    func testNothingIsWrittenAfterAStop() async throws {
        let fake = FakeClaude([FakeClaude.half("Half")])
        let notebook = try notebook(""), tutor = Tutor(client: fake.client)
        tutor.begin("", cell: notebook.cells[0].id)
        tutor.ask("A problem", in: notebook)
        try await until { !tutor.exchanges[0].answer.isEmpty }
        fake.afterInterrupt = [FakeClaude.call("late")]
        tutor.stop()
        try await until { self.toolResult(fake) != nil }
        XCTAssertEqual(toolResult(fake)?["isError"]?.bool, true)
        XCTAssertEqual(notebook.cells[0].source, "")
    }

    func testCellWithCodeIsNotWritten() async throws {
        let fake = FakeClaude([FakeClaude.begins + [FakeClaude.call("theirs"), FakeClaude.block("text"), FakeClaude.text("Hi"), FakeClaude.result("Hi")]])
        let notebook = try notebook(), tutor = Tutor(client: fake.client)
        tutor.begin(notebook.cells[0].source, cell: notebook.cells[0].id)
        tutor.ask("Q", in: notebook); try await wait(tutor)
        XCTAssertEqual(toolResult(fake)?["isError"]?.bool, true)
        XCTAssertFalse(notebook.cells[0].source.contains("theirs"))
        XCTAssertEqual(tutor.exchanges[0].answer, "Hi")
    }

    func testChangesAndAddsCells() async throws {
        let fake = FakeClaude([FakeClaude.begins + [FakeClaude.call("a = 2", ["cell": 1]), FakeClaude.call("# New", kind: "markdown", ["after": 1]),
                                                    FakeClaude.call("c = 3", ["cell": 3]), FakeClaude.call("top = 0", ["after": 0]),
                                                    FakeClaude.call("a = 4", ["cell": 2]), FakeClaude.result("Done")]])
        let notebook = try notebook("a = 1")
        notebook.insert(at: 1, source: "b = 1")
        notebook.selection = notebook.cells[0].id
        let selection = notebook.selection
        let other = Tutor(client: fake.client)
        other.ask("Change it", in: notebook); try await wait(other)
        XCTAssertEqual(notebook.cells.map(\.source), ["top = 0", "a = 4", "# New", "c = 3"])
        XCTAssertEqual(notebook.cells[2].kind, .markdown)
        XCTAssertTrue(notebook.cells[2].rendered)
        XCTAssertEqual(notebook.selection, selection)
        XCTAssertTrue(notebook.dirty)
        XCTAssertTrue(notebook.finder.claimReplacement(in: notebook.cells[1]))
        XCTAssertEqual(other.exchanges[0].answer, "Done")
        // Where the student went on, nothing is taken back.
        notebook.setSource("c = mine", of: notebook.cells[3])
        XCTAssertTrue(other.exchanges[0].canUndo)
        other.undo(other.exchanges[0].id, in: notebook)
        XCTAssertEqual(notebook.cells.map(\.source), ["a = 1", "c = mine"])
        XCTAssertFalse(other.exchanges[0].canUndo)
        XCTAssertTrue(other.exchanges[0].answer.contains("except"))
        XCTAssertEqual(notebook.selection, selection)
    }

    func testDoesNotChangeWhatItDoesNotKnow() async throws {
        func result(_ call: String, long: Bool = false, meanwhile: (Notebook) -> Void = { _ in }) async throws -> (Notebook, Tutor, FakeClaude) {
            let fake = FakeClaude([FakeClaude.begins + [call, FakeClaude.result("Hi")]])
            let notebook = try self.notebook(long ?String(repeating: "x = 1\n", count: 5000) : "a = 1")
            notebook.insert(at: 1, source: "b = 1")
            let tutor = Tutor(client: fake.client)
            tutor.ask("Q", in: notebook)
            meanwhile(notebook)
            try await wait(tutor)
            XCTAssertEqual(toolResult(fake)?["isError"]?.bool, true)
            XCTAssertFalse(tutor.exchanges[0].wrote)
            XCTAssertFalse(notebook.cells.contains { $0.source == "theirs" })
            return (notebook, tutor, fake)
        }
        let changed = try await result(FakeClaude.call("theirs", ["cell": 1])) { $0.setSource("mine", of: $0.cells[0]) }
        XCTAssertEqual(changed.0.cells[0].source, "mine")
        XCTAssertTrue(changed.1.exchanges[0].answer.contains("theirs"))
        _ = try await result(FakeClaude.call("theirs", ["cell": 2])) { $0.deleteSelected() }
        for place in [["cell": 0], ["cell": 3], ["after": 3], ["after": -1], ["cell": 1, "after": 1]] { _ = try await result(FakeClaude.call("theirs", place)) }
        _ = try await result(FakeClaude.call("theirs", kind: "markdown", ["cell": 1]))
        _ = try await result(FakeClaude.call("theirs", ["cell": 1]), long: true)
        // Its number is still right after the student moved it.
        let fake = FakeClaude([FakeClaude.begins + [FakeClaude.call("theirs", ["cell": 1]), FakeClaude.result("Hi")]])
        let notebook = try notebook("a = 1"), tutor = Tutor(client: fake.client)
        notebook.insert(at: 1, source: "b = 1")
        tutor.ask("Q", in: notebook)
        notebook.moveSelected(by: -1)
        try await wait(tutor)
        XCTAssertEqual(notebook.cells.map(\.source), ["b = 1", "theirs"])
    }

    func testABigNotebookIsDescribedQuickly() async throws {
        // Forty outputs of a million letters, and so many cells that not all of them are sent.
        let big = JSON.dict(["output_type": .string("display_data"), "metadata": .dict([:]),
                             "data": .dict(["text/plain": .string(String(repeating: "x", count: 1_000_000))])])
        let cells = (0..<1000).map { index in JSON.dict([
            "cell_type": .string("code"), "execution_count": .null, "id": .string(Cell.newID()), "metadata": .dict([:]),
            "source": .string(String(repeating: "y = \(index)\n", count: 40)),
            "outputs": .array(index == 0 ? Array(repeating: big, count: 40) : []),
        ]) }
        let url = folder.appendingPathComponent("Big.ipynb")
        try JSON.dict(["cells": .array(cells), "metadata": .dict([:]), "nbformat": .int(4), "nbformat_minor": .int(5)]).serialized().write(to: url)
        let notebook = try Notebook(url: url, root: folder, server: nil)
        let described = Tutor.describe(notebook)
        XCTAssertTrue(described.contains("[Output]\nxxx"))
        XCTAssertTrue(described.contains("(left out)"))
        // The last cell is sent whole, and one in the middle is not sent.
        let fake = FakeClaude([FakeClaude.begins + [FakeClaude.call("theirs", ["cell": 1000]), FakeClaude.call("mine", ["cell": 500]),
                                                    FakeClaude.result("Hi")]])
        let tutor = Tutor(client: fake.client)
        let start = ContinuousClock.now
        tutor.ask("Q", in: notebook)
        let took = ContinuousClock.now - start
        try await wait(tutor)
        XCTAssertEqual(notebook.cells[999].source, "theirs")
        XCTAssertNotEqual(notebook.cells[499].source, "mine")
        XCTAssertLessThan(took, .milliseconds(100))
    }

    func testClearForgets() async throws {
        let fake = FakeClaude([FakeClaude.answer(["One"]), FakeClaude.answer(["Two"])])
        let notebook = try notebook()
        let tutor = Tutor(client: fake.client)
        tutor.ask("A", in: notebook); try await wait(tutor)
        tutor.clear()
        XCTAssertTrue(tutor.exchanges.isEmpty)
        XCTAssertEqual(fake.ended, [true])
        tutor.ask("B", in: notebook); try await wait(tutor)
        XCTAssertNotNil(value("--session-id", in: fake.launches[1]))
        XCTAssertTrue(fake.messages[1].contains("x = [1]"))
        XCTAssertFalse(fake.messages[1].contains("One"))
    }

    // MARK: Practice notebooks

    func testPracticeNotebook() async throws {
        let lessons = folder.appendingPathComponent("Lessons")
        try FileManager.default.createDirectory(at: lessons, withIntermediateDirectories: true)
        let fake = FakeClaude([FakeClaude.begins + [
            FakeClaude.rpc("tools/list"),
            tool("new_notebook", ["path": .string("Lessons/List: Slices"), "kind": .string("markdown"), "source": .string("# Warm-up")]),
            cell("a = [1]\nprint(a)", in: "Lessons/List Slices", ["after": 1]),
            // It has no open notebook to write into.
            FakeClaude.call("lost"),
            FakeClaude.result("Two cells on slices."),
        ]])
        var counts: [Int] = []
        let practice = try await Practice.write("slices", in: lessons, root: folder, client: fake.client) { counts.append($0) }
        XCTAssertEqual(practice.url.path, lessons.appendingPathComponent("List Slices.ipynb").path)
        XCTAssertFalse(practice.cutOff)
        let notebook = try Notebook(url: practice.url, root: folder, server: nil)
        XCTAssertEqual(notebook.cells.map(\.source), ["# Warm-up", "a = [1]\nprint(a)"])
        XCTAssertEqual(notebook.cells.map(\.kind), [.markdown, .code])
        // It grows cell by cell, and the sheet says how far it is.
        XCTAssertEqual(counts, [1, 2])
        XCTAssertEqual(reply(fake, 4).failed, true)
        XCTAssertEqual(fake.messages.count, 1)
        XCTAssertTrue(fake.messages[0].contains("the folder \"Lessons\""), fake.messages[0])
        XCTAssertTrue(fake.messages[0].hasSuffix("slices"))
        XCTAssertEqual(fake.ended, [true])

        // The tutor's own Claude: its skills, its tools, what the student studied, and no notebook file edited by hand.
        let launch = fake.launches[0]
        XCTAssertEqual(value("--plugin-dir", in: launch), Briefs.plugin.path)
        XCTAssertTrue(launch.contains("--no-session-persistence"))
        XCTAssertNil(value("--tools", in: launch))
        let names = fake.controls[1]["response"]?["response"]?["mcp_response"]?["result"]?["tools"]?.array?.compactMap { $0["name"]?.string }
        XCTAssertEqual(names, ["write_cell", "practice_record", "new_notebook", "new_folder", "read_notebook"])
        let settings = try JSON.parse(Data(XCTUnwrap(value("--settings", in: launch)).utf8))
        XCTAssertEqual(settings["permissions"]?["deny"]?.array?.first?.string?.hasSuffix("/**/*.ipynb)"), true)
        // In the notebooks folder itself, the path is the name alone.
        XCTAssertTrue(Practice.question("x", in: folder, root: folder).contains("the notebooks folder itself"))
    }

    func testPracticeThatIsCutOffIsKeptAndSaidToBe() async throws {
        let fake = FakeClaude([[tool("new_notebook", ["path": .string("Long"), "kind": .string("markdown"), "source": .string("# Warm-up")]), FakeClaude.result(stop: "max_tokens")]])
        let practice = try await Practice.write("x", in: folder, root: folder, client: fake.client) { _ in }
        XCTAssertTrue(practice.cutOff)
        XCTAssertEqual(try sources("Long"), ["# Warm-up"])
    }

    func testPracticeLeavesNothingHalfMade() async throws {
        // It broke after the notebook was begun, in a folder made for it.
        let broken = FakeClaude([[tool("new_notebook", ["path": .string("New/Half"), "kind": .string("markdown"), "source": .string("# Warm-up")]), FakeClaude.failure("it broke")]])
        do {
            _ = try await Practice.write("x", in: folder, root: folder, client: broken.client) { _ in }
            XCTFail("It broke.")
        } catch { XCTAssertEqual(error.localizedDescription, "it broke") }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])

        // Without a notebook, what Claude said tells why.
        for (line, message) in [(FakeClaude.result("What did you study?"), "What did you study?"),
                                (FakeClaude.result(), "Claude did not make a notebook. Try again.")] {
            do {
                _ = try await Practice.write("x", in: folder, root: folder, client: FakeClaude([[line]]).client) { _ in }
                XCTFail(line)
            } catch { XCTAssertEqual(error.localizedDescription, message) }
        }
    }

    func testNames() {
        XCTAssertEqual(Practice.fileName("../.hidden"), "hidden")
        XCTAssertEqual(Practice.fileName("  "), "Practice")
        XCTAssertEqual(Practice.fileName("a\nb.ipynb"), "a b")
        XCTAssertLessThanOrEqual(Practice.fileName(String(repeating: "ş", count: 300)).utf8.count, 200)
    }
}
