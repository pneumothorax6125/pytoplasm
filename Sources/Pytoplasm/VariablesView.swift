import AppKit
import NotebookKit
import SwiftUI

/// The names the notebook's code defined, with their types, sizes and values. It refreshes after each run.
struct VariablesView: View {
    let notebook: Notebook
    @State private var variables: [Variable]?
    @State private var filter = ""
    @FocusState private var filtering: Bool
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
            variables = await notebook.variables()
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

    private var filterField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
            TextField("Filter", text: $filter).textFieldStyle(.plain).focused($filtering)
                .onExitCommand { filter = "" }
            if !filter.isEmpty {
                Button { filter = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Clear the filter").accessibilityLabel("Clear the filter")
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 9).padding(.vertical, 4)
        .frame(width: 170)
        .background(Theme.fill, in: .capsule)
        // The keyboard's place, as the focus ring is gone.
        .overlay { Capsule().strokeBorder(filtering ? Theme.accent.opacity(0.6) : Theme.line, lineWidth: filtering ? 2 : 1) }
    }

    @ViewBuilder private var content: some View {
        if let variables, !variables.isEmpty {
            let rows = shown
            if rows.isEmpty {
                Text("No names match “\(filter)”.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).frame(height: Self.rowHeight * 2)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in VariableRow(variable: row, nameWidth: nameWidth, zoom: zoom) { opened = row } }
                    }
                    .padding(6)
                }
                .scrollIndicators(rows.count > Self.mostRows ? .automatic : .never)
                // As tall as its rows, so that there are no empty ones below.
                .frame(height: CGFloat(min(rows.count, Self.mostRows)) * Self.rowHeight + 12)
            }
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
}

private struct VariableRow: View {
    let variable: Variable
    let nameWidth: CGFloat
    let zoom: CGFloat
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
        .background(Color.primary.opacity(hovering ? 0.06 : 0), in: .rect(cornerRadius: 7))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onTapGesture(perform: open)
        .help("Click to see all of it")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Show Whole Value", open)
        .contextMenu {
            Button("Show Whole Value", action: open)
            Button("Copy Name") { copy(variable.name) }
            Button("Copy Value") { copy(variable.value) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(variable.name), \(kind)")
        .accessibilityValue(variable.value)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
