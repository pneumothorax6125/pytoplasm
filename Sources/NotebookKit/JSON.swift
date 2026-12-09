import Foundation

public struct KitError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// JSON that keeps key order and number spelling, so a notebook can be written back unchanged.
public enum JSON: Equatable, Sendable {
    public struct Member: Equatable, Sendable {
        public var key: String
        public var value: JSON
    }

    case null
    case bool(Bool)
    case number(String)
    case string(String)
    case array([JSON])
    case object([Member])

    // MARK: Access

    public static func int(_ value: Int) -> JSON { .number(String(value)) }

    /// Keys are sorted, as Jupyter writes them.
    public static func dict(_ values: [String: JSON]) -> JSON {
        .object(values.sorted { $0.key < $1.key }.map { Member(key: $0.key, value: $0.value) })
    }

    public subscript(key: String) -> JSON? {
        get {
            guard case .object(let members) = self else { return nil }
            return members.first { $0.key == key }?.value
        }
        set {
            guard case .object(var members) = self else { return }
            if let index = members.firstIndex(where: { $0.key == key }) {
                if let newValue { members[index].value = newValue } else { members.remove(at: index) }
            } else if let newValue {
                let index = members.firstIndex { $0.key > key } ?? members.count
                members.insert(Member(key: key, value: newValue), at: index)
            }
            self = .object(members)
        }
    }

    public var string: String? { if case .string(let s) = self { s } else { nil } }
    public var int: Int? { if case .number(let n) = self { Int(n) } else { nil } }
    public var double: Double? { if case .number(let n) = self { Double(n) } else { nil } }
    public var bool: Bool? { if case .bool(let b) = self { b } else { nil } }
    public var array: [JSON]? { if case .array(let a) = self { a } else { nil } }
    public var members: [Member]? { if case .object(let m) = self { m } else { nil } }

    /// Notebook text is either one string or a list of lines.
    public var text: String? { string ?? array.map { $0.compactMap(\.string).joined() } }

    /// Splits text into lines the way Jupyter stores it.
    public static func lines(_ text: String) -> JSON {
        var result: [JSON] = []
        var text = text
        text.withUTF8 { bytes in
            var start = 0
            func take(_ end: Int) {
                result.append(.string(String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<end]), as: UTF8.self)))
                start = end
            }
            for i in 0..<bytes.count where bytes[i] == 0x0A { take(i + 1) }
            if start < bytes.count { take(bytes.count) }
        }
        return .array(result)
    }

    // MARK: Parsing

    public static func parse(_ data: Data) throws -> JSON {
        // Every read below is checked against the count.
        try data.withUnsafeBytes { raw in
            var parser = Parser(bytes: raw.bindMemory(to: UInt8.self))
            let value = try parser.value()
            parser.space()
            guard parser.i == parser.bytes.count else { throw KitError("Unexpected text after the JSON.") }
            return value
        }
    }

    private struct Parser {
        let bytes: UnsafeBufferPointer<UInt8>
        var i = 0

        mutating func space() {
            while i < bytes.count {
                let byte = bytes[i]
                guard byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 else { return }
                i += 1
            }
        }

        func fail() -> KitError { KitError("The JSON is not valid at byte \(i).") }

        mutating func literal(_ word: String, _ value: JSON) throws -> JSON {
            guard bytes[i...].starts(with: word.utf8) else { throw fail() }
            i += word.utf8.count
            return value
        }

        mutating func value() throws -> JSON {
            space()
            guard i < bytes.count else { throw fail() }
            switch bytes[i] {
            case UInt8(ascii: "{"): return try object()
            case UInt8(ascii: "["): return try array()
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): return try literal("true", .bool(true))
            case UInt8(ascii: "f"): return try literal("false", .bool(false))
            case UInt8(ascii: "n"): return try literal("null", .null)
            default:
                let start = i
                var digits = true
                number: while i < bytes.count {
                    switch bytes[i] {
                    case 0x30...0x39: break
                    case UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "e"), UInt8(ascii: "E"): digits = false
                    default: break number
                    }
                    i += 1
                }
                let text = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<i]), as: UTF8.self)
                if digits, i > start { return .number(text) }
                guard Double(text) != nil else { throw fail() }
                return .number(text)
            }
        }

        mutating func object() throws -> JSON {
            i += 1
            var members: [Member] = []
            space()
            if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object(members) }
            while true {
                space()
                guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw fail() }
                let key = try string()
                space()
                guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw fail() }
                i += 1
                members.append(Member(key: key, value: try value()))
                space()
                guard i < bytes.count else { throw fail() }
                i += 1
                if bytes[i - 1] == UInt8(ascii: "}") { return .object(members) }
                guard bytes[i - 1] == UInt8(ascii: ",") else { throw fail() }
            }
        }

        mutating func array() throws -> JSON {
            i += 1
            var items: [JSON] = []
            space()
            if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
            while true {
                items.append(try value())
                space()
                guard i < bytes.count else { throw fail() }
                i += 1
                if bytes[i - 1] == UInt8(ascii: "]") { return .array(items) }
                guard bytes[i - 1] == UInt8(ascii: ",") else { throw fail() }
            }
        }

        mutating func hex() throws -> UInt32 {
            guard i + 4 <= bytes.count,
                  let value = UInt32(String(decoding: bytes[i..<i + 4], as: UTF8.self), radix: 16) else { throw fail() }
            i += 4
            return value
        }

        /// A string whose only escapes are of one letter, as in most code and output.
        /// Nil, without moving, for anything else.
        mutating func simple(_ start: Int) -> String? {
            var end = start
            var all: UInt8 = 0
            while true {
                guard end < bytes.count else { return nil }
                let byte = bytes[end]
                if byte == UInt8(ascii: "\"") { break }
                all |= byte
                if byte == UInt8(ascii: "\\") {
                    guard end + 1 < bytes.count else { return nil }
                    switch bytes[end + 1] {
                    case UInt8(ascii: "n"), UInt8(ascii: "r"), UInt8(ascii: "t"), UInt8(ascii: "b"), UInt8(ascii: "f"),
                         UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): end += 2
                    default: return nil
                    }
                } else {
                    end += 1
                }
            }
            let source = bytes
            let text = String(unsafeUninitializedCapacity: end - start) { out in
                var from = start, to = 0
                while from < end {
                    var byte = source[from]
                    from += 1
                    if byte == UInt8(ascii: "\\") {
                        switch source[from] {
                        case UInt8(ascii: "n"): byte = 0x0A
                        case UInt8(ascii: "r"): byte = 0x0D
                        case UInt8(ascii: "t"): byte = 0x09
                        case UInt8(ascii: "b"): byte = 0x08
                        case UInt8(ascii: "f"): byte = 0x0C
                        default: byte = source[from]
                        }
                        from += 1
                    }
                    out[to] = byte
                    to += 1
                }
                return to
            }
            // Bytes that Swift replaced must be refused, which the careful way below does.
            if all >= 0x80 {
                let replaced = text.utf8.withContiguousStorageIfAvailable { out in
                    out.count > 2 && (2..<out.count).contains { out[$0] == 0xBD && out[$0 - 1] == 0xBF && out[$0 - 2] == 0xEF }
                }
                if replaced != false { return nil }
            }
            i = end + 1
            return text
        }

        mutating func string() throws -> String {
            i += 1
            // Most strings have no escapes and are taken whole.
            let start = i
            while i < bytes.count, bytes[i] != UInt8(ascii: "\""), bytes[i] != UInt8(ascii: "\\") { i += 1 }
            guard i < bytes.count else { throw fail() }
            let plain = UnsafeBufferPointer(rebasing: bytes[start..<i])
            if bytes[i] == UInt8(ascii: "\"") {
                i += 1
                guard let text = String(validating: plain, as: UTF8.self) else { throw fail() }
                return text
            }
            if let text = simple(start) { return text }
            var out = [UInt8](plain)
            while i < bytes.count {
                let byte = bytes[i]
                i += 1
                if byte == UInt8(ascii: "\"") {
                    // Refuse bytes that Swift would silently replace.
                    guard let text = String(validating: out, as: UTF8.self) else { throw fail() }
                    return text
                }
                guard byte == UInt8(ascii: "\\") else { out.append(byte); continue }
                guard i < bytes.count else { break }
                let escape = bytes[i]
                i += 1
                switch escape {
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(escape)
                case UInt8(ascii: "u"):
                    var code = try hex()
                    if (0xD800..<0xDC00).contains(code), i + 1 < bytes.count,
                       bytes[i] == UInt8(ascii: "\\"), bytes[i + 1] == UInt8(ascii: "u") {
                        i += 2
                        let low = try hex()
                        guard (0xDC00..<0xE000).contains(low) else { throw fail() }
                        code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                    }
                    guard let scalar = Unicode.Scalar(code) else { throw fail() }
                    out.append(contentsOf: Array(String(Character(scalar)).utf8))
                default: throw fail()
                }
            }
            throw fail()
        }
    }

    // MARK: Writing

    /// Matches Python's `json.dumps(indent=1, ensure_ascii=False)`, which is what Jupyter uses.
    public func serialized(indent: Bool = true) -> Data {
        var out: [UInt8] = []
        write(to: &out, indent: indent, depth: 0)
        return Data(out)
    }

    private func write(to out: inout [UInt8], indent: Bool, depth: Int) {
        func newline(_ depth: Int) {
            guard indent else { return }
            out.append(0x0A)
            out.append(contentsOf: repeatElement(0x20, count: depth))
        }
        switch self {
        case .null: out.append(contentsOf: "null".utf8)
        case .bool(let b): out.append(contentsOf: (b ? "true" : "false").utf8)
        case .number(let n): out.append(contentsOf: n.utf8)
        case .string(let s): Self.quote(s, to: &out)
        case .array(let items):
            out.append(UInt8(ascii: "["))
            for (n, item) in items.enumerated() {
                if n > 0 { out.append(UInt8(ascii: ",")) }
                newline(depth + 1)
                item.write(to: &out, indent: indent, depth: depth + 1)
            }
            if !items.isEmpty { newline(depth) }
            out.append(UInt8(ascii: "]"))
        case .object(let members):
            out.append(UInt8(ascii: "{"))
            for (n, member) in members.enumerated() {
                if n > 0 { out.append(UInt8(ascii: ",")) }
                newline(depth + 1)
                Self.quote(member.key, to: &out)
                out.append(contentsOf: ": ".utf8)
                member.value.write(to: &out, indent: indent, depth: depth + 1)
            }
            if !members.isEmpty { newline(depth) }
            out.append(UInt8(ascii: "}"))
        }
    }

    private static func quote(_ string: String, to out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        var string = string
        string.withUTF8 { bytes in
            // Everything between two escapes is copied at once.
            var start = 0
            for i in 0..<bytes.count {
                let byte = bytes[i]
                guard byte < 0x20 || byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "\\") else { continue }
                if start < i { out.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[start..<i])) }
                start = i + 1
                out.append(UInt8(ascii: "\\"))
                switch byte {
                case 0x0A: out.append(UInt8(ascii: "n"))
                case 0x0D: out.append(UInt8(ascii: "r"))
                case 0x09: out.append(UInt8(ascii: "t"))
                case 0x08: out.append(UInt8(ascii: "b"))
                case 0x0C: out.append(UInt8(ascii: "f"))
                case 0..<0x20: out.append(contentsOf: String(format: "u%04x", byte).utf8)
                default: out.append(byte)
                }
            }
            if start < bytes.count { out.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[start...])) }
        }
        out.append(UInt8(ascii: "\""))
    }
}
