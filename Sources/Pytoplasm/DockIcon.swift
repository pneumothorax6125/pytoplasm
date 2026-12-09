import AppKit

/// The app's icon in the Dock, with its mint in the chosen accent. The Mac has no other icon to give an app,
/// so it holds while Pytoplasm is open only: the Finder, and the Dock once Pytoplasm is quit, show the mint one.
@MainActor
enum DockIcon {
    static func show(_ choice: Accent.Choice) {
        guard let app = NSApp, Bundle.main.bundlePath.hasSuffix(".app") else { return }
        // Nothing of ours for mint: the system draws its own, which also follows its dark and tinted icons.
        guard choice != .mint else { app.applicationIconImage = nil; return }
        // Asked of the file, as the app's own is what was set here last.
        let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        app.applicationIconImage = tinted(icon, to: choice.color) ?? icon
    }

    /// The picture with what is mint in it in another color. The rest is kept, and so is the light and shade
    /// on the mint itself.
    nonisolated static func tinted(_ image: NSImage, to accent: NSColor, pixels: Int = 512) -> NSImage? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: pixels * 4, bitsPerPixel: 32),
            let context = NSGraphicsContext(bitmapImageRep: rep), let data = rep.bitmapData,
            let accent = accent.usingColorSpace(.sRGB), let mint = Accent.Choice.mint.color.usingColorSpace(.sRGB)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        let hue = Double(accent.hueComponent), saturation = Double(accent.saturationComponent)
        let brighter = Double(accent.brightnessComponent / max(mint.brightnessComponent, 0.01))
        let mintHue = Double(mint.hueComponent)
        for offset in stride(from: 0, to: pixels * pixels * 4, by: 4) {
            let alpha = Double(data[offset + 3]) / 255
            guard alpha > 0 else { continue }
            // The colors are kept multiplied by how solid they are.
            let (h, s, b) = hsb(Double(data[offset]) / 255 / alpha, Double(data[offset + 1]) / 255 / alpha,
                                Double(data[offset + 2]) / 255 / alpha)
            guard s > 0.08, abs(h - mintHue) < 0.12 else { continue }
            let (red, green, blue) = rgb(hue, min(1, s * saturation), min(1, b * (1 + (brighter - 1) * s)))
            data[offset] = UInt8((red * alpha * 255).rounded())
            data[offset + 1] = UInt8((green * alpha * 255).rounded())
            data[offset + 2] = UInt8((blue * alpha * 255).rounded())
        }
        let out = NSImage(size: image.size == .zero ? NSSize(width: pixels, height: pixels) : image.size)
        out.addRepresentation(rep)
        return out
    }

    private nonisolated static func hsb(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let most = max(r, g, b), spread = most - min(r, g, b)
        guard most > 0, spread > 0 else { return (0, 0, most) }
        var hue = most == r ? (g - b) / spread : most == g ? 2 + (b - r) / spread : 4 + (r - g) / spread
        hue /= 6
        return (hue < 0 ? hue + 1 : hue, spread / most, most)
    }

    private nonisolated static func rgb(_ h: Double, _ s: Double, _ b: Double) -> (Double, Double, Double) {
        let sixth = (h - h.rounded(.down)) * 6, part = sixth - sixth.rounded(.down)
        let low = b * (1 - s), falling = b * (1 - s * part), rising = b * (1 - s * (1 - part))
        switch Int(sixth) {
        case 0: return (b, rising, low)
        case 1: return (falling, b, low)
        case 2: return (low, b, rising)
        case 3: return (low, falling, b)
        case 4: return (rising, low, b)
        default: return (b, low, falling)
        }
    }
}
