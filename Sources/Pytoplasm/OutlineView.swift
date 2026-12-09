import NotebookKit
import SwiftUI

/// The notebook's headings, to see how it is built and to go to a part of it.
struct OutlineView: View {
    let notebook: Notebook
    let close: () -> Void

    var body: some View {
        let items = notebook.outline
        Group {
            if items.isEmpty {
                ContentUnavailableView("No Headings", systemImage: "list.bullet.indent",
                                       description: Text("Markdown cells that begin with # show here."))
                    .frame(height: 180)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        // Indented from the highest level that is there, so that a notebook of ## starts at the edge.
                        let top = items.map(\.level).min() ?? 1
                        ForEach(items) { item in OutlineRow(item: item, indent: item.level - top, selected: item.id == notebook.selection) {
                            notebook.show(item.id)
                            close()
                        } }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 420)
            }
        }
        .frame(width: 320)
    }
}

private struct OutlineRow: View {
    let item: Notebook.OutlineItem
    let indent: Int
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(item.title.isEmpty ? "Untitled" : item.title)
                .font(.system(size: 13 * SystemText.shared.scale, weight: indent == 0 ? .semibold : .regular))
                .foregroundStyle(indent < 2 ? .primary : .secondary)
                .lineLimit(1).truncationMode(.tail)
                .padding(.leading, CGFloat(indent) * 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).frame(height: 26)
                .background(selected ? Theme.accent.opacity(0.15) : Color.primary.opacity(hovering ? 0.06 : 0), in: .rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(item.title), heading level \(item.level)")
    }
}
