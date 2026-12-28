import Foundation

/// The app's accent is #5A80F0, the color it is built with in Resources/Assets.xcassets, so menus and the
/// system's own drawing take it too.
enum Accent {
    /// Settings once had a choice of colors, kept under the first key, and told the system the nearest of its
    /// own under the second, which would keep menus in that color. Both are forgotten before anything is drawn.
    nonisolated static func forgetEarlierChoice(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: "Accent")
        defaults.removeObject(forKey: "AppleAccentColor")
    }
}
