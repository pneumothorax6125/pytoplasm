import ShellCore
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

@MainActor
final class SidebarTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!
    private var last: Any?

    override func setUp() async throws {
        last = UserDefaults.standard.object(forKey: "LastNotebook")
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(root: folder)
    }

    override func tearDown() async throws {
        UserDefaults.standard.set(last, forKey: "LastNotebook")
        try? FileManager.default.removeItem(at: folder)
    }

    private func notebooks(_ count: Int) throws -> [URL] {
        try (0..<count).map { _ in
            let url = try Notebook.createFile(in: folder)
            state.open[url] = try Notebook(url: url, root: folder, server: nil)
            return url
        }
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func testSelectingMoreKeepsTheOpenNotebook() throws {
        let urls = try notebooks(3)
        state.selected = [urls[0]]
        XCTAssertEqual(state.selection, urls[0])
        state.selected = [urls[0], urls[1]]
        XCTAssertEqual(state.selection, urls[0])
        state.selected = [urls[1], urls[2]]
        XCTAssertEqual(state.selection, urls[0])
        state.selected = [urls[2]]
        XCTAssertEqual(state.selection, urls[2])
        state.selected = [urls[0], urls[2]]
        state.selection = urls[1]
        XCTAssertEqual(state.selected, [urls[1]])
        state.selection = nil
        XCTAssertTrue(state.selected.isEmpty)
    }

    /// Notebooks not shown lately are let go, to free their memory. Not one with edits.
    func testLetsGoOfNotebooksNotShownLately() throws {
        let urls = try notebooks(AppState.kept + 3)
        let edited = try XCTUnwrap(state.open[urls[1]])
        edited.setSource("x = 1", of: edited.cells[0])
        for url in urls { state.selection = url }
        XCTAssertNil(state.open[urls[0]], "kept a notebook not shown lately")
        XCTAssertNil(state.open[urls[2]])
        XCTAssertTrue(state.open[urls[1]] === edited)
        XCTAssertEqual(state.open.count, AppState.kept + 1)
    }

    /// A big notebook is read and parsed where it does not hold up the window.
    func testOpensANotebookOffTheMainThread() async throws {
        let server = try JupyterServer(root: folder, venv: folder)
        state = AppState(root: folder, server: server)
        let url = try Notebook.createFile(in: folder)
        state.selection = url
        XCTAssertNil(state.open[url], "read the notebook on the main thread")
        let end = Date().addingTimeInterval(5)
        while state.open[url] == nil, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(state.current)
        // Before its Python would be started.
        state.selection = nil
    }

    func testDeletesSeveral() throws {
        let urls = try notebooks(3)
        state.selected = [urls[0]]
        state.selected = [urls[0], urls[1]]
        state.delete([urls[0], urls[1]]) { try FileManager.default.removeItem(at: $0) }
        XCTAssertEqual(urls.map(exists), [false, false, true])
        XCTAssertEqual(Array(state.open.keys), [urls[2]])
        XCTAssertNil(state.selection)
        XCTAssertTrue(state.selected.isEmpty)
        XCTAssertEqual(state.files.map { $0.url.lastPathComponent }, [urls[2].lastPathComponent])
    }

    func testDeletingKeepsTheOpenNotebookThatWasNotDeleted() throws {
        let urls = try notebooks(3)
        state.selected = [urls[0]]
        state.delete([urls[1], urls[2]]) { try FileManager.default.removeItem(at: $0) }
        XCTAssertEqual(state.selection, urls[0])
        XCTAssertEqual(state.selected, [urls[0]])
    }

    func testDeletesNoneIfOneCannotBeSaved() throws {
        let urls = try notebooks(2), notebook = try XCTUnwrap(state.open[urls[1]])
        notebook.setSource("x", of: notebook.cells[0])
        try Data("{}".utf8).write(to: urls[1])
        state.delete(urls) { try FileManager.default.removeItem(at: $0) }
        XCTAssertEqual(urls.map(exists), [true, true])
        XCTAssertEqual(state.selection, urls[1])
    }

    func testDeletesTheOthersIfOneFails() throws {
        let urls = try notebooks(3)
        state.delete(urls) {
            if $0 == urls[1] { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.removeItem(at: $0)
        }
        XCTAssertEqual(urls.map(exists), [false, true, false])
        XCTAssertEqual(state.problem?.contains(urls[1].deletingPathExtension().lastPathComponent), true)
        XCTAssertNotNil(state.open[urls[1]])
    }

    func testNeverAsksAboutTheNotebooksFolderItself() throws {
        let urls = try notebooks(2)
        state.askToDelete(Set(urls + [folder]))
        XCTAssertEqual(Set(state.deleting), Set(urls))
        state.deleting = []
        state.askToDelete([folder])
        XCTAssertTrue(state.deleting.isEmpty)
    }

    private func inFolder(_ name: String) throws -> (folder: URL, notebook: URL) {
        let inner = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        let url = try Notebook.createFile(in: inner)
        state.open[url] = try Notebook(url: url, root: folder, server: nil)
        return (inner, url)
    }

    func testRenamesAFolderWithItsOpenNotebook() throws {
        let (inner, url) = try inFolder("Week 1")
        let notebook = try XCTUnwrap(state.open[url])
        notebook.setSource("x = 1", of: notebook.cells[0])
        state.selection = url
        state.rename(inner, to: "Week 2")
        XCTAssertNil(state.problem)
        let new = folder.appendingPathComponent("Week 2/" + url.lastPathComponent)
        XCTAssertTrue(exists(new))
        XCTAssertFalse(exists(inner))
        XCTAssertTrue(state.open[new] === notebook)
        XCTAssertEqual(notebook.url.path, new.path)
        XCTAssertEqual(state.selection?.path, new.path)
        // What was typed went along, and later saves go to the new place.
        XCTAssertEqual(try Notebook(url: new, root: folder, server: nil).cells[0].source, "x = 1")
        notebook.setSource("x = 2", of: notebook.cells[0])
        XCTAssertTrue(notebook.save())
        XCTAssertFalse(exists(url))
    }

    func testMovesAFolderButNotIntoItself() throws {
        let (inner, url) = try inFolder("A")
        let other = folder.appendingPathComponent("B")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        state.move([inner], to: inner)
        XCTAssertTrue(exists(url))
        state.move([inner], to: other)
        XCTAssertNil(state.problem)
        XCTAssertTrue(exists(other.appendingPathComponent("A/" + url.lastPathComponent)))
        XCTAssertNotNil(state.open[other.appendingPathComponent("A/" + url.lastPathComponent)])
    }

    func testDeletesAFolderWithItsOpenNotebook() throws {
        let (inner, url) = try inFolder("Old")
        let keep = try notebooks(1)[0]
        state.selection = url
        state.askToDelete([inner, url])
        // The notebook goes with its folder, so it is not asked about apart.
        XCTAssertEqual(state.deleting.map(\.path), [inner.path])
        state.delete(state.deleting) { try FileManager.default.removeItem(at: $0) }
        XCTAssertFalse(exists(inner))
        XCTAssertEqual(Array(state.open.keys), [keep])
        XCTAssertNil(state.selection)
    }

    func testANotebookIsShownInOnePlace() throws {
        let urls = try notebooks(2)
        state.selection = urls[0]
        let shown = try XCTUnwrap(state.current)
        // In a window of its own, the main window no longer shows it.
        state.windowed.insert(shown.id)
        XCTAssertNil(state.current)
        XCTAssertTrue(state.selectedElsewhere === shown)
        XCTAssertTrue(state.notebook(shown.id) === shown)
        // Another one is shown as before.
        state.selection = urls[1]
        XCTAssertNotNil(state.current)
        XCTAssertNil(state.selectedElsewhere)
        // Its window closed, it comes back.
        state.windowed.remove(shown.id)
        state.selection = urls[0]
        XCTAssertTrue(state.current === shown)
        XCTAssertNil(state.moveToWindow(folder.appendingPathComponent("data.csv")))
    }

    func testCopiesInANotebookFromElsewhere() throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-out-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let source = try Notebook.createFile(in: outside)
        state.take([source], into: nil)
        state.take([source], into: nil)
        XCTAssertNil(state.problem)
        XCTAssertTrue(exists(source))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["Untitled 2.ipynb", "Untitled.ipynb"])
        XCTAssertEqual(state.selection?.lastPathComponent, "Untitled 2.ipynb")
        XCTAssertEqual(state.notice?.contains("Copied"), true)
        // One that is in the folder already is only shown.
        state.take([folder.appendingPathComponent("Untitled.ipynb")], into: nil)
        XCTAssertEqual(state.selection?.lastPathComponent, "Untitled.ipynb")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)
        state.take([outside.appendingPathComponent("data.csv")], into: nil)
        XCTAssertNotNil(state.problem)
    }

    /// A line found by search is a row of its own. It stays selected while its notebook shows, so the arrow keys go on from it.
    func testFoundLinesAreRowsOfTheirOwn() throws {
        let urls = try notebooks(2)
        let hit = NotebookSearch.Hit(url: urls[1], cell: 0, line: "x = 1")
        let row = AppState.row(hit)
        XCTAssertNotEqual(row, urls[1])
        state.selected = [row]
        XCTAssertNil(state.selection, "a found line is not a file to open")
        state.show(hit, query: "x")
        XCTAssertEqual(state.selection, urls[1])
        XCTAssertEqual(state.selected, [row], "the found line stays selected")
        XCTAssertEqual(state.target, urls[1], "new notebooks go beside it")
    }

    func testFindsTextInAllNotebooks() throws {
        let urls = try notebooks(2)
        let notebook = try XCTUnwrap(state.open[urls[1]])
        notebook.setSource("import numpy as np\nweights = np.zeros(3)  # \"start\"", of: notebook.cells[0])
        XCTAssertTrue(notebook.save())
        let hits = NotebookSearch.search("NP.ZEROS", in: urls)
        XCTAssertEqual(hits.map(\.url), [urls[1]])
        XCTAssertEqual(hits.first?.cell, 0)
        XCTAssertEqual(hits.first?.line, "weights = np.zeros(3)  # \"start\"")
        XCTAssertEqual(NotebookSearch.search("\"start\"", in: urls).count, 1)
        XCTAssertTrue(NotebookSearch.search("pandas", in: urls).isEmpty)
        XCTAssertTrue(NotebookSearch.search("n", in: urls).isEmpty)
    }

    func testListsOtherFilesOnlyOnRequest() throws {
        _ = try notebooks(1)
        try Data().write(to: folder.appendingPathComponent("data.csv"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("__pycache__"), withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("__pycache__/a.pyc"))
        XCTAssertEqual(AppState.scan(folder, depth: 0).map(\.name), ["Untitled"])
        XCTAssertEqual(AppState.scan(folder, depth: 0, all: true).map(\.name), ["data.csv", "Untitled"])
    }

    func testMakesAFolderAndANotebookInIt() throws {
        let beside = try notebooks(1)[0]
        state.askForFolder(at: beside)
        XCTAssertEqual(state.folderPlace?.path, folder.path)
        state.makeFolder(" Week 1 ")
        XCTAssertNil(state.problem)
        let made = try XCTUnwrap(state.files.first)
        XCTAssertEqual(made.name, "Week 1")
        XCTAssertEqual(made.children, [])

        state.askForFolder(at: made.url)
        state.makeFolder("Inner")
        XCTAssertEqual(state.files.first?.children?.map(\.name), ["Inner"])

        state.selection = made.url
        state.newNotebook()
        XCTAssertEqual(state.selection?.deletingLastPathComponent().lastPathComponent, "Week 1")
    }

    func testRefusesABadFolderName() throws {
        for name in ["", "  "] {
            state.askForFolder(at: nil)
            state.makeFolder(name)
            XCTAssertNil(state.problem)
        }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Taken"), withIntermediateDirectories: true)
        for name in ["a/b", "a:b", ".hidden", "..", "Taken", "taken", "node_modules", "x.ipynb"] {
            state.problem = nil
            state.askForFolder(at: nil)
            state.makeFolder(name)
            XCTAssertNotNil(state.problem, name)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Taken"])
    }

    func testFoldersWithOnlyOtherFilesStayHidden() throws {
        for name in ["Empty", "Data"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data().write(to: folder.appendingPathComponent("Empty/.DS_Store"))
        try Data().write(to: folder.appendingPathComponent("Data/a.csv"))
        XCTAssertEqual(AppState.scan(folder, depth: 0).map(\.name), ["Empty"])
    }
}
