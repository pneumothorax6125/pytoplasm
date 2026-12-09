import AppKit
import NotebookKit
import SwiftUI

extension EnvironmentValues {
    /// Scales everything on the notebook page. Real sizes rather than a transform, so text stays sharp.
    @Entry var zoom: CGFloat = 1
    /// Whether scripts in output that was saved in the notebook's file run: only in a notebook that is trusted.
    @Entry var runsSavedScripts = true
    /// Where the pictures of the Markdown being shown are found.
    @Entry var markdownImages = MarkdownImages(folder: nil, attachments: nil)
    /// The cell an output belongs to.
    @Entry var cell: UUID?
    /// The notebook's ipywidgets.
    @Entry var widgets: WidgetStore?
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
