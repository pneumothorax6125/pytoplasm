import XCTest
@testable import NotebookKit

@MainActor
final class TutorHistoryTests: XCTestCase {
    private var folder: URL!
    private var api: FakeClaude!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        api = FakeClaude([])
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func notebook(answers: [String]) throws -> Notebook {
        api = FakeClaude(answers.map { FakeClaude.answer([$0]) })
        let notebook = try Notebook(url: Notebook.createFile(in: folder), root: folder, server: nil, claude: api.client)
        notebook.setSource("x = 1", of: notebook.cells[0])
        return notebook
    }

    private func wait(_ tutor: Tutor) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while tutor.isBusy, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(tutor.isBusy)
    }

    /// Asks with a cell selected, as the panel does.
    private func ask(_ question: String, _ cell: Cell, _ notebook: Notebook) async throws {
        notebook.selection = cell.id
        notebook.tutor.begin(cell.source, cell: cell.id)
        notebook.tutor.ask(question, in: notebook)
        try await wait(notebook.tutor)
    }

    private func reopen(_ notebook: Notebook) throws -> Notebook {
        XCTAssertTrue(notebook.save())
        return try Notebook(url: notebook.url, root: folder, server: nil, claude: api.client)
    }

    /// Asks, and leaves the answer streaming.
    private func startAnswer(_ notebook: Notebook) async throws {
        notebook.tutor.ask("Q", in: notebook)
        let end = ContinuousClock.now + .seconds(5)
        while notebook.tutor.exchanges[0].answer.isEmpty, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(notebook.tutor.isBusy)
    }

    private func hanging() throws -> Notebook {
        let notebook = try notebook(answers: [])
        api = FakeClaude([FakeClaude.half("Half")])
        return try Notebook(url: notebook.url, root: folder, server: nil, claude: api.client)
    }

    func testOneConversationGoesOnFromCellToCell() async throws {
        let notebook = try notebook(answers: ["One", "Two", "Three"])
        let first = notebook.cells[0], second = notebook.insert(at: 1, source: "y = 2")
        let tutor = notebook.tutor
        try await ask("A", first, notebook)
        // Another cell is not another conversation. Its code goes along, and Claude is told where the student is.
        try await ask("B", second, notebook)
        XCTAssertEqual(tutor.exchanges.map(\.question), ["A", "B"])
        XCTAssertEqual(api.places, [0, 0])
        XCTAssertTrue(api.messages[1].contains("The code I selected:\n\ny = 2"), api.messages[1])
        XCTAssertTrue(api.messages[1].contains("[The student is at cell 2]"), api.messages[1])
        notebook.setSource("x = 5", of: first)
        notebook.selection = first.id
        tutor.begin(first.source, cell: first.id)
        XCTAssertEqual(tutor.attached, "x = 5")
        tutor.restart()
        try await ask("C", first, notebook)
        // Restarting is undone by begin, so C went on with A and B.
        XCTAssertEqual(tutor.exchanges.map(\.question), ["A", "B", "C"])
        let again = try reopen(notebook)
        XCTAssertEqual(again.tutor.exchanges.map(\.answer), ["One", "Two", "Three"])
        XCTAssertEqual(again.tutor.exchanges.map(\.code), ["x = 1", "y = 2", "x = 5"])
        XCTAssertFalse(again.dirty)
    }

    func testConversationsAreInTheNotebooksMetadata() async throws {
        let nb = try notebook(answers: ["It fits a line.", "Cell one."])
        nb.tutor.ask("What is this notebook about?", in: nb)
        try await wait(nb.tutor)
        XCTAssertEqual(nb.tutor.exchanges.map(\.answer), ["It fits a line."])
        XCTAssertTrue(nb.hasTutorHistory)
        try await ask("And this?", nb.cells[0], nb)

        let again = try reopen(nb)
        XCTAssertEqual(again.tutor.exchanges.map(\.question), ["What is this notebook about?", "And this?"])
        // Where other programs leave it alone, and none of it in a cell.
        let file = try JSON.parse(Data(contentsOf: nb.url))
        XCTAssertEqual(file["metadata"]?["pytoplasm"]?["tutor"]?.array?.count, 1)
        XCTAssertNil(file["cells"]?.array?.first?["metadata"]?["pytoplasm"])

        again.clearTutorHistory()
        XCTAssertFalse(again.hasTutorHistory)
        XCTAssertTrue(again.save())
        XCTAssertNil(try JSON.parse(Data(contentsOf: nb.url))["metadata"]?["pytoplasm"])
    }

    func testEarlierConversations() async throws {
        let notebook = try notebook(answers: ["One", "Two", "Three"])
        let cell = notebook.cells[0], tutor = notebook.tutor
        try await ask("A", cell, notebook)
        tutor.restart()
        XCTAssertTrue(tutor.exchanges.isEmpty)
        tutor.ask("B", in: notebook); try await wait(tutor)
        XCTAssertEqual(tutor.earlier.map { $0.exchanges[0].question }, ["A"])
        tutor.open(tutor.earlier[0].id)
        XCTAssertEqual(tutor.exchanges.map(\.question), ["A"])
        tutor.ask("C", in: notebook); try await wait(tutor)
        // Each is its own.
        XCTAssertEqual(api.places, [0, 1, 2])
        XCTAssertEqual(session(2), session(0))
        XCTAssertNotEqual(session(1), session(0))
        XCTAssertTrue(api.launches[2].contains("--resume"))
        // Now the latest.
        let again = try reopen(notebook).tutor
        XCTAssertEqual(again.exchanges.map(\.question), ["A", "C"])
        XCTAssertEqual(again.earlier.map { $0.exchanges[0].question }, ["B"])
        tutor.remove(tutor.earlier[0].id, in: notebook)
        XCTAssertTrue(try reopen(notebook).tutor.earlier.isEmpty)
    }

    /// The session a start was for.
    private func session(_ launch: Int) -> String? {
        let arguments = api.launches[launch]
        return arguments.firstIndex { $0 == "--session-id" || $0 == "--resume" }.map { arguments[$0 + 1] }
    }

    func testLoadedConversationIsResumed() async throws {
        var notebook = try notebook(answers: ["One", "Two"])
        try await ask("A", notebook.cells[0], notebook)
        notebook = try reopen(notebook)
        try await ask("B", notebook.cells[0], notebook)
        XCTAssertTrue(api.launches[1].contains("--resume"))
        XCTAssertEqual(session(1), session(0))
        XCTAssertFalse(api.messages[1].contains("One"))
        XCTAssertTrue(api.messages[1].contains("x = 1"))
        XCTAssertEqual(notebook.tutor.exchanges.map(\.answer), ["One", "Two"])
    }

    func testConversationFromAnotherMacIsTold() async throws {
        var notebook = try notebook(answers: [])
        api = FakeClaude([FakeClaude.answer(["One"]), [FakeClaude.failure("No conversation found with session ID: x"), FakeClaude.crash],
                          FakeClaude.answer(["Two"]), FakeClaude.answer(["Three"])])
        notebook = try Notebook(url: notebook.url, root: folder, server: nil, claude: api.client)
        notebook.setSource("x = 1", of: notebook.cells[0])
        try await ask("A", notebook.cells[0], notebook)
        notebook = try reopen(notebook)
        try await ask("B", notebook.cells[0], notebook)
        XCTAssertEqual(notebook.tutor.exchanges.map(\.answer), ["One", "Two"])
        XCTAssertNil(notebook.tutor.exchanges[1].problem)
        for part in ["One", "x = 1", "B"] { XCTAssertTrue(api.messages[2].contains(part), part) }
        XCTAssertNotEqual(session(2), session(0))
        // From then on it has a record of its own.
        notebook = try reopen(notebook)
        try await ask("C", notebook.cells[0], notebook)
        XCTAssertEqual(session(3), session(2))
    }

    func testSessionInTheFileIsOnlyAnID() throws {
        let exchange = #"{"question":"Q","answer":"A"}"#
        func read(_ session: String) throws -> UUID? {
            Tutor.Conversation(try JSON.parse(Data(#"{"session":"\#(session)","exchanges":[\#(exchange)]}"#.utf8)))?.session
        }
        XCTAssertNil(try read("--dangerously-skip-permissions"))
        XCTAssertNotNil(try read("0ffd1e86-418b-4eff-9394-20ca535cc5a1"))
    }

    func testLoadedFailureCanBeRetriedAndFollowedUp() async throws {
        var notebook = try notebook(answers: [])
        api = FakeClaude([[FakeClaude.failure("Overloaded")], FakeClaude.answer(["Fine"]), FakeClaude.answer(["More"])])
        notebook = try Notebook(url: notebook.url, root: folder, server: nil, claude: api.client)
        try await ask("A", notebook.cells[0], notebook)
        notebook = try reopen(notebook)
        let tutor = notebook.tutor
        XCTAssertNotNil(tutor.exchanges[0].problem)
        tutor.retry(in: notebook); try await wait(tutor)
        tutor.ask("B", in: notebook); try await wait(tutor)
        XCTAssertEqual(api.messages[2], "B")
        XCTAssertEqual(tutor.exchanges.map(\.answer), ["Fine", "More"])
    }

    func testConversationsStayWhenTheirCellGoes() async throws {
        let notebook = try notebook(answers: ["One"])
        try await ask("A", notebook.cells[0], notebook)
        // They are the notebook's, so nothing that happens to a cell takes them along.
        notebook.duplicateSelected()
        notebook.selection = notebook.cells[0].id
        notebook.cutSelected()
        notebook.paste(below: true)
        notebook.deleteSelected()
        XCTAssertEqual(notebook.tutor.exchanges.map(\.question), ["A"])
        let again = try reopen(notebook)
        XCTAssertEqual(again.tutor.exchanges.map(\.answer), ["One"])
        XCTAssertFalse(try String(contentsOf: notebook.url, encoding: .utf8).components(separatedBy: "\"tutor\"").count > 2)
    }

    func testClearing() async throws {
        let notebook = try notebook(answers: ["One"])
        try await ask("A", notebook.cells[0], notebook)
        XCTAssertTrue(notebook.save())
        notebook.clearTutorHistory()
        XCTAssertFalse(notebook.hasTutorHistory)
        XCTAssertTrue(notebook.save())
        XCTAssertFalse(try String(contentsOf: notebook.url, encoding: .utf8).contains("pytoplasm"))
    }

    /// A notebook from when every cell had conversations of its own, besides the notebook's.
    private func oldNotebook() throws -> URL {
        func conversation(_ question: String, _ answer: String, day: Int) -> String {
            #"{"started":"2026-01-0\#(day)T00:00:00Z","exchanges":[{"question":"\#(question)","answer":"\#(answer)","asked":"2026-01-0\#(day)T00:00:00Z"}]}"#
        }
        let first = #"{"cell_type":"code","execution_count":null,"id":"a","metadata":{"pytoplasm":{"other":1,"tutor":[{"odd":true},\#(conversation("About a", "A1", day: 2))]},"tags":["t"]},"outputs":[],"source":["x"]}"#
        let second = #"{"cell_type":"code","execution_count":null,"id":"b","metadata":{"pytoplasm":{"tutor":[\#(conversation("About b", "B1", day: 5))]}},"outputs":[],"source":["y"]}"#
        let json = try JSON.parse(Data(#"{"cells":[\#(first),\#(second)],"metadata":{"pytoplasm":{"tutor":[\#(conversation("About all", "N1", day: 3))]}},"nbformat":4,"nbformat_minor":5}"#.utf8))
        let url = folder.appendingPathComponent("old.ipynb")
        try (json.serialized() + Data("\n".utf8)).write(to: url)
        return url
    }

    func testConversationsKeptInCellsBecomeTheNotebooks() async throws {
        let url = try oldNotebook(), before = try Data(contentsOf: url)
        api = FakeClaude([FakeClaude.answer(["One"])])
        let notebook = try Notebook(url: url, root: folder, server: nil, claude: api.client)
        // All in one list, the one last gone on with shown, and the others earlier, latest first.
        XCTAssertEqual(notebook.tutor.exchanges.map(\.question), ["About b"])
        XCTAssertEqual(notebook.tutor.earlier.map { $0.exchanges[0].question }, ["About all", "About a"])
        // Opening alone writes nothing.
        XCTAssertFalse(notebook.dirty)
        XCTAssertTrue(notebook.save())
        XCTAssertEqual(try Data(contentsOf: url), before)

        // With the next save they are in the notebook's own place, each once, and gone from the cells.
        try await ask("And now?", notebook.cells[0], notebook)
        XCTAssertTrue(notebook.save())
        let file = try JSON.parse(Data(contentsOf: url))
        let cells = file["cells"]?.array ?? []
        XCTAssertEqual(cells.first?["metadata"]?["tags"], .array([.string("t")]))
        XCTAssertEqual(cells.first?["metadata"]?["pytoplasm"], .dict(["other": .int(1)]))
        XCTAssertNil(cells.last?["metadata"]?["pytoplasm"])
        let kept = file["metadata"]?["pytoplasm"]?["tutor"]?.array ?? []
        XCTAssertEqual(kept.count, 4)
        // What could not be read stays as it was.
        XCTAssertEqual(kept.first, .dict(["odd": .bool(true)]))

        let again = try Notebook(url: url, root: folder, server: nil, claude: api.client)
        XCTAssertEqual(again.tutor.exchanges.map(\.question), ["About b", "And now?"])
        XCTAssertEqual(again.tutor.earlier.map { $0.exchanges[0].question }, ["About all", "About a"])
    }

    /// The app was called Jupy, and kept its conversations under `jupy`.
    func testConversationsUnderTheOldNameAreKept() async throws {
        let name = "jupy"
        let old = #"{"started":"2026-01-02T00:00:00Z","exchanges":[{"question":"Before","answer":"A","asked":"2026-01-02T00:00:00Z"}]}"#
        let url = folder.appendingPathComponent("named.ipynb")
        try Data(#"{"cells":[{"cell_type":"code","execution_count":null,"id":"a","metadata":{},"outputs":[],"source":["x"]}],"metadata":{"\#(name)":{"tutor":[\#(old)]}},"nbformat":4,"nbformat_minor":5}"#.utf8).write(to: url)
        api = FakeClaude([FakeClaude.answer(["One"])])
        let notebook = try Notebook(url: url, root: folder, server: nil, claude: api.client)
        XCTAssertEqual(notebook.tutor.exchanges.map(\.question), ["Before"])

        try await ask("After", notebook.cells[0], notebook)
        XCTAssertTrue(notebook.save())
        let file = try JSON.parse(Data(contentsOf: url))
        XCTAssertNil(file["metadata"]?[name])
        XCTAssertEqual(file["metadata"]?["pytoplasm"]?["tutor"]?.array?.count, 1)
        let again = try Notebook(url: url, root: folder, server: nil, claude: api.client)
        XCTAssertEqual(again.tutor.exchanges.map(\.question), ["Before", "After"])
    }

    func testOldConversationsAreNotLostWithTheirCell() throws {
        let url = try oldNotebook(), before = try Data(contentsOf: url)
        let notebook = try Notebook(url: url, root: folder, server: nil, claude: api.client)
        // An edit that is put back leaves the file as it was, byte for byte.
        notebook.setSource("x = 2", of: notebook.cells[0])
        XCTAssertTrue(notebook.save())
        notebook.setSource("x", of: notebook.cells[0])
        XCTAssertTrue(notebook.save())
        XCTAssertEqual(try Data(contentsOf: url), before)
        // The cell that kept one goes. The notebook takes them all then.
        notebook.selection = notebook.cells[0].id
        notebook.deleteSelected()
        XCTAssertTrue(notebook.save())
        let again = try Notebook(url: url, root: folder, server: nil, claude: api.client)
        XCTAssertEqual(again.tutor.exchanges.map(\.question), ["About b"])
        XCTAssertEqual(again.tutor.earlier.map { $0.exchanges[0].question }, ["About all", "About a"])
        XCTAssertEqual(try JSON.parse(Data(contentsOf: url))["metadata"]?["pytoplasm"]?["tutor"]?.array?.count, 4)
    }

    func testQuestionIsSavedBeforeTheAnswerEnds() async throws {
        let notebook = try hanging()
        try await startAnswer(notebook)
        let exchange = try XCTUnwrap(reopen(notebook).tutor.exchanges.first)
        XCTAssertEqual(exchange.question, "Q")
        XCTAssertEqual(exchange.answer, "Half")
        XCTAssertNotNil(exchange.problem)
        notebook.tutor.stop()
    }

    func testChangeOnDiskWaitsForTheAnswer() async throws {
        let notebook = try hanging(), cell = notebook.cells[0]
        try await startAnswer(notebook)
        XCTAssertTrue(notebook.save())
        let other = try String(contentsOf: notebook.url, encoding: .utf8) + "\n"
        try other.write(to: notebook.url, atomically: true, encoding: .utf8)
        notebook.checkDisk()
        XCTAssertTrue(notebook.cells[0] === cell)
        notebook.tutor.stop()
        // Both sides changed, so it asks.
        XCTAssertFalse(notebook.save())
        XCTAssertTrue(notebook.conflict)
        XCTAssertEqual(try String(contentsOf: notebook.url, encoding: .utf8), other)
        XCTAssertEqual(notebook.tutor.exchanges.map(\.answer), ["Half"])
    }

    func testClosingStopsTheAnswerAndDeletingACellDoesNot() async throws {
        let notebook = try hanging()
        try await startAnswer(notebook)
        // The answer is the notebook's, not the cell's.
        notebook.deleteSelected()
        XCTAssertTrue(notebook.tutor.isBusy)
        XCTAssertEqual(api.ended, [false])
        notebook.close()
        XCTAssertFalse(notebook.tutor.isBusy)
        XCTAssertEqual(notebook.tutor.exchanges.map(\.answer), ["Half"])
        XCTAssertEqual(api.ended, [true])
    }
}
