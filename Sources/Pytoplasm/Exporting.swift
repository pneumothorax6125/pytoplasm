import AppKit
import NotebookKit
import UniformTypeIdentifiers

/// File > Export As: asks where, then writes the notebook as a script, a web page or a PDF.
@MainActor
enum Exporting {
    static func export(_ notebook: Notebook, as format: Export.Format) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = notebook.url.deletingPathExtension().lastPathComponent + "." + format.fileExtension
        panel.directoryURL = notebook.url.deletingLastPathComponent()
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .data]
        panel.canCreateDirectories = true
        let window = NSApp.keyWindow
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            Task { await write(notebook, as: format, to: url) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { done(panel.runModal()) }
    }

    static func write(_ notebook: Notebook, as format: Export.Format, to url: URL) async {
        do {
            switch format {
            case .python:
                try Data(Export.python(notebook).utf8).write(to: url, options: .atomic)
            case .html:
                guard let venv = notebook.venv else { throw ExportProblem("Python is not ready yet.") }
                try await Export.html(notebook.data, venv: venv).write(to: url, options: .atomic)
            case .pdf:
                guard Printing.pdf(notebook, to: url) else { throw ExportProblem("The PDF could not be written.") }
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not export \(notebook.url.lastPathComponent)"
            alert.informativeText = "\(error)"
            if let window = NSApp.keyWindow { alert.beginSheetModal(for: window, completionHandler: nil) } else { alert.runModal() }
        }
    }

    private struct ExportProblem: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
