import AppKit
import Observation
import SwiftUI

/// The font of code and output.
@MainActor @Observable
final class CodeFont {
    static let shared = CodeFont()
    private static let key = "CodeFont"

    /// Empty for the system's.
    var family = UserDefaults.standard.string(forKey: key) ?? "" {
        didSet {
            guard family != oldValue else { return }
            UserDefaults.standard.set(family, forKey: Self.key)
            fonts = [:]
        }
    }

    struct Fonts {
        let regular: NSFont
        let bold: NSFont
        let advance: CGFloat
    }

    @ObservationIgnored private var fonts: [CGFloat: Fonts] = [:]

    /// The same for every editor and output, as they zoom together.
    func fonts(_ size: CGFloat) -> Fonts {
        let family = family // Also tells SwiftUI that the caller depends on it.
        if let known = fonts[size] { return known }
        let new = Self.make(family, size)
        if fonts.count > 200 { fonts = [:] }
        fonts[size] = new
        return new
    }

    /// For the names of a table's columns and rows: between regular and bold, or the nearest the family has.
    func semibold(_ size: CGFloat) -> NSFont {
        let family = family
        func font(_ weight: Int) -> NSFont? { NSFontManager.shared.font(withFamily: family, traits: [], weight: weight, size: size) }
        guard !family.isEmpty, let regular = font(5), let bold = font(9) else {
            return .monospacedSystemFont(ofSize: size, weight: .semibold)
        }
        // Asked for a weight it does not have, a family gives its bold or its regular. The first that is neither.
        return [8, 7, 6].lazy.compactMap(font).first { $0.fontName != bold.fontName && $0.fontName != regular.fontName } ?? bold
    }

    private static func make(_ family: String, _ size: CGFloat) -> Fonts {
        func width(_ font: NSFont) -> CGFloat { ("0" as NSString).size(withAttributes: [.font: font]).width }
        func height(_ font: NSFont) -> CGFloat { font.ascender - font.descender + font.leading }
        // A chosen font may have been removed since.
        guard !family.isEmpty, let regular = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) else {
            let regular = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            return Fonts(regular: regular, bold: .monospacedSystemFont(ofSize: size, weight: .semibold), advance: width(regular))
        }
        let bold = NSFontManager.shared.convert(regular, toHaveTrait: .boldFontMask)
        // The height of text is counted from the regular font, so a bold one of another size cannot be used.
        let fits = abs(width(bold) - width(regular)) < 0.01 && abs(height(bold) - height(regular)) < 0.01
        return Fonts(regular: regular, bold: fits ? bold : regular, advance: width(regular))
    }

    /// Every installed family whose letters are all equally wide.
    static func installed() -> [String] {
        NSFontManager.shared.availableFontFamilies.filter { family in
            guard !family.hasPrefix("."), let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 13) else { return false }
            // Measured, as some coding fonts with wide symbols do not say that they are monospaced.
            var characters = Array("0iWm.@ ()".utf16), glyphs = [CGGlyph](repeating: 0, count: characters.count)
            guard CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count) else { return false }
            var advances = [CGSize](repeating: .zero, count: glyphs.count)
            CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, glyphs.count)
            return advances[0].width > 0 && advances.allSatisfy { abs($0.width - advances[0].width) < 0.01 }
        }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

