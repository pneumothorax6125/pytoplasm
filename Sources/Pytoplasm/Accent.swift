import AppKit
import SwiftUI

/// The color of what is chosen, running or linked: mint unless another of the Mac's own colors is chosen.
@MainActor @Observable
final class Accent {
    static let shared = Accent()
    nonisolated static let key = "Accent"

    enum Choice: String, CaseIterable, Identifiable, Sendable {
        case mint, red, orange, yellow, green, teal, cyan, blue, indigo, purple, pink, brown, graphite

        var id: String { rawValue }
        var name: String { rawValue.capitalized }

        /// The number of the Mac's accent that is this color, or the nearest to it. None for mint, which the
        /// system does not have as an accent: it is the color the app is built with, in Resources/Assets.xcassets.
        var systemNumber: Int? {
            switch self {
            case .mint: nil
            case .graphite: -1
            case .red: 0
            case .orange, .brown: 1
            case .yellow: 2
            case .green: 3
            case .blue, .teal, .cyan: 4
            case .purple, .indigo: 5
            case .pink: 6
            }
        }

        /// The Mac's colors are its own, so they shift with light and dark, and with more contrast.
        var color: NSColor {
            switch self {
            case .red: .systemRed
            case .orange: .systemOrange
            case .yellow: .systemYellow
            case .green: .systemGreen
            case .mint: .systemMint
            case .teal: .systemTeal
            case .cyan: .systemCyan
            case .blue: .systemBlue
            case .indigo: .systemIndigo
            case .purple: .systemPurple
            case .pink: .systemPink
            case .brown: .systemBrown
            case .graphite: .systemGray
            }
        }
    }

    var choice: Choice {
        didSet {
            guard choice != oldValue else { return }
            UserDefaults.standard.set(choice.rawValue, forKey: Self.key)
            Self.tellTheSystem(choice)
            DockIcon.show(choice)
            Theme.redraw()
        }
    }

    private init() {
        choice = Self.stored()
        Self.tellTheSystem(choice)
    }

    /// The key the Mac keeps its own accent under. Kept for this app alone, it is the accent of what the system
    /// draws here: menus, the sidebar's selection, the buttons of its dialogs.
    nonisolated static let systemKey = "AppleAccentColor"

    /// The system has eight accents only, so the others get the nearest. Without the key it is the app's own mint,
    /// unless another was chosen for the whole Mac.
    nonisolated static func tellTheSystem(_ choice: Choice, _ defaults: UserDefaults = .standard) {
        if let number = choice.systemNumber { defaults.set(number, forKey: systemKey) }
        else { defaults.removeObject(forKey: systemKey) }
    }

    /// What is kept, or mint if nothing is, or something that is not a color here.
    nonisolated static func stored(_ defaults: UserDefaults = .standard) -> Choice {
        defaults.string(forKey: key).flatMap(Choice.init) ?? .mint
    }

    /// The chosen color as it is under an appearance, for what AppKit draws. Read from what is kept, as colors
    /// are asked for on any thread.
    nonisolated static func color(in appearance: NSAppearance, alpha: CGFloat = 1) -> NSColor {
        let color = stored().color
        var out = color
        appearance.performAsCurrentDrawingAppearance { out = color.usingColorSpace(.sRGB) ?? color }
        return alpha < 1 ? out.withAlphaComponent(alpha) : out
    }

}

/// A view that keeps the accent itself, where it is not asked for again at each drawing.
@MainActor
protocol AccentFollowing {
    func accentChanged()
}
