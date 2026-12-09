import Foundation

/// Finds LaTeX math in Markdown and in outputs, as Jupyter does with MathJax.
public enum MathText {
    public enum Segment: Equatable, Sendable {
        case text(String)
        case math(String)
    }

    /// The math of a `text/latex` output, such as SymPy's `$\displaystyle x^{2}$`.
    /// Nil for LaTeX that is not math, which is shown as text.
    public static func display(_ latex: String) -> String? {
        let text = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("$$", "$$"), ("\\[", "\\]"), ("$", "$"), ("\\(", "\\)")] {
            if text.count > open.count + close.count, text.hasPrefix(open), text.hasSuffix(close) {
                let inner = text.dropFirst(open.count).dropLast(close.count).trimmingCharacters(in: .whitespacesAndNewlines)
                return inner.isEmpty ? nil : inner
            }
        }
        if text.hasPrefix("\\begin{"), text.hasSuffix("}") { return text }
        return nil
    }

    /// MathJax commands that SwiftMath does not know, as ones it does that look the same or nearly.
    private static let renamed: [(String, String)] = [
        ("dfrac", "frac"), ("tfrac", "frac"), ("dbinom", "binom"), ("tbinom", "binom"),
        ("dots", "ldots"), ("dotsc", "ldots"), ("dotso", "ldots"), ("dotsb", "cdots"), ("dotsm", "cdots"), ("dotsi", "cdots"),
        ("operatorname*", "mathrm"), ("operatorname", "mathrm"), ("boldsymbol", "bm"),
        ("lVert", "|"), ("rVert", "|"), ("lvert", "|"), ("rvert", "|"),
        ("implies", "Longrightarrow"), ("impliedby", "Longleftarrow"),
    ]

    /// The math as SwiftMath, which draws it, can read it.
    public static func forDrawing(_ latex: String) -> String {
        guard latex.contains("\\") else { return latex }
        var out = latex
        for (name, plain) in renamed where out.contains("\\" + name) {
            // Only the whole command: `\dots` but not `\dotsc`.
            let pattern = "\\\\" + NSRegularExpression.escapedPattern(for: name) + (name.last!.isLetter ? "(?![a-zA-Z*])" : "")
            out = out.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: "\\" + plain), options: .regularExpression)
        }
        return twoColumnCases(out)
    }

    /// SwiftMath reads `cases` only with two columns. A system of equations has one, so its first row gets
    /// an empty second.
    private static func twoColumnCases(_ latex: String) -> String {
        let open = "\\begin{cases}", close = "\\end{cases}"
        var out = "", rest = Substring(latex)
        while let start = rest.range(of: open), let end = rest[start.upperBound...].range(of: close) {
            let body = rest[start.upperBound..<end.lowerBound]
            out += rest[..<start.upperBound]
            if body.contains("&") || body.contains("\\begin{") {
                out += body
            } else if let row = body.range(of: "\\\\") {
                out += body[..<row.lowerBound] + "& " + body[row.lowerBound...]
            } else {
                out += body + "& "
            }
            out += close
            rest = rest[end.upperBound...]
        }
        return out + rest
    }

    /// Splits a line of Markdown into text and inline math. `\$` is a dollar sign, and math is never
    /// looked for inside code spans. A `$` that opens is not followed by a space, and one that closes is not
    /// after one, so prices such as $5 and $10 stay text.
    public static func segments(_ source: String) -> [Segment] {
        guard source.contains("$") || source.contains("\\(") else { return [.text(source)] }
        let chars = Array(source)
        var out: [Segment] = []
        var text = ""
        var i = 0
        func flush() {
            if !text.isEmpty { out.append(.text(text)) }
            text = ""
        }
        /// The index of `close` from `start` on, outside of escapes.
        func find(_ close: [Character], from start: Int) -> Int? {
            var j = start
            while j + close.count <= chars.count {
                if chars[j] == "\\", close != ["\\", ")"] { j += 2; continue }
                if Array(chars[j..<(j + close.count)]) == close { return j }
                j += 1
            }
            return nil
        }
        while i < chars.count {
            let c = chars[i]
            if c == "`" {
                // A code span runs to the next run of as many backticks.
                var ticks = 0
                while i + ticks < chars.count, chars[i + ticks] == "`" { ticks += 1 }
                let fence = [Character](repeating: "`", count: ticks)
                var j = i + ticks, end: Int?
                while j + ticks <= chars.count {
                    if Array(chars[j..<(j + ticks)]) == fence { end = j; break }
                    j += 1
                }
                let stop = end.map { $0 + ticks } ?? (i + ticks)
                text += String(chars[i..<stop])
                i = stop
                continue
            }
            if c == "\\", i + 1 < chars.count {
                if chars[i + 1] == "$" {
                    // Kept as written: Markdown itself turns `\$` into `$`.
                    text += "\\$"
                    i += 2
                    continue
                }
                if chars[i + 1] == "(", let end = find(["\\", ")"], from: i + 2), end > i + 2 {
                    flush()
                    out.append(.math(String(chars[(i + 2)..<end]).trimmingCharacters(in: .whitespaces)))
                    i = end + 2
                    continue
                }
                text.append(c)
                text.append(chars[i + 1])
                i += 2
                continue
            }
            if c == "$" {
                let double = i + 1 < chars.count && chars[i + 1] == "$"
                let open = double ? 2 : 1
                let start = i + open
                if start < chars.count, double || !chars[start].isWhitespace,
                   let end = find(double ? ["$", "$"] : ["$"], from: start), end > start,
                   double || !chars[end - 1].isWhitespace,
                   // `$5 and $10`: a closing `$` right before a digit is a price.
                   double || end + 1 >= chars.count || !chars[end + 1].isNumber {
                    flush()
                    out.append(.math(String(chars[start..<end]).trimmingCharacters(in: .whitespaces)))
                    i = end + open
                    continue
                }
            }
            text.append(c)
            i += 1
        }
        flush()
        return out
    }

    /// Whether these lines, from the first, are a block of display math, and where it ends.
    /// Returns the math and the number of lines it takes.
    static func block(_ lines: ArraySlice<String>) -> (math: String, count: Int)? {
        guard let first = lines.first?.trimmingCharacters(in: .whitespaces) else { return nil }
        let pairs: [(String, String)] = [("$$", "$$"), ("\\[", "\\]")]
        for (open, close) in pairs where first.hasPrefix(open) {
            let rest = String(first.dropFirst(open.count))
            // All on one line.
            if let end = rest.range(of: close) {
                guard rest[end.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                let math = rest[..<end.lowerBound].trimmingCharacters(in: .whitespaces)
                return math.isEmpty ? nil : (math, 1)
            }
            var body = rest.isEmpty ? [] : [rest]
            var index = lines.startIndex + 1
            while index < lines.endIndex {
                let line = lines[index].trimmingCharacters(in: .whitespaces)
                if let end = line.range(of: close) {
                    guard line[end.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                    let before = line[..<end.lowerBound]
                    if !before.isEmpty { body.append(String(before)) }
                    let math = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    return math.isEmpty ? nil : (math, index - lines.startIndex + 1)
                }
                // Math has no empty lines. Without a close, this is not math.
                if line.isEmpty { return nil }
                body.append(line)
                index += 1
            }
            return nil
        }
        if first.hasPrefix("\\begin{"), let name = first.firstMatch(of: #/^\\begin\{([a-zA-Z*]+)\}/#)?.1 {
            let end = "\\end{\(name)}"
            var index = lines.startIndex
            var body: [String] = []
            while index < lines.endIndex {
                let line = lines[index].trimmingCharacters(in: .whitespaces)
                body.append(line)
                if line.contains(end) { return (body.joined(separator: "\n"), index - lines.startIndex + 1) }
                if line.isEmpty { return nil }
                index += 1
            }
        }
        return nil
    }
}
