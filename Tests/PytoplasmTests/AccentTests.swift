import AppKit
import XCTest
@testable import Pytoplasm

@MainActor
final class AccentTests: XCTestCase {
    private func rgb(_ color: NSColor, _ appearance: NSAppearance.Name = .aqua) -> [Int] {
        var out: [Int] = []
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            let c = color.usingColorSpace(.sRGB)!
            out = [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent].map { Int(($0 * 255).rounded()) }
        }
        return out
    }

    func testTheAccentIsMintUnlessAnotherIsKept() {
        let name = "pytoplasm-accent-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        XCTAssertEqual(Accent.stored(defaults), .mint)
        defaults.set("teal", forKey: Accent.key)
        XCTAssertEqual(Accent.stored(defaults), .teal)
        defaults.set("ultraviolet", forKey: Accent.key)
        XCTAssertEqual(Accent.stored(defaults), .mint, "A name that is no color here")
    }

    func testTheSystemIsToldTheAccentForItsOwnDrawing() {
        let name = "pytoplasm-accent-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        Accent.tellTheSystem(.purple, defaults)
        XCTAssertEqual(defaults.object(forKey: Accent.systemKey) as? Int, 5)
        Accent.tellTheSystem(.graphite, defaults)
        XCTAssertEqual(defaults.object(forKey: Accent.systemKey) as? Int, -1)
        Accent.tellTheSystem(.teal, defaults)
        XCTAssertEqual(defaults.object(forKey: Accent.systemKey) as? Int, 4, "The nearest the system has")
        Accent.tellTheSystem(.mint, defaults)
        XCTAssertNil(defaults.persistentDomain(forName: name)?[Accent.systemKey], "The color the app is built with again")
    }

    func testWhatAppKitDrawsFollowsTheChoice() {
        let before = UserDefaults.standard.string(forKey: Accent.key)
        defer { UserDefaults.standard.set(before, forKey: Accent.key) }

        UserDefaults.standard.removeObject(forKey: Accent.key)
        XCTAssertEqual(rgb(Theme.accentNS), rgb(.systemMint))
        XCTAssertEqual(rgb(Theme.selectionNS), Array(rgb(.systemMint).prefix(3)) + [71])
        // The color the app is built with is the same mint, so menus match it.
        XCTAssertEqual(rgb(.systemMint), [0x00, 0xC8, 0xB3, 255])
        XCTAssertEqual(rgb(.systemMint, .darkAqua), [0x00, 0xDA, 0xC3, 255])

        // The same color objects, asked again: they are kept by the text views.
        UserDefaults.standard.set("blue", forKey: Accent.key)
        XCTAssertEqual(rgb(Theme.accentNS), rgb(.systemBlue))
        XCTAssertEqual(rgb(Theme.accentNS, .darkAqua), rgb(.systemBlue, .darkAqua))
        XCTAssertEqual(Array(rgb(Theme.selectionNS).prefix(3)), Array(rgb(.systemBlue).prefix(3)))
    }

    @MainActor func testCodeTakesTheColorsOfTheChosenTheme() {
        let style = SyntaxStyle.shared, before = style.theme
        defer { style.theme = before }

        UserDefaults.standard.removeObject(forKey: SyntaxTheme.key)
        XCTAssertEqual(SyntaxTheme.stored(), .one)
        style.theme = .pierre
        style.theme = .one
        XCTAssertEqual(rgb(Theme.color(.keyword)), [0xA6, 0x26, 0xA4, 255])
        XCTAssertEqual(rgb(Theme.color(.keyword), .darkAqua), [0xC6, 0x78, 0xDD, 255])
        XCTAssertEqual(rgb(Theme.color(.decorator)), rgb(Theme.color(.definition)), "One has a single color for both")
        XCTAssertEqual(rgb(Theme.text), [0x38, 0x3A, 0x42, 255])

        // The same color objects, asked again: the editor keeps them on its text.
        style.theme = .pierre
        XCTAssertEqual(rgb(Theme.color(.keyword)), [0xD3, 0x2A, 0x61, 255])
        XCTAssertEqual(rgb(Theme.color(.keyword), .darkAqua), [0xFF, 0x67, 0x8D, 255])
        XCTAssertEqual(rgb(Theme.color(.string)), [0x19, 0x9F, 0x43, 255])
        XCTAssertEqual(rgb(Theme.color(.decorator)), [0x1A, 0x85, 0xD4, 255])
        XCTAssertEqual(rgb(Theme.color(.variable), .darkAqua), [0xFA, 0xFA, 0xFA, 255])

        UserDefaults.standard.set("solarized", forKey: SyntaxTheme.key)
        XCTAssertEqual(SyntaxTheme.stored(), .one, "A name that is no theme here")
    }

    @MainActor func testCodeColorsAreNotReadFromSettingsAtEachDrawing() {
        let style = SyntaxStyle.shared, before = style.theme
        defer { style.theme = before }
        style.theme = .pierre
        style.theme = .one
        XCTAssertEqual(rgb(Theme.color(.keyword)), [0xA6, 0x26, 0xA4, 255])

        // Kept by the app, not asked of the settings each time a color is drawn.
        UserDefaults.standard.set("pierre", forKey: SyntaxTheme.key)
        XCTAssertEqual(rgb(Theme.color(.keyword)), [0xA6, 0x26, 0xA4, 255])
        UserDefaults.standard.set("one", forKey: SyntaxTheme.key)
    }

    func testTheIconTakesTheAccentWhereItIsMint() throws {
        // White, with a black bar and a mint one.
        let icon = NSImage(size: NSSize(width: 30, height: 30), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            NSColor.black.setFill(); NSRect(x: 0, y: 0, width: 10, height: 30).fill()
            NSColor(srgbRed: 0, green: 0xC8 / 255, blue: 0xB3 / 255, alpha: 1).setFill()
            NSRect(x: 10, y: 0, width: 10, height: 30).fill()
            return true
        }
        func pixel(_ image: NSImage, _ x: Int) throws -> [Int] {
            let rep = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
            let data = try XCTUnwrap(rep.bitmapData), at = (15 * rep.pixelsWide + x) * 4
            return [Int(data[at]), Int(data[at + 1]), Int(data[at + 2])]
        }

        let blue = try XCTUnwrap(DockIcon.tinted(icon, to: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), pixels: 30))
        XCTAssertEqual(try pixel(blue, 5), [0, 0, 0])
        let bar = try pixel(blue, 15)
        XCTAssertLessThan(bar[0], 10); XCTAssertLessThan(bar[1], 10); XCTAssertGreaterThan(bar[2], 240)
        XCTAssertEqual(try pixel(blue, 25), [255, 255, 255])

        let gray = try XCTUnwrap(DockIcon.tinted(icon, to: .systemGray, pixels: 30))
        let dull = try pixel(gray, 15)
        XCTAssertLessThan(dull.max()! - dull.min()!, 20, "Graphite has no color")
    }

    /// Lines, fills and selection are stronger when the Mac is set to Increase Contrast.
    func testIncreaseContrastMakesLinesAndSelectionStronger() {
        let standard = Theme.Strength(.standard), increased = Theme.Strength(.increased)
        XCTAssertGreaterThan(increased.line, standard.line * 2)
        XCTAssertGreaterThan(increased.selectedFill, standard.selectedFill)
        XCTAssertGreaterThan(increased.selectedBorder, standard.selectedBorder)
        XCTAssertGreaterThan(increased.hoverFill, standard.hoverFill)
    }

    func testEveryChoiceHasANameAndItsOwnColor() {
        XCTAssertEqual(Accent.Choice.mint.name, "Mint")
        XCTAssertEqual(Accent.Choice.graphite.name, "Graphite")
        XCTAssertEqual(Set(Accent.Choice.allCases.map { rgb($0.color) }).count, Accent.Choice.allCases.count)
    }
}
