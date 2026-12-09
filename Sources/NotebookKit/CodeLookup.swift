import Foundation

/// Finds things in Python code by reading its text. Nothing is run, and no kernel is needed.
public enum CodeLookup {
    public struct Place: Equatable, Sendable {
        /// The cell's place in the notebook, from 0.
        public let cell: Int
        /// The name where it is defined, in UTF-16 as text views count.
        public let range: NSRange
    }

    /// The name around a place in the text, such as the one that was clicked.
    public static func name(at location: Int, in text: String) -> String? {
        let text = text as NSString
        func isPart(_ index: Int) -> Bool {
            guard index >= 0, index < text.length, let scalar = Unicode.Scalar(text.character(at: index)) else { return false }
            return scalar == "_" || CharacterSet.alphanumerics.contains(scalar)
        }
        var start = min(max(location, 0), text.length), end = start
        while isPart(start - 1) { start -= 1 }
        while isPart(end) { end += 1 }
        guard end > start else { return nil }
        let name = text.substring(with: NSRange(location: start, length: end - start))
        return name.first?.isNumber == true ? nil : name
    }

    /// Where a name gets its meaning: a `def`, a `class`, an assignment, an import or a `for`.
    /// The nearest one at or above the cell it is used in, as cells are mostly run from the top. Otherwise the first below.
    /// `sources` has the text of every cell, empty for those that are not code.
    public static func definition(of name: String, in sources: [String], from cell: Int) -> Place? {
        guard !name.isEmpty else { return nil }
        let word = NSRegularExpression.escapedPattern(for: name)
        let other = #"[A-Za-z_]\w*"#
        let patterns = [
            #"^[ \t]*(?:async[ \t]+)?(?:def|class)[ \t]+(\#(word))\b"#,
            // Also one of several names, as in `a, b = 1, 2`, and with a type, as in `n: int = 3`.
            #"^[ \t]*(?:\#(other)[ \t]*,[ \t]*)*(\#(word))[ \t]*(?:,[ \t]*\#(other)[ \t]*)*(?::[^=\n]+)?=(?!=)"#,
            #"^[ \t]*(?:from[ \t]+\S+[ \t]+)?import[ \t]+(?:.*[ \t,(])?(\#(word))[ \t]*(?:[,)#].*)?$"#,
            #"^[ \t]*(?:async[ \t]+)?for[ \t]+(?:.*[ \t,(])?(\#(word))\b[^=\n]*[ \t]in[ \t]"#,
            #"^[ \t]*with[ \t]+.*[ \t]as[ \t]+(\#(word))\b"#,
        ].compactMap { try? NSRegularExpression(pattern: $0, options: [.anchorsMatchLines]) }

        /// The last place in a cell, as a later line gives the name its meaning anew.
        func find(in index: Int) -> Place? {
            let text = sources[index] as NSString
            guard text.length > 0, text.range(of: name).location != NSNotFound else { return nil }
            let all = NSRange(location: 0, length: text.length)
            let found = patterns.flatMap { $0.matches(in: text as String, range: all) }.map { $0.range(at: 1) }
                .filter { $0.location != NSNotFound }.max { $0.location < $1.location }
            return found.map { Place(cell: index, range: $0) }
        }
        let from = min(max(cell, 0), sources.count - 1)
        guard from >= 0 else { return nil }
        for index in stride(from: from, through: 0, by: -1) { if let place = find(in: index) { return place } }
        for index in sources.indices.dropFirst(from + 1) { if let place = find(in: index) { return place } }
        return nil
    }

    static let keywords = ["False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del",
                           "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in", "is", "lambda",
                           "nonlocal", "not", "or", "pass", "raise", "return", "try", "while", "with", "yield"]
    static let builtins = ["abs", "all", "any", "bool", "dict", "dir", "enumerate", "filter", "float", "format", "getattr", "hasattr",
                           "help", "input", "int", "isinstance", "iter", "len", "list", "map", "max", "min", "next", "open", "print",
                           "range", "repr", "reversed", "round", "set", "sorted", "str", "sum", "super", "tuple", "type", "zip",
                           "Exception", "KeyError", "TypeError", "ValueError", "IndexError"]
    nonisolated(unsafe) private static let word = #/[A-Za-z_]\w*/#
    nonisolated(unsafe) private static let member = #/\.([A-Za-z_]\w*)/#

    /// How the name before the cursor can go on, from what is written in the notebook: its own names, and Python's
    /// words. Used while Python is not running or is busy, when it cannot be asked. After a dot, the names that
    /// follow a dot anywhere in the notebook, as what the thing really has is not known without running it.
    public static func completions(_ text: String, cursor: Int, in sources: [String]) -> (matches: [String], range: NSRange)? {
        let code = text as NSString
        let cursor = min(max(cursor, 0), code.length)
        var start = cursor
        while start > 0, let scalar = Unicode.Scalar(code.character(at: start - 1)),
              scalar == "_" || CharacterSet.alphanumerics.contains(scalar) { start -= 1 }
        let prefix = code.substring(with: NSRange(location: start, length: cursor - start))
        let afterDot = start > 0 && code.character(at: start - 1) == 46 // A dot.
        guard afterDot || (!prefix.isEmpty && prefix.first?.isNumber != true) else { return nil }
        var names = Set<String>()
        for source in sources {
            if afterDot { for match in source.matches(of: member) { names.insert(String(match.1)) } }
            else { for match in source.matches(of: word) { names.insert(String(match.0)) } }
        }
        if !afterDot { names.formUnion(keywords + builtins) }
        // Not the word being typed itself, which is in the notebook too.
        let matches = names.filter { $0.hasPrefix(prefix) && $0 != prefix }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !matches.isEmpty else { return nil }
        return (Array(matches.prefix(60)), NSRange(location: start, length: cursor - start))
    }

    public struct SyntaxError: Equatable, Sendable {
        /// What to underline, in UTF-16.
        public let range: NSRange
        public let message: String
    }

    /// The program that finds the first mistake in the way a cell is written. It reads the cell from its input and
    /// writes nothing if all is well. What only IPython understands, such as `%time` and `!pip`, is not a mistake.
    public static let checker = """
        import ast, json, sys
        lines = sys.stdin.read().split("\\n")
        if lines and lines[0].lstrip().startswith("%%"):
            sys.exit(0)
        for i, line in enumerate(lines):
            code = line.lstrip()
            if code.startswith(("%", "!", "?")) or code.rstrip().endswith("?") or "= !" in code or "= %" in code:
                lines[i] = line[:len(line) - len(code)] + "pass"
        try:
            compile("\\n".join(lines), "<cell>", "exec", flags=ast.PyCF_ALLOW_TOP_LEVEL_AWAIT, dont_inherit=True)
        except SyntaxError as e:
            print(json.dumps({"line": e.lineno, "column": e.offset, "end_line": getattr(e, "end_lineno", None),
                              "end_column": getattr(e, "end_offset", None), "message": e.msg}))
        except Exception:
            pass
        """

    /// Reads what the checker wrote. Lines and columns count from 1, in characters.
    public static func syntaxError(from output: String, in text: String) -> SyntaxError? {
        guard let json = try? JSON.parse(Data(output.utf8)), let line = json["line"]?.int, line >= 1 else { return nil }
        let lines = text.components(separatedBy: "\n")
        // A mistake at the very end is told on the line after the last.
        let index = min(line, lines.count) - 1
        let before = lines[..<index].reduce(0) { $0 + $1.utf16.count + 1 }
        let shown = lines[index]
        func offset(_ column: Int?) -> Int? {
            guard let column, column >= 1 else { return nil }
            return String(shown.prefix(column - 1)).utf16.count
        }
        var start = 0, end = 0
        if line <= lines.count, let column = offset(json["column"]?.int), column < shown.utf16.count {
            start = column
            end = (json["end_line"]?.int == line ? offset(json["end_column"]?.int) : nil) ?? column
            // Python often names only where it begins.
            if end <= start { end = start + 1 }
        } else {
            // No place in the line: the whole line shows where it is.
            start = shown.utf16.count - String(shown.drop { $0 == " " || $0 == "\t" }).utf16.count
            end = shown.utf16.count
        }
        return SyntaxError(range: NSRange(location: before + start, length: max(0, min(end, shown.utf16.count) - start)),
                           message: json["message"]?.string ?? "This is not written as Python expects.")
    }
}
