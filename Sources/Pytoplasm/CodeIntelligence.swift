import AppKit
import NotebookKit
import SwiftUI

/// The help with writing code. Each is off until it is switched on in Settings, so that someone who is
/// learning writes the code alone.
enum CodeAid: String, CaseIterable, Identifiable {
    case completion = "CodeCompletion"
    case help = "CodeHelp"
    case lineNumbers = "CodeLineNumbers"
    case errors = "CodeErrors"
    case formatter = "CodeFormatter"
    case definition = "CodeDefinition"

    var id: String { rawValue }

    /// Read when it is needed, so that a switch works at once.
    var isOn: Bool { UserDefaults.standard.bool(forKey: rawValue) }

    var title: String {
        switch self {
        case .completion: "Completion with Tab"
        case .help: "Help with Shift-Tab"
        case .lineNumbers: "Line numbers"
        case .errors: "Underline syntax errors"
        case .formatter: "Format Cell"
        case .definition: "Jump to definition"
        }
    }

    var detail: String {
        switch self {
        case .completion: "After a name or a dot, Tab offers how it can go on. Python must be running."
        case .help: "After a name or inside a call, Shift-Tab shows its documentation."
        case .lineNumbers: "Beside the code of every cell."
        case .errors: "Marks the first place that is not written as Python expects, shortly after you stop typing."
        case .formatter: "Adds a command to the Cell menu that tidies the code with black or ruff."
        case .definition: "Command-click a name, or choose it from the menu, to go to where the notebook defines it."
        }
    }
}

/// Runs the Python of the notebooks' environment for a short job, such as checking or formatting a cell.
enum PythonTool {
    struct Result: Sendable {
        let status: Int32
        let output: String
        let errors: String
    }

    private final class Box: @unchecked Sendable { var data = Data() }

    /// Nil if Python could not be started.
    static func run(_ python: URL, _ arguments: [String], input: String = "", in folder: URL? = nil) async -> Result? {
        await Task.detached(priority: .utility) { runNow(python, arguments, input: input, in: folder) }.value
    }

    /// Waits for Python, so not on the main thread.
    nonisolated static func runNow(_ python: URL, _ arguments: [String], input: String = "", in folder: URL? = nil) -> Result? {
        do {
            guard FileManager.default.isExecutableFile(atPath: python.path) else { return nil }
            let process = Process(), out = Pipe(), err = Pipe(), into = Pipe()
            process.executableURL = python
            process.arguments = arguments
            process.currentDirectoryURL = folder
            process.standardOutput = out
            process.standardError = err
            process.standardInput = into
            do { try process.run() } catch { return nil }
            // Both are read while it runs, as a full pipe would make it wait for ever.
            let errors = Box(), reading = DispatchGroup()
            DispatchQueue.global(qos: .utility).async(group: reading) { errors.data = err.fileHandleForReading.readDataToEndOfFile() }
            let writing = DispatchGroup()
            DispatchQueue.global(qos: .utility).async(group: writing) {
                try? into.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                try? into.fileHandleForWriting.close()
            }
            let output = out.fileHandleForReading.readDataToEndOfFile()
            reading.wait()
            writing.wait()
            process.waitUntilExit()
            return Result(status: process.terminationStatus, output: String(decoding: output, as: UTF8.self),
                          errors: String(decoding: errors.data, as: UTF8.self))
        }
    }

    /// The first syntax error of a cell, or nil.
    static func check(_ source: String, python: URL) async -> CodeLookup.SyntaxError? {
        guard let result = await run(python, ["-I", "-c", CodeLookup.checker], input: source), result.status == 0 else { return nil }
        return CodeLookup.syntaxError(from: result.output, in: source)
    }

    enum Formatted {
        case code(String)
        case failed(String)
    }

    /// With black, or with ruff if black is not installed.
    static func format(_ source: String, python: URL) async -> Formatted {
        var missing = 0
        for arguments in [["-m", "black", "-q", "-"], ["-m", "ruff", "format", "-"]] {
            guard let result = await run(python, arguments, input: source) else { return .failed("Python could not be started.") }
            if result.status == 0 {
                var code = result.output
                while code.last?.isNewline == true { code.removeLast() }
                return .code(code)
            }
            if result.errors.contains("No module named") { missing += 1; continue }
            // Mostly a mistake in the code, which the formatter cannot read.
            let line = result.errors.split(separator: "\n").last.map(String.init) ?? "The code could not be read."
            return .failed("Could not format the cell. \(line.prefix(200))")
        }
        return .failed(missing == 2 ? "Formatting needs black or ruff. Install one under Settings > Python > Packages." : "Could not format the cell.")
    }
}

/// Where the caret goes in a cell that is about to be edited, after a jump to a definition.
@MainActor
enum CodeJump {
    static var pending: (cell: UUID, range: NSRange)?

    /// Goes to where the notebook defines the name at a place in a cell's code.
    static func go(from view: CellTextView, at location: Int) {
        guard let notebook = view.notebook, let cell = view.cell, let from = notebook.cells.firstIndex(where: { $0 === cell }),
              let name = CodeLookup.name(at: location, in: view.string),
              let place = CodeLookup.definition(of: name, in: notebook.cells.map { $0.kind == .code ? $0.source : "" }, from: from)
        else { return NSSound.beep() }
        let target = notebook.cells[place.cell]
        if target === cell { return view.show(place.range) }
        pending = (target.id, place.range)
        notebook.show(target.id)
        notebook.edit(target)
    }
}

extension CellActions {
    /// Formats the selected code cells. Each can be undone.
    static func format(_ notebook: Notebook, state: AppState) {
        let cells = notebook.selectedCells.filter { $0.kind == .code && $0.run == .none && !$0.source.isEmpty }
        guard !cells.isEmpty else { return NSSound.beep() }
        let python = state.python
        Task {
            for cell in cells {
                let source = cell.source
                switch await PythonTool.format(source, python: python) {
                // Not over what was typed meanwhile.
                case .code(let code): if cell.source == source { notebook.rewrite(cell, as: code, name: "Format Cell") }
                case .failed(let message):
                    state.problem = message
                    return
                }
            }
        }
    }
}

/// Settings > Code Intelligence.
struct CodeAidSettings: View {
    var body: some View {
        Section {
            ForEach(CodeAid.allCases) { aid in AidToggle(aid: aid) }
        } header: {
            Text("Code Intelligence")
        } footer: {
            Text("All of these are off at first, so that you write the code yourself. Switch on only what you want to lean on.")
                .foregroundStyle(.secondary)
        }
    }

    private struct AidToggle: View {
        let aid: CodeAid
        @AppStorage private var isOn: Bool

        init(aid: CodeAid) {
            self.aid = aid
            _isOn = AppStorage(wrappedValue: false, aid.rawValue)
        }

        var body: some View {
            Toggle(isOn: $isOn) {
                Text(aid.title)
                Text(aid.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
