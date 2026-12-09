import Foundation

/// A notebook in other formats. PDF is drawn by the app's own printing.
public enum Export {
    public enum Format: String, CaseIterable, Sendable {
        case python, html, pdf

        public var fileExtension: String {
            switch self {
            case .python: "py"
            case .html: "html"
            case .pdf: "pdf"
            }
        }

        public var title: String {
            switch self {
            case .python: "Python Script"
            case .html: "HTML"
            case .pdf: "PDF"
            }
        }
    }

    /// The code as a script, in the percent format that VS Code, Spyder and Jupytext read as cells.
    /// Markdown becomes comments, and IPython's `%` and `!` lines are left as comments, as they are not Python.
    @MainActor
    public static func python(_ notebook: Notebook) -> String {
        var parts: [String] = []
        for cell in notebook.cells {
            switch cell.kind {
            case .code:
                let lines = cell.source.components(separatedBy: "\n").map { line in
                    let code = line.trimmingCharacters(in: .whitespaces)
                    return code.hasPrefix("%") || code.hasPrefix("!") ? "# " + line : line
                }
                parts.append("# %%\n" + lines.joined(separator: "\n"))
            case .markdown:
                let lines = cell.source.components(separatedBy: "\n").map { $0.isEmpty ? "#" : "# " + $0 }
                parts.append("# %% [markdown]\n" + lines.joined(separator: "\n"))
            default:
                let lines = cell.source.components(separatedBy: "\n").map { $0.isEmpty ? "#" : "# " + $0 }
                parts.append("# %% [raw]\n" + lines.joined(separator: "\n"))
            }
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    /// A page with the outputs, by Jupyter's nbconvert from the environment's Python.
    public static func html(_ notebook: Data, venv: URL) async throws -> Data {
        let tool = venv.appendingPathComponent("bin/jupyter-nbconvert")
        guard FileManager.default.isExecutableFile(atPath: tool.path) else {
            throw KitError("HTML export needs nbconvert in \(venv.path). Install it with pip install nbconvert.")
        }
        return try await Task.detached {
            let process = Process()
            process.executableURL = tool
            process.arguments = ["--to", "html", "--stdin", "--stdout", "--log-level", "ERROR"]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "\(venv.path)/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
            process.environment = env
            let input = Pipe(), output = Pipe(), errors = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = errors
            try process.run()
            // Read while writing, or a large page would fill the pipe and both would wait.
            async let page = Task.detached { output.fileHandleForReading.readDataToEndOfFile() }.value
            async let problem = Task.detached { errors.fileHandleForReading.readDataToEndOfFile() }.value
            try input.fileHandleForWriting.write(contentsOf: notebook)
            try input.fileHandleForWriting.close()
            let (data, log) = await (page, problem)
            process.waitUntilExit()
            guard process.terminationStatus == 0, !data.isEmpty else {
                let message = String(decoding: log, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? ""
                throw KitError("nbconvert could not export the notebook. \(message)")
            }
            return data
        }.value
    }
}
