import AppKit
import NotebookKit
import SwiftMath
import SwiftUI

/// LaTeX math drawn natively by SwiftMath, as pictures that take the color of the text around them.
@MainActor
enum MathRenderer {
    struct Drawn {
        let image: NSImage
        /// How far it reaches below the baseline.
        let descent: CGFloat
    }

    private final class Box {
        let drawn: Drawn?
        init(_ drawn: Drawn?) { self.drawn = drawn }
    }
    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 500
        return cache
    }()

    /// Nil for LaTeX that SwiftMath cannot read.
    static func draw(_ latex: String, size: CGFloat, display: Bool) -> Drawn? {
        let key = "\(display ? "D" : "T")\(size)|\(latex)" as NSString
        if let known = cache.object(forKey: key) { return known.drawn }
        var math = MathImage(latex: MathText.forDrawing(latex), fontSize: size, textColor: .black, labelMode: display ? .display : .text,
                             textAlignment: .left)
        // Its box is the type's, not the ink's: italics lean out of it and some glyphs reach below it, so they were cut.
        // Equal at top and bottom, so the descent below works out as before.
        let (across, up) = ((size * 0.1).rounded(.up), (size * 0.15).rounded(.up))
        math.contentInsets = MTEdgeInsets(top: up, left: across, bottom: up, right: across)
        let (error, image, info) = math.asImage()
        var drawn: Drawn?
        if error == nil, let image, let info, image.size.width > 0, image.size.height > 0 {
            // Drawn in black and tinted where it is shown, so it follows light and dark appearance.
            image.isTemplate = true
            drawn = Drawn(image: image, descent: max(0, image.size.height - info.ascent - info.descent) / 2 + info.descent)
        }
        cache.setObject(Box(drawn), forKey: key)
        return drawn
    }

    /// The math inside AppKit text, in the given color, or as written if it cannot be read.
    static func attachment(_ latex: String, size: CGFloat, display: Bool, color: NSColor) -> NSAttributedString {
        guard let drawn = draw(latex, size: size, display: display) else {
            return NSAttributedString(string: display ? latex : "$\(latex)$", attributes: [
                .font: Theme.code(size / 14), .foregroundColor: NSColor.systemRed,
            ])
        }
        let attachment = NSTextAttachment()
        attachment.image = tinted(drawn.image, color)
        attachment.bounds = CGRect(x: 0, y: -drawn.descent, width: drawn.image.size.width, height: drawn.image.size.height)
        let out = NSMutableAttributedString(attachment: attachment)
        out.addAttribute(.toolTip, value: latex, range: NSRange(location: 0, length: out.length))
        return out
    }

    /// The black drawing in another color. Text attachments do not tint templates.
    static func tinted(_ image: NSImage, _ color: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { bounds in
            image.draw(in: bounds)
            color.set()
            bounds.fill(using: .sourceAtop)
            return true
        }
    }
}

/// Display math on a line of its own, centered as Jupyter shows it.
struct MathBlock: View {
    let latex: String
    var size: CGFloat = 15
    @Environment(\.zoom) private var zoom

    var body: some View {
        if let drawn = MathRenderer.draw(latex, size: size * zoom, display: true) {
            ScrollView(.horizontal) {
                Image(nsImage: drawn.image).foregroundStyle(.primary)
                    .accessibilityLabel(latex)
            }
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4 * zoom)
        } else {
            MathProblem(latex: latex)
        }
    }
}

/// What could not be read is shown as written.
private struct MathProblem: View {
    let latex: String
    @Environment(\.zoom) private var zoom

    var body: some View {
        Text(verbatim: latex).font(Font(Theme.code(zoom))).foregroundStyle(.red)
            .textSelection(.enabled)
            .help("This math could not be shown.")
    }
}

/// Inline Markdown with math in it, marked by find like any other text.
struct MathInlineText: View {
    let pieces: [MarkdownBlock.Piece]
    let size: CGFloat
    let bold: Bool
    let marks: FindMarks
    let finder: NotebookFinder
    @Environment(\.zoom) private var zoom

    var body: some View {
        var offset = 0
        var parts: [Text] = []
        for piece in pieces {
            switch piece {
            case .text(let text):
                let styled = Theme.inlineCode(text, size: size * zoom, bold: bold)
                let length = String(styled.characters).utf16.count
                parts.append(Text(marked(styled, from: offset, length: length)))
                offset += length
            case .math(let latex):
                let length = latex.utf16.count
                let hit = marks.ranges.contains { NSIntersectionRange($0, NSRange(location: offset, length: length)).length > 0 }
                if let drawn = MathRenderer.draw(latex, size: size * zoom, display: false) {
                    var image = Text(Image(nsImage: drawn.image)).baselineOffset(-drawn.descent)
                    if hit { image = image.foregroundStyle(Color(nsColor: Theme.currentMatch)) }
                    parts.append(image)
                } else {
                    parts.append(Text(verbatim: "$\(latex)$").foregroundStyle(.red))
                }
                offset += length
            }
        }
        return parts.reduce(Text(verbatim: "")) { Text("\($0)\($1)") }
            .background { if marks.current != nil { RevealAnchor(finder: finder, reveal: marks.reveal) } }
    }

    private func marked(_ text: AttributedString, from offset: Int, length: Int) -> AttributedString {
        var out = text
        for range in marks.ranges {
            let shared = NSIntersectionRange(range, NSRange(location: offset, length: length))
            guard shared.length > 0,
                  let target = Range(NSRange(location: shared.location - offset, length: shared.length), in: out) else { continue }
            out[target].backgroundColor = Color(nsColor: range == marks.current ? Theme.currentMatch : Theme.match)
        }
        return out
    }
}
