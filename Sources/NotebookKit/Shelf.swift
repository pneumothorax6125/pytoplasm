import Foundation

/// The notebooks and folders Claude makes, reads and writes in the notebooks folder, besides the one the student has open.
@MainActor
final class Shelf {
    /// A cell of such a notebook as Claude knows it. Its number is its place in the list.
    private struct Known {
        var source: String
        /// Not left out for its length.
        var whole: Bool
    }

    let root: URL
    /// By the notebook's path inside the notebooks folder.
    private var known: [String: [Known]] = [:]
    /// A notebook or a folder that was not there before.
    var onMade: (Tutor.Made) -> Void = { _ in }
    /// A notebook's path, and how many cells were written into it.
    var onCells: (String, Int) -> Void = { _, _ in }

    init(root: URL) { self.root = root }

    static let definitions: [JSON] = [
        .dict([
            "name": .string("new_notebook"),
            "description": .string("Makes a new notebook in the student's notebooks folder, and makes any folders on its path. Use it when they ask for a new notebook, or for a whole set of material such as a practice set or a worksheet, unless they ask for it in the open notebook. The open notebook is not changed. It makes the notebook with its first cell, usually a Markdown cell with the title. Then add every further cell with write_cell, giving `notebook` and `after`, one call for each cell, so that the student sees it grow and nothing is lost if you are cut off. Afterwards, say in a sentence where you put it."),
            // Plain text like write_cell's, not a list of cells: after writing text inside a list, Claude goes on
            // escaping the text of the cells that follow, which then show \n instead of new lines.
            "inputSchema": .dict([
                "type": .string("object"), "additionalProperties": .bool(false), "required": .array([.string("path"), .string("kind"), .string("source")]),
                "properties": .dict([
                    "path": .dict(["type": .string("string"), "description": .string("Where it goes, inside the notebooks folder, without .ipynb, such as \"ML math/Warm-up\". Folders are separated by /.")]),
                    "kind": .dict(["type": .string("string"), "enum": .array([.string("code"), .string("markdown")]), "description": .string("Of its first cell.")]),
                    "source": .dict(["type": .string("string"), "description": .string("The text of its first cell.")]),
                ]),
            ]),
        ]),
        .dict([
            "name": .string("new_folder"),
            "description": .string("Makes an empty folder in the student's notebooks folder, with any folders on its path. Not needed before new_notebook, which makes its own."),
            "inputSchema": .dict([
                "type": .string("object"), "additionalProperties": .bool(false), "required": .array([.string("path")]),
                "properties": .dict(["path": .dict(["type": .string("string"), "description": .string("Inside the notebooks folder, such as \"ML math/Week 2\".")])]),
            ]),
        ]),
        .dict([
            "name": .string("read_notebook"),
            "description": .string("Reads another notebook in the student's notebooks folder, with its outputs and the numbers of its cells. Use it before you change a notebook that you did not make in this conversation, and again when you are told that it was changed. Not for the open notebook, which comes with the questions."),
            "inputSchema": .dict([
                "type": .string("object"), "additionalProperties": .bool(false), "required": .array([.string("path")]),
                "properties": .dict(["path": .dict(["type": .string("string"), "description": .string("Inside the notebooks folder, without .ipynb, such as \"ML math/Warm-up\".")])]),
            ]),
        ]),
    ]

    var tools: [ClaudeSession.Tool] {
        [
            ClaudeSession.Tool(name: "new_notebook", definition: Self.definitions[0]) { [weak self] in self?.make($0, notebook: true) ?? Self.closed },
            ClaudeSession.Tool(name: "new_folder", definition: Self.definitions[1]) { [weak self] in self?.make($0, notebook: false) ?? Self.closed },
            ClaudeSession.Tool(name: "read_notebook", definition: Self.definitions[2]) { [weak self] in self?.read($0) ?? Self.closed },
        ]
    }

    private static let closed = ("The notebooks folder is closed.", failed: true)

    // MARK: Where a path leads

    private static let help = "Give a path inside the notebooks folder, such as \"ML math/Warm-up\", without .. in it."

    /// The names on a path, each one a file can have. Nil for a path that leaves the notebooks folder or names nothing.
    static func names(_ path: String) -> [String]? {
        var names: [String] = []
        for part in path.split(whereSeparator: { $0 == "/" || $0 == "\\" }) {
            let part = part.trimmingCharacters(in: .whitespaces)
            if part.isEmpty || part == "." { continue }
            // Dots alone are the folder above, or no name at all.
            if part == "~" || part.allSatisfy({ $0 == "." }) { return nil }
            names.append(Practice.fileName(part))
        }
        return names
    }

    private static func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeSymbolicLink
    }

    /// The folder of a path, and the name of the notebook at its end. Throws what to tell Claude.
    private func locate(_ path: String?, notebook: Bool) throws -> (folder: URL, folders: [String], name: String?) {
        guard let path, var names = Self.names(path), !names.isEmpty else { throw KitError(Self.help) }
        let name = notebook ? names.removeLast() : nil
        // The sidebar shows no more.
        guard names.count <= Tutor.folderDepth else {
            throw KitError("That is too deep for the sidebar. Use at most \(Tutor.folderDepth) folders inside one another.")
        }
        var folder = root
        for part in names {
            folder.appendPathComponent(part, isDirectory: true)
            // It may lead out of the notebooks folder.
            guard !Self.isLink(folder) else { throw KitError("\(part) is a link to another place. Choose a folder that is in the notebooks folder itself.") }
        }
        return (folder, names, name)
    }

    /// A notebook that is there, and its path inside the notebooks folder.
    private func notebook(_ path: String?) throws -> (url: URL, relative: String) {
        let place = try locate(path, notebook: true)
        let file = (place.name ?? "") + ".ipynb", url = place.folder.appendingPathComponent(file)
        let relative = (place.folders + [file]).joined(separator: "/")
        guard !Self.isLink(url), FileManager.default.fileExists(atPath: url.path) else {
            throw KitError("There is no notebook \(Tutor.Made.name(relative)). Make it with new_notebook, or give its path as the sidebar has it.")
        }
        return (url, relative)
    }

    /// Where a notebook's path leads, whether it is there or not.
    func url(of path: String) -> URL? {
        guard let place = try? locate(path, notebook: true), let name = place.name else { return nil }
        return place.folder.appendingPathComponent(name + ".ipynb")
    }

    /// The notebook as the app has it open, with what is not saved yet, or else from its file.
    private func with<T>(_ url: URL, _ body: (Notebook) throws -> T) throws -> T {
        if let live = Tutor.opened(url) { return try body(live) }
        let notebook = try Notebook(url: url, root: root, server: nil)
        defer { notebook.close() }
        let result = try body(notebook)
        guard notebook.save() else { throw KitError(notebook.problem ?? "The notebook could not be saved, as its file was changed meanwhile.") }
        return result
    }

    // MARK: The tools

    /// Makes a notebook or a folder. Gives what to tell Claude, and whether it failed.
    func make(_ input: JSON, notebook: Bool) -> (String, failed: Bool) {
        do {
            let place = try locate(input["path"]?.string, notebook: notebook)
            var cells: [(Cell.Kind, String)] = []
            if notebook {
                guard let kind = input["kind"]?.string.flatMap(Cell.Kind.init), let source = input["source"]?.string else {
                    return ("Give the notebook's first cell: a kind, which is code or markdown, and a source.", true)
                }
                cells.append((kind, source))
            }
            let wasThere = FileManager.default.fileExists(atPath: place.folder.path)
            try FileManager.default.createDirectory(at: place.folder, withIntermediateDirectories: true)
            guard let name = place.name else {
                let relative = place.folders.joined(separator: "/")
                guard !wasThere else { return ("The folder \(relative) is there already.", false) }
                NotificationCenter.default.post(name: Tutor.created, object: place.folder)
                onMade(Tutor.Made(path: relative, kind: .folder))
                return ("Made the folder \(relative).", false)
            }
            let url = try Notebook.createFile(in: place.folder, name: name, numbered: { "\($0) \($1 + 1)" }, cells: cells)
            let relative = (place.folders + [url.lastPathComponent]).joined(separator: "/"), shown = Tutor.Made.name(relative)
            known[relative] = cells.map { Known(source: $0.1, whole: true) }
            NotificationCenter.default.post(name: Tutor.created, object: url)
            onMade(Tutor.Made(path: relative, kind: .notebook))
            onCells(relative, cells.count)
            return ("Made the notebook \(shown) with its first cell, which is cell 1. The student sees it in the sidebar. "
                + "Add its next cells with write_cell, giving notebook \"\(shown)\" and after 1. Do not repeat it in the chat.", false)
        } catch {
            return (error.localizedDescription, true)
        }
    }

    func read(_ input: JSON) -> (String, failed: Bool) {
        do {
            let (url, relative) = try notebook(input["path"]?.string)
            return try with(url) { notebook in
                let (text, whole) = Tutor.described(notebook)
                known[relative] = zip(notebook.cells, whole).map { Known(source: $0.source, whole: $1) }
                let count = notebook.cells.count
                return ("The notebook \(Tutor.Made.name(relative)) has \(count) \(count == 1 ? "cell" : "cells"):\n\n\(text)", false)
            }
        } catch {
            return (error.localizedDescription, true)
        }
    }

    /// Writes one cell of a notebook that Claude made or read. Gives what to tell it, and whether it failed.
    func write(_ input: JSON, into path: String) -> (String, failed: Bool) {
        guard let source = input["source"]?.string, let kind = input["kind"]?.string.flatMap(Cell.Kind.init) else {
            return ("The cell needs a kind, which is code or markdown, and a source.", true)
        }
        let number = input["cell"]?.int, after = input["after"]?.int
        guard (number == nil) != (after == nil) else { return ("With a notebook, give either cell or after.", true) }
        do {
            let (url, relative) = try notebook(path)
            let shown = Tutor.Made.name(relative)
            guard var cells = known[relative] else {
                return ("You do not know the cells of \(shown) yet. Read it with read_notebook, then write.", true)
            }
            return try with(url) { notebook in
                // Its numbers would be others now.
                guard notebook.cells.map(\.source) == cells.map(\.source) else {
                    known[relative] = nil
                    return ("The student changed \(shown) meanwhile. Read it again with read_notebook, then write.", true)
                }
                if let after {
                    guard after >= 0, after <= cells.count else { return ("There is no cell \(after) in \(shown). The last is cell \(cells.count).", true) }
                    notebook.markCheck(notebook.add(kind, at: after, source: source), topic: input["check"]?.string)
                    cells.insert(Known(source: source, whole: true), at: after)
                    known[relative] = cells
                    onCells(relative, 1)
                    return ("Added as cell \(after + 1) of \(shown). The numbers of the cells below went up by one. "
                        + "If more cells belong to this, go on below cell \(after + 1). Do not repeat it in the chat.", false)
                }
                let index = (number ?? 0) - 1
                guard cells.indices.contains(index) else { return ("There is no cell \(index + 1) in \(shown). The last is cell \(cells.count).", true) }
                guard cells[index].whole else {
                    return ("You were not shown all of cell \(index + 1), so you cannot replace it. Show the change in the chat instead.", true)
                }
                let cell = notebook.cells[index]
                guard cell.run == .none else { return ("The cell is running. Show the change in the chat instead.", true) }
                // Its outputs would be lost.
                guard cell.kind == kind || cell.source.allSatisfy(\.isWhitespace) else {
                    return ("That is a \(cell.kind.rawValue) cell. Its kind cannot be changed. Add a new cell instead.", true)
                }
                if cell.kind != kind { notebook.setKind(kind, of: cell) }
                notebook.replaceSource(source, of: cell)
                notebook.markCheck(cell, topic: input["check"]?.string)
                cells[index] = Known(source: source, whole: true)
                known[relative] = cells
                onCells(relative, 1)
                return ("Written into cell \(index + 1) of \(shown). If more cells belong to this, go on with the next one below it. Do not repeat it in the chat.", false)
            }
        } catch {
            return (error.localizedDescription, true)
        }
    }
}
