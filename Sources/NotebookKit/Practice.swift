import Foundation

/// A notebook of exercises written on request, by the tutor's Claude with the tutor's skills and tools.
public struct Practice: Sendable {
    public let url: URL
    /// Whether Claude was cut off, so that it may not be whole.
    public let cutOff: Bool

    static let system = """
    You write practice notebooks for a student, inside a notebook app, for programming in Python and the math, statistics and \
    machine learning that follow it. From the request, make one complete notebook, pitched at where the student is if they wrote \
    about themselves below.

    Your skills say how to make practice material: math problem sets, Python exercises and SQL exercises. Use the one that fits \
    before you write.

    Make the notebook with the app's tool mcp__pytoplasm__new_notebook, which you may have to look up first, in the folder you are \
    told. It takes the first cell, then add every further cell with mcp__pytoplasm__write_cell, giving its `notebook` and \
    `after`, one call for each cell, from top to bottom. Never write a notebook's file any other way. Make that one notebook and \
    nothing else, and ask nothing back, as nobody is there to answer: where the request leaves something open, choose. When the \
    notebook is whole, say in one sentence what is in it.

    Give every cell that checks the student's work write_cell's `check`, with the topic it practices. When the request names \
    what to practice, make exactly that, and do not look at the practice record. Only when it leaves the topic to you, or asks \
    for review, look with mcp__pytoplasm__practice_record and choose from it, gently: a mix of what is still open and what could \
    use a refresher, pitched so the student can succeed, never a sheet of only their hardest topics. Never write about past \
    results in the notebook.

    Write simple Markdown without HTML, which the app cannot show in Markdown. For math, use $…$ in a line and $$…$$ on lines of \
    their own. Start every SQL cell with %%sql. Always write in English, whatever language the request is in.
    """

    /// What Claude is asked, with where the notebook goes.
    static func question(_ request: String, in folder: URL, root: URL) -> String {
        let path = String(folder.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count)).trimmingCharacters(in: ["/"])
        let place = path.isEmpty || !folder.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path)
            ? "the notebooks folder itself, so give its path as the name alone" : "the folder \"\(path)\", so start its path with that"
        return "Make a practice notebook in \(place). This is what I want to practice:\n\n\(request)"
    }

    /// Makes the notebook in `folder`, which is in the notebooks folder `root`, where the student's profile is.
    /// Reports how many cells were written so far. Nothing stays behind if it fails or is cancelled.
    @MainActor public static func write(_ request: String, in folder: URL, root: URL, client: ClaudeCode = ClaudeCode(),
                                        progress: @escaping @MainActor (Int) -> Void) async throws -> Practice {
        let shelf = Shelf(root: root)
        var made: [URL] = [], cells = 0
        shelf.onMade = { if $0.kind == .notebook { made.append($0.url(in: root)) } }
        shelf.onCells = { _, count in
            cells += count
            progress(cells)
        }
        let tool = ClaudeSession.Tool(name: "write_cell", definition: Tutor.tool) { [shelf] input in
            guard let path = input["notebook"]?.string else { return ("Give the notebook you made, as `notebook`.", true) }
            return shelf.write(input, into: path)
        }
        let arguments = ClaudeCode.conversation(id: UUID().uuidString.lowercased(), resuming: false,
                                                system: system + Briefs.profileForTheTutor(in: root), root: root,
                                                profile: root.appendingPathComponent(Briefs.profileName), kept: false)
        let session = try client.session(arguments, in: root, tools: [tool, PracticeRecord.claudeTool(root: root)] + shelf.tools)
        defer { session.close() }
        do {
            let answer = try await session.ask([question(request, in: folder, root: root)])
            try Task.checkCancellation()
            // Without a notebook, what it said tells why.
            guard let url = made.first else { throw KitError(answer.text.isEmpty ? "Claude did not make a notebook. Try again." : answer.text) }
            return Practice(url: url, cutOff: answer.stopReason == "max_tokens")
        } catch {
            for url in made { discard(url, upTo: root) }
            throw error
        }
    }

    /// Takes away a notebook that was not finished, and the folders that were made for it alone.
    private static func discard(_ url: URL, upTo root: URL) {
        let files = FileManager.default
        try? files.removeItem(at: url)
        var folder = url.deletingLastPathComponent().standardizedFileURL
        while folder.path != root.standardizedFileURL.path, folder.path.hasPrefix(root.standardizedFileURL.path + "/"),
              (try? files.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? files.removeItem(at: folder)
            folder = folder.deletingLastPathComponent()
        }
        NotificationCenter.default.post(name: Tutor.created, object: root)
    }

    static func fileName(_ name: String) -> String {
        var name = name.hasSuffix(".ipynb") ? String(name.dropLast(6)) : name
        name = name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines))
            .joined(separator: " ")
            .split(separator: " ").joined(separator: " ")
        name = String(name.drop { $0 == "." || $0 == " " })
        while name.utf8.count > 200 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Practice" : name
    }
}
