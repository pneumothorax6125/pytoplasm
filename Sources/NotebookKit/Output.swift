import Foundation
import Observation

/// Turns terminal text into styled text as it arrives. Each piece costs only its own length,
/// however much came before it. Colors and escape sequences may be split between pieces.
public struct TerminalBuffer {
    /// Keep the first `keep` UTF-16 units of the shown text and put `runs` after them.
    public struct Edit {
        public let keep: Int
        public let runs: [TerminalText.Run]
    }

    private struct Glyph {
        var scalar: Unicode.Scalar
        var color: Int?
        var bold: Bool
        var width: Int { scalar.value > 0xFFFF ? 2 : 1 }
    }

    /// UTF-16 units shown so far.
    public private(set) var length = 0
    public private(set) var lineCount = 1

    private var line: [Glyph] = []
    private var lineStart = 0
    private var column = 0
    private var color: Int?
    private var bold = false
    private var escape: [Unicode.Scalar] = []
    /// The last line break is not shown until something follows it.
    private var heldBreak = false

    public init() {}

    public mutating func feed(_ text: String) -> Edit {
        var runs: [TerminalText.Run] = []
        var written = 0
        var keep = length
        var firstLine = true
        // From here on, the current line differs from what is shown.
        let shown = line.count
        var from = shown

        func emit(_ glyph: Glyph) {
            written += glyph.width
            let last = runs.count - 1
            if last >= 0, runs[last].color == glyph.color, runs[last].bold == glyph.bold {
                runs[last].text.unicodeScalars.append(glyph.scalar)
            } else {
                runs.append(.init(text: String(Character(glyph.scalar)), color: glyph.color, bold: glyph.bold))
            }
        }
        func emitLine() {
            if firstLine, from < shown { keep = lineStart + line[..<from].reduce(0) { $0 + $1.width } }
            // Letters that look the same, together.
            var i = from
            while i < line.count {
                let first = line[i]
                scratch.removeAll(keepingCapacity: true)
                while i < line.count, line[i].color == first.color, line[i].bold == first.bold {
                    let scalar = line[i].scalar
                    if scalar.isASCII { scratch.append(UInt8(scalar.value)) } else { scratch.append(contentsOf: UTF8.encode(scalar)!) }
                    written += line[i].width
                    i += 1
                }
                let text = String(decoding: scratch, as: UTF8.self)
                if let last = runs.last, last.color == first.color, last.bold == first.bold {
                    runs[runs.count - 1].text += text
                } else {
                    runs.append(.init(text: text, color: first.color, bold: first.bold))
                }
            }
        }
        var scratch: [UInt8] = []
        func releaseBreak() {
            guard heldBreak else { return }
            heldBreak = false
            emitLine()
            emit(Glyph(scalar: "\n", color: nil, bold: false))
            firstLine = false
            line.removeAll(keepingCapacity: true)
            column = 0
            from = 0
            lineCount += 1
        }

        /// Whole plain lines, taken at once. Returns how many bytes it took.
        func plainLines(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int) -> Int {
            var end = -1, breaks = 0, i = start
            while i < bytes.count {
                let byte = bytes[i]
                if byte == 0x0A { end = i; breaks += 1 }
                else if byte < 0x20, byte != 0x09 { break }
                i += 1
            }
            guard end >= 0 else {
                slowUntil = i
                return 0
            }
            releaseBreak()
            emitLine()
            // Nothing can change a line after its line break, so it is not kept.
            firstLine = false
            line.removeAll(keepingCapacity: true)
            column = 0
            from = 0
            if end > start {
                let block = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<end]), as: UTF8.self)
                written += block.utf16.count
                if let last = runs.last, last.color == nil, !last.bold {
                    runs[runs.count - 1].text += block
                } else {
                    runs.append(.init(text: block, color: nil, bold: false))
                }
            }
            lineCount += breaks - 1
            heldBreak = true
            return end + 1 - start
        }
        /// There is no line break before here to take whole lines up to.
        var slowUntil = 0
        var text = text
        text.withUTF8 { bytes in
        var i = 0
        while i < bytes.count {
            if i >= slowUntil, escape.isEmpty, color == nil, !bold, heldBreak || (line.isEmpty && column == 0) {
                let taken = plainLines(bytes, i)
                if taken > 0 { i += taken; continue }
            }
            let scalar: Unicode.Scalar
            let lead = bytes[i]
            if lead == 0x1B, escape.isEmpty, i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "[") {
                // A short color sequence that is all here.
                var end = i + 2, code = 0
                while end < bytes.count, end < i + 4, (0x30...0x39).contains(bytes[end]) {
                    code = code * 10 + Int(bytes[end] - 0x30)
                    end += 1
                }
                if end < bytes.count, bytes[end] == UInt8(ascii: "m") {
                    style(code)
                    i = end + 1
                    continue
                }
            }
            if lead < 0x80 {
                scalar = Unicode.Scalar(lead)
                i += 1
            } else {
                // A Swift string is always valid UTF-8.
                let count = lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4
                var value = UInt32(lead) & (0xFF >> UInt32(count + 1))
                for next in 1..<count { value = value << 6 | UInt32(bytes[i + next] & 0x3F) }
                scalar = Unicode.Scalar(value) ?? "\u{FFFD}"
                i += count
            }
            if !escape.isEmpty {
                if escape.count == 1, scalar != "[" {
                    escape = []
                } else {
                    escape.append(scalar)
                    guard escape.count > 2, (0x40...0x7E).contains(scalar.value) || escape.count > 64 else { continue }
                    let body = String(String.UnicodeScalarView(escape[2..<(escape.count - 1)]))
                    escape = []
                    if scalar == "m" { style(body) }
                    if scalar == "K" {
                        releaseBreak()
                        // 0 erases to the end of the line, 1 to its start, 2 all of it.
                        if body != "1", column < line.count { line.removeSubrange(column...); from = min(from, column) }
                        if body == "1" || body == "2" {
                            for index in 0..<min(column, line.count) { line[index].scalar = " " }
                            from = 0
                        }
                    }
                    continue
                }
            }
            switch scalar {
            case "\u{1B}": escape = [scalar]
            case "\n":
                releaseBreak()
                heldBreak = true
            case "\r":
                // Before a line break this changes nothing, so it must not cost anything.
                releaseBreak()
                column = 0
            case "\u{8}":
                releaseBreak()
                column = max(0, column - 1)
            default:
                releaseBreak()
                let glyph = Glyph(scalar: scalar, color: color, bold: bold)
                if column < line.count {
                    line[column] = glyph
                    from = min(from, column)
                } else {
                    line.append(glyph)
                }
                column += 1
            }
        }
        }
        emitLine()
        length = keep + written
        if !firstLine { lineStart = length - line.reduce(0) { $0 + $1.width } }
        return Edit(keep: keep, runs: runs)
    }

    private mutating func style(_ body: String) {
        let codes = body.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        var n = 0
        while n < codes.count {
            switch codes[n] {
            case 38, 48:
                // 256-color and RGB sequences. Only the first 16 palette entries are kept.
                let skip = n + 1 < codes.count && codes[n + 1] == 2 ? 4 : 2
                if codes[n] == 38, skip == 2, n + 2 < codes.count, (0..<16).contains(codes[n + 2]) { color = codes[n + 2] }
                n += skip
            default: style(codes[n])
            }
            n += 1
        }
    }

    private mutating func style(_ code: Int) {
        switch code {
        case 0: color = nil; bold = false
        case 1: bold = true
        case 22: bold = false
        case 30...37: color = code - 30
        case 39: color = nil
        case 90...97: color = code - 82
        default: break
        }
    }
}

/// Printed text as a terminal leaves it: text written over is gone, as JupyterLab saves it. Shown, it looks
/// the same as the text that came. Very long output keeps its start and its end, and says how much is left out.
struct KeptText {
    /// How much is kept of the start, and as much again of the end.
    static let limit = (lines: 5_000, characters: 500_000)
    /// How much is kept at each end of a very long line.
    static let lineLimit = 10_000

    /// Whole lines, each with its line break: the start, a line that says how many are left out, then the end.
    private var lines: [JSON] = []
    private var head = 0, headCharacters = 0
    private var left = 0, tailCharacters = 0
    private var hasLongLine = false
    private var line = Line()
    /// UTF-8 bytes that came since the last cut.
    private var since = 0

    /// The line being written. Escape sequences are kept with the letter they come before.
    private struct Line {
        var scalars: [Unicode.Scalar] = []
        var before: [Int: String] = [:]
        /// Those after the last letter written.
        var after = ""
        var column = 0
        /// A sequence that has not all come yet.
        var escape: [Unicode.Scalar] = []
        /// Something came that shows the line break before, even if it shows nothing itself.
        var begun = false

        var isClear: Bool { scalars.isEmpty && column == 0 && after.isEmpty && escape.isEmpty && !begun }
        var isEmpty: Bool { scalars.isEmpty && after.isEmpty }

        /// As `TerminalBuffer` takes it. Returns whether the line ended.
        mutating func take(_ scalar: Unicode.Scalar) -> Bool {
            if !escape.isEmpty {
                if escape.count == 1, scalar != "[" {
                    // Not a sequence: the escape is not shown, and does nothing.
                    escape = []
                } else {
                    escape.append(scalar)
                    guard escape.count > 2, (0x40...0x7E).contains(scalar.value) || escape.count > 64 else { return false }
                    if scalar == "K" {
                        begun = true
                        erase(String(String.UnicodeScalarView(escape[2..<(escape.count - 1)])))
                    } else {
                        after += String(String.UnicodeScalarView(escape))
                    }
                    escape = []
                    return false
                }
            }
            switch scalar {
            case "\u{1B}": escape = [scalar]
            case "\n": return true
            case "\r":
                begun = true
                column = 0
            case "\u{8}":
                begun = true
                column = max(0, column - 1)
            default:
                if !after.isEmpty {
                    before[column, default: ""] += after
                    after = ""
                }
                if column < scalars.count { scalars[column] = scalar } else { scalars.append(scalar) }
                column += 1
            }
            return false
        }

        private mutating func erase(_ body: String) {
            // 0 erases to the end of the line, 1 to its start, 2 all of it. Colors set on the way still count.
            if body != "1", column < scalars.count {
                for index in column..<scalars.count { if let escape = before.removeValue(forKey: index) { after += escape } }
                scalars.removeSubrange(column...)
            }
            if body == "1" || body == "2" {
                for index in 0..<min(column, scalars.count) { scalars[index] = " " }
            }
        }

        /// With `cursor`, also what puts the next letter where it goes.
        func text(cursor: Bool) -> String {
            var text = cursor && begun && scalars.isEmpty ? "\r" : ""
            text.reserveCapacity(scalars.count)
            for (index, scalar) in scalars.enumerated() {
                if let escape = before[index] { text += escape }
                text.unicodeScalars.append(scalar)
            }
            text += after
            if cursor {
                text += String(repeating: "\u{8}", count: scalars.count - column)
                text.unicodeScalars.append(contentsOf: escape)
            }
            return text
        }

        /// Keeps the ends of a very long line, and says how much is left out between.
        mutating func cut() {
            let keep = KeptText.lineLimit
            guard scalars.count > 2 * keep + 64 else { return }
            let middle = keep..<(scalars.count - keep)
            var count = middle.count
            // A line cut before is counted from what was left out then.
            let old = String(String.UnicodeScalarView(scalars[middle]))
            if let earlier = old.firstMatch(of: #/ … (\d+) characters not kept … /#), let number = Int(earlier.1) {
                count += number - earlier.0.unicodeScalars.count
            }
            let marker = Array(" … \(count) characters not kept … ".unicodeScalars)
            var moved: [Int: String] = [:]
            for (index, escape) in before where index < middle.lowerBound || index >= middle.upperBound {
                moved[index < middle.lowerBound ? index : index - middle.count + marker.count] = escape
            }
            before = moved
            scalars.replaceSubrange(middle, with: marker)
            if column >= middle.upperBound {
                column -= middle.count - marker.count
            } else if column > middle.lowerBound {
                column = middle.lowerBound + marker.count
            }
        }
    }

    /// The nbformat lines.
    var json: [JSON] { line.isEmpty ? lines : lines + [.string(line.text(cursor: false))] }

    /// What shows as all of it, and leaves the next text to go where it would have gone.
    var text: String {
        var text = ""
        text.reserveCapacity(headCharacters + tailCharacters + line.scalars.count + 64)
        for line in lines { text += line.string ?? "" }
        return text + line.text(cursor: true)
    }

    /// Returns whether what was kept was cut short, rather than only added to.
    mutating func feed(_ text: String) -> Bool {
        since += text.utf8.count
        var text = text
        text.withUTF8 { bytes in
            var i = 0
            while i < bytes.count {
                if line.isClear {
                    // Whole plain lines, taken at once.
                    var j = i, end = -1
                    while j < bytes.count {
                        let byte = bytes[j]
                        if byte == 0x0A { end = j } else if byte == 0x0D || byte == 0x08 || byte == 0x1B { break }
                        j += 1
                    }
                    if end >= 0 {
                        var start = i
                        for k in i...end where bytes[k] == 0x0A {
                            add(String(decoding: UnsafeBufferPointer(rebasing: bytes[start...k]), as: UTF8.self))
                            start = k + 1
                        }
                        i = end + 1
                        continue
                    }
                }
                let scalar: Unicode.Scalar
                let lead = bytes[i]
                if lead < 0x80 {
                    scalar = Unicode.Scalar(lead)
                    i += 1
                } else {
                    // A Swift string is always valid UTF-8.
                    let count = lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4
                    var value = UInt32(lead) & (0xFF >> UInt32(count + 1))
                    for next in 1..<count { value = value << 6 | UInt32(bytes[i + next] & 0x3F) }
                    scalar = Unicode.Scalar(value) ?? "\u{FFFD}"
                    i += count
                }
                if line.take(scalar) {
                    add(line.text(cursor: false) + "\n")
                    line = Line()
                }
            }
        }
        return cutIfLong()
    }

    private mutating func add(_ text: String) {
        let size = text.utf8.count
        if size > 2 * Self.lineLimit { hasLongLine = true }
        if head == lines.count, head < Self.limit.lines, headCharacters < Self.limit.characters {
            head += 1
            headCharacters += size
        } else {
            tailCharacters += size
        }
        lines.append(.string(text))
    }

    private mutating func cutIfLong() -> Bool {
        let first = head + (left > 0 ? 1 : 0)
        let tail = lines.count - first
        guard tail > Self.limit.lines || tailCharacters > Self.limit.characters || hasLongLine
                || line.scalars.count > 2 * Self.lineLimit + 64 else { return false }
        // A cut costs what is kept, so it waits until about half as much again has come.
        guard since >= (headCharacters + tailCharacters + line.scalars.count) / 2 else { return false }
        since = 0
        if hasLongLine {
            hasLongLine = false
            for index in lines.indices where index != head || left == 0 {
                guard let text = lines[index].string, text.utf8.count > 2 * Self.lineLimit else { continue }
                var long = Line()
                for scalar in text.unicodeScalars.dropLast() { _ = long.take(scalar) }
                long.cut()
                let new = long.text(cursor: false) + "\n"
                if index < head { headCharacters += new.utf8.count - text.utf8.count } else { tailCharacters += new.utf8.count - text.utf8.count }
                lines[index] = .string(new)
            }
        }
        line.cut()
        var drop = 0, dropped = 0
        while drop < tail - 1, tail - drop > Self.limit.lines || tailCharacters - dropped > Self.limit.characters {
            dropped += lines[first + drop].string?.utf8.count ?? 0
            drop += 1
        }
        if drop > 0 {
            lines.removeSubrange(first..<(first + drop))
            tailCharacters -= dropped
            left += drop
            let marker = JSON.string("… \(left) \(left == 1 ? "line" : "lines") not kept …\n")
            if first > head { lines[head] = marker } else { lines.insert(marker, at: head) }
        }
        return true
    }
}

/// Printed output. It grows without its earlier text being touched, and without updating any SwiftUI view:
/// the view that shows it listens here instead.
@MainActor
public final class StreamText {
    /// Where a reader is. Each reader keeps its own.
    public struct Place {
        fileprivate var cuts = -1, count = 0
        public init() {}
        fileprivate init(cuts: Int, count: Int) { (self.cuts, self.count) = (cuts, count) }
    }

    /// Pieces since the last cut that a reader may not have had yet.
    private(set) var chunks: [String] = []
    /// Pieces since the last cut that every reader that listens has had.
    private var forgotten = 0
    /// Times what is kept was cut short. A reader from before starts again.
    private var cuts = 0
    private var kept = KeptText()
    /// Whether it grew since the notebook was opened.
    public private(set) var live = false
    let name: JSON?
    private var raw: JSON
    private var listeners: [ObjectIdentifier: () -> Void] = [:]
    private var places: [ObjectIdentifier: Place] = [:]

    init(_ raw: JSON) {
        self.raw = raw
        name = raw["name"]
    }

    func append(_ text: String) {
        guard !text.isEmpty else { return }
        var cut = false
        if !live {
            live = true
            cut = kept.feed(raw["text"]?.text ?? "")
            raw["text"] = nil
        }
        if kept.feed(text) || cut {
            cuts += 1
            chunks = []
            forgotten = 0
        } else {
            chunks.append(text)
            forget()
        }
        listeners.values.forEach { $0() }
    }

    /// The nbformat output. A stream from a file is written back unchanged until it grows.
    var json: JSON {
        guard live else { return raw }
        var json = raw
        json["text"] = .array(kept.json)
        return json
    }

    /// All of it, as it came or as a terminal leaves it.
    public var text: String { live ? kept.text : raw["text"]?.text ?? "" }

    /// What a reader has not had yet. When `fresh`, it is all of it, and what the reader had before goes.
    public func unread(_ place: inout Place, by reader: AnyObject) -> (text: String, fresh: Bool)? {
        let end = forgotten + chunks.count
        let had = place
        place = Place(cuts: cuts, count: end)
        places[ObjectIdentifier(reader)] = place
        defer { forget() }
        guard had.cuts == cuts, had.count >= forgotten else { return (text, true) }
        return had.count < end ? (chunks[(had.count - forgotten)...].joined(), false) : nil
    }

    /// Pieces every reader that listens has had are not kept twice.
    private func forget() {
        let had = listeners.keys.map { places[$0].map { $0.cuts == cuts ? $0.count : .max } ?? .max }.min() ?? .max
        let count = min(had, forgotten + chunks.count) - forgotten
        guard count > 0 else { return }
        chunks.removeFirst(count)
        forgotten += count
    }

    private var buffer = TerminalBuffer()
    private var shown = Place()
    private let shownSoFar = NSMutableString()

    /// The text as it is shown. Each call costs only what was added since the last, unless it was cut short.
    var shownText: NSString {
        if let (text, fresh) = unread(&shown, by: self) {
            if fresh {
                buffer = TerminalBuffer()
                shownSoFar.setString("")
            }
            let edit = buffer.feed(text)
            shownSoFar.replaceCharacters(in: NSRange(location: edit.keep, length: shownSoFar.length - edit.keep),
                                         with: edit.runs.map(\.text).joined())
        }
        return shownSoFar
    }

    public func listen(_ owner: AnyObject, _ action: @escaping () -> Void) { listeners[ObjectIdentifier(owner)] = action }

    public func stopListening(_ owner: AnyObject) {
        listeners[ObjectIdentifier(owner)] = nil
        places[ObjectIdentifier(owner)] = nil
    }
}

/// One output of a cell.
@MainActor @Observable
public final class CellOutput: Identifiable {
    public nonisolated let id = UUID()
    /// Set for printed output.
    public let stream: StreamText?
    private var value: JSON

    public var json: JSON { stream?.json ?? value }

    /// Printed to stderr. Unlike `json`, this is cheap for long output.
    public var isError: Bool { (stream?.name ?? value["name"])?.string == "stderr" }

    /// Whether it was read from the notebook's file, and not made by code that ran here.
    public let saved: Bool

    init(_ json: JSON, saved: Bool = false) {
        stream = json["output_type"]?.string == "stream" ? StreamText(json) : nil
        value = stream == nil ? json : .null
        self.saved = saved
    }

    /// Whether it is HTML that would do something by itself: a script, a frame, or code on an event.
    public var hasScript: Bool {
        guard case .html(let html) = shown else { return false }
        if let cachedScript { return cachedScript }
        scriptChecks += 1
        let found = Self.hasScript(html)
        cachedScript = found
        return found
    }

    @ObservationIgnored private var cachedScript: Bool?

    /// How often the HTML was looked through, for tests.
    @ObservationIgnored private(set) var scriptChecks = 0

    nonisolated(unsafe) private static let active = #/<\s*(script|iframe|object|embed)\b|\son[a-z]+\s*=|javascript:/#.ignoresCase()

    static func hasScript(_ html: String) -> Bool { html.firstMatch(of: active) != nil }

    /// What the page shows for it.
    public enum Shown {
        case stream(StreamText)
        case text(String, isError: Bool)
        /// `width` is the size the kernel wants it shown at, such as half the pixels for a Retina plot.
        case image(base64: String, width: Double?)
        case svg(String)
        case table(HTMLTable)
        /// A page of its own: anything in HTML that is not a plain table, and scripts.
        case html(String)
        case markdown(String)
        /// LaTeX, such as SymPy's, without the `$` around it.
        case latex(String)
        /// An ipywidgets view, and the text shown when its model is gone, as after reopening.
        case widget(model: String, text: String)
        case unsupported
    }

    @ObservationIgnored private var cachedShown: Shown?

    public var shown: Shown {
        let value = value // Also on a cache hit, so that views still update.
        if let cachedShown { return cachedShown }
        let shown = Self.shown(stream, value)
        cachedShown = shown
        return shown
    }

    private static func shown(_ stream: StreamText?, _ value: JSON) -> Shown {
        if let stream { return .stream(stream) }
        if value["output_type"]?.string == "error" {
            return .text(value["traceback"]?.array?.compactMap(\.string).joined(separator: "\n")
                ?? "\(value["ename"]?.string ?? ""): \(value["evalue"]?.string ?? "")", isError: true)
        }
        let data = value["data"]
        if let model = data?[WidgetStore.mimeType]?["model_id"]?.string {
            return .widget(model: model, text: data?["text/plain"]?.text ?? "")
        }
        for type in ["image/png", "image/jpeg", "image/gif"] {
            if let image = data?[type]?.text { return .image(base64: image, width: value["metadata"]?[type]?["width"]?.double) }
        }
        if let svg = data?["image/svg+xml"]?.text { return .svg(svg) }
        if let html = data?["text/html"]?.text {
            if let table = HTMLTable(html) { return .table(table) }
            return .html(html)
        }
        if let script = data?["application/javascript"]?.text { return .html("<script>\(script)</script>") }
        if let markdown = data?["text/markdown"]?.text { return .markdown(markdown) }
        if let latex = data?["text/latex"]?.text, let math = MathText.display(latex) { return .latex(math) }
        // As `IPython.display.JSON` gives it: shown laid out, to be read.
        if let json = data?["application/json"] { return .text(String(decoding: json.serialized(indent: true), as: UTF8.self), isError: false) }
        if let text = (data?["text/plain"] ?? data?["text/latex"])?.text { return .text(text, isError: false) }
        return .unsupported
    }

    func replace(data: JSON?, metadata: JSON?) {
        cachedShown = nil
        cachedScript = nil
        value["data"] = data
        value["metadata"] = metadata
    }
}
