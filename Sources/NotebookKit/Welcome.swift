import Foundation

/// The notebook that a new notebooks folder starts with, so that the first thing seen is not an empty window.
/// It is an ordinary notebook: a short tour to run, change and throw away.
public enum Welcome {
    public static let name = "Welcome"

    /// Writes it into the notebooks folder, beside one of the same name if there is one.
    @MainActor public static func write(in root: URL) throws -> URL {
        try Notebook.createFile(in: root, name: name, numbered: { "\($0) \($1 + 1)" }, cells: cells)
    }

    /// Whether a folder has a notebook anywhere in it, hidden folders and Python environments aside.
    public static func hasNotebooks(_ folder: URL) -> Bool {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return false }
        for case let url as URL in files {
            if url.pathExtension == "ipynb" { return true }
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("pyvenv.cfg").path) { files.skipDescendants() }
        }
        return false
    }

    static let cells: [(Cell.Kind, String)] = [
        (.markdown, """
        # Welcome to Pytoplasm

        This is a notebook: a page of **cells**. Some hold text, like this one. Others hold Python code, which runs right \
        here and shows its result underneath.

        Work through it from the top. It takes about five minutes. It is an ordinary notebook in your notebooks folder, \
        so change anything you like, and delete it when you are done.
        """),
        (.markdown, """
        ## 1. Run a cell

        Click the cell below, then press **Shift-Return**. The result appears under it, and the next cell is selected.
        """),
        (.code, """
        total = 2 + 3
        total
        """),
        (.markdown, """
        ## 2. Python remembers

        Python keeps `total` after the cell has run. The next cell uses it, so run that one too.

        Then go back and change the `3` above to `30`, without running it. A small pencil appears beside that cell: \
        what you see under it is from the code as it was. A notebook only knows what you have *run*, in the order you \
        ran it. When results surprise you, **Run > Run All Cells** runs everything again from the top.
        """),
        (.code, "total * 2"),
        (.markdown, """
        ## 3. A plot

        Pictures appear in the notebook too.
        """),
        (.code, """
        import matplotlib.pyplot as plt

        days = ["Mon", "Tue", "Wed", "Thu", "Fri"]
        minutes = [20, 35, 30, 50, 45]

        plt.bar(days, minutes)
        plt.title("Minutes of practice")
        plt.show()
        """),
        (.markdown, """
        ## 4. When something goes wrong

        Errors are a normal part of writing code, and Python's messages are there to help. The cell below fails on \
        purpose. Run it, and read the last line of the message first: it says what went wrong.

        Under the error is **Explain This Error**, which asks the tutor about it. Can you fix the cell?
        """),
        (.code, """
        practice = [20, 35, 30, 50, 45]
        print(sum(practise))
        """),
        (.markdown, """
        ## 5. The tutor

        The tutor sees the notebook you are in. Select a cell and press **Shift-Command-A** to ask about it, or open \
        its panel with **Control-Command-T** and ask anything.

        When you want more practice on a topic, **File > New Practice Notebook…** writes exercises for you, with \
        checks that tell you when you have solved them. If a check does not pass, **Get a Hint** appears under it.

        The tutor is optional. It runs on Claude Code, which you install yourself and use with your own Claude \
        subscription. Everything else works without it.
        """),
        (.markdown, """
        ## 6. Text and math

        Double-click this cell to see how it is written, and press **Shift-Return** to show it as text again. Text \
        cells are Markdown, and math is LaTeX:

        $$
        \\bar{x} = \\frac{1}{n} \\sum_{i=1}^{n} x_i
        $$

        With a cell selected and not being edited, **B** adds a cell below, **M** makes it text and **Y** makes it code.
        """),
        (.markdown, """
        ## Where to go next

        - **File > New Notebook** starts an empty one. **File > Open…** brings in notebooks from a course.
        - **Help > Keyboard Shortcuts** lists every key.
        - **File > Edit Learner Profile…** tells the tutor where you are and where you want to go.
        - **Settings > Python > Packages…** adds libraries. If an import fails for a well-known one, the notebook \
        offers to install it.
        """),
    ]
}
