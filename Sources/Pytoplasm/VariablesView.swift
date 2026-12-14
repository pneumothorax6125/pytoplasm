import AppKit
import NotebookKit
import SwiftUI

/// The names the notebook's code defined, with their types, sizes and values. It refreshes after each run.
struct VariablesView: View {
    let notebook: Notebook
    /// Asks Python for them. Tests give their own.
    var load: (() async -> [Variable]?)?
    @State private var variables: [Variable]?
    /// Until Python has answered once. Nil variables then say nothing yet.
    @State private var loading = true
    /// The row the arrow keys are on.
    @State private var chosen: Variable.ID?
    @State private var filter = ""
    @State private var filtering = false
    @Environment(\.zoom) private var zoom

    static let width: CGFloat = 520
    private static let rowHeight: CGFloat = 30
    private static let mostRows = 12

    private var shown: [Variable] {
        let all = (variables ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let words = filter.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(words) || $0.type.localizedCaseInsensitiveContains(words) }
    }

    /// The name column is as wide as the longest name, within reason.
    private var nameWidth: CGFloat {
        let font = Theme.code(zoom * 12 / 13)
        let longest = (variables ?? []).map { ($0.name as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(180, max(60, ceil(longest)))
    }

    /// The variable whose whole value is shown, and that value once Python has given it.
    @State private var opened: Variable?
    @State private var detail: String?

    var body: some View {
        VStack(spacing: 0) {
            if let opened {
                detailHeader(opened)
                Divider().opacity(0.6)
                detailText
            } else {
                header
                Divider().opacity(0.6)
                content
            }
        }
        .frame(width: Self.width)
        .task(id: notebook.isBusy) {
            guard !notebook.isBusy else { return }
            variables = await (load ?? notebook.variables)()
            loading = false
        }
        .task(id: opened) {
            detail = nil
            guard let opened else { return }
            detail = await notebook.detail(of: opened.name) ?? opened.value
        }
    }

    private func detailHeader(_ variable: Variable) -> some View {
        HStack(spacing: 8) {
            Button { opened = nil } label: { Label("Variables", systemImage: "chevron.left") }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
            Spacer(minLength: 8)
            Text(variable.name).font(Font(Theme.code(1))).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            Text(variable.size.isEmpty ? variable.type : "\(variable.type) · \(variable.size)")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            Button("Copy", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(detail ?? variable.value, forType: .string)
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Copy the value").disabled(detail == nil)
        }
        .font(.system(size: 13 * SystemText.shared.scale))
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    @ViewBuilder private var detailText: some View {
        if let detail {
            // Both ways, as the rows of a table are not wrapped.
            ScrollView([.vertical, .horizontal]) {
                Text(detail).font(Font(Theme.code(zoom * 12 / 13))).textSelection(.enabled)
                    .fixedSize().padding(12)
                    .frame(minWidth: Self.width, minHeight: 360, alignment: .topLeading)
            }
            .frame(height: 360)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).frame(height: 360)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Variables").fontWeight(.semibold)
                if let variables, !variables.isEmpty {
                    Text("\(variables.count)").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer(minLength: 8)
            if let variables, variables.count > 5 { filterField }
        }
        .font(.system(size: 13 * SystemText.shared.scale))
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    /// AppKit's search field, for its glass, its clear button, Escape and VoiceOver's "search field",
    /// with the app's well in place of its bezel.
    private var filterField: some View {
        FilterField(text: $filter, focused: $filtering)
            .padding(.horizontal, 3).padding(.vertical, 2)
            .frame(width: 170)
            .modifier(FieldWell(focused: filtering, capsule: true))
    }

    @ViewBuilder private var content: some View {
        if let variables, !variables.isEmpty {
            let rows = shown
            if rows.isEmpty {
                Text("No names match “\(filter)”.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).frame(height: Self.rowHeight * 2)
            } else {
                // A list, so that the arrow keys move through it and Return shows the whole value.
                List(rows, selection: $chosen) { row in
                    VariableRow(variable: row, nameWidth: nameWidth, zoom: zoom, selected: chosen == row.id) { opened = row }
                        .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6))
                        .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, Self.rowHeight)
                .contextMenu(forSelectionType: Variable.ID.self) { ids in
                    if let row = rows.first(where: { ids.contains($0.id) }) {
                        Button("Show Whole Value") { opened = row }
                        Button("Copy Name") { Self.copy(row.name) }
                        Button("Copy Value") { Self.copy(row.value) }
                    }
                } primaryAction: { ids in
                    opened = rows.first { ids.contains($0.id) }
                }
                .scrollIndicators(rows.count > Self.mostRows ? .automatic : .never)
                // As tall as its rows, so that there are no empty ones below.
                .frame(height: CGFloat(min(rows.count, Self.mostRows)) * Self.rowHeight + 12)
            }
        } else if loading {
            ProgressView().controlSize(.small)
                .accessibilityLabel("Loading Variables")
                .frame(maxWidth: .infinity).frame(height: 180)
        } else {
            ContentUnavailableView(variables == nil ? "No Kernel" : "No Variables", systemImage: "equal",
                                   description: Text(variables == nil ? "Run a cell to see its variables here."
                                                                      : "The code has not defined any names yet."))
                .frame(height: 180)
        }
    }

    /// Without the address, which says nothing to a student: `<function f at 0x10b5>` is `<function f>`.
    static func short(_ value: String) -> String {
        value.replacing(#/ at 0x[0-9a-fA-F]+>/#, with: ">")
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct VariableRow: View {
    let variable: Variable
    let nameWidth: CGFloat
    let zoom: CGFloat
    let selected: Bool
    /// Shows the whole value.
    let open: () -> Void
    @State private var hovering = false

    private var kind: String { variable.size.isEmpty ? variable.type : "\(variable.type) · \(variable.size)" }

    var body: some View {
        let code = Font(Theme.code(zoom * 12 / 13))
        HStack(spacing: 12) {
            Text(variable.name).font(code).lineLimit(1).truncationMode(.middle)
                .frame(width: nameWidth, alignment: .leading)
            Text(kind)
                .font(.system(size: 11, weight: .medium)).monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Theme.fill, in: .capsule)
                .overlay { Capsule().strokeBorder(Theme.line) }
                .fixedSize()
            Text(VariablesView.short(variable.value)).font(code).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                .opacity(hovering ? 1 : 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .modifier(RowBed(selected: selected, hovering: hovering))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        // A click selects the row, as in any list. Double-click or Return shows the whole value.
        .help("Double-click to see all of it")
        .accessibilityAction(named: "Show Whole Value", open)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(variable.name), \(kind)")
        .accessibilityValue(variable.value)
    }
}

/// NSSearchField without its bezel: the well around it is the app's.
private struct FilterField: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool

    func makeNSView(context: Context) -> NSSearchField {
        let field = Field()
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12)
        field.placeholderString = "Filter"
        field.setAccessibilityLabel("Filter variables")
        field.sendsSearchStringImmediately = true
        field.delegate = context.coordinator
        field.focusChanged = { [weak coordinator = context.coordinator] has in
            // Later, as the field can take the keyboard during a SwiftUI update.
            DispatchQueue.main.async { coordinator?.parent.focused = has }
        }
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: FilterField
        init(_ parent: FilterField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }
    }

    /// Says when it takes the keyboard, not only with the first key typed.
    final class Field: NSSearchField {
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
}
