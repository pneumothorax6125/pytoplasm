import ShellCore
import XCTest
@testable import NotebookKit

/// Kernel features beyond running code, with a real Jupyter server.
@MainActor
final class KernelFeatureTests: XCTestCase {
    static let home = URL(fileURLWithPath: NSHomeDirectory() + "/notebooks")
    var root: URL!
    var server: JupyterServer!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("nbkernel-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        server = try JupyterServer(root: root, venv: Self.home.appendingPathComponent(".venv"))
        try await server.start()
    }

    override func tearDown() async throws {
        server?.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func notebook(_ cells: [String]) throws -> Notebook {
        let list = cells.map { JSON.dict([
            "cell_type": .string("code"), "execution_count": .null, "id": .string(Cell.newID()),
            "metadata": .dict([:]), "outputs": .array([]), "source": JSON.lines($0),
        ]) }
        let text = String(decoding: JSON.dict(["cells": .array(list), "metadata": .dict([:]), "nbformat": .int(4),
                                               "nbformat_minor": .int(5)]).serialized(), as: UTF8.self) + "\n"
        let url = root.appendingPathComponent("k.ipynb")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return try Notebook(url: url, root: root, server: server)
    }

    private func wait(_ seconds: Double = 30, _ what: String = "", _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < end else { return XCTFail("timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private func run(_ notebook: Notebook, _ cells: [Cell]) async throws {
        notebook.run(cells)
        try await wait { !notebook.isBusy }
    }

    // MARK: Kernels and help

    func testKernelSpecsAndChangingKernel() async throws {
        // A second kernel of its own, found through JUPYTER_PATH.
        let spec = root.appendingPathComponent("jupyter/kernels/pytoplasm-test")
        try FileManager.default.createDirectory(at: spec, withIntermediateDirectories: true)
        let python = Self.home.appendingPathComponent(".venv/bin/python").path
        try JSON.dict([
            "argv": .array([.string(python), .string("-m"), .string("ipykernel_launcher"), .string("-f"), .string("{connection_file}")]),
            "display_name": .string("Test Kernel"), "language": .string("python"),
        ]).serialized().write(to: spec.appendingPathComponent("kernel.json"))
        server.stop()
        setenv("JUPYTER_PATH", root.appendingPathComponent("jupyter").path, 1)
        defer { unsetenv("JUPYTER_PATH") }
        server = try JupyterServer(root: root, venv: Self.home.appendingPathComponent(".venv"))
        try await server.start()

        let specs = try await server.kernelSpecs()
        XCTAssertEqual(specs.first?.name, "python3")
        let other = try XCTUnwrap(specs.first { $0.name == "pytoplasm-test" })
        XCTAssertEqual(other.displayName, "Test Kernel")
        let nb = try notebook(["x = 5", "import sys\nsys.executable"])
        XCTAssertEqual(nb.kernelName, "python3")
        try await run(nb, [nb.cells[0]])
        nb.change(kernel: other)
        XCTAssertEqual(nb.kernelName, other.name)
        XCTAssertEqual(nb.status, "not started")
        // Saved in the file, as Jupyter does.
        let saved = try JSON.parse(nb.data)
        XCTAssertEqual(saved["metadata"]?["kernelspec"]?["name"]?.string, other.name)
        XCTAssertEqual(saved["metadata"]?["kernelspec"]?["display_name"]?.string, other.displayName)
        // A new kernel, which does not know x.
        try await run(nb, [nb.cells[1]])
        XCTAssertEqual(nb.status, "idle", nb.problem ?? "")
        nb.cells[0].source = "x"
        try await run(nb, [nb.cells[0]])
        XCTAssertEqual(nb.cells[0].outputs.first?["ename"]?.string, "NameError")
    }

    func testInspect() async throws {
        let nb = try notebook(["def area(r):\n    \"\"\"The area of a circle of radius r.\"\"\"\n    return 3.14 * r * r"])
        try await run(nb, [nb.cells[0]])
        let help = try await XCTUnwrapAsync(await nb.inspect("area(", cursor: 5))
        let plain = TerminalText.runs(help).map(\.text).joined()
        XCTAssertTrue(plain.contains("area(r)"), plain)
        XCTAssertTrue(plain.contains("The area of a circle"), plain)
        let none = await nb.inspect("nothing_by_this_name", cursor: 20)
        XCTAssertNil(none)
    }

    func testRunsAreTimedAndTheTimesSaved() async throws {
        let nb = try notebook(["import time\ntime.sleep(0.4)"])
        try await run(nb, [nb.cells[0]])
        let duration = try XCTUnwrap(nb.cells[0].duration)
        XCTAssertGreaterThan(duration, 0.35)
        XCTAssertLessThan(duration, 5)
        let saved = try JSON.parse(nb.data)
        let timing = try XCTUnwrap(saved["cells"]?.array?.first?["metadata"]?["execution"])
        XCTAssertNotNil(timing["iopub.execute_input"]?.string)
        XCTAssertNotNil(timing["shell.execute_reply"]?.string)
        // And read back when the notebook opens.
        try nb.data.write(to: nb.url)
        let again = try Notebook(url: nb.url, root: root, server: nil)
        XCTAssertEqual(try XCTUnwrap(again.cells[0].duration), duration, accuracy: 0.002)
    }

    func testVariables() async throws {
        let nb = try notebook(["import os\nimport numpy as np\nname = 'Ada'\nnums = [1, 2, 3]\ngrid = np.zeros((3, 4))\n_hidden = 1\ndef f(): pass"])
        let before = await nb.variables()
        XCTAssertNil(before, "no kernel yet")
        try await run(nb, [nb.cells[0]])
        let vars = try await XCTUnwrapAsync(await nb.variables())
        XCTAssertEqual(vars.map(\.name), ["f", "grid", "name", "nums"])
        let byName = Dictionary(uniqueKeysWithValues: vars.map { ($0.name, $0) })
        XCTAssertEqual(byName["name"]?.value, "'Ada'")
        XCTAssertEqual(byName["name"]?.type, "str")
        XCTAssertEqual(byName["name"]?.size, "")
        XCTAssertEqual(byName["nums"]?.size, "3")
        XCTAssertEqual(byName["grid"]?.size, "3 × 4")
        XCTAssertEqual(byName["grid"]?.type, "ndarray")
        // Asking left nothing behind, and did not count as a run.
        XCTAssertEqual(nb.cells[0].executionCount, 1)
        let again = try await XCTUnwrapAsync(await nb.variables())
        XCTAssertEqual(again.map(\.name), ["f", "grid", "name", "nums"])
        // The whole value of one of them.
        let grid = await nb.detail(of: "grid")
        XCTAssertEqual(grid, "array([[0., 0., 0., 0.],\n       [0., 0., 0., 0.],\n       [0., 0., 0., 0.]])")
        let name = await nb.detail(of: "name")
        XCTAssertEqual(name, "Ada")
        // A name is only looked up, never run.
        let odd = await nb.detail(of: "x'); nums.clear(); ('")
        XCTAssertNil(odd)
        let kept = await nb.detail(of: "nums")
        XCTAssertEqual(kept, "[1, 2, 3]")
        let names = try await XCTUnwrapAsync(await nb.variables())
        XCTAssertEqual(names.map(\.name), ["f", "grid", "name", "nums"])
    }

    // MARK: SQL

    private func text(_ cell: Cell) -> String {
        cell.items.map { item -> String in
            let json = item.json
            return (json["text"]?.text ?? "") + (json["data"]?["text/plain"]?.text ?? "") + (json["evalue"]?.string ?? "")
        }.joined()
    }

    func testSQLCellsRunOnSQLiteWithNoSetup() async throws {
        let nb = try notebook([
            "%%sql\nCREATE TABLE books (title TEXT, pages INTEGER);\nINSERT INTO books VALUES ('Dune', 412), ('Emma', 474);",
            "%%sql\nSELECT title, pages FROM books WHERE pages > 450",
            "rows = %sql SELECT COUNT(*) AS n FROM books\nprint(rows.DataFrame()['n'][0])",
        ])
        try await run(nb, nb.cells)
        XCTAssertTrue(nb.cells.allSatisfy { $0.items.allSatisfy { $0.json["output_type"]?.string != "error" } },
                      nb.cells.map(text).joined(separator: " | "))
        XCTAssertTrue(text(nb.cells[1]).contains("Emma"), text(nb.cells[1]))
        XCTAssertFalse(text(nb.cells[1]).contains("Dune"), text(nb.cells[1]))
        XCTAssertEqual(text(nb.cells[2]).trimmingCharacters(in: .whitespacesAndNewlines), "2")
        XCTAssertEqual(nb.cells[2].executionCount, 3, "setting up SQL does not count as a run")
    }

    func testSQLRowsKeptInAVariableAreShownToo() async throws {
        let nb = try notebook([
            "%%sql\nCREATE TABLE books (title TEXT, pages INTEGER);\nINSERT INTO books VALUES ('Dune', 412), ('Emma', 474);",
            "%%sql answer <<\nSELECT title FROM books ORDER BY pages DESC",
            "print(list(answer))",
        ])
        try await run(nb, nb.cells)
        XCTAssertTrue(nb.cells.allSatisfy { $0.items.allSatisfy { $0.json["output_type"]?.string != "error" } },
                      nb.cells.map(text).joined(separator: " | "))
        XCTAssertTrue(text(nb.cells[1]).contains("Emma"), "The rows are shown: \(text(nb.cells[1]))")
        XCTAssertEqual(text(nb.cells[2]).trimmingCharacters(in: .whitespacesAndNewlines), "[('Emma',), ('Dune',)]")
        XCTAssertEqual(nb.cells[1].source, "%%sql answer <<\nSELECT title FROM books ORDER BY pages DESC", "The cell is as it was written")
    }

    func testTutorSeesTheSQLTables() async throws {
        let nb = try notebook([
            "%%sql\nCREATE TABLE books (title TEXT NOT NULL, pages INTEGER);\nCREATE TABLE loans (book TEXT, until DATE);",
            "x = 1",
        ])
        try await run(nb, [nb.cells[1]])
        XCTAssertEqual(nb.sqlTables, [], "no SQL yet")
        try await run(nb, [nb.cells[0]])
        XCTAssertEqual(nb.sqlTables, ["books(title TEXT, pages INTEGER)", "loans(book TEXT, until DATE)"])
        XCTAssertTrue(Tutor.describe(nb).contains("[Tables in the SQL database]\nbooks(title TEXT, pages INTEGER)\nloans(book TEXT, until DATE)"),
                      Tutor.describe(nb))
        XCTAssertEqual(nb.cells[0].executionCount, 2, "looking does not count as a run")
    }

    func testSQLCellSaysHowToInstallJupySQL() async throws {
        // As if it were not installed.
        let nb = try notebook(["import sys\nsys.modules['sql'] = None", "%%sql\nSELECT 1", "print('not reached')"])
        try await run(nb, nb.cells)
        let error = try XCTUnwrap(nb.cells[1].items.first?.json)
        XCTAssertEqual(error["output_type"]?.string, "error")
        // This environment was made by uv and has no pip.
        XCTAssertTrue(error["evalue"]?.string?.contains("Run !uv pip install jupysql in a cell") == true, error["evalue"]?.string ?? "")
        XCTAssertTrue(nb.cells[2].items.isEmpty, "the cells after it do not run")
    }

    /// The app's own server, used as if it ran elsewhere: by its address and token alone, and under a base path
    /// given as a page of it.
    func testRemoteServer() async throws {
        let page = URL(string: server.baseURL.absoluteString + "/tree?token=x")!
        let remote = try JupyterServer(remote: page, token: server.token, root: root, venv: Self.home.appendingPathComponent(".venv"))
        XCTAssertEqual(remote.baseURL, server.baseURL)
        try await remote.start()
        let nb = try notebook(["import os\nos.getpid()"])
        let onRemote = try Notebook(url: nb.url, root: root, server: remote)
        try await run(onRemote, [onRemote.cells[0]])
        XCTAssertNotNil(onRemote.cells[0].outputs.first?["data"]?["text/plain"]?.text, "\(onRemote.cells[0].outputs)")
        remote.stop()
        XCTAssertTrue(server.isRunning, "stopping a remote server leaves it running")
        await onRemote.shutDownKernel()
        let left = try await server.kernels()
        XCTAssertEqual(left.count, 0)

        let wrong = try JupyterServer(remote: server.baseURL, token: "wrong", root: root, venv: root)
        do {
            try await wrong.start()
            XCTFail("a wrong token connected")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("did not accept the token"), error.localizedDescription)
        }
        XCTAssertThrowsError(try JupyterServer(remote: URL(string: "ftp://x")!, token: "", root: root, venv: root))
        XCTAssertEqual(try JupyterServer(remote: URL(string: "https://hub.example.edu/user/ada/lab/tree/a.ipynb")!, token: "",
                                         root: root, venv: root).channelsURL(kernel: "k", session: "s").absoluteString,
                       "wss://hub.example.edu/user/ada/api/kernels/k/channels?session_id=s")
    }

    func testDebugger() async throws {
        let nb = try notebook([
            "def total(items):\n    s = 0\n    for x in items:\n        s += x\n    return s",
            "nums = [4, 5, 6]\nresult = total(nums)\nprint('done', result)",
        ])
        let (define, use) = (nb.cells[0], nb.cells[1])
        await nb.setDebugging(true)
        XCTAssertTrue(nb.debugger.isOn, nb.debugger.problem ?? "")
        try await run(nb, [define])

        // Stops in the cell that calls, then steps into the one that was defined.
        nb.debugger.toggle(line: 2, in: use)
        nb.run([use])
        try await wait(15, "stopped") { nb.debugger.stopped != nil }
        let top = try XCTUnwrap(nb.debugger.stopped?.top)
        XCTAssertEqual(top.cell, use.id)
        XCTAssertEqual(top.line, 2)
        try await wait(5, "locals") { nb.debugger.variables.contains { $0.name == "nums" } }
        let nums = try XCTUnwrap(nb.debugger.variables.first { $0.name == "nums" })
        XCTAssertEqual(nums.value, "[4, 5, 6]")
        XCTAssertGreaterThan(nums.reference, 0)
        let items = try await nb.debugger.children(nums.reference)
        XCTAssertEqual(items.filter { $0.name != "len()" }.map(\.value), ["4", "5", "6"])
        XCTAssertTrue(nb.isBusy, "the run waits")

        await nb.debugger.stepIn()
        try await wait(10, "in total") { nb.debugger.stopped?.top?.cell == define.id }
        XCTAssertEqual(nb.debugger.stopped?.top?.name, "total")
        XCTAssertEqual(nb.debugger.stopped?.top?.line, 2)
        await nb.debugger.stepOver()
        try await wait(10, "next line") { nb.debugger.stopped?.top?.line == 3 }
        try await wait(5, "s") { nb.debugger.variables.first { $0.name == "s" }?.value == "0" }

        // A breakpoint set while waiting is used, then going on finishes the run.
        nb.debugger.toggle(line: 5, in: define)
        await nb.debugger.resume()
        try await wait(10, "at return") { nb.debugger.stopped?.top?.line == 5 }
        try await wait(5, "s is the sum") { nb.debugger.variables.first { $0.name == "s" }?.value == "15" }
        nb.debugger.toggle(line: 5, in: define)
        await nb.debugger.resume()
        try await wait(10, "finished") { !nb.isBusy }
        XCTAssertEqual(use.outputs.first?["text"]?.text, "done 15\n")

        // Off, breakpoints are not used.
        await nb.setDebugging(false)
        XCTAssertFalse(nb.debugger.isOn)
        try await run(nb, [use])
        XCTAssertNil(nb.debugger.stopped)
        XCTAssertEqual(use.outputs.first?["text"]?.text, "done 15\n")
    }

    private func XCTUnwrapAsync<T>(_ value: T?) async throws -> T { try XCTUnwrap(value) }

    // MARK: Python stopping

    /// When Python dies, the notice offers to restart it, and its Restart brings back a Python that runs.
    func testRestartFromTheNoticeThatPythonStopped() async throws {
        let nb = try notebook(["import os\nos._exit(1)", "x = 2\nx"])
        try await run(nb, [nb.cells[0]])
        try await wait(30, "the notice") { nb.problem != nil }
        XCTAssertEqual(nb.problem, Notebook.died)
        XCTAssertTrue(nb.problemOffersRestart)
        nb.restartAfterProblem()
        XCTAssertNil(nb.problem)
        try await wait(60, "Python back") { nb.status == "idle" }
        try await run(nb, [nb.cells[1]])
        XCTAssertNil(nb.problem)
        XCTAssertEqual(nb.cells[1].outputs.first?["data"]?["text/plain"]?.text, "2")

        nb.problem = "Could not save."
        XCTAssertFalse(nb.problemOffersRestart, "only when Python stopped")
    }

    // MARK: Widgets

    func testWidgets() async throws {
        let nb = try notebook([
            "import ipywidgets as w\ns = w.IntSlider(value=3, min=0, max=10, description='n')\nseen = []\ns.observe(lambda c: seen.append(c['new']), 'value')\ns",
            "s.value",
            "b = w.Button(description='Go')\nclicks = []\nb.on_click(lambda _: clicks.append(1))\nw.VBox([b, w.Label('hi')])",
            "len(clicks), seen",
            "s.value = 9",
            "from ipywidgets import interact\n@interact(x=(0, 10))\ndef f(x=4):\n    print('x is', x)",
        ])
        let c = nb.cells
        try await run(nb, [c[0]])
        guard case .widget(let id, let text) = try XCTUnwrap(c[0].items.first).shown else { return XCTFail("\(c[0].outputs)") }
        XCTAssertTrue(text.hasPrefix("IntSlider("), text)
        let slider = try XCTUnwrap(nb.widgets[id])
        XCTAssertEqual(slider.name, "IntSliderModel")
        XCTAssertEqual(slider["value"]?.int, 3)
        XCTAssertEqual(slider["description"]?.string, "n")

        // The page changes the kernel's value.
        nb.widgets.set(id, ["value": .int(7)])
        try await Task.sleep(for: .milliseconds(300))
        try await run(nb, [c[1]])
        XCTAssertEqual(c[1].outputs.first?["data"]?["text/plain"]?.text, "7")

        // Boxes hold other models, and a click reaches the kernel.
        try await run(nb, [c[2]])
        guard case .widget(let box, _) = try XCTUnwrap(c[2].items.first).shown else { return XCTFail() }
        let children = try XCTUnwrap(nb.widgets[box]).models("children")
        XCTAssertEqual(children.compactMap { nb.widgets[$0]?.name }, ["ButtonModel", "LabelModel"])
        nb.widgets.event(children[0], "click")
        nb.widgets.event(children[0], "click")
        try await Task.sleep(for: .milliseconds(300))
        try await run(nb, [c[3]])
        XCTAssertEqual(c[3].outputs.first?["data"]?["text/plain"]?.text, "(2, [7])")

        // And the kernel changes the page.
        try await run(nb, [c[4]])
        try await wait(5, "update") { slider["value"]?.int == 9 }

        // `interact` prints into an Output widget, which follows the slider.
        try await run(nb, [c[5]])
        guard case .widget(let shown, _) = try XCTUnwrap(c[5].items.first).shown else { return XCTFail("\(c[5].outputs)") }
        let parts = try XCTUnwrap(nb.widgets[shown]).models("children")
        let output = try XCTUnwrap(parts.compactMap { nb.widgets[$0] }.first { $0.name == "OutputModel" })
        let x = try XCTUnwrap(parts.compactMap { nb.widgets[$0] }.first { $0.name == "IntSliderModel" })
        try await wait(5, "first output") { output.outputs.first?.json["text"]?.text == "x is 4\n" }
        nb.widgets.set(x.id, ["value": .int(6)])
        try await wait(5, "second output") { output.outputs.map { $0.json["text"]?.text ?? "" }.joined() == "x is 6\n" }
        // None of it went to the cell.
        XCTAssertEqual(c[5].items.count, 1)
    }

    // MARK: Practice record

    func testCheckCellRunsAreNotedQuietlyAndTheLatestWins() async throws {
        let notebook = try notebook(["answer = None", "assert answer == 4\nprint('Nice!')", "print('not a check')"])
        let c = notebook.cells
        notebook.markCheck(c[1], topic: "arithmetic")
        try await run(notebook, [c[0], c[1], c[2]])
        XCTAssertEqual(PracticeRecord.load(in: root).topics(now: Date()).map(\.state), [.open])

        notebook.setSource("answer = 4", of: c[0])
        try await run(notebook, [c[0], c[1], c[2]])
        let record = PracticeRecord.load(in: root)
        XCTAssertEqual(record.entries.count, 1, "only the check cell, once")
        XCTAssertEqual(record.entries.values.first?.notebook, "k.ipynb")
        XCTAssertEqual(record.topics(now: Date()).map(\.state), [.fresh])

        // The tag is kept in the file.
        XCTAssertTrue(notebook.save())
        let reopened = try Notebook(url: notebook.url, root: root, server: server)
        XCTAssertEqual(reopened.cells.map(\.practiceTopic), [nil, "arithmetic", nil])
    }
}
