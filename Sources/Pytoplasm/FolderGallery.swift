import NotebookKit
import Synchronization
import SwiftUI

/// What the gallery has read, from any thread, for the tests.
enum GalleryReads {
    struct Counts { var notebooks = 0, decodes = 0, decodesOnMain = 0 }
    static let counts = Mutex(Counts())

    static func notebook() { counts.withLock { $0.notebooks += 1 } }
    static func decode() {
        let main = Thread.isMainThread
        counts.withLock { $0.decodes += 1; if main { $0.decodesOnMain += 1 } }
    }
}

/// A folder's notebooks as cards of their first cells, in columns like a waterfall. A click opens one.
struct FolderGallery: View {
    let state: AppState
    let folder: FileNode

    /// Its notebooks first, then those in the folders inside it.
    private var notebooks: [FileNode] {
        func all(_ nodes: [FileNode]) -> [FileNode] {
            nodes.filter(\.isNotebook) + nodes.compactMap(\.children).flatMap(all)
        }
        return all(folder.children ?? [])
    }

    var body: some View {
        let notebooks = notebooks
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.name).font(.title2.weight(.semibold))
                    Text(notebooks.count == 1 ? "1 notebook" : "\(notebooks.count) notebooks")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if notebooks.isEmpty {
                    ContentUnavailableView("No Notebooks", systemImage: "book.closed",
                                           description: Text("Notebooks in this folder show here."))
                        .frame(maxWidth: .infinity).padding(.top, 60)
                } else {
                    Waterfall(minColumnWidth: 230, spacing: 14) {
                        ForEach(notebooks) { node in
                            PreviewCard(node: node, place: place(node.url)) { state.selected = [node.url] }
                        }
                    }
                }
            }
            .padding(24)
        }
        .background(Theme.desk)
    }

    /// The folder inside this one that a notebook is in, if it is not in this one itself.
    private func place(_ url: URL) -> String {
        let parent = url.deletingLastPathComponent().standardizedFileURL.path, top = folder.url.standardizedFileURL.path
        return parent.hasPrefix(top) ? String(parent.dropFirst(top.count)).trimmingCharacters(in: ["/"]) : ""
    }
}

private struct PreviewCard: View {
    let node: FileNode
    let place: String
    let open: () -> Void
    @State private var blocks: [Shown]?
    @State private var hovered = false
    /// Read once the card first comes into sight, so that a folder of many notebooks reads only those looked at.
    @State private var seen = false

    /// A block as the card shows it: its picture decoded and its code colored, once.
    private enum Shown {
        case heading(String), text(String), code(AttributedString), image(NSImage)
    }

    /// What is read away from the main thread.
    private enum Read: Sendable {
        case heading(String), text(String), code(String, [(range: NSRange, token: PythonHighlighter.Token)]), image(CGImage?)
    }

    private nonisolated static func read(_ url: URL) -> [Read] {
        GalleryReads.notebook()
        return (NotebookPreview.read(url)?.blocks ?? []).map { block in
            switch block {
            case .heading(let text): return .heading(text)
            case .text(let text): return .text(text)
            case .code(let code): return .code(code, CodeHighlighter.tokens(code))
            case .image(let data):
                GalleryReads.decode()
                // Decoded here, not when it is first drawn.
                let source = CGImageSourceCreateWithData(data as CFData, nil)
                return .image(source.flatMap {
                    CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
                })
            }
        }
    }

    private static func shown(_ read: Read) -> Shown? {
        switch read {
        case .heading(let text): return .heading(text)
        case .text(let text): return .text(text)
        case .code(let code, let tokens): return .code(highlighted(code, tokens))
        case .image(let image): return image.map { .image(NSImage(cgImage: $0, size: .zero)) }
        }
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.name).font(.headline).lineLimit(2)
                    if !place.isEmpty { Text(place).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                if let blocks {
                    if blocks.isEmpty {
                        Text("Empty").font(.callout).foregroundStyle(.tertiary)
                    }
                    ForEach(blocks.indices, id: \.self) { block(blocks[$0]) }
                } else {
                    // Room for what is being read, so the columns move less when it comes.
                    RoundedRectangle(cornerRadius: Theme.Radius.well).fill(Theme.fill).frame(height: 60)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Theme.page, in: .rect(cornerRadius: Theme.Radius.card))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.card)
                    .strokeBorder(hovered ? Theme.accent.opacity(0.7) : Theme.line, lineWidth: hovered ? 2 : 1)
            }
            .contentShape(.rect(cornerRadius: Theme.Radius.card))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(.snappy(duration: 0.15), value: hovered)
        .help("Open \(node.name)")
        .onScrollVisibilityChange(threshold: 0.01) { if $0 { seen = true } }
        .task(id: seen) {
            guard seen, blocks == nil else { return }
            let url = node.url
            blocks = await Task.detached(priority: .userInitiated) { Self.read(url) }.value.compactMap(Self.shown)
        }
    }

    /// In the editor's font and colors, smaller.
    private static func highlighted(_ code: String, _ tokens: [(range: NSRange, token: PythonHighlighter.Token)]) -> AttributedString {
        let out = NSMutableAttributedString(string: code, attributes: [.font: CodeFont.shared.fonts(10.5).regular, .foregroundColor: Theme.text])
        for (range, token) in tokens { out.addAttribute(.foregroundColor, value: Theme.color(token), range: range) }
        return (try? AttributedString(out, including: \.appKit)) ?? AttributedString(code)
    }

    @ViewBuilder private func block(_ block: Shown) -> some View {
        switch block {
        case .heading(let text):
            Text(text).font(.system(size: 13, weight: .semibold)).lineLimit(2)
        case .text(let text):
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(5)
        case .code(let code):
            Text(code).lineLimit(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(7)
                .background(Theme.fill, in: .rect(cornerRadius: Theme.Radius.well))
        case .image(let image):
            Image(nsImage: image).resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 180)
                .clipShape(.rect(cornerRadius: Theme.Radius.chip))
        }
    }
}

/// Columns as many as fit, each card going under the shortest one.
struct Waterfall: Layout {
    let minColumnWidth: CGFloat
    let spacing: CGFloat

    func columns(_ width: CGFloat) -> (count: Int, width: CGFloat) {
        // Offered all the room there is, as when measured for its ideal size: one column, as narrow as it may be.
        guard width.isFinite else { return (1, minColumnWidth) }
        let count = max(1, Int((width + spacing) / (minColumnWidth + spacing)))
        return (count, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
    }

    /// Where each card goes, and how tall the whole is.
    private func place(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
        let (count, columnWidth) = columns(width)
        var heights = Array(repeating: CGFloat(0), count: count), frames: [CGRect] = []
        for subview in subviews {
            let column = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            let height = subview.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height
            frames.append(CGRect(x: CGFloat(column) * (columnWidth + spacing), y: heights[column], width: columnWidth, height: height))
            heights[column] += height + spacing
        }
        return (frames, max(0, (heights.max() ?? 0) - spacing))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? minColumnWidth
        return CGSize(width: width, height: place(subviews, width: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, place(subviews, width: bounds.width).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}
