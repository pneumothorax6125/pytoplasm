import AppKit
import NotebookKit
import SwiftUI

extension EnvironmentValues {
    /// Scales everything on the notebook page. Real sizes rather than a transform, so text stays sharp.
    @Entry var zoom: CGFloat = 1
    /// The zoom the page comes to rest at. Output takes its sizes from it, and is scaled on the way there. See `AtRestZoom`.
    @Entry var restingZoom: CGFloat?
    /// Whether scripts in output that was saved in the notebook's file run: only in a notebook that is trusted.
    @Entry var runsSavedScripts = true
    /// Where the pictures of the Markdown being shown are found.
    @Entry var markdownImages = MarkdownImages(folder: nil, attachments: nil)
    /// The cell an output belongs to.
    @Entry var cell: UUID?
    /// The notebook's ipywidgets.
    @Entry var widgets: WidgetStore?
}

/// How things come and go: a slide, or under Reduce Motion a plain fade.
struct Motion {
    let reduced: Bool

    var slides: Bool { !reduced }
    /// Moving the page to a place: a jump under Reduce Motion.
    var scroll: Animation? { reduced ? nil : .snappy(duration: 0.2) }

    func slide(from edge: Edge) -> AnyTransition { slides ? .move(edge: edge).combined(with: .opacity) : .opacity }
}

/// Cell surfaces, plus the One Light / One Dark colors of Atom's themes.
enum Theme {
    static func dynamic(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }

    /// The color chosen in Settings: mint unless it was changed. The mint is also in Resources/Assets.xcassets,
    /// for what the system draws itself, such as menus. See `Accent` for how those follow another choice.
    static let accentNS = NSColor(name: nil) { Accent.color(in: $0) }
    /// Behind selected text.
    static let selectionNS = NSColor(name: nil) { Accent.color(in: $0, alpha: 0.28) }
    /// Behind found text.
    static let match = dynamic(0xFFEFA8, 0x5C4F14)
    static let currentMatch = dynamic(0xFFC044, 0xA65E00)
    /// Read from the choice itself, so that a view showing it is drawn again when it changes.
    @MainActor static var accent: Color { Color(nsColor: Accent.shared.choice.color) }
    static let page = Color(nsColor: dynamic(0xFFFFFF, 0x1E1E1E))
    /// Behind the sheet in Page View.
    static let desk = Color(nsColor: dynamic(0xEBEBED, 0x121213))
    static let fill = Color(nsColor: dynamic(0xF5F5F7, 0x28282A))
    static let line = Color.primary.opacity(0.08)

    /// Corners by role, so that like things round alike.
    enum Radius {
        /// Small chips and rows: a key in Keyboard Shortcuts, a row on hover.
        static let chip: CGFloat = 6
        /// Wells cut into a surface: an editor, a code box, a field.
        static let well: CGFloat = 8
        /// A cell's card.
        static let card: CGFloat = 12
        /// Glass floating over the page: notices, the debugger. The least they are, as they are concentric with the window.
        static let floating: CGFloat = 14
    }

    /// A glass shape over the page, concentric with the window's corners where it comes near them.
    static let floatingShape = ConcentricRectangle(corners: .concentric(minimum: .fixed(Radius.floating)), isUniform: true)

    /// A fixed text size, grown or shrunk with the text size chosen for the whole Mac, as the page is.
    @MainActor static func size(_ points: CGFloat) -> CGFloat { points * SystemText.shared.scale }

    /// How strong lines, fills and selection are: more so under Increase Contrast, read from `colorSchemeContrast`.
    struct Strength {
        let line: Double
        let selectedFill: Double
        let selectedBorder: Double
        let hoverFill: Double

        init(_ contrast: ColorSchemeContrast) {
            (line, selectedFill, selectedBorder, hoverFill) = contrast == .increased ? (0.35, 0.2, 1, 0.08) : (0.08, 0.10, 0.45, 0.04)
        }
    }
    /// The code theme's keyword color, the one `def` is in.
    static let sql = Color(nsColor: color(.keyword))
    /// White over a dark page, black over a light one. Not `labelColor.withAlphaComponent`: that keeps the
    /// first appearance it is drawn in, so after anything light, such as a printed page, it stays black in Dark Mode.
    static func ink(_ alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { NSColor(white: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 1 : 0, alpha: alpha) }
    }
    /// Around a table and between its rows and columns, as in a spreadsheet: clear enough to read the grid by.
    static let tableLineNS = ink(0.18)
    static let tableLine = Color(nsColor: tableLineNS)
    /// The corners of a table: nearly square, as a spreadsheet's are.
    static let tableRadius: CGFloat = 4
    /// Behind the names of a table's columns.
    static let tableBandNS = ink(0.05)
    @MainActor static func code(_ zoom: CGFloat) -> NSFont { CodeFont.shared.fonts(13 * zoom).regular }
    @MainActor static func boldCode(_ zoom: CGFloat) -> NSFont { CodeFont.shared.fonts(13 * zoom).bold }
    /// Marks bold output, as not every font has a bold one to tell it by.
    static let boldKey = NSAttributedString.Key("PytoplasmBold")

    /// How many rows monospaced text takes, if that can be told without laying it out:
    /// plain ASCII whose lines all fit.
    static func rows(_ text: String, width: CGFloat, advance: CGFloat) -> Int? {
        // A little room, as layout rounds in its own ways.
        let most = Int((width - 1) / advance)
        var text = text
        return text.withUTF8 { bytes -> Int? in
            var rows = 1, column = 0
            for byte in bytes {
                if byte == 0x0A { rows += 1; column = 0; continue }
                column += 1
                guard byte >= 0x20, byte < 0x7F, column <= most else { return nil }
            }
            return rows
        }
    }

    @MainActor static func advance(_ zoom: CGFloat) -> CGFloat { CodeFont.shared.fonts(13 * zoom).advance }

    /// The colors of code are the chosen theme's, whichever it is when they are drawn. See `SyntaxTheme`.
    static let text = SyntaxTheme.current(\.text)

    static func color(_ token: PythonHighlighter.Token) -> NSColor { tokens[token] ?? text }

    private static let tokens: [PythonHighlighter.Token: NSColor] = Dictionary(uniqueKeysWithValues:
        [.keyword, .atom, .number, .definition, .decorator, .builtin, .op, .comment, .string, .variable].map { token in
            (token, SyntaxTheme.current { $0.color(token) })
        })

    private static let ansi = (0..<8).map { index in SyntaxTheme.current { $0.ansi[index] } }

    /// What AppKit has drawn already is drawn again, as nothing tells it that a color it asked for is another now.
    @MainActor static func redraw() {
        func visit(_ view: NSView) {
            (view as? AccentFollowing)?.accentChanged()
            view.needsDisplay = true
            view.subviews.forEach(visit)
        }
        for window in NSApp?.windows ?? [] { window.contentView.map(visit) }
    }

    @MainActor static func terminal(_ runs: [TerminalText.Run], zoom: CGFloat) -> NSAttributedString {
        let bold = boldCode(zoom)
        let out = NSMutableAttributedString(string: runs.count == 1 ? runs[0].text : runs.map(\.text).joined(), attributes: [
            .font: code(zoom), .foregroundColor: NSColor.labelColor,
        ])
        out.beginEditing()
        var start = 0
        for run in runs {
            let range = NSRange(location: start, length: run.text.utf16.count)
            start += range.length
            if let color = run.color { out.addAttribute(.foregroundColor, value: ansi[color % 8], range: range) }
            if run.bold { out.addAttributes([.font: bold, boldKey: true], range: range) }
        }
        out.endEditing()
        return out
    }

    /// Code in Markdown text takes the code font.
    @MainActor static func inlineCode(_ text: AttributedString, size: CGFloat, bold: Bool) -> AttributedString {
        var out = text
        for run in text.runs {
            guard let intent = run.inlinePresentationIntent, intent.contains(.code) else { continue }
            let fonts = CodeFont.shared.fonts(size)
            out[run.range].font = Font(bold || intent.contains(.stronglyEmphasized) ? fonts.bold : fonts.regular)
            // It would bring back the system's font.
            out[run.range].inlinePresentationIntent = intent.subtracting(.code)
        }
        return out
    }

    @MainActor static func python(_ source: String, language: String = "", zoom: CGFloat) -> AttributedString {
        var out = AttributedString(source)
        out.font = Font(code(zoom))
        // The theme's own colors, not the ones that follow it, so that the text is another when the theme is.
        let colors = SyntaxStyle.shared.theme.colors
        for (range, token) in CodeHighlighter.tokens(source, language: language) {
            guard let range = Range(range, in: source), let range = Range(range, in: out) else { continue }
            out[range].foregroundColor = Color(nsColor: colors.color(token))
        }
        return out
    }
}

/// A list row's bed: the app's accent when selected, as a selected cell is, and a faint one under the pointer.
/// The List keeps its keys and VoiceOver's rows; AppKit's own grey or system-blue highlight is turned off.
struct RowBed: ViewModifier {
    let selected: Bool
    let hovering: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let strength = Theme.Strength(contrast)
        content
            .background(selected ? Theme.accent.opacity(strength.selectedFill + (hovering ? strength.hoverFill : 0))
                                 : Color.primary.opacity(hovering ? 0.06 : 0),
                        in: .rect(cornerRadius: Theme.Radius.chip))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.chip)
                    .strokeBorder(Theme.accent.opacity(selected ? strength.selectedBorder : 0))
                    .allowsHitTesting(false)
            }
            .background { NoTableHighlight() }
    }

    /// Finds the table the row is in and turns its own highlight off.
    private struct NoTableHighlight: NSViewRepresentable {
        func makeNSView(context: Context) -> Probe { Probe() }
        func updateNSView(_ view: Probe, context: Context) {}

        final class Probe: NSView {
            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                var view = superview
                while let next = view, !(next is NSTableView) { view = next.superview }
                (view as? NSTableView)?.selectionHighlightStyle = .none
            }
        }
    }
}

/// A text box as a well cut into its surface, not AppKit's grey bezel: one fill, one corner,
/// and the accent's rim for the keyboard, as the focus ring is gone.
struct FieldWell: ViewModifier {
    let focused: Bool
    /// For a search field, which is a capsule on the Mac.
    var capsule = false
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .background(Theme.fill, in: shape)
            .overlay {
                shape.strokeBorder(focused ? Theme.accent.opacity(0.6) : Color.primary.opacity(Theme.Strength(contrast).line),
                                   lineWidth: focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
    }

    /// A corner past half the height is drawn as half of it, so this is the capsule.
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: capsule ? 1000 : Theme.Radius.well) }
}
