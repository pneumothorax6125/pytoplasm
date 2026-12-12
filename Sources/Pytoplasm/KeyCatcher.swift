import AppKit
import NotebookKit
import SwiftUI

/// Sends command-mode keys to the notebook wherever the keyboard focus is, except in text being edited.
struct KeyCatcher: NSViewRepresentable {
    let notebook: Notebook
    let zoom: Zoom

    func makeNSView(context: Context) -> CatcherView { CatcherView() }
    func updateNSView(_ view: CatcherView, context: Context) {
        view.notebook = notebook
        view.zoom = zoom
    }
    static func dismantleNSView(_ view: CatcherView, coordinator: ()) { view.stop() }

    final class CatcherView: NSView {
        weak var notebook: Notebook?
        weak var zoom: Zoom?
        private var keys = CommandKeys()
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .magnify, .scrollWheel]) { [weak self] event in
                guard let self else { return event }
                let handled = switch event.type {
                case .magnify: pinch(event)
                case .scrollWheel: scroll(event)
                default: handle(event, in: event.window)
                }
                return handled ? nil : event
            }
        }

        /// A trackpad scroll that zooms, until it and its momentum end. Letting go of Option does not make it scroll.
        private var scrollZooms = false
        private var wheel: CGFloat = 0
        private var lastStep: TimeInterval = 0

        /// Shift scrolls the page sideways, Option zooms it.
        private func scroll(_ event: NSEvent) -> Bool {
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) { scrollZooms = false }
            if scrollZooms, !event.phase.isEmpty || !event.momentumPhase.isEmpty {
                if event.phase.contains(.ended) || event.phase.contains(.cancelled) { zoom?.endPinch() }
                else if !event.phase.isEmpty { zoomBy(event) }
                return true
            }
            guard let window, event.window === window, window.attachedSheet == nil,
                  bounds.contains(convert(event.locationInWindow, from: nil)) else { return false }
            switch event.modifierFlags.intersection([.shift, .command, .option, .control]) {
            case .shift:
                // macOS turns most wheels sideways itself when Shift is down, but not all.
                let sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
                return PageScroll.scrollSideways(by: event.hasPreciseScrollingDeltas ? sideways : sideways * 12, in: window)
            case .option:
                if event.phase.isEmpty { // A mouse wheel, or momentum of a scroll that did not zoom.
                    if event.momentumPhase.isEmpty { step(event) }
                    return true
                }
                guard event.scrollingDeltaY != 0 else { return true }
                scrollZooms = true
                zoom?.beginPinch()
                zoomBy(event)
                return true
            default: return false
            }
        }

        /// Above zero away from the hand, whichever way the system scrolls.
        private func away(_ event: NSEvent) -> CGFloat {
            event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        }

        private func zoomBy(_ event: NSEvent) { zoom?.changePinch(by: away(event) * 0.005) }

        /// One stop for a notch of the wheel.
        private func step(_ event: NSEvent) {
            let delta = away(event)
            guard delta != 0 else { return }
            if event.timestamp - lastStep > 0.4 || wheel * delta < 0 { wheel = 0 }
            wheel += event.hasPreciseScrollingDeltas ? delta / 24 : (delta > 0 ? 1 : -1)
            guard abs(wheel) >= 1, event.timestamp - lastStep > 0.08 else { return }
            if wheel > 0 { zoom?.zoomIn() } else { zoom?.zoomOut() }
            wheel = 0
            lastStep = event.timestamp
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// Here rather than in a SwiftUI gesture, so pinching also works over the text editors.
        private func pinch(_ event: NSEvent) -> Bool {
            guard let zoom else { return false }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                zoom.endPinch()
                return true
            }
            guard event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) else { return false }
            if event.phase.contains(.began) { zoom.beginPinch() }
            zoom.changePinch(by: event.magnification)
            return true
        }

        func handle(_ event: NSEvent, in window: NSWindow?) -> Bool {
            guard let notebook, let window, window === self.window, window.attachedSheet == nil else { return false }
            // Command-= zooms in as the menu's Command-Plus does, which on most keyboards needs Shift. Also while editing.
            if event.modifierFlags.intersection([.shift, .command, .option, .control]) == .command,
               event.charactersIgnoringModifiers == "=", let zoom {
                if zoom.canZoomIn { zoom.zoomIn() }
                return true
            }
            guard notebook.editing == nil else { return false }
            let focus = window.firstResponder
            // Keys typed in the tutor's text must not change the notebook.
            if let text = focus as? NSTextView, text.isEditable || text is TutorTextView { return false }
            let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])

            switch event.keyCode {
            case 53: // Escape
                guard flags.isEmpty, notebook.finder.isOpen else { return false }
                notebook.finder.close()
                return true
            case 36, 76: // Return
                if event.isARepeat { return true }
                if flags == .shift { notebook.runSelected(advance: true) }
                else if flags == .command || flags == .control { notebook.runSelected(advance: false) }
                else if flags == .option { notebook.runSelectedAndInsert() }
                else if flags.isEmpty, !(focus is NSControl), let cell = notebook.selectedCell { notebook.edit(cell) }
                else { return false }
                return true
            case 126, 125: // Up, Down. The sidebar keeps its own arrow keys.
                guard flags.isEmpty || flags == .shift, !(focus is NSControl) else { return false }
                let offset = event.keyCode == 126 ? -1 : 1
                if flags == .shift { notebook.extendSelection(offset: offset) } else { notebook.select(offset: offset) }
                return true
            case 123, 124: // Left folds the section the cell is in, Right shows it again.
                guard flags.isEmpty, !(focus is NSControl), !(focus is NSTextView) else { return false }
                return event.keyCode == 123 ? notebook.foldSelected() : notebook.unfoldSelected()
            default:
                // The cells' own undo, and all of them selected. In a text field these keys stay its own.
                if flags.contains(.command), flags.isSubset(of: [.command, .shift]), !(focus is NSControl), !(focus is NSTextView) {
                    switch (event.charactersIgnoringModifiers?.lowercased(), flags.contains(.shift)) {
                    case ("z", false): notebook.undo(); return true
                    case ("z", true): notebook.redo(); return true
                    case ("a", false): notebook.selectAll(); return true
                    default: return false
                    }
                }
                guard flags.isSubset(of: .shift), let typed = event.charactersIgnoringModifiers else { return false }
                return keys.handle(typed, shift: flags == .shift, isRepeat: event.isARepeat, in: notebook)
            }
        }
    }
}
