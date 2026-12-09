import AppKit
import NotebookKit
import SwiftUI
import WebKit

/// HTML and scripts from the kernel, such as styled tables and interactive charts, each in a page of its own.
/// The page is as tall as its content, so the notebook scrolls and not the page.
struct HTMLOutput: View {
    let html: String
    /// Whether its scripts run. Not those of output saved in a notebook that is not trusted yet.
    var scripts = true
    @State private var height: CGFloat = 1
    @Environment(\.zoom) private var zoom

    var body: some View {
        HTMLPage(html: html, scripts: scripts, zoom: zoom, height: $height)
            // Whether scripts run is set when the page's view is made.
            .id(scripts)
            .frame(height: max(1, height))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Tells the app how tall the page is. The app's own, so it also runs where the page's scripts do not.
    static let sizeScript = """
        (() => {
            let last = 0;
            const report = () => {
                if (!document.body) return;
                const h = Math.ceil(Math.max(document.body.scrollHeight, document.documentElement.scrollHeight,
                                             document.body.getBoundingClientRect().height));
                if (h !== last) { last = h; window.webkit.messageHandlers.size.postMessage(h); }
            };
            new ResizeObserver(report).observe(document.documentElement);
            window.addEventListener('load', report);
            document.addEventListener('DOMContentLoaded', () => { new ResizeObserver(report).observe(document.body); report(); });
            setInterval(report, 500);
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
    let zoom: CGFloat
    @Binding var height: CGFloat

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
        load(view, context: context)
        return view
    }

    func updateNSView(_ view: OutputWebView, context: Context) {
        context.coordinator.height = $height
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
        var height: Binding<CGFloat>
        var loaded: String?
        init(height: Binding<CGFloat>) { self.height = height }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let value = message.body as? Double, let view = message.webView else { return }
            let shown = CGFloat(value) * view.pageZoom
            if abs(height.wrappedValue - shown) >= 1 { height.wrappedValue = shown }
        }

        /// Once more when the page is there, asked by the app itself.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("Math.ceil(Math.max(document.body.scrollHeight, document.documentElement.scrollHeight))") { [weak self, weak webView] value, _ in
                guard let self, let webView, let value = value as? Double else { return }
                let shown = CGFloat(value) * webView.pageZoom
                if abs(self.height.wrappedValue - shown) >= 1 { self.height.wrappedValue = shown }
            }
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
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}
