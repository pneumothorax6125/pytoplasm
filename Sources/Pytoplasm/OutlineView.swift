import NotebookKit
import SwiftUI

/// The notebook's headings, to see how it is built and to go to a part of it.
struct OutlineView: View {
    let notebook: Notebook
    let close: () -> Void
    /// The heading the arrow keys are on. Return or a click goes to it.
    @State private var chosen: Cell.ID?

    private static let rowHeight: CGFloat = 26
    /// Between the rows and the popover's edge.
    private static let margin: CGFloat = 10

    var body: some View {
        let items = notebook.outline
        Group {
            if items.isEmpty {
                ContentUnavailableView("No Headings", systemImage: "list.bullet.indent",
                                       description: Text("Markdown cells that begin with # show here."))
                    .frame(height: 180)
            } else {
                // Indented from the highest level that is there, so that a notebook of ## starts at the edge.
                let top = items.map(\.level).min() ?? 1
                // A list, so that the arrow keys move through it and Return goes, as in the Variables.
                List(items, selection: $chosen) { item in
                    OutlineRow(item: item, indent: item.level - top, selected: chosen == item.id)
                        // A click goes at once: this is a list to jump from, not one to pick in.
                        .simultaneousGesture(TapGesture().onEnded { go(item.id) })
                        .listRowInsets(EdgeInsets(top: 0, leading: Self.margin, bottom: 0, trailing: Self.margin))
                        .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, Self.rowHeight)
                .contextMenu(forSelectionType: Cell.ID.self) { _ in } primaryAction: { ids in
                    if let id = ids.first { go(id) }
                }
                .frame(height: min(CGFloat(items.count) * Self.rowHeight + 4, 420 - 2 * Self.margin))
                // Room between the rows and the popover's rounded edge, at the top and bottom as at the sides.
                // Around the list, which takes no margin of its own at the top.
                .padding(.vertical, Self.margin)
                .onAppear { chosen = items.first { $0.id == notebook.selection }?.id }
            }
        }
        .frame(width: 320)
    }

    private func go(_ id: Cell.ID) {
        notebook.show(id)
        close()
    }
}

private struct OutlineRow: View {
    let item: Notebook.OutlineItem
    let indent: Int
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        Text(item.title.isEmpty ? "Untitled" : item.title)
            .font(.system(size: 13 * SystemText.shared.scale, weight: indent == 0 ? .semibold : .regular))
            .foregroundStyle(indent < 2 ? .primary : .secondary)
            .lineLimit(1).truncationMode(.tail)
            .padding(.leading, CGFloat(indent) * 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .modifier(RowBed(selected: selected, hovering: hovering))
            .contentShape(.rect)
            .onHover { hovering = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel("\(item.title), heading level \(item.level)")
    }
}
