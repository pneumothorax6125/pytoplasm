import XCTest
@testable import NotebookKit

final class NotebookPreviewTests: XCTestCase {
    private func notebook(_ cells: [String]) -> Data {
        Data("{\"cells\": [\(cells.joined(separator: ","))], \"metadata\": {}, \"nbformat\": 4, \"nbformat_minor\": 5}".utf8)
    }

    func testReadsHeadingsTextCodeAndThePlot() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
        let data = notebook([
            ##"{"cell_type": "markdown", "metadata": {}, "source": ["# Sales\n", "Numbers for **May**."]}"##,
            ##"{"cell_type": "code", "metadata": {}, "source": "", "outputs": []}"##,
            ##"{"cell_type": "code", "metadata": {}, "source": ["import pandas as pd\n", "df = pd.read_csv('a.csv')"], "outputs": [{"output_type": "display_data", "data": {"image/png": "\##(png)"}, "metadata": {}}]}"##,
        ])
        let preview = try NotebookPreview.make(JSON.parse(data))
        XCTAssertEqual(preview.blocks, [
            .heading("Sales"),
            .text("Numbers for May."),
            .code("import pandas as pd\ndf = pd.read_csv('a.csv')"),
            .image(Data([0x89, 0x50, 0x4E, 0x47])),
        ])
    }

    /// A preview stays small: a few blocks, long code cut short, one picture.
    func testStaysSmall() throws {
        let code = (1...30).map { "x\($0) = \($0)" }.joined(separator: "\n")
        let cell = #"{"cell_type": "code", "metadata": {}, "source": \#(String(decoding: JSON.string(code).serialized(indent: false), as: UTF8.self)), "outputs": []}"#
        let preview = try NotebookPreview.make(JSON.parse(notebook(Array(repeating: cell, count: 20))))
        XCTAssertEqual(preview.blocks.count, NotebookPreview.maxBlocks)
        guard case .code(let first) = preview.blocks[0] else { return XCTFail("Not code: \(preview.blocks[0])") }
        XCTAssertEqual(first.split(separator: "\n").count, NotebookPreview.maxCodeLines)
    }

    func testEmptyNotebookHasNoBlocks() throws {
        XCTAssertEqual(try NotebookPreview.make(JSON.parse(notebook([]))).blocks, [])
    }
}
