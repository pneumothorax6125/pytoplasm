import XCTest
@testable import NotebookKit

@MainActor
final class ExportTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("nbexport-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func notebook() throws -> Notebook {
        func cell(_ kind: String, _ source: String, outputs: [JSON] = []) -> JSON {
            var fields: [String: JSON] = ["cell_type": .string(kind), "id": .string(Cell.newID()), "metadata": .dict([:]),
                                          "source": JSON.lines(source)]
            if kind == "code" { fields["outputs"] = .array(outputs); fields["execution_count"] = .int(1) }
            return .dict(fields)
        }
        let cells: [JSON] = [
            cell("markdown", "# Title\n\nSome *text*."),
            cell("code", "%matplotlib inline\nx = 1\n!ls\nprint(x)", outputs: [.dict([
                "output_type": .string("stream"), "name": .string("stdout"), "text": JSON.lines("1\n"),
            ])]),
            cell("raw", "raw stuff"),
        ]
        let data = JSON.dict(["cells": .array(cells), "metadata": .dict([:]), "nbformat": .int(4), "nbformat_minor": .int(5)])
        let url = root.appendingPathComponent("e.ipynb")
        try data.serialized().write(to: url)
        return try Notebook(url: url, root: root, server: nil)
    }

    func testPythonScript() throws {
        let script = Export.python(try notebook())
        XCTAssertEqual(script, """
        # %% [markdown]
        # # Title
        #
        # Some *text*.

        # %%
        # %matplotlib inline
        x = 1
        # !ls
        print(x)

        # %% [raw]
        # raw stuff

        """)
    }

    func testHTMLHasTheOutputs() async throws {
        let nb = try notebook()
        let venv = URL(fileURLWithPath: NSHomeDirectory() + "/notebooks/.venv")
        let page = String(decoding: try await Export.html(nb.data, venv: venv), as: UTF8.self)
        XCTAssertTrue(page.hasPrefix("<!DOCTYPE html>"), String(page.prefix(80)))
        XCTAssertTrue(page.contains("Title"))
        XCTAssertTrue(page.contains("print"))
        XCTAssertTrue(page.contains("<pre>1\n</pre>"), "the output")
    }

    func testHTMLWithoutNbconvertSaysWhy() async throws {
        do {
            _ = try await Export.html(Data(), venv: root)
            XCTFail("no error")
        } catch {
            XCTAssertTrue("\(error)".contains("nbconvert"), "\(error)")
        }
    }
}
