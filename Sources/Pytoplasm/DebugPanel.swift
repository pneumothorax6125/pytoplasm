import NotebookKit
import SwiftUI

/// While the debugger is on: the buttons to go on and step, and, at a breakpoint, the call stack and the variables.
struct DebugPanel: View {
    let notebook: Notebook
    private var debugger: Debugger { notebook.debugger }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "ant.fill").foregroundStyle(.secondary)
                Text(status).font(.callout.weight(.medium)).lineLimit(1)
                Spacer(minLength: 12)
                Group {
                    Button("Continue", systemImage: "play.fill") { Task { await debugger.resume() } }
                        .keyboardShortcut("y", modifiers: [.command, .control])
                        .help("Continue (Control-Command-Y)")
                    Button("Step Over", systemImage: "arrow.turn.down.right") { Task { await debugger.stepOver() } }
                        // Letters, not F6–F8: on many keyboards those are media keys.
                        .keyboardShortcut("o", modifiers: [.command, .shift])
                        .help("Step over (Shift-Command-O)")
                    Button("Step Into", systemImage: "arrow.down.to.line") { Task { await debugger.stepIn() } }
                        .keyboardShortcut("i", modifiers: [.command, .shift])
                        .help("Step into (Shift-Command-I)")
                    Button("Step Out", systemImage: "arrow.up.to.line") { Task { await debugger.stepOut() } }
                        .keyboardShortcut("u", modifiers: [.command, .shift])
                        .help("Step out (Shift-Command-U)")
                }
                .labelStyle(.iconOnly)
                .disabled(debugger.stopped == nil)
                Divider().frame(height: 16)
                Button("Stop Debugging", systemImage: "xmark") { Task { await notebook.setDebugging(false) } }
                    .labelStyle(.iconOnly)
                    .help("Turn the debugger off")
            }
            .buttonStyle(.borderless)

            if let stop = debugger.stopped {
                HStack(alignment: .top, spacing: 12) {
                    // A list the arrow keys move through. Choosing a frame shows its variables.
                    List(stop.frames, selection: Binding(get: { debugger.frame?.id }, set: { choose($0, in: stop) })) { frame in
                        FrameRow(name: frame.name, place: place(frame), selected: debugger.frame?.id == frame.id)
                    }
                    .frame(width: 200)
                    .modifier(Well())
                    List(debugger.variables) { value in DebugValueRow(debugger: debugger, value: value) }
                        .modifier(Well())
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .frame(height: 180)
            }
        }
        .padding(12)
        .glassEffect(.regular, in: Theme.floatingShape)
        .frame(maxWidth: 720)
    }

    /// A frame of the call stack, with the app's selection rather than AppKit's.
    private struct FrameRow: View {
        let name: String
        let place: String
        let selected: Bool
        @State private var hovering = false

        var body: some View {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.callout.monospaced())
                Text(place).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .modifier(RowBed(selected: selected, hovering: hovering))
            .onHover { hovering = $0 }
            .accessibilityElement(children: .combine)
        }
    }

    /// Lists are content, so they sit in a painted well cut into the glass, not on the glass itself.
    private struct Well: ViewModifier {
        func body(content: Content) -> some View {
            content
                .padding(.vertical, 4)
                .background(Theme.fill, in: .rect(cornerRadius: Theme.Radius.well))
                .overlay { RoundedRectangle(cornerRadius: Theme.Radius.well).strokeBorder(Theme.line) }
        }
    }

    private var status: String {
        if let top = debugger.stopped?.top { return "Paused in \(top.name), line \(top.line)" }
        return notebook.isBusy ? "Running…" : "Debugger on. Add breakpoints with Command-B."
    }

    /// Shows the variables of the frame chosen in the list.
    private func choose(_ id: Debugger.Frame.ID?, in stop: Debugger.Stop) {
        guard let frame = stop.frames.first(where: { $0.id == id }) else { return }
        Task { await debugger.show(frame) }
    }

    private func place(_ frame: Debugger.Frame) -> String {
        if let cell = frame.cell, let index = notebook.cells.firstIndex(where: { $0.id == cell }) {
            return "Cell \(index + 1), line \(frame.line)"
        }
        return "\((frame.file as NSString).lastPathComponent):\(frame.line)"
    }
}

/// A variable, which opens to show its members.
private struct DebugValueRow: View {
    let debugger: Debugger
    let value: Debugger.Value
    @State private var open = false
    @State private var children: [Debugger.Value]?

    var body: some View {
        if value.reference > 0 {
            DisclosureGroup(isExpanded: $open) {
                ForEach(children ?? []) { DebugValueRow(debugger: debugger, value: $0) }
            } label: { label }
            .task(id: open) {
                guard open, children == nil else { return }
                children = (try? await debugger.children(value.reference)) ?? []
            }
        } else {
            label
        }
    }

    private var label: some View {
        HStack(spacing: 8) {
            Text(value.name).font(.callout.monospaced())
            Text(value.type).font(.caption).foregroundStyle(.tertiary)
            Spacer(minLength: 8)
            Text(value.value).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                .help(value.value)
        }
    }
}
