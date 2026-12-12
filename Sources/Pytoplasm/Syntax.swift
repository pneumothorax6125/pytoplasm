import AppKit
import NotebookKit
import SwiftUI
import Synchronization

/// The colors of code, each for light and for dark.
struct SyntaxColors: Sendable {
    let text, keyword, atom, number, definition, decorator, builtin, op, comment, string: NSColor
    /// ANSI black, red, green, yellow, blue, magenta, cyan, white, for what a program prints in color.
    let ansi: [NSColor]

    func color(_ token: PythonHighlighter.Token) -> NSColor {
        switch token {
        case .keyword: keyword
        case .atom: atom
        case .number: number
        case .definition: definition
        case .decorator: decorator
        case .builtin: builtin
        case .op: op
        case .comment: comment
        case .string: string
        case .variable: text
        }
    }
}

/// Which colors code is shown in, chosen under Settings > Code.
enum SyntaxTheme: String, CaseIterable, Identifiable, Sendable {
    /// One Light and One Dark, the colors of Atom's themes.
    case one
    /// Pierre Light and Pierre Dark, from github.com/pierrecomputer/theme (MIT).
    case pierre

    nonisolated static let key = "SyntaxTheme"

    var id: String { rawValue }
    var name: String { self == .one ? "One" : "Pierre" }

    /// What is kept, or One if nothing is, or something that is not a theme here.
    static func stored(_ defaults: UserDefaults = .standard) -> SyntaxTheme {
        defaults.string(forKey: key).flatMap(SyntaxTheme.init) ?? .one
    }

    /// The theme code is drawn in. Kept here, as colors are asked for at every drawing, on any thread.
    nonisolated static var chosen: SyntaxTheme {
        get { kept.withLock { $0 } }
        set { kept.withLock { $0 = newValue } }
    }

    private static let kept = Mutex(stored())

    var colors: SyntaxColors { self == .one ? Self.oneColors : Self.pierreColors }

    private static let oneColors: SyntaxColors = {
        let d = Theme.dynamic
        let keyword = d(0xA626A4, 0xC678DD), definition = d(0x4078F2, 0x61AFEF), builtin = d(0x0184BC, 0x56B6C2), string = d(0x50A14F, 0x98C379)
        return SyntaxColors(
            text: d(0x383A42, 0xABB2BF), keyword: keyword, atom: d(0x0184BC, 0xD19A66), number: d(0x986801, 0xD19A66),
            definition: definition, decorator: definition, builtin: builtin, op: builtin, comment: d(0xA0A1A7, 0x7F848E), string: string,
            ansi: [d(0x383A42, 0x7F848E), d(0xE45649, 0xE06C75), string, d(0xC18401, 0xE5C07B), definition, keyword, builtin, d(0x8E8E93, 0xD7DAE0)])
    }()

    /// Its plain text is nearly black and nearly white. Names are left plain, as the theme colors only some of them.
    private static let pierreColors: SyntaxColors = {
        let d = Theme.dynamic
        let function = d(0x693ACF, 0x9D6AFB), constant = d(0x1CA1C7, 0x68CDF2)
        return SyntaxColors(
            text: d(0x0A0A0A, 0xFAFAFA), keyword: d(0xD32A61, 0xFF678D), atom: constant, number: constant,
            definition: function, decorator: d(0x1A85D4, 0x69B1FF), builtin: function, op: d(0x636363, 0xA3A3A3),
            comment: d(0x737373, 0x737373), string: d(0x199F43, 0x5ECC71),
            ansi: [d(0x1D1D1D, 0x737373), d(0xD52C36, 0xFF2E3F), d(0x18A46C, 0x0DBE4E), d(0xD5A910, 0xFFCA00),
                   d(0x1A85D4, 0x009FFF), d(0xBD2E90, 0xE130AC), d(0x1CA1C7, 0x08C0EF), d(0xBCBCBC, 0xBCBCBC)])
    }()

    /// A color that is the chosen theme's at each drawing, for text that AppKit keeps: it needs only to be drawn again.
    static func current(_ pick: @escaping @Sendable (SyntaxColors) -> NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let color = pick(chosen.colors)
            var out = color
            appearance.performAsCurrentDrawingAppearance { out = color.usingColorSpace(.sRGB) ?? color }
            return out
        }
    }
}

/// The chosen theme, for the views that show it.
@MainActor @Observable
final class SyntaxStyle {
    static let shared = SyntaxStyle()

    var theme: SyntaxTheme {
        didSet {
            guard theme != oldValue else { return }
            UserDefaults.standard.set(theme.rawValue, forKey: SyntaxTheme.key)
            SyntaxTheme.chosen = theme
            Theme.redraw()
        }
    }

    private init() { theme = SyntaxTheme.stored() }
}
