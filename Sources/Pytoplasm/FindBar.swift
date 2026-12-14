import AppKit
import NotebookKit
import os
import SwiftUI

/// Find in the notebook. Floats over the page while it is open.
struct FindBar: View {
    @Bindable var finder: NotebookFinder
    private static let fieldWidth: CGFloat = 170
    /// Which field has the keyboard, for the rim that stands in for AppKit's focus ring.
    @State private var focused: Field?

    private enum Field { case find, replace }

    var body: some View {
        GlassEffectContainer {
            VStack(alignment: .leading, spacing: 2) {
                findRow
                if finder.showsReplace { replaceRow }
            }
            .padding(.leading, 8).padding(.trailing, 6).padding(.vertical, 4)
            .fixedSize()
            .glassEffect(.regular, in: .rect(cornerRadius: 17))
        }
        // A click beside the field must not reach the page below.
        .contentShape(.rect(cornerRadius: 17))
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Find in notebook")
    }

    private var findRow: some View {
            HStack(spacing: 2) {
                button(finder.showsReplace ? "Hide Replace" : "Show Replace", finder.showsReplace ? "chevron.down" : "chevron.right", enabled: true) {
                    finder.showsReplace.toggle()
                }
                // The count takes its room from the field, so the bar keeps one width.
                HStack(spacing: 6) {
                    FindField(label: "Find in Notebook", text: $finder.query, request: finder.focusRequests, claimFocus: finder.claimFocus,
                              submit: { if $0 { finder.previous() } else { finder.next() } }, close: finder.close,
                              focus: { focus(.find, $0) })
                    if !finder.summary.isEmpty {
                        Text(finder.summary).font(.system(size: Theme.size(11)).monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                    }
                }
                .frame(width: Theme.size(Self.fieldWidth))
                .modifier(FieldRim(on: focused == .find))
                Toggle(isOn: $finder.matchCase) {
                    Text("Aa").font(.system(size: Theme.size(11), weight: .semibold))
                }
                .toggleStyle(.button)
                .buttonBorderShape(.circle)
                .tint(Theme.accent)
                .help("Match Case")
                .accessibilityLabel("Match Case")
                button("Find Previous", "chevron.up") { finder.previous() }
                button("Find Next", "chevron.down") { finder.next() }
                button("Close Find", "xmark", enabled: true) { finder.close() }
            }
    }

    private var replaceRow: some View {
        HStack(spacing: 2) {
            Color.clear.frame(width: Theme.size(24), height: Theme.size(24))
            FindField(label: "Replace in Code", text: $finder.replacement, submit: { _ in finder.replace() }, close: finder.close,
                      focus: { focus(.replace, $0) })
                .frame(width: Theme.size(Self.fieldWidth))
                .modifier(FieldRim(on: focused == .replace))
            Button("Replace") { finder.replace() }.disabled(!finder.canReplace).padding(.trailing, 6)
            Button("All") { finder.replaceAll() }.disabled(!finder.canReplaceAll).help("Replace every match in code cells")
        }
        .buttonStyle(.borderless)
        .font(.system(size: Theme.size(12), weight: .medium))
        .tint(Theme.accent)
    }

    private func focus(_ field: Field, _ has: Bool) {
        if has { focused = field } else if focused == field { focused = nil }
    }

    private func button(_ title: String, _ symbol: String, enabled: Bool? = nil, action: @escaping () -> Void) -> some View {
        let enabled = enabled ?? !finder.matches.isEmpty
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: Theme.size(11), weight: .semibold))
                .foregroundStyle(Theme.accent.opacity(enabled ? 1 : 0.35))
                .frame(width: Theme.size(24), height: Theme.size(24)).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// The keyboard's place in a field whose focus ring is gone: the accent's rim, as on the app's other fields.
struct FieldRim: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        content.overlay {
            if on {
                RoundedRectangle(cornerRadius: Theme.Radius.chip)
                    .strokeBorder(Theme.accent.opacity(0.6), lineWidth: 2)
                    .padding(.horizontal, -4).padding(.vertical, -2)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// A text field that says when it takes the keyboard and when it gives it up.
/// Not controlTextDidBeginEditing: that comes with the first key typed, not with the click.
final class FocusReportingField: NSTextField {
    var focusChanged: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { focusChanged?(true) }
        return took
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        focusChanged?(false)
    }
}

/// The same, for a password.
final class FocusReportingSecureField: NSSecureTextField {
    var focusChanged: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { focusChanged?(true) }
        return took
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        focusChanged?(false)
    }
}

/// An AppKit field, so that taking the keyboard is certain and Shift-Return is seen.
private struct FindField: NSViewRepresentable {
    let label: String
    @Binding var text: String
    /// Changes when the field may have to take the keyboard.
    var request = 0
    /// Nil for a field that waits to be clicked.
    var claimFocus: (() -> Bool)?
    /// Return was pressed, with Shift or without.
    let submit: (Bool) -> Void
    let close: () -> Void
    /// The field took the keyboard, or gave it up.
    var focus: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusReportingField()
        // Later, as the field takes the keyboard during a SwiftUI update.
        field.focusChanged = { [weak coordinator = context.coordinator] has in
            DispatchQueue.main.async { coordinator?.parent.focus(has) }
        }
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.placeholderString = label
        field.setAccessibilityLabel(label)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        // Here, so that it follows the Mac's text size while the bar is open, as the bar around it does.
        let size = 13 * SystemText.shared.scale
        if field.font?.pointSize != size { field.font = .systemFont(ofSize: size) }
        if field.stringValue != text { field.stringValue = text }
        guard claimFocus?() == true else { return }
        // Not during a SwiftUI update.
        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window else { return }
            window.makeFirstResponder(field)
            field.selectText(nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: FindField
        init(_ parent: FindField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.submit(NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
            case #selector(NSResponder.cancelOperation(_:)):
                // Gives the keys back to the notebook.
                control.window?.makeFirstResponder(nil)
                parent.close()
            default: return false
            }
            return true
        }
    }
}

@MainActor
enum FindSelection {
    /// Finds the text selected in the window.
    static func use(in notebook: Notebook, window: NSWindow?) {
        guard let view = window?.firstResponder as? NSTextView, view.selectedRange().length > 0 else { return NSSound.beep() }
        let range = view.selectedRange()
        let place = (view as? CellTextView)?.cell.map { FindPlace(cell: $0.id) }
        notebook.finder.use((view.string as NSString).substring(with: range), at: place.map { FindMatch(place: $0, range: range) })
    }
}

/// A Text with its matches marked.
struct FoundText: View {
    let text: AttributedString
    let marks: FindMarks
    let finder: NotebookFinder

    var body: some View {
        Text(marked).background { if marks.current != nil { RevealAnchor(finder: finder, reveal: marks.reveal) } }
    }

    private var marked: AttributedString {
        var out = text
        for range in marks.ranges {
            guard let target = Range(range, in: out) else { continue }
            out[target].backgroundColor = Color(nsColor: range == marks.current ? Theme.currentMatch : Theme.match)
        }
        return out
    }
}

/// Scrolls the page to the text it lies behind.
struct RevealAnchor: NSViewRepresentable {
    let finder: NotebookFinder
    let reveal: Int

    func makeNSView(context: Context) -> NSView { PassiveView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { [weak view] in
            guard let view, view.window != nil, finder.claimReveal() else { return }
            PageScroll.reveal(view.bounds, in: view)
        }
    }

    private final class PassiveView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Keeps the page from staying to the side, further than it can be scrolled.
/// In AppKit, as SwiftUI does not see, or does not answer, every move of its scroll view.
struct PageGuard: NSViewRepresentable {
    let fits: Bool
    /// Where the page has to start.
    let edge: PageEdge

    func makeNSView(context: Context) -> Guard { Guard() }

    func updateNSView(_ view: Guard, context: Context) {
        view.fits = fits
        view.edge = edge
        view.correctSoon()
    }

    final class Guard: NSView {
        var fits = false
        weak var edge: PageEdge?
        private var waiting = false
        private var corrections = 0
        private var second: TimeInterval = 0
        private static let log = Logger(subsystem: "Pytoplasm", category: "page")

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil, let scroll = enclosingScrollView else { return }
            PageScroll.guards.setObject(self, forKey: scroll)
            // Bouncing past the edge would be corrected in every frame.
            scroll.horizontalScrollElasticity = .none
            scroll.contentView.postsBoundsChangedNotifications = true
            scroll.contentView.postsFrameChangedNotifications = true
            for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(moved), name: name, object: scroll.contentView)
            }
            // After every event, as a view above can move without telling.
            NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSWindow.didUpdateNotification, object: window)
            correctSoon()
        }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            correctSoon()
        }

        @objc private func moved() { correctSoon() }

        /// How far right of its place the page is on screen, and by how much it is wider than its space.
        /// Measured, as the insets of the scroll view can include a sidebar it is not under.
        fileprivate var place: (shift: CGFloat, excess: CGFloat)? {
            guard let window, let edge, edge.window === window else { return nil }
            let page = convert(bounds, to: nil), space = edge.convert(edge.bounds, to: nil)
            guard space.width > 0, page.width > 0 else { return nil }
            // Nothing is right of the page's space, so it ends with the window.
            let left = min(space.minX, (window.contentView?.bounds.width ?? space.maxX) - space.width)
            return (page.minX - left, max(0, page.width - space.width))
        }

        private var shift: CGFloat? {
            guard let place else { return nil }
            // A page that fits has one place. A wider one scrolls from its left edge to its right one.
            let off = place.shift - (fits ? 0 : max(-place.excess, min(0, place.shift)))
            return abs(off) > 0.5 ? off : nil
        }

        /// After the layout that moved it.
        func correctSoon() {
            guard !waiting, shift != nil else { return }
            waiting = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                waiting = false
                guard let shift, let scroll = enclosingScrollView else { return }
                // Never forever against something else that moves it.
                let now = ProcessInfo.processInfo.systemUptime
                if now - second > 1 { (second, corrections) = (now, 0) }
                corrections += 1
                guard corrections <= 60 else { return }
                let clip = scroll.contentView
                if corrections == 1 {
                    let frame = scroll.convert(scroll.bounds, to: nil), space = edge.map { $0.convert($0.bounds, to: nil) } ?? .zero
                    Self.log.notice("""
                        Page off by \(shift, privacy: .public), inset \(scroll.contentInsets.left, privacy: .public), \
                        clip \(clip.bounds.debugDescription, privacy: .public), scroll \(frame.debugDescription, privacy: .public), \
                        space \(space.debugDescription, privacy: .public)
                        """)
                }
                clip.scroll(to: NSPoint(x: clip.bounds.minX + shift, y: clip.bounds.minY))
                scroll.reflectScrolledClipView(clip)
            }
        }
    }
}

/// Lies where the page is shown, without scrolling with it.
final class PageEdge: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    struct Place: NSViewRepresentable {
        let edge: PageEdge
        func makeNSView(context: Context) -> PageEdge { edge }
        func updateNSView(_ view: PageEdge, context: Context) {}
    }
}

@MainActor
enum PageScroll {
    fileprivate static let guards = NSMapTable<NSScrollView, PageGuard.Guard>.weakToWeakObjects()

    /// Whether the page in the window is wide enough to be scrolled sideways.
    static func scrollSideways(by delta: CGFloat, in window: NSWindow) -> Bool {
        let pages = guards.objectEnumerator()?.allObjects as? [PageGuard.Guard] ?? []
        guard let page = pages.first(where: { $0.window === window }), !page.fits,
              let scroll = page.enclosingScrollView, let place = page.place else { return false }
        let clip = scroll.contentView
        // Until its left edge is at the left, or its right edge at the right.
        let x = clip.bounds.minX + place.shift - max(-place.excess, min(0, place.shift + delta))
        if x != clip.bounds.minX {
            clip.scroll(to: NSPoint(x: x, y: clip.bounds.minY))
            scroll.reflectScrolledClipView(clip)
        }
        return true
    }

    /// Scrolls every scroll view around the view, from the inside out, until the rectangle shows.
    static func reveal(_ rect: NSRect, in view: NSView) {
        var view = view, rect = rect
        while let scroll = view.enclosingScrollView, let document = scroll.documentView {
            let clip = scroll.contentView
            let target = document.convert(rect, from: view)
            let insets = scroll.contentInsets
            let page = NSRect(x: clip.bounds.minX + insets.left, y: clip.bounds.minY + insets.top,
                              width: clip.bounds.width - insets.left - insets.right,
                              height: clip.bounds.height - insets.top - insets.bottom)
            // The find bar covers the top of the page itself.
            let room = scroll.enclosingScrollView == nil ? min(64, page.height / 4) : 0
            var bounds = clip.bounds
            if target.minY < page.minY + room || target.maxY > page.maxY - room { bounds.origin.y += target.midY - page.midY }
            if target.minX < page.minX || target.maxX > page.maxX { bounds.origin.x += target.midX - page.midX }
            // Not only constrainBoundsRect: SwiftUI's lets the page go past its edges.
            var allowed = clip.constrainBoundsRect(bounds).origin
            allowed.x = max(-insets.left, min(allowed.x, document.frame.width + insets.right - bounds.width))
            allowed.y = max(-insets.top, min(allowed.y, document.frame.height + insets.bottom - bounds.height))
            if allowed != clip.bounds.origin {
                clip.scroll(to: allowed)
                scroll.reflectScrolledClipView(clip)
            }
            rect = scroll.convert(rect, from: view)
            view = scroll
        }
    }
}
