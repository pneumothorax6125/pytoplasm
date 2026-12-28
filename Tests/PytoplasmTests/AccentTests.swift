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

    /// Settings had a choice of colors, and told the system the nearest of its own. Both are forgotten, or menus
    /// would stay in that color rather than the one the app is built with.
    func testAnEarlierChoiceIsForgotten() {
        let name = "pytoplasm-accent-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        defaults.set("teal", forKey: "Accent")
        defaults.set(4, forKey: "AppleAccentColor")
        Accent.forgetEarlierChoice(defaults)
        XCTAssertNil(defaults.persistentDomain(forName: name)?["Accent"])
        XCTAssertNil(defaults.persistentDomain(forName: name)?["AppleAccentColor"])
    }

    /// #5A80F0, in light and in dark.
    private let accent = [0x5A, 0x80, 0xF0]

    func testWhatAppKitDrawsIsTheAccent() {
        UserDefaults.standard.set("blue", forKey: "Accent")
        defer { UserDefaults.standard.removeObject(forKey: "Accent") }

        XCTAssertEqual(rgb(Theme.accentNS), accent + [255], "Whatever was kept")
        XCTAssertEqual(rgb(Theme.accentNS, .darkAqua), accent + [255])
        XCTAssertEqual(rgb(Theme.selectionNS), accent + [71])
        XCTAssertEqual(rgb(Theme.selectionNS, .darkAqua), accent + [71])
    }

    /// The color the app is built with, which the system draws menus in, is the same one.
    func testTheBuiltInAccentIsTheSame() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Assets.xcassets/AccentColor.colorset/Contents.json")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let colors = try XCTUnwrap(json["colors"] as? [[String: Any]])
        func hex(_ entry: [String: Any]) throws -> [Int] {
            let components = try XCTUnwrap((entry["color"] as? [String: Any])?["components"] as? [String: String])
            return try ["red", "green", "blue"].map { try XCTUnwrap(Int(XCTUnwrap(components[$0]).dropFirst(2), radix: 16)) }
        }
        let light = try XCTUnwrap(colors.first { $0["appearances"] == nil })
        let dark = try XCTUnwrap(colors.first { $0["appearances"] != nil })
        XCTAssertEqual(try hex(light), accent)
        XCTAssertEqual(try hex(dark), accent)
    }

    /// The cursor in the app's icon ends in the same color.
    func testTheIconsCursorIsTheAccent() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/AppIcon.icon/Assets/3-cursor.svg")
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("stop-color=\"#5A80F0\""))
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

    /// Lines, fills and selection are stronger when the Mac is set to Increase Contrast.
    func testIncreaseContrastMakesLinesAndSelectionStronger() {
        let standard = Theme.Strength(.standard), increased = Theme.Strength(.increased)
        XCTAssertGreaterThan(increased.line, standard.line * 2)
        XCTAssertGreaterThan(increased.selectedFill, standard.selectedFill)
        XCTAssertGreaterThan(increased.selectedBorder, standard.selectedBorder)
        XCTAssertGreaterThan(increased.hoverFill, standard.hoverFill)
    }
}
