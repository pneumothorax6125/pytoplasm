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
    /// Topics practiced before that are still open, or were not looked at for a while. Offered, never pressed on.
    @State private var again: [String] = []
    @FocusState private var focused: Bool

    private var isBlank: Bool { request.allSatisfy(\.isWhitespace) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Practice Notebook").font(.headline)
            TextField("What do you want to practice? For example: list comprehensions, 8 exercises, medium. Or: the chain rule, a sheet to print", text: $request, axis: .vertical)
                .lineLimit(4...10).focused($focused)
                .disabled(writing != nil)
                .onSubmit(write)
                .padding(10)
                .modifier(FieldWell(focused: focused))
            if !again.isEmpty, writing == nil, isBlank {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Worth another go").font(.callout).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach(again, id: \.self) { topic in
                            Button(topic) {
                                request = topic
                                focused = true
                            }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small).lineLimit(1)
                            .help("Practice \(topic) again")
                        }
                    }
                }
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
        .onAppear {
            focused = true
            again = Self.again(in: root)
        }
        .onDisappear { writing?.cancel() }
    }

    /// A few at most, the open ones first, so that it stays a suggestion and does not become a list of what went wrong.
    static func again(in root: URL, now: Date = Date()) -> [String] {
        PracticeRecord.load(in: root).topics(now: now).filter { $0.state != .fresh }.prefix(3).map(\.name)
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
