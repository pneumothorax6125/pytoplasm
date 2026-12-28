import AppKit
import NotebookKit
import SwiftUI
import WebKit

/// HTML and scripts from the kernel, such as styled tables and interactive charts, each in a page of its own.
/// The page is as tall as its content, so the notebook scrolls and not the page.
/// Made once it comes within two screens of what is shown, and then kept: a notebook can have many.
struct HTMLOutput: View {
    let html: String
    /// Whether its scripts run. Not those of output saved in a notebook that is not trusted yet.
    var scripts = true
    @State private var height: CGFloat?
    /// Whether the page is made. Nil until it is known whether it is near the screen.
    @State private var made: Bool?
    /// Made after it was passed over, as by a jump.
    @State private var late = false
    @Environment(\.zoom) private var zoom

    /// How tall each page was, at 100 %, so that it takes its room before it is made again.
    @MainActor static var heights: [Int: CGFloat] = [:]

    var body: some View {
        Group {
            if made == true {
                HTMLPage(html: html, scripts: scripts, late: late, zoom: zoom, height: $height)
                    // Whether scripts run is set when the page's view is made.
                    .id(scripts)
            } else {
                Color.clear
            }
        }
        .frame(height: max(1, height ?? room))
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self, of: { Self.near($0) }) { near in
            if near, made != true { late = made == false; made = true } else if made == nil { made = false }
        }
    }

    /// The room it takes until its page tells: as tall as it was, or about a line for each row of a table.
    private var room: CGFloat {
        if let known = Self.heights[html.hashValue] { return known * zoom }
        let rows = html.ranges(of: "<tr").count
        return (rows > 0 ? CGFloat(rows) * 29 + 2 : 200) * zoom
    }

    /// Within two screens of what the scroll view shows. Outside of one, always.
    private nonisolated static func near(_ proxy: GeometryProxy) -> Bool {
        guard let screen = proxy.bounds(of: .scrollView), screen.height > 0 else { return true }
        let frame = proxy.frame(in: .scrollView)
        return frame.maxY > screen.minY - 2 * screen.height && frame.minY < screen.maxY + 2 * screen.height
    }

    /// How tall the content is. Not the document's scroll height, which is never less than the page, so that
    /// a page made in more room than it needs still shrinks to its content.
    static let measure = "Math.ceil(Math.max(document.body.scrollHeight, document.documentElement.getBoundingClientRect().height))"

    /// Tells the app how tall the page is. The app's own, so it also runs where the page's scripts do not.
    /// Only when it changes: each page asking on a timer added up in notebooks with many.
    static let sizeScript = """
        (() => {
            let last = 0;
            const report = () => {
                if (!document.body) return;
                const h = \(measure);
                if (h !== last) { last = h; window.webkit.messageHandlers.size.postMessage(h); }
            };
            new ResizeObserver(report).observe(document.documentElement);
            window.addEventListener('load', report);
            document.addEventListener('DOMContentLoaded', () => { new ResizeObserver(report).observe(document.body); report(); });
        })();
        """

    /// The document around the kernel's HTML. It follows the app's light or dark appearance.
    static func document(_ html: String) -> String {
        """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width">
        <style>
        :root { color-scheme: light dark; }
        html, body { margin: 0; padding: 0; background: transparent; }
        body { font: 14px -apple-system, system-ui, sans-serif; line-height: 1.45; overflow-x: auto; overflow-y: hidden; }
        table { --line: color-mix(in srgb, currentColor 18%, transparent); border-collapse: separate; border-spacing: 0;
                border: 1px solid var(--line); border-radius: 4px; overflow: hidden; font-size: 12px; font-variant-numeric: tabular-nums; }
        th, td { padding: 6px 12px; border: 0; border-bottom: 1px solid var(--line); border-right: 1px solid var(--line); text-align: right; }
        thead th { background: color-mix(in srgb, currentColor 5%, transparent); }
        tbody th { color: color-mix(in srgb, currentColor 60%, transparent); }
        table > :last-child > tr:last-child > * { border-bottom: 0; }
        tr > :last-child { border-right: 0; }
        pre, code { font: 12.5px ui-monospace, monospace; }
        img, svg, canvas { max-width: 100%; }
        a { color: -apple-system-control-accent; }
        </style>
        </head><body>\(html)</body></html>
        """
    }
}

private struct HTMLPage: NSViewRepresentable {
    let html: String
    let scripts: Bool
    let late: Bool
    let zoom: CGFloat
    @Binding var height: CGFloat?

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }

    func makeNSView(context: Context) -> OutputWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = scripts
        configuration.userContentController.add(context.coordinator, name: "size")
        configuration.userContentController.addUserScript(
            WKUserScript(source: HTMLOutput.sizeScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.suppressesIncrementalRendering = true
        let view = OutputWebView(frame: .zero, configuration: configuration)
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.setAccessibilityLabel("Output")
        view.keepsPlace = late
        load(view, context: context)
        return view
    }

    func updateNSView(_ view: OutputWebView, context: Context) {
        context.coordinator.height = $height
        view.keepsPlace = late
        if view.pageZoom != zoom { view.pageZoom = zoom }
        if context.coordinator.loaded != html { load(view, context: context) }
    }

    private func load(_ view: OutputWebView, context: Context) {
        context.coordinator.loaded = html
        view.pageZoom = zoom
        // A web origin, so that scripts from the web can load, as in Jupyter.
        view.loadHTMLString(HTMLOutput.document(html), baseURL: URL(string: "https://pytoplasm.invalid/"))
    }

    static func dismantleNSView(_ view: OutputWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "size")
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        var height: Binding<CGFloat?>
        var loaded: String?
        init(height: Binding<CGFloat?>) { self.height = height }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let value = message.body as? Double, let view = message.webView else { return }
            tell(CGFloat(value), view)
        }

        /// Once more when the page is there, asked by the app itself.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript(HTMLOutput.measure) { [weak self, weak webView] value, _ in
                guard let self, let webView, let value = value as? Double else { return }
                tell(CGFloat(value), webView)
            }
        }

        private func tell(_ value: CGFloat, _ view: WKWebView) {
            if let loaded { HTMLOutput.heights[loaded.hashValue] = value }
            let shown = value * view.pageZoom
            guard height.wrappedValue.map({ abs($0 - shown) < 1 }) != true else { return }
            if let view = view as? OutputWebView { view.keepingPlace { height.wrappedValue = shown } } else { height.wrappedValue = shown }
        }

        /// Links open in the browser, not in the output.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.navigationType == .linkActivated, let url = action.request.url {
                // Only web and mail addresses. Others are not followed at all.
                if OutputLinks.opens(url) { NSWorkspace.shared.open(url) } else { NSSound.beep() }
                return .cancel
            }
            return .allow
        }

        /// `target="_blank"` and `window.open`.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url, OutputLinks.opens(url) { NSWorkspace.shared.open(url) }
            return nil
        }
    }
}

/// Lets the notebook scroll over it. Only sideways scrolling, for a wide table, stays in the output.
final class OutputWebView: WKWebView {
    /// Made after a jump past it. Taking its height above the selected cell, or above the screen, it does not move
    /// what one jumped to: the page scrolls by as much.
    var keepsPlace = false

    func keepingPlace(_ change: () -> Void) {
        guard let window, let scroll = enclosingScrollView else { return change() }
        let clip = scroll.contentView
        var screen = clip.bounds
        screen.origin.y += scroll.contentInsets.top
        func place(_ view: NSView) -> NSRect { clip.convert(view.bounds, from: view) }
        // One made at open also keeps the place once it is wholly above the screen: it can still be loading when one
        // jumps past it. On screen it does not, so that a notebook that opens stays at its top.
        guard keepsPlace || place(self).maxY <= screen.minY else { return change() }
        let selected = SelectedCellMark.marks.allObjects.first { $0.window === window && $0.enclosingScrollView === scroll && place($0).intersects(screen) }
        guard place(self).minY < (selected.map { place($0).minY } ?? screen.minY) else { return change() }
        // The selected cell stays where it is on screen, or else what comes after this page.
        let anchor = { selected.map { place($0).minY } ?? place(self).maxY }
        let before = anchor() - clip.bounds.minY
        change()
        window.contentView?.layoutSubtreeIfNeeded()
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: anchor() - before))
        scroll.reflectScrolledClipView(clip)
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}

/// Behind the selected cell, so that pages made late know where it is.
struct SelectedCellMark: NSViewRepresentable {
    @MainActor static let marks = NSHashTable<NSView>.weakObjects()

    func makeNSView(context: Context) -> NSView {
        let view = PassiveView()
        Self.marks.add(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class PassiveView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
