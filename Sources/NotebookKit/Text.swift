import Foundation

/// Splits Python into colored pieces. Ranges are UTF-16, for use with NSTextStorage.
public enum PythonHighlighter {
    public enum Token: Sendable { case keyword, atom, number, definition, builtin, comment, string, decorator, op, variable }

    private static let keywords: Set<String> = [
        "and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del", "elif", "else", "except",
        "finally", "for", "from", "global", "if", "import", "in", "is", "lambda", "nonlocal", "not", "or", "pass",
        "raise", "return", "try", "while", "with", "yield", "match", "case",
    ]
    private static let atoms: Set<String> = ["True", "False", "None"]
    private static let builtins: Set<String> = [
        "abs", "all", "any", "bool", "bytes", "callable", "chr", "dict", "dir", "divmod", "enumerate", "eval", "exec",
        "filter", "float", "format", "frozenset", "getattr", "hasattr", "hash", "help", "hex", "id", "input", "int",
        "isinstance", "issubclass", "iter", "len", "list", "map", "max", "min", "next", "object", "open", "ord", "pow",
        "print", "property", "range", "repr", "reversed", "round", "set", "setattr", "slice", "sorted", "staticmethod",
        "str", "sum", "super", "tuple", "type", "vars", "zip",
    ]

    private static func isLetter(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) || c == 95 || c > 127 }
    private static func isDigit(_ c: UInt16) -> Bool { (48...57).contains(c) }

    public static func tokens(_ source: String) -> [(range: NSRange, token: Token)] {
        let s = Array(source.utf16)
        var out: [(NSRange, Token)] = []
        var i = 0
        var previousWord = ""
        func add(_ start: Int, _ token: Token) { out.append((NSRange(location: start, length: i - start), token)) }

        func quoted() {
            let quote = s[i]
            let triple = i + 2 < s.count && s[i + 1] == quote && s[i + 2] == quote
            i += triple ? 3 : 1
            while i < s.count {
                if s[i] == 92 { i = min(i + 2, s.count); continue }
                if !triple, s[i] == 10 { return }
                if s[i] == quote {
                    if !triple { i += 1; return }
                    if i + 2 < s.count, s[i + 1] == quote, s[i + 2] == quote { i += 3; return }
                }
                i += 1
            }
        }

        while i < s.count {
            let start = i
            let c = s[i]
            if c == 35 {
                while i < s.count, s[i] != 10 { i += 1 }
                add(start, .comment)
            } else if c == 34 || c == 39 {
                quoted()
                add(start, .string)
                previousWord = ""
            } else if isLetter(c) {
                while i < s.count, isLetter(s[i]) || isDigit(s[i]) { i += 1 }
                let word = String(decoding: s[start..<i], as: UTF16.self)
                if i < s.count, s[i] == 34 || s[i] == 39, word.count <= 2, word.lowercased().allSatisfy({ "rbfut".contains($0) }) {
                    quoted()
                    add(start, .string)
                } else if previousWord == "def" || previousWord == "class" { add(start, .definition) }
                else if start > 0, s[start - 1] == 46 { add(start, .definition) }
                else if keywords.contains(word) { add(start, .keyword) }
                else if atoms.contains(word) { add(start, .atom) }
                else if builtins.contains(word) { add(start, .builtin) }
                else { add(start, .variable) }
                previousWord = word
            } else if isDigit(c) || (c == 46 && i + 1 < s.count && isDigit(s[i + 1])) {
                while i < s.count, isDigit(s[i]) || isLetter(s[i]) || s[i] == 46 { i += 1 }
                add(start, .number)
            } else if c == 64, s[..<i].reversed().first(where: { $0 != 32 && $0 != 9 }).map({ $0 == 10 }) ?? true {
                i += 1
                while i < s.count, isLetter(s[i]) || isDigit(s[i]) || s[i] == 46 { i += 1 }
                add(start, .decorator)
            } else {
                i += 1
                if "+-*/%=<>!&|^~@".utf16.contains(c) { add(start, .op) }
                if c == 10 { previousWord = "" }
            }
        }
        return out
    }
}

/// Terminal text from a kernel: ANSI colors, carriage returns and backspaces.
public enum TerminalText {
    public struct Run: Equatable, Sendable {
        public var text: String
        public var color: Int?   // 0–7, or 8–15 for bright.
        public var bold = false
    }

    public static func runs(_ source: String) -> [Run] {
        var buffer = TerminalBuffer()
        return buffer.feed(source).runs
    }
}

/// The first table in an HTML output, such as a pandas DataFrame.
public struct HTMLTable: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let text: String
        public let header: Bool
    }
    public let rows: [[Item]]
    /// A long table is cut off on the page.
    public var shownRows: ArraySlice<[Item]> { rows.prefix(300) }

    public init?(_ html: String) {
        guard html.range(of: "<table", options: .caseInsensitive) != nil,
              let table = Self.clean(html) ?? Self.tidied(html) else { return nil }
        var nodes: [XMLNode] = []
        func collect(_ node: XMLNode) {
            for child in node.children ?? [] where child.kind == .element {
                if child.localName == "tr" { nodes.append(child) }
                collect(child)
            }
        }
        collect(table)
        let rows = nodes.compactMap { node -> [Item]? in
            let items = (node.children ?? []).flatMap { child -> [Item] in
                guard let element = child as? XMLElement, let name = element.name, name == "td" || name == "th" else { return [] }
                let span = Int(element.attribute(forName: "colspan")?.stringValue ?? "") ?? 1
                let text = (element.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return [Item(text: text, header: name == "th")]
                    + Array(repeating: Item(text: "", header: name == "th"), count: min(max(span, 1), 200) - 1)
            }
            return items.isEmpty ? nil : items
        }
        guard !rows.isEmpty else { return nil }
        self.rows = rows
        join()
    }

    /// Most tables, such as those from pandas, are valid XML, which is much faster to read than HTML.
    private static func clean(_ html: String) -> XMLNode? {
        guard let start = html.range(of: "<table"), let end = html.range(of: "</table>", range: start.lowerBound..<html.endIndex),
              html.range(of: "<table", range: start.upperBound..<end.lowerBound) == nil,
              let doc = try? XMLDocument(xmlString: String(html[start.lowerBound..<end.upperBound])) else { return nil }
        return doc.rootElement()
    }

    private static func tidied(_ html: String) -> XMLNode? {
        guard let doc = try? XMLDocument(xmlString: html, options: [.documentTidyHTML]) else { return nil }
        return try? doc.nodes(forXPath: "//*[local-name()='table']").first
    }

    /// The table as text: a tab before each item, a row on each line.
    public private(set) var shownText = ""
    public private(set) var headers: [NSRange] = []

    private mutating func join() {
        var text = ""
        var length = 0
        for (index, row) in shownRows.enumerated() {
            if index > 0 { text += "\n"; length += 1 }
            for item in row {
                let shown = item.text.contains { $0.isNewline || $0 == "\t" }
                    ? String(item.text.map { $0.isNewline || $0 == "\t" ? " " : $0 }) : item.text
                let count = shown.utf16.count
                text += "\t" + shown
                if item.header, count > 0 { headers.append(NSRange(location: length + 1, length: count)) }
                length += count + 1
            }
        }
        shownText = text
    }
}

/// Markdown split into blocks. Inline styles are left to AttributedString.
public enum MarkdownBlock: Equatable, Sendable {
    case heading(Int, String)
    case paragraph(String)
    case item(indent: Int, marker: String, text: String)
    case quote(String)
    /// With the language named after the fence, such as `sql`, or nothing.
    case code(String, language: String)
    case table([[String]])
    case rule
    /// Display math, such as `$$x^2$$` on its own lines.
    case math(String)
    /// A picture: `![alt](source)` or an `<img>`. The source is a file beside the notebook, a web address,
    /// `attachment:name` for one kept in the cell, or a `data:` address. `width` is what an `<img>` asked for.
    case image(source: String, alt: String, width: Double?)

    public static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    /// Inline Markdown in pieces, with math apart, so that `$x_1$` is not taken for emphasis.
    public enum Piece: Equatable, Sendable {
        case text(AttributedString)
        case math(String)
    }

    public static func pieces(_ text: String) -> [Piece] {
        MathText.segments(text).map {
            switch $0 {
            case .text(let text): .text(inline(text))
            case .math(let math): .math(math)
            }
        }
    }

    /// What find searches. Math counts as its source.
    public static func plain(_ text: String) -> String {
        pieces(text).map {
            switch $0 {
            case .text(let text): String(text.characters)
            case .math(let math): math
            }
        }.joined()
    }

    /// The text as it is shown, one piece for each Text on the page.
    public var shownTexts: [String] {
        let plain = Self.plain
        switch self {
        case .heading(_, let text), .paragraph(let text), .quote(let text): return [plain(text)]
        case .item(_, _, let text): return [plain(text)]
        case .code(let text, _): return [text]
        case .table(let rows): return rows.joined().map(plain)
        case .rule, .math, .image: return []
        }
    }

    nonisolated(unsafe) private static let linkedImage = #/\[(!\[[^\]]*\]\([^)]*\))\]\([^)]*\)/#
    /// The address may be in angle brackets, which lets it have spaces.
    nonisolated(unsafe) private static let imageMark = #/!\[([^\]]*)\]\(\s*(?:<([^>]*)>|([^)\s]+))(?:\s+"([^"]*)")?\s*\)/#

    /// A paragraph with pictures in it becomes the text before, each picture, and the text after.
    static func splitImages(_ text: String) -> [MarkdownBlock] {
        guard text.contains("![") else { return [.paragraph(text)] }
        let text = text.replacing(linkedImage) { String($0.1) }
        var blocks: [MarkdownBlock] = [], rest = text[...]
        func words(_ part: Substring) {
            let part = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty { blocks.append(.paragraph(part)) }
        }
        while let match = rest.firstMatch(of: imageMark) {
            words(rest[..<match.range.lowerBound])
            // An <img> was rewritten with its width in the title.
            let width = match.4.flatMap { $0.hasPrefix(MarkdownHTML.widthMark) ? Double($0.dropFirst(MarkdownHTML.widthMark.count)) : nil }
            blocks.append(.image(source: String(match.2 ?? match.3 ?? ""), alt: String(match.1), width: width))
            rest = rest[match.range.upperBound...]
        }
        words(rest)
        return blocks
    }

    nonisolated(unsafe) private static let headingLine = #/^(#{1,6})\s+(.*?)\s*#*$/#
    nonisolated(unsafe) private static let itemLine = #/^(\s*)([-*+]|\d+[.)])\s+(.*)$/#

    private final class Parsed {
        let blocks: [MarkdownBlock]
        init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
    }
    nonisolated(unsafe) private static let cache: NSCache<NSString, Parsed> = {
        let cache = NSCache<NSString, Parsed>()
        cache.countLimit = 300
        return cache
    }()

    /// Views ask again whenever they update, mostly for the same text.
    public static func parse(_ source: String) -> [MarkdownBlock] {
        if let known = cache.object(forKey: source as NSString) { return known.blocks }
        let blocks = parseAfresh(source)
        cache.setObject(Parsed(blocks), forKey: source as NSString)
        return blocks
    }

    static func parseAfresh(_ source: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks += splitImages(paragraph.joined(separator: "\n")) }
            paragraph = []
        }
        func row(_ line: String) -> [String] {
            line.trimmingCharacters(in: CharacterSet(charactersIn: "| ")).components(separatedBy: "|")
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
        // Course notebooks mix HTML into their Markdown.
        let lines = MarkdownHTML.simplify(source).components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            i += 1
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush()
                let fence = String(trimmed.prefix(3))
                let language = trimmed.dropFirst(3).split(separator: " ").first.map { $0.lowercased() } ?? ""
                var code: [String] = []
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[i])
                    i += 1
                }
                i += 1
                blocks.append(.code(code.joined(separator: "\n"), language: language))
            } else if trimmed.isEmpty {
                flush()
            } else if "$\\".contains(trimmed.first!), let found = MathText.block(lines[(i - 1)...]) {
                flush()
                blocks.append(.math(found.math))
                i += found.count - 1
            // The first character rules out most expressions, which are slow.
            } else if trimmed.utf8.first == UInt8(ascii: "#"), let match = trimmed.firstMatch(of: Self.headingLine) {
                flush()
                blocks.append(.heading(match.1.count, String(match.2)))
            } else if let first = trimmed.first, "-*_".contains(first),
                      trimmed.allSatisfy({ $0 == first || $0.isWhitespace }), trimmed.filter({ $0 == first }).count >= 3 {
                flush()
                blocks.append(.rule)
            } else if let first = trimmed.first, "-*+".contains(first) || first.isNumber, let match = line.firstMatch(of: Self.itemLine) {
                flush()
                let marker = match.2.first!.isNumber ? String(match.2) : "•"
                blocks.append(.item(indent: match.1.count / 2, marker: marker, text: String(match.3)))
            } else if trimmed.hasPrefix(">") {
                flush()
                var quote = [String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)]
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    quote.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                blocks.append(.quote(quote.joined(separator: "\n")))
            } else if trimmed.contains("|"), i < lines.count, lines[i].contains("-"),
                      lines[i].wholeMatch(of: #/[\s|:\-]+/#) != nil, lines[i].contains("|") {
                flush()
                var rows = [row(trimmed)]
                i += 1
                while i < lines.count, lines[i].contains("|") {
                    rows.append(row(lines[i]))
                    i += 1
                }
                blocks.append(.table(rows))
            } else {
                paragraph.append(trimmed)
            }
        }
        flush()
        return blocks
    }
}
