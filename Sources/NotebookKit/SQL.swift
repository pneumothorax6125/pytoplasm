import Foundation

/// SQL in cells, by JupySQL's `%sql` and `%%sql` magics, with an in-memory SQLite database to start with.
public enum SQL {
    /// A cell whose code is SQL: its first line is `%%sql`, maybe with a connection or options after it.
    public static func isSQLCell(_ source: String) -> Bool {
        source.drop(while: \.isWhitespace).hasPrefix("%%sql")
    }

    /// How long, in UTF-16, a first line is that says only `%%sql`, with its line break. Zero for any other.
    /// Such a line tells nothing but that the cell is SQL, so the editor can show a badge in its place.
    public static func magicLine(_ source: String) -> Int {
        let text = source as NSString
        guard text.hasPrefix("%%sql") else { return 0 }
        var end = 5
        while end < text.length, [0x20, 0x09].contains(text.character(at: end)) { end += 1 }
        return end < text.length && text.character(at: end) == 0x0A ? end + 1 : 0
    }

    /// The cell without its `%%sql` line, as Python.
    public static func withoutMagicLine(_ source: String) -> String {
        guard isSQLCell(source) else { return source }
        let text = source.drop(while: \.isWhitespace)
        return text.firstIndex(of: "\n").map { String(text[text.index(after: $0)...]) } ?? ""
    }

    /// The cell as it is run. `%%sql rows <<` keeps the result in `rows` and shows nothing, so it is run as
    /// `%%sql rows = <<`, which keeps it and shows it too.
    public static func showingResult(_ source: String) -> String {
        guard isSQLCell(source) else { return source }
        let first = source.prefix { $0 != "\n" }
        guard let arrow = first.range(of: "<<") else { return source }
        // The word before the arrows is a name: not the magic itself, and not a name with `=` after it.
        guard let name = first[..<arrow.lowerBound].split(whereSeparator: { $0 == " " || $0 == "\t" }).last,
              name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return source }
        return source.replacingCharacters(in: arrow, with: "= <<")
    }

    /// Whether the cell needs the magics: a `%%sql` cell, or a line with `%sql`, as in `rows = %sql SELECT 1`.
    public static func uses(_ source: String) -> Bool {
        isSQLCell(source) || source.split(separator: "\n").contains { line in
            line.contains("%sql ") || line.trimmingCharacters(in: .whitespaces).hasSuffix("%sql")
        }
    }

    public enum Setup: Equatable, Sendable {
        case ready
        /// With the command that installs it in this environment.
        case missing(install: String)
        case failed
    }

    /// Loads the extension once in each kernel, and connects to SQLite in memory if nothing else is connected.
    /// Silent, so it leaves nothing in the notebook's history.
    static let setupCode = #"""
    def _pytoplasm_sql():
        ip = get_ipython()
        try:
            import sql
        except ModuleNotFoundError:
            # A command that works here: environments made by uv have no pip.
            import importlib.util, shutil
            if importlib.util.find_spec('pip') is None and shutil.which('uv'):
                print('\x1fJUPYSQL missing !uv pip install jupysql')
            else:
                print('\x1fJUPYSQL missing %pip install jupysql')
            return
        if 'sql' not in ip.extension_manager.loaded:
            ip.run_line_magic('load_ext', 'sql')
            for option in ('SqlMagic.displaycon = False', 'SqlMagic.feedback = 0'):
                try:
                    ip.run_line_magic('config', option)
                except Exception:
                    pass
            ip.run_line_magic('sql', 'sqlite://')
        print('\x1fJUPYSQL ready')
    try:
        _pytoplasm_sql()
    finally:
        del _pytoplasm_sql
    """#

    /// Prints each table of the current connection with its columns, for the tutor. Nothing if SQL was never used.
    static let tablesCode = #"""
    def _pytoplasm_tables():
        if 'sql' not in get_ipython().extension_manager.loaded:
            return
        import sqlalchemy
        from sql.connection import ConnectionManager
        inspector = sqlalchemy.inspect(ConnectionManager.current.connection_sqlalchemy)
        for table in inspector.get_table_names()[:60]:
            columns = ', '.join(f"{c['name']} {c['type']}" for c in inspector.get_columns(table))
            print(f'\x1fJUPYSQL table {table}({columns})')
    try:
        _pytoplasm_tables()
    except Exception:
        pass
    finally:
        del _pytoplasm_tables
    """#

    /// What a cell shows when JupySQL is not in the environment.
    static func missingOutput(install: String) -> JSON {
        let text = "SQL cells need it. Run \(install) in a cell, then run this one again."
        return .dict([
            "output_type": .string("error"),
            "ename": .string("JupySQL is not installed"),
            "evalue": .string(text),
            "traceback": .array([.string("JupySQL is not installed. " + text)]),
        ])
    }
}

extension KernelClient {
    public func prepareSQL() async -> SQL.Setup {
        var printed = ""
        let outcome = await execute(SQL.setupCode, silent: true) { event in
            if case .output(let output) = event, output["output_type"]?.string == "stream" {
                printed += output["text"]?.text ?? ""
            }
        }
        guard outcome == .ok else { return .failed }
        if printed.contains("\u{1f}JUPYSQL ready") { return .ready }
        guard let line = printed.split(separator: "\n").first(where: { $0.hasPrefix("\u{1f}JUPYSQL missing ") }) else { return .failed }
        return .missing(install: String(line.dropFirst("\u{1f}JUPYSQL missing ".count)))
    }

    /// The tables of the database SQL cells use, as `name(column TYPE, …)`.
    public func sqlTables() async -> [String] {
        var printed = ""
        _ = await execute(SQL.tablesCode, silent: true) { event in
            if case .output(let output) = event, output["output_type"]?.string == "stream" {
                printed += output["text"]?.text ?? ""
            }
        }
        let mark = "\u{1f}JUPYSQL table "
        return printed.split(separator: "\n").filter { $0.hasPrefix(mark) }.map { String($0.dropFirst(mark.count)) }
    }
}

/// Colors for SQL, in the same kinds as Python's, so that the theme is the same.
public enum SQLHighlighter {
    public typealias Token = PythonHighlighter.Token

    private static let keywords: Set<String> = [
        "select", "from", "where", "and", "or", "not", "in", "is", "null", "as", "on", "join", "inner", "left", "right",
        "outer", "full", "cross", "group", "by", "order", "having", "limit", "offset", "distinct", "union", "all",
        "insert", "into", "values", "update", "set", "delete", "create", "table", "view", "index", "drop", "alter",
        "add", "column", "primary", "key", "foreign", "references", "unique", "default", "check", "constraint",
        "case", "when", "then", "else", "end", "asc", "desc", "between", "like", "exists", "with", "if", "replace",
        "integer", "int", "text", "real", "blob", "numeric", "varchar", "char", "boolean", "date", "float", "double",
        "autoincrement", "begin", "commit", "rollback", "transaction", "returning", "using", "natural", "except",
        "intersect", "cast", "collate", "escape", "glob", "pragma", "temp", "temporary", "trigger", "explain", "over",
        "partition", "window", "rows", "range", "true", "false",
    ]
    private static let functions: Set<String> = [
        "count", "sum", "avg", "min", "max", "round", "abs", "length", "lower", "upper", "trim", "substr", "substring",
        "coalesce", "ifnull", "nullif", "date", "time", "datetime", "strftime", "julianday", "group_concat", "total",
        "instr", "printf", "format", "random", "typeof", "row_number", "rank", "dense_rank", "lag", "lead",
    ]

    private static func isLetter(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) || c == 95 || c > 127 }
    private static func isDigit(_ c: UInt16) -> Bool { (48...57).contains(c) }

    /// For a `%%sql` cell: the first line is the magic, the rest is SQL.
    public static func tokens(_ source: String) -> [(range: NSRange, token: Token)] {
        let s = Array(source.utf16)
        var out: [(NSRange, Token)] = []
        var i = 0
        func add(_ start: Int, _ token: Token) { out.append((NSRange(location: start, length: i - start), token)) }

        // The magic line: `%%sql` itself, and what follows it, such as a connection or `name <<`.
        while i < s.count, s[i] == 32 || s[i] == 9 || s[i] == 10 { i += 1 }
        if i + 5 <= s.count, String(decoding: s[i..<i + 5], as: UTF16.self) == "%%sql" {
            var start = i
            i += 5
            add(start, .decorator)
            while i < s.count, s[i] == 32 || s[i] == 9 { i += 1 }
            start = i
            while i < s.count, s[i] != 10 { i += 1 }
            if i > start { add(start, .string) }
        }

        while i < s.count {
            let start = i
            let c = s[i]
            if c == 45, i + 1 < s.count, s[i + 1] == 45 {
                while i < s.count, s[i] != 10 { i += 1 }
                add(start, .comment)
            } else if c == 47, i + 1 < s.count, s[i + 1] == 42 {
                i += 2
                while i < s.count, !(s[i] == 42 && i + 1 < s.count && s[i + 1] == 47) { i += 1 }
                i = min(i + 2, s.count)
                add(start, .comment)
            } else if c == 39 {
                // 'it''s' is one string.
                i += 1
                while i < s.count {
                    if s[i] == 39 { if i + 1 < s.count, s[i + 1] == 39 { i += 2; continue }; i += 1; break }
                    i += 1
                }
                add(start, .string)
            } else if c == 34 || c == 96 || c == 91 {
                // A quoted name: "name", `name` or [name].
                let close: UInt16 = c == 91 ? 93 : c
                i += 1
                while i < s.count, s[i] != close, s[i] != 10 { i += 1 }
                i = min(i + 1, s.count)
                add(start, .variable)
            } else if c == 123, i + 1 < s.count, s[i + 1] == 123 {
                // {{name}}: a Python value put into the query.
                while i < s.count, !(s[i] == 125 && i + 1 < s.count && s[i + 1] == 125), s[i] != 10 { i += 1 }
                i = min(i + 2, s.count)
                add(start, .atom)
            } else if (c == 58 || c == 64 || c == 36), i + 1 < s.count, isLetter(s[i + 1]) {
                // :name, @name or $name: a parameter.
                i += 1
                while i < s.count, isLetter(s[i]) || isDigit(s[i]) { i += 1 }
                add(start, .atom)
            } else if isLetter(c) {
                while i < s.count, isLetter(s[i]) || isDigit(s[i]) { i += 1 }
                let word = String(decoding: s[start..<i], as: UTF16.self).lowercased()
                var next = i
                while next < s.count, s[next] == 32 { next += 1 }
                if next < s.count, s[next] == 40, functions.contains(word) { add(start, .builtin) }
                else if keywords.contains(word) { add(start, .keyword) }
                else if start > 0, s[start - 1] == 46 { add(start, .definition) }
                else { add(start, .variable) }
            } else if isDigit(c) || (c == 46 && i + 1 < s.count && isDigit(s[i + 1])) {
                while i < s.count, isDigit(s[i]) || s[i] == 46 || s[i] == 101 || s[i] == 69 { i += 1 }
                add(start, .number)
            } else {
                i += 1
                if "+-*/%=<>!|".utf16.contains(c) { add(start, .op) }
            }
        }
        return out
    }
}

/// The colors for a cell's code: SQL for a `%%sql` cell, otherwise Python.
public enum CodeHighlighter {
    private static let sqlNames: Set<String> = ["sql", "sqlite", "postgresql", "postgres", "mysql", "plsql", "tsql"]

    /// With the language a Markdown fence names, if any.
    public static func tokens(_ source: String, language: String = "") -> [(range: NSRange, token: PythonHighlighter.Token)] {
        SQL.isSQLCell(source) || sqlNames.contains(language) ? SQLHighlighter.tokens(source) : PythonHighlighter.tokens(source)
    }
}
