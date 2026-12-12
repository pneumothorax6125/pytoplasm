import NotebookKit
import SwiftUI
import UniformTypeIdentifiers

/// A cell on its way to another place in its notebook, dragged by the column beside it.
/// Only for this app: a text editor must not take it for text.
@MainActor
enum CellDrag {
    /// Also in scripts/build.sh.
    nonisolated static let type = UTType(exportedAs: "local.notebooks.native.cell")

    /// The cell being dragged. A drag stays in the app, so the cell itself need not travel.
    private(set) static weak var dragged: Cell?

    static func provider(_ cell: Cell) -> NSItemProvider {
        dragged = cell
        let provider = NSItemProvider()
        let id = cell.id.uuidString
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(Data(id.utf8), nil)
            return nil
        }
        return provider
    }

    /// All selected cells go along if the dragged one is among them.
    static func cells(_ cell: Cell, in notebook: Notebook) -> [Cell] {
        cell.isMarked && notebook.marked.count > 1 ? notebook.selectedCells : [cell]
    }

    static func count(_ cell: Cell, in notebook: Notebook) -> Int { cells(cell, in: notebook).count }
}

/// How tall a cell is, for a drop. Not state: the cell need not be built again each time it grows.
final class CellHeight {
    var value: CGFloat = 0
}

/// Takes a dragged cell above or below the cell it is over, whichever half the pointer is in.
struct CellDrop: DropDelegate {
    let notebook: Notebook
    let cell: Cell
    let height: CellHeight
    @Binding var above: Bool?

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [CellDrag.type]) }

    private func isAbove(_ info: DropInfo) -> Bool { info.location.y < height.value / 2 }

    func dropEntered(info: DropInfo) { above = isAbove(info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let now = isAbove(info)
        if above != now { above = now }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { above = nil }

    func performDrop(info: DropInfo) -> Bool {
        let before = isAbove(info)
        above = nil
        return MainActor.assumeIsolated {
            guard let dragged = CellDrag.dragged, notebook.cells.contains(where: { $0 === dragged }),
                  let index = notebook.cells.firstIndex(where: { $0 === cell }) else { return false }
            notebook.move(CellDrag.cells(dragged, in: notebook), to: before ? index : index + 1)
            return true
        }
    }
}
