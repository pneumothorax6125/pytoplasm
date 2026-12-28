import NotebookKit
import ShellCore
import SwiftUI

/// What is offered under a cell that failed, so that the next step is one click away and need not be known:
/// the tutor's explanation of the error, a missing package, or a hint for a practice exercise.
struct CellHelp: View {
    let notebook: Notebook
    let cell: Cell
    @Environment(\.zoom) private var zoom
    @State private var installing = false

    /// Packages go into this Mac's Python. A server elsewhere has its own.
    private var installs: Bool { RemoteServer.address == nil && AppState.shared.hasPython }

    var body: some View {
        HStack(spacing: 6 * zoom) {
            if cell.checkIsOpen {
                // Not the error's explanation, which would give the exercise away.
                button("Get a Hint", "lightbulb", help: "Asks the tutor for a hint, not the solution. Ask again for the next one.") {
                    ask(CellError.hintQuestion)
                }
            } else if let error = cell.failure {
                if let package = error.missingPackage, installs {
                    button(installing ? "Installing \(package)…" : "Install \(package)", "arrow.down.circle",
                           help: "Adds \(package) to the notebooks’ Python, then runs this cell again.") { install(package) }
                        .disabled(installing)
                }
                button("Explain This Error", "eyeglasses", help: "Asks the tutor what the error means and where it comes from.") {
                    ask(error.question(after: notebook.tutor.exchanges.map(\.question)))
                }
            }
        }
        .padding(.horizontal, 6 * zoom)
    }

    private func button(_ title: String, _ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12 * zoom))
        }
        // As the app's other buttons that stand for the next step: prominent glass in the accent.
        .buttonStyle(.glassProminent).buttonBorderShape(.capsule).tint(Theme.accent).controlSize(.small)
        .help(help)
    }

    /// Opens the tutor on the cell and asks. If it is answering something else, the panel opens with the cell
    /// attached, for the student to ask when it is done.
    private func ask(_ question: String) {
        TutorAsk.openCell(notebook, cell)
        notebook.tutor.ask(question, in: notebook)
    }

    private func install(_ package: String) {
        guard !installing else { return }
        installing = true
        let python = AppState.shared.python
        Task {
            let problem = await PythonEnvironment.install(package, python: python)
            installing = false
            if let problem {
                AppState.shared.problem = problem
            } else {
                AppState.shared.notice = "Installed \(package)."
                // An import that failed can be tried again in the same Python.
                if cell.run == .none, notebook.cells.contains(where: { $0 === cell }) { notebook.run([cell]) }
            }
        }
    }
}
