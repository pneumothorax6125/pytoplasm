import Foundation

/// Jupyter's single-key shortcuts, used while no cell is being edited.
@MainActor
public struct CommandKeys {
    private var first: (key: String, time: Date)?

    public init() {}

    /// Returns false for keys that mean nothing here.
    public mutating func handle(_ typed: String, shift: Bool = false, isRepeat: Bool = false, at now: Date = Date(),
                                in notebook: Notebook) -> Bool {
        // Turkish keyboards have both i and ı.
        let key = typed.lowercased(with: Locale(identifier: "en_US")).replacingOccurrences(of: "ı", with: "i")
        let twice = first.map { $0.key == key && now.timeIntervalSince($0.time) < 0.6 } ?? false
        first = nil

        if !shift {
            if key == "j" { notebook.select(offset: 1); return true }
            if key == "k" { notebook.select(offset: -1); return true }
        }
        // Holding a key down must not repeat a change.
        if shift, !isRepeat || key == "j" || key == "k" {
            // Shift selects several cells, as in Jupyter.
            if key == "j" { notebook.extendSelection(offset: 1); return true }
            if key == "k" { notebook.extendSelection(offset: -1); return true }
        }
        if isRepeat { return "abcxvymrzsdi123456".contains(key) }
        guard let cell = notebook.selectedCell else { return false }
        if shift {
            switch key {
            case "v": notebook.paste(below: false)
            case "m": notebook.mergeSelected()
            case "z": notebook.redo()
            default: return false
            }
            return true
        }
        switch key {
        case "a": notebook.insert(below: false, edit: false)
        case "b": notebook.insert(below: true, edit: false)
        case "c": notebook.copySelected()
        case "x": notebook.cutSelected()
        case "v": notebook.paste(below: true)
        case "y": notebook.setKindOfSelected(.code)
        case "m": notebook.setKindOfSelected(.markdown)
        case "r": notebook.setKindOfSelected(.raw)
        case "1", "2", "3", "4", "5", "6": notebook.setHeading(Int(key)!, of: cell)
        case "z": notebook.undo()
        case "s": notebook.saveSoon()
        case "d", "i":
            if !twice { first = (key, now) }
            else if key == "d" { notebook.deleteSelected() }
            else { notebook.interrupt() }
        default: return false
        }
        return true
    }
}
