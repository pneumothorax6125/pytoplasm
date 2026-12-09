import Foundation

/// The HTML that notebooks mix into Markdown, rewritten as Markdown: pictures, links, bold, line breaks,
/// and the tags that only arrange things, which are dropped. Not a browser: tables in HTML stay as they are written.
public enum MarkdownHTML {
    /// Before the width of an `<img>`, in the title of the picture it becomes.
    static let widthMark = "pytoplasm-width="

    nonisolated(unsafe) private static let comment = #/<!--.*?-->/#.dotMatchesNewlines()
    nonisolated(unsafe) private static let tag = #/<(/?)([A-Za-z][A-Za-z0-9]*)((?:\s+[^<>]*)?)\s*/?>/#
    nonisolated(unsafe) private static let anchor = #/<a\s[^<>]*?href\s*=\s*["']([^"']*)["'][^<>]*>(.*?)</a\s*>/#.ignoresCase().dotMatchesNewlines()

    /// Tags that only arrange or style, and say nothing Markdown has a word for.
    private static let dropped: Set<String> = ["span", "font", "u", "sub", "sup", "small", "big", "mark", "kbd", "ins", "del", "s", "a"]
    /// Tags that start a new line.
    private static let breaking: Set<String> = ["p", "div", "center", "ul", "ol", "details", "section", "article", "figure",
                                                "figcaption", "blockquote", "header", "footer", "nav"]

    private static func attribute(_ name: String, in attributes: Substring) -> String? {
        guard let expression = try? Regex("\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'>]+))").ignoresCase(),
              let match = attributes.firstMatch(of: expression) else { return nil }
        return (1...3).compactMap { match.output[$0].substring.map(String.init) }.first
    }

    public static func simplify(_ source: String) -> String {
        guard source.contains("<") else { return source }
        // Code keeps its angle brackets.
        var out: [String] = [], text: [String] = [], fence: String?
        func flush() {
            if !text.isEmpty { out.append(rewrite(text.joined(separator: "\n"))) }
            text = []
        }
        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                out.append(line)
                if trimmed.hasPrefix(open) { fence = nil }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush()
                fence = String(trimmed.prefix(3))
                out.append(line)
            } else {
                text.append(line)
            }
        }
        flush()
        return out.joined(separator: "\n")
    }

    private static func rewrite(_ source: String) -> String {
        guard source.contains("<") else { return source }
        var text = source.replacing(comment, with: "")
        text = text.replacing(anchor) { match in
            let words = String(match.2).trimmingCharacters(in: .whitespacesAndNewlines)
            // A picture that is a link stays a picture.
            return words.contains("<") || words.isEmpty ? String(match.2) : "[\(words)](\(match.1))"
        }
        text = text.replacing(tag) { match -> String in
            let closing = !match.1.isEmpty, name = match.2.lowercased(), attributes = match.3
            switch name {
            case "br": return "\n"
            case "hr": return "\n\n---\n\n"
            case "img":
                guard let source = attribute("src", in: attributes) else { return "" }
                let alt = (attribute("alt", in: attributes) ?? "").replacing("]", with: "")
                let width = (attribute("width", in: attributes) ?? styleWidth(attributes)).flatMap { Double($0.replacing("px", with: "")) }
                return "\n\n![\(alt)](<\(source)>" + (width.map { " \"\(widthMark)\($0)\"" } ?? "") + ")\n\n"
            case "b", "strong": return "**"
            case "i", "em": return "*"
            case "code", "tt": return "`"
            case "h1", "h2", "h3", "h4", "h5", "h6":
                return closing ? "\n\n" : "\n\n" + String(repeating: "#", count: Int(name.dropFirst())!) + " "
            case "li": return closing ? "" : "\n- "
            case "summary": return closing ? "**\n\n" : "\n\n**"
            case _ where breaking.contains(name): return "\n\n"
            case _ where dropped.contains(name): return ""
            // Not HTML this knows, such as `List<int>` or a table. Left as written.
            default: return String(match.0)
            }
        }
        for (entity, character) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text
    }

    /// `style="width: 300px"`.
    private static func styleWidth(_ attributes: Substring) -> String? {
        guard let style = attribute("style", in: attributes), let match = style.firstMatch(of: #/(?:^|;)\s*width\s*:\s*(\d+(?:\.\d+)?)px/#) else { return nil }
        return String(match.1)
    }
}

/// Which links in a cell's output the Mac is asked to open. The HTML comes with the notebook, which may be
/// someone else's, so a link there must not open a file, run an app's own address, or start a script.
public enum OutputLinks {
    public static func opens(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https", "mailto"].contains(scheme)
    }
}

/// Where the pictures of a Markdown cell come from.
public struct MarkdownImages: Equatable, Sendable {
    /// The notebook's folder, for a file named beside it.
    public let folder: URL?
    /// The cell's attachments, as the notebook keeps them: for each name, the picture in base64 by its type.
    public let attachments: JSON?

    public init(folder: URL?, attachments: JSON?) {
        self.folder = folder
        self.attachments = attachments
    }

    public enum Found: Equatable, Sendable {
        case data(Data)
        case file(URL)
        case web(URL)
        case missing
    }

    public func find(_ source: String) -> Found {
        let source = source.trimmingCharacters(in: .whitespaces)
        if source.hasPrefix("attachment:") {
            let name = String(source.dropFirst("attachment:".count))
            let kinds = attachments?[name] ?? attachments?[name.removingPercentEncoding ?? name]
            guard let text = kinds?.members?.first?.value.text, let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else { return .missing }
            return .data(data)
        }
        if source.hasPrefix("data:") {
            guard let comma = source.firstIndex(of: ","), source[..<comma].hasSuffix(";base64"),
                  let data = Data(base64Encoded: String(source[source.index(after: comma)...]), options: .ignoreUnknownCharacters) else { return .missing }
            return .data(data)
        }
        if let url = URL(string: source), let scheme = url.scheme?.lowercased() {
            if scheme == "http" || scheme == "https" { return .web(url) }
            if scheme == "file" { return .file(url) }
            if scheme.count > 1 { return .missing }
        }
        let path = source.removingPercentEncoding ?? source
        if path.hasPrefix("/") { return .file(URL(fileURLWithPath: path)) }
        guard let folder else { return .missing }
        return .file(folder.appendingPathComponent(path).standardizedFileURL)
    }
}
