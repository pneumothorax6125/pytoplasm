import XCTest
@testable import NotebookKit

/// What helps someone who is learning: the help under an error, the marks on cells whose output is of other code,
/// folded solutions, and the welcome notebook.
@MainActor
final class LearnerHelpTests: XCTestCase {
    var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("nbhelp-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func error(_ name: String, _ message: String) -> JSON {
        .dict(["output_type": .string("error"), "ename": .string(name), "evalue": .string(message),
               "traceback": .array([.string("\(name): \(message)")])])
    }

    private func notebook(_ cells: [(source: String, outputs: [JSON])]) throws -> Notebook {
        let list = cells.map { JSON.dict([
            "cell_type": .string("code"), "execution_count": .null, "id": .string(Cell.newID()),
            "metadata": .dict([:]), "source": JSON.lines($0.source), "outputs": .array($0.outputs),
        ]) }
        let url = root.appendingPathComponent(UUID().uuidString + ".ipynb")
        try (JSON.dict(["cells": .array(list), "metadata": .dict([:]), "nbformat": .int(4), "nbformat_minor": .int(5)]).serialized()
            + Data("\n".utf8)).write(to: url)
        return try Notebook(url: url, root: root, server: nil)
    }

    // MARK: Errors

    func testAnErrorIsSummedUpInOneLine() {
        let found = CellError(outputs: [error("NameError", "name 'totl' is not defined\nmore")])
        XCTAssertEqual(found?.summary, "NameError: name 'totl' is not defined")
        XCTAssertTrue(found?.question.contains("NameError: name 'totl' is not defined") == true)
        XCTAssertNil(found?.missingModule)
    }

    /// Asked again about the same error, the tutor is not sent the same words: the first answer did not get there.
    func testAskingAgainAboutTheSameErrorAsksForABiggerHint() throws {
        let found = try XCTUnwrap(CellError(outputs: [error("NameError", "name 'practise' is not defined")]))
        XCTAssertEqual(found.question(after: []), found.question)
        XCTAssertEqual(found.question(after: ["What is a list?"]), found.question)
        XCTAssertEqual(found.question(after: [found.question]), CellError.biggerHint)
        // And again after that.
        XCTAssertEqual(found.question(after: [found.question, CellError.biggerHint]), CellError.biggerHint)
        // Something else was asked since, or the error is another one: from the start.
        XCTAssertEqual(found.question(after: [found.question, "What is a list?"]), found.question)
        let other = try XCTUnwrap(CellError(outputs: [error("TypeError", "unsupported operand")]))
        XCTAssertEqual(other.question(after: [found.question, CellError.biggerHint]), other.question)
    }

    func testStoppingTheCodeIsNoError() {
        XCTAssertNil(CellError(outputs: [error("KeyboardInterrupt", "")]))
        XCTAssertNil(CellError(outputs: []))
    }

    func testAMissingModuleIsOfferedOnlyWhenItIsWellKnown() {
        let known = CellError(outputs: [error("ModuleNotFoundError", "No module named 'sklearn.linear_model'")])
        XCTAssertEqual(known?.missingModule, "sklearn")
        XCTAssertEqual(known?.missingPackage, "scikit-learn")
        // A slip of the keys is not installed under whatever name it happens to spell.
        let slip = CellError(outputs: [error("ModuleNotFoundError", "No module named 'padnas'")])
        XCTAssertEqual(slip?.missingModule, "padnas")
        XCTAssertNil(slip?.missingPackage)
    }

    func testACellKnowsItsErrorFromTheFileAndForgetsItWithItsOutputs() throws {
        let notebook = try notebook([("print(x)", [error("NameError", "name 'x' is not defined")]), ("1", [])])
        XCTAssertEqual(notebook.cells[0].failure?.name, "NameError")
        XCTAssertNil(notebook.cells[1].failure)
        notebook.selection = notebook.cells[0].id
        notebook.clearOutputs(all: false)
        XCTAssertNil(notebook.cells[0].failure)
        notebook.undo()
        XCTAssertEqual(notebook.cells[0].failure?.name, "NameError")
    }

    func testAFailedCheckOffersAHintAndASolvedOneDoesNot() throws {
        let notebook = try notebook([("assert f(2) == 4", [error("AssertionError", "")]), ("check()", [])])
        let c = notebook.cells
        XCTAssertFalse(c[0].checkIsOpen)
        notebook.markCheck(c[0], topic: "functions")
        notebook.markCheck(c[1], topic: "functions")
        c[0].updateHelp()
        c[1].updateHelp()
        XCTAssertTrue(c[0].checkIsOpen)
        // Not run yet.
        XCTAssertFalse(c[1].checkIsOpen)
    }

    // MARK: Cells whose output is of other code

    func testACellChangedSinceItRanIsMarkedUntilItIsTheSameAgain() throws {
        let notebook = try notebook([("total = 2 + 3", [])])
        let cell = notebook.cells[0]
        notebook.setSource("total = 2 + 30", of: cell)
        // It never ran in this Python, so nothing is known about it.
        XCTAssertFalse(cell.editedSinceRun)
        cell.noteRan("total = 2 + 30")
        XCTAssertFalse(cell.editedSinceRun)
        notebook.setSource("total = 2 + 300", of: cell)
        XCTAssertTrue(cell.editedSinceRun)
        notebook.setSource("total = 2 + 30", of: cell)
        XCTAssertFalse(cell.editedSinceRun)
        notebook.setSource("total = 1", of: cell)
        cell.forgetRun()
        XCTAssertFalse(cell.editedSinceRun)
    }

    func testACellThatRanBeforeOneAboveItIsMarked() throws {
        let notebook = try notebook([("a = 1", []), ("b = a", []), ("c = b", [])])
        let c = notebook.cells
        for (cell, count) in zip(c, [3, 1, 2]) {
            cell.executionCount = count
            cell.noteRan(cell.source)
        }
        // Any change to the notebook looks at the order again.
        notebook.setSource("c = b + 0", of: c[2])
        XCTAssertEqual(c.map(\.ranBeforeAbove), [false, true, true])
        // Run from the top, none is.
        for (cell, count) in zip(c, [4, 5, 6]) { cell.executionCount = count }
        notebook.setSource("c = b", of: c[2])
        XCTAssertEqual(c.map(\.ranBeforeAbove), [false, false, false])
    }

    // MARK: Practice

    func testTheSolutionsOfAPracticeNotebookAreFoldedAway() throws {
        let notebook = try notebook([("1", [])])
        let heading = notebook.add(.markdown, at: 1, source: "## Solutions")
        let solution = notebook.add(.markdown, at: 2, source: "```python\nx = 1\n```")
        let other = notebook.add(.markdown, at: 0, source: "## Exercises")
        XCTAssertTrue(heading.isCollapsed)
        XCTAssertFalse(other.isCollapsed)
        XCTAssertFalse(notebook.visibleCells.contains { $0 === solution })
    }

    // MARK: The welcome notebook

    func testTheWelcomeNotebookIsANotebookThatOpens() throws {
        XCTAssertFalse(Welcome.hasNotebooks(root))
        let url = try Welcome.write(in: root)
        XCTAssertEqual(url.lastPathComponent, "Welcome.ipynb")
        XCTAssertTrue(Welcome.hasNotebooks(root))
        let notebook = try Notebook(url: url, root: root, server: nil)
        XCTAssertEqual(notebook.cells.count, Welcome.cells.count)
        XCTAssertEqual(notebook.cells.first?.headingTitle, "Welcome to Pytoplasm")
        XCTAssertTrue(notebook.cells.contains { $0.kind == .code && $0.source.contains("matplotlib") })
        // A second one goes beside the first.
        XCTAssertEqual(try Welcome.write(in: root).lastPathComponent, "Welcome 2.ipynb")
    }

    func testAFolderWithOnlyAnEnvironmentHasNoNotebooks() throws {
        let venv = root.appendingPathComponent("env/share", isDirectory: true)
        try FileManager.default.createDirectory(at: venv, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("env/pyvenv.cfg"))
        try Data("{}".utf8).write(to: venv.appendingPathComponent("sample.ipynb"))
        XCTAssertFalse(Welcome.hasNotebooks(root))
    }
}
