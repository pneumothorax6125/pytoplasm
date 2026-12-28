import AppKit
import NotebookKit
import SwiftUI

/// What the menus do that needs to know where the caret is.
@MainActor
enum CellActions {
    /// Splits the cell being edited at its caret.
    static func split(_ notebook: Notebook) {
        guard let view = NSApp.keyWindow?.firstResponder as? CellTextView, let cell = view.cell, view.notebook === notebook else { return NSSound.beep() }
        notebook.split(cell, at: view.selectedRange().location)
    }
}

/// Menu keys chosen apart from the ones macOS gives every app.
enum MenuKeys {
    /// Command-T, which no menu here has for tabs or fonts. Not Option-Command-T, which is View > Show Toolbar.
    static let tutor = KeyboardShortcut("t", modifiers: .command)
    /// Not Shift-Command-/, which is Help's search. Also left to commenting code where the slash needs Shift.
    static let keyboardShortcuts = KeyboardShortcut("/", modifiers: [.command, .option])
}

/// Help > Keyboard Shortcuts: the keys of the notebook, most of which are single letters and so cannot be in the menus.
struct ShortcutsView: View {
    static let windowID = "shortcuts"

    struct Group: Identifiable {
        let title: String
        let rows: [(keys: String, what: String)]
        var id: String { title }
    }

    /// As the code handles them, in CommandKeys, KeyCatcher and CellTextView.
    static let groups: [Group] = [
        Group(title: "Run", rows: [
            ("⇧ Return", "Run and select the next cell"),
            ("⌘ Return", "Run and stay on the cell"),
            ("⌥ Return", "Run and insert a cell below"),
            ("⌘ .", "Interrupt"),
            ("I  I", "Interrupt"),
        ]),
        Group(title: "Move Between Cells", rows: [
            ("↑  ↓", "Select the cell above or below"),
            ("K  J", "Select the cell above or below"),
            ("⇧ ↑  ⇧ ↓", "Select several cells"),
            ("⇧ K  ⇧ J", "Select several cells"),
            ("⇧ Click", "Select every cell up to the clicked one"),
            ("←  →", "Fold the section the cell is in, or show it again"),
            ("⌘ A", "Select all cells"),
            ("Return", "Edit the selected cell"),
            ("Esc", "Stop editing"),
        ]),
        Group(title: "Change Cells", rows: [
            ("A", "Insert a cell above"),
            ("B", "Insert a cell below"),
            ("D  D", "Delete the selected cells"),
            ("Z", "Undo the last change to the cells"),
            ("⇧ Z", "Redo"),
            ("X  C  V", "Cut, copy, paste below"),
            ("⇧ V", "Paste above"),
            ("⇧ M", "Merge the selected cells, or with the one below"),
            ("⌃ ⇧ −", "Split the cell at the cursor"),
            ("⌃ ⌘ ↑  ⌃ ⌘ ↓", "Move the selected cells up or down"),
        ]),
        Group(title: "Cell Type", rows: [
            ("Y", "Code"),
            ("M", "Markdown"),
            ("R", "Raw"),
            ("1 … 6", "Markdown heading of that level"),
        ]),
        Group(title: "While Editing", rows: [
            ("Tab", "Indent"),
            ("⇧ Tab", "Unindent"),
            ("⌘ /", "Comment or uncomment"),
            ("⌘ B", "Add or remove a breakpoint"),
            ("⌘ F", "Find"),
            ("⌥ ⌘ F", "Find and replace"),
        ]),
        Group(title: "Debugger", rows: [
            ("⌃ ⌘ Y", "Continue"),
            ("⇧ ⌘ O", "Step over"),
            ("⇧ ⌘ I", "Step into"),
            ("⇧ ⌘ U", "Step out"),
        ]),
        Group(title: "View", rows: [
            ("⌘ T", "Show or hide the tutor"),
            ("⇧ ⌘ A", "Ask the tutor about the cell"),
            ("⌥ ⌘ P", "Page view"),
            ("⌘ +  ⌘ −  ⌘ 0", "Zoom in, zoom out, actual size"),
            ("S", "Save"),
        ]),
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .top), GridItem(.flexible(), alignment: .top)], spacing: 22) {
                ForEach(Self.groups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.title).font(.headline)
                        ForEach(Array(group.rows.enumerated()), id: \.offset) { _, row in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(row.keys).font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit()
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Theme.fill, in: .rect(cornerRadius: Theme.Radius.chip))
                                    .overlay { RoundedRectangle(cornerRadius: Theme.Radius.chip).strokeBorder(Theme.line) }
                                    .fixedSize()
                                Text(row.what).font(.system(size: 13)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(24)
        }
        .frame(width: 680, height: 560)
    }
}
