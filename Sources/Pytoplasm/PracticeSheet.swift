import NotebookKit
import SwiftUI

/// Asks what to practice, then writes the notebook.
struct PracticeSheet: View {
    let folder: URL
    /// The notebooks folder, with the student's profile.
    let root: URL
    let done: (Practice?) -> Void
    @State private var request = ""
    @State private var problem: String?
    @State private var writing: Task<Void, Never>?
    @State private var cells = 0
    @FocusState private var focused: Bool

    private var isBlank: Bool { request.allSatisfy(\.isWhitespace) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Practice Notebook").font(.headline)
            TextField("What do you want to practice? For example: list comprehensions, 8 exercises, medium. Or: the chain rule, a sheet to print", text: $request, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(4...10).focused($focused)
                .disabled(writing != nil)
                .onSubmit(write)
                .padding(10)
                .background(Theme.fill, in: .rect(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(focused ? Theme.accent.opacity(0.6) : Theme.line, lineWidth: focused ? 2 : 1)
                }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if writing != nil {
                    ProgressView().controlSize(.small)
                    Text(cells == 0 ? "Planning…" : "Writing cell \(cells)…").foregroundStyle(.secondary).monospacedDigit()
                } else {
                    Label(folder.lastPathComponent, systemImage: "folder").foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("Cancel", role: .cancel) {
                    writing?.cancel()
                    done(nil)
                }
                .keyboardShortcut(.cancelAction)
                Button("Create", action: write).keyboardShortcut(.defaultAction).disabled(isBlank || writing != nil)
            }
        }
        .padding(20)
        .frame(width: 440)
        .interactiveDismissDisabled(writing != nil)
        .onAppear { focused = true }
        .onDisappear { writing?.cancel() }
    }

    private func write() {
        guard !isBlank, writing == nil else { return }
        problem = nil
        cells = 0
        writing = Task {
            do {
                done(try await Practice.write(request, in: folder, root: root) { cells = $0 })
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
                writing = nil
                focused = true
            }
        }
    }
}
