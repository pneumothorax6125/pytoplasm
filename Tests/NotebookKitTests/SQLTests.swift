import XCTest
@testable import NotebookKit

final class SQLTests: XCTestCase {
    private func colored(_ source: String) -> [String: PythonHighlighter.Token] {
        var out: [String: PythonHighlighter.Token] = [:]
        for (range, token) in CodeHighlighter.tokens(source) { out[(source as NSString).substring(with: range)] = token }
        return out
    }

    func testFindsSQLCells() {
        XCTAssertTrue(SQL.isSQLCell("%%sql\nSELECT 1"))
        XCTAssertTrue(SQL.isSQLCell("\n  %%sql sqlite:///books.db\nSELECT 1"))
        XCTAssertFalse(SQL.isSQLCell("x = 1\n%%sql"))
        XCTAssertTrue(SQL.uses("rows = %sql SELECT 1"))
        XCTAssertTrue(SQL.uses("%sql sqlite:///a.db"))
        XCTAssertFalse(SQL.uses("print('%sqlite')\nx = 1"))
    }

    /// Rows that are kept in a variable are shown as well.
    func testRowsKeptInAVariableAreShownToo() {
        XCTAssertEqual(SQL.showingResult("%%sql rows <<\nSELECT 1"), "%%sql rows = <<\nSELECT 1")
        XCTAssertEqual(SQL.showingResult("%%sql sqlite:// rows<<\nSELECT 1"), "%%sql sqlite:// rows= <<\nSELECT 1")
        // Shown already.
        XCTAssertEqual(SQL.showingResult("%%sql rows = <<\nSELECT 1"), "%%sql rows = <<\nSELECT 1")
        XCTAssertEqual(SQL.showingResult("%%sql rows=<<\nSELECT 1"), "%%sql rows=<<\nSELECT 1")
        // Not on the line of the magic, or not SQL.
        XCTAssertEqual(SQL.showingResult("%%sql\nSELECT 1 << 2"), "%%sql\nSELECT 1 << 2")
        XCTAssertEqual(SQL.showingResult("%%sql <<\nSELECT 1"), "%%sql <<\nSELECT 1")
        XCTAssertEqual(SQL.showingResult("x = y << 2"), "x = y << 2")
    }

    /// Only a line that says nothing but that the cell is SQL can go behind a badge.
    func testAPlainMagicLineCanBeHidden() {
        XCTAssertEqual(SQL.magicLine("%%sql\nSELECT 1"), 6)
        XCTAssertEqual(SQL.magicLine("%%sql  \t\n"), 9)
        // Not finished, so it is still being typed.
        XCTAssertEqual(SQL.magicLine("%%sql"), 0)
        // It names a database, or where the rows go.
        XCTAssertEqual(SQL.magicLine("%%sql sqlite:///books.db\nSELECT 1"), 0)
        XCTAssertEqual(SQL.magicLine("%%sql rows <<\nSELECT 1"), 0)
        // Python, with SQL in a line or further down.
        XCTAssertEqual(SQL.magicLine("rows = %sql SELECT 1\n"), 0)
        XCTAssertEqual(SQL.magicLine("x = 1\n%%sql\n"), 0)
        XCTAssertEqual(SQL.magicLine("%%sqlite\n"), 0)
        XCTAssertEqual(SQL.withoutMagicLine("%%sql\nSELECT 1\nFROM t"), "SELECT 1\nFROM t")
        XCTAssertEqual(SQL.withoutMagicLine("%%sql sqlite:///books.db\nSELECT 1"), "SELECT 1")
        XCTAssertEqual(SQL.withoutMagicLine("%%sql"), "")
        XCTAssertEqual(SQL.withoutMagicLine("x = 1"), "x = 1")
    }

    func testSQLCellsAreColoredAsSQL() {
        let tokens = colored("%%sql\n-- heavy ones\nSELECT title, COUNT(*) FROM books WHERE pages > 450 AND title = 'It''s' LIMIT {{n}}")
        XCTAssertEqual(tokens["%%sql"], .decorator)
        XCTAssertEqual(tokens["-- heavy ones"], .comment)
        XCTAssertEqual(tokens["SELECT"], .keyword)
        XCTAssertEqual(tokens["FROM"], .keyword)
        XCTAssertEqual(tokens["COUNT"], .builtin)
        XCTAssertEqual(tokens["title"], .variable)
        XCTAssertEqual(tokens["450"], .number)
        XCTAssertEqual(tokens["'It''s'"], .string)
        XCTAssertEqual(tokens["{{n}}"], .atom)
        // The connection after the magic is one piece.
        XCTAssertEqual(colored("%%sql sqlite:///books.db\nSELECT 1")["sqlite:///books.db"], .string)
    }

    func testFencedSQLIsColoredAsSQL() {
        XCTAssertEqual(MarkdownBlock.parse("```sql\nSELECT 1\n```\n```\nx = 1\n```"),
                       [.code("SELECT 1", language: "sql"), .code("x = 1", language: "")])
        let select = CodeHighlighter.tokens("SELECT name FROM t", language: "sql")
        XCTAssertEqual(select.first?.token, .keyword)
        XCTAssertEqual(CodeHighlighter.tokens("select = 1", language: "").first?.token, .variable)
    }

    func testPythonCellsStayPython() {
        let tokens = colored("select = 1  # SELECT\nprint(select)")
        XCTAssertEqual(tokens["select"], .variable)
        XCTAssertEqual(tokens["# SELECT"], .comment)
        XCTAssertEqual(tokens["print"], .builtin)
    }
}
