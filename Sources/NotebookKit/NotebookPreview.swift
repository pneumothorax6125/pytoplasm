import Foundation

/// The start of a notebook, read from its file without opening it: for a card in a folder's gallery.
public struct NotebookPreview: Equatable, Sendable {
    public enum Block: Equatable, Sendable {
        case heading(String), text(String), code(String), image(Data)
    }

    public static let maxBlocks = 6, maxCodeLines = 8, maxTextLength = 220

    public let blocks: [Block]

    public init(blocks: [Block]) { self.blocks = blocks }

    /// Nil when the file cannot be read as a notebook.
    public static func read(_ url: URL) -> NotebookPreview? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), let json = try? JSON.parse(data) else { return nil }
        return make(json)
    }

    public static func make(_ notebook: JSON) -> NotebookPreview {
        var blocks: [Block] = [], hasImage = false
        cells: for cell in notebook["cells"]?.array ?? [] {
            let source = (cell["source"]?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var found: [Block] = []
            switch cell["cell_type"]?.string {
            case "markdown": found = markdown(source)
            case "code":
                if !source.isEmpty { found.append(.code(source.split(separator: "\n", omittingEmptySubsequences: false).prefix(maxCodeLines).joined(separator: "\n"))) }
                // One picture is enough to tell notebooks apart.
                if !hasImage, let image = firstImage(cell["outputs"]?.array ?? []) {
                    found.append(.image(image))
                    hasImage = true
                }
            default: break
            }
            for block in found {
                blocks.append(block)
                if blocks.count >= maxBlocks { break cells }
            }
        }
        return NotebookPreview(blocks: blocks)
    }

    /// Headings on their own, the rest as one paragraph without the marks.
    private static func markdown(_ source: String) -> [Block] {
        var blocks: [Block] = [], paragraph: [String] = []
        func flush() {
            let text = paragraph.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { blocks.append(.text(text.count > maxTextLength ? String(text.prefix(maxTextLength)) + "…" : text)) }
            paragraph = []
        }
        for line in source.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                flush()
                let heading = plain(String(trimmed.drop { $0 == "#" }))
                if !heading.isEmpty { blocks.append(.heading(heading)) }
            } else if !trimmed.isEmpty {
                paragraph.append(plain(trimmed))
            }
        }
        flush()
        return blocks
    }

    private static func plain(_ text: String) -> String {
        var text = text
        for mark in ["**", "__", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
        if let first = text.first, "-*>".contains(first), text.dropFirst().first == " " { text.removeFirst() }
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static func firstImage(_ outputs: [JSON]) -> Data? {
        for output in outputs {
            for kind in ["image/png", "image/jpeg"] {
                if let base64 = output["data"]?[kind]?.text,
                   let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) { return data }
            }
        }
        return nil
    }
}
