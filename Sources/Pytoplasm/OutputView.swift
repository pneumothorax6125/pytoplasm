import AppKit
import NotebookKit
import SwiftUI

struct OutputView: View {
    let item: CellOutput
    /// Selects the cell.
    let click: () -> Void
    let place: FindPlace
    let finder: NotebookFinder
    @Environment(\.zoom) private var zoom
    @Environment(\.runsSavedScripts) private var runsSavedScripts

    private func terminal(_ content: TerminalView.Content) -> some View {
        TerminalView(content: content, marks: finder.marks(in: place), finder: finder, click: click)
    }

    var body: some View {
        switch item.shown {
        case .stream(let stream):
            terminal(.stream(stream))
                .padding(item.isError ? 8 * zoom : 0)
                .background(item.isError ? Color.red.opacity(0.08) : .clear, in: .rect(cornerRadius: 8 * zoom))
        case .text(let text, let isError):
            terminal(.text(text))
                .padding(isError ? 10 * zoom : 0)
                .background(isError ? Color.red.opacity(0.08) : .clear, in: .rect(cornerRadius: 8 * zoom))
        case .image(let source, let width): ImageOutput(source: source, base64: true, width: width)
        case .svg(let source): ImageOutput(source: source, base64: false, width: nil)
        case .table(let table): TableOutput(table: table, marks: finder.marks(in: place), finder: finder, click: click)
        case .markdown(let source): MarkdownView(source: source, place: place, finder: finder)
        case .html(let html): HTMLOutput(html: html, scripts: !item.saved || runsSavedScripts)
        case .latex(let latex): MathBlock(latex: latex).frame(maxWidth: .infinity, alignment: .leading)
        case .widget(let model, let text): WidgetOutput(model: model, text: text, place: place, finder: finder, click: click)
        case .unsupported:
            Text("This output type is not supported.").font(.system(size: 13 * zoom)).foregroundStyle(.secondary)
        }
    }
}

/// The number of the first piece in each row, for find.
private func firstParts(_ counts: [Int]) -> [Int] {
    var next = 0
    return counts.map { count in
        defer { next += count }
        return next
    }
}

private struct ImageOutput: View {
    let source: String
    let base64: Bool
    let width: Double?
    @State private var image: NSImage?
    /// The picture as the kernel sent it, for saving.
    @State private var data: Data?
    @Environment(\.zoom) private var zoom

    /// What kind of file the picture is, from how it begins.
    private var kind: String {
        guard let data else { return "png" }
        if !base64 { return "svg" }
        if data.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        return data.starts(with: [0xFF, 0xD8]) ? "jpg" : "png"
    }

    var body: some View {
        Group {
            if let image {
                Group {
                    // A moving picture needs a view that plays it.
                    if kind == "gif" {
                        MovingImage(image: image).aspectRatio(image.size, contentMode: .fit)
                    } else {
                        Image(nsImage: image).resizable().scaledToFit()
                    }
                }
                .frame(maxWidth: image.size.width * zoom, alignment: .leading)
                .contextMenu {
                    Button("Copy Image") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([image])
                    }
                    Button("Save Image…") { save() }
                    Button("Open in Preview") { openLarge() }
                }
                // A double click shows it large, in Preview.
                .onTapGesture(count: 2) { openLarge() }
            } else {
                Color.clear.frame(height: 1)
            }
        }
        .task(id: source) {
            data = base64 ? Data(base64Encoded: source, options: .ignoreUnknownCharacters) : Data(source.utf8)
            image = base64 ? outputImage(data, width: width) : data.flatMap { NSImage(data: $0) }
        }
    }

    private func save() {
        guard let data else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Figure." + kind
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try data.write(to: url, options: .atomic) } catch { AppState.shared.problem = "Could not save the picture. \(error.localizedDescription)" }
    }

    /// Preview can zoom into it, and save it in other formats.
    private func openLarge() {
        guard let data else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Pytoplasm Figures", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Figure \(abs(source.hashValue) % 100_000).\(kind)")
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        NSWorkspace.shared.open(url)
    }
}

/// A GIF, playing.
private struct MovingImage: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) { if view.image !== image { view.image = image } }
}

/// A picture at the size Jupyter means: the width the kernel gave, or else a point per pixel, as in a browser.
func outputImage(_ data: Data?, width: Double?) -> NSImage? {
    guard let image = data.flatMap({ NSImage(data: $0) }), let rep = image.representations.first,
          rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return nil }
    let shown = width.flatMap { $0 > 0 ? $0 : nil } ?? Double(rep.pixelsWide)
    image.size = CGSize(width: shown, height: shown * Double(rep.pixelsHigh) / Double(rep.pixelsWide))
    return image
}

private struct TableOutput: View {
    let table: HTMLTable
    let marks: FindMarks
    let finder: NotebookFinder
    let click: () -> Void
    @Environment(\.zoom) private var zoom

    var body: some View {
        ScrollView(.horizontal) {
            TableText(table: table, zoom: zoom, marks: marks, finder: finder, click: click)
            .clipShape(.rect(cornerRadius: Theme.tableRadius * zoom))
            .overlay(RoundedRectangle(cornerRadius: Theme.tableRadius * zoom).strokeBorder(Theme.tableLine))
        }
        .scrollIndicators(.automatic)
    }
}

/// The columns of a Markdown table that hold only numbers under their names.
func markdownNumeric(_ rows: [[String]]) -> [Bool] {
    (0..<(rows.map(\.count).max() ?? 0)).map { column in
        let items = rows.dropFirst().compactMap { column < $0.count && !$0[column].isEmpty ? $0[column] : nil }
        return !items.isEmpty && items.allSatisfy(TableTextView.isNumber)
    }
}

/// How high the row that names a Markdown table's columns is.
private struct HeadingHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Around a Markdown table: the outline of a table from the kernel, and its band behind the names of the columns.
private struct TableFrame<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var heading: CGFloat = 0
    @Environment(\.zoom) private var zoom

    var body: some View {
        content
            .onPreferenceChange(HeadingHeight.self) { heading = $0 }
            .background(alignment: .top) { Color(nsColor: Theme.tableBandNS).frame(height: heading) }
            .clipShape(.rect(cornerRadius: Theme.tableRadius * zoom))
            .overlay(RoundedRectangle(cornerRadius: Theme.tableRadius * zoom).strokeBorder(Theme.tableLine))
    }
}

struct MarkdownView: View {
    let source: String
    let place: FindPlace
    let finder: NotebookFinder
    @Environment(\.zoom) private var zoom
    @Environment(\.markdownImages) private var images

    var body: some View {
        let blocks = MarkdownBlock.parse(source)
        let parts = firstParts(blocks.map(\.shownTexts.count))
        VStack(alignment: .leading, spacing: 8 * zoom) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in view(block, parts[index]) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func inline(_ text: String, _ part: Int, size: CGFloat = 14, bold: Bool = false) -> some View {
        let pieces = MarkdownBlock.pieces(text)
        if pieces.contains(where: { if case .math = $0 { true } else { false } }) {
            MathInlineText(pieces: pieces, size: size, bold: bold, marks: finder.marks(in: place.part(part)), finder: finder)
        } else {
            found(Theme.inlineCode(MarkdownBlock.inline(text), size: size * zoom, bold: bold), part)
        }
    }

    private func found(_ text: AttributedString, _ part: Int) -> FoundText {
        FoundText(text: text, marks: finder.marks(in: place.part(part)), finder: finder)
    }

    private func headingSize(_ level: Int) -> CGFloat {
        let sizes: [CGFloat] = [26, 21, 17, 15, 14, 13]
        return sizes[level - 1]
    }

    @ViewBuilder private func view(_ block: MarkdownBlock, _ part: Int) -> some View {
        switch block {
        case .heading(let level, let text):
            inline(text, part, size: headingSize(level), bold: true).font(.system(size: headingSize(level) * zoom, weight: .bold)).padding(.top, level < 3 ? 4 * zoom : 0)
        case .paragraph(let text):
            inline(text, part).font(.system(size: 14 * zoom)).lineSpacing(3 * zoom)
        case .item(let indent, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8 * zoom) {
                Text(marker).foregroundStyle(.secondary).frame(minWidth: 14 * zoom, alignment: .trailing)
                inline(text, part)
            }
            .font(.system(size: 14 * zoom))
            .padding(.leading, CGFloat(indent) * 20 * zoom)
        case .quote(let text):
            inline(text, part).font(.system(size: 14 * zoom)).foregroundStyle(.secondary)
                .padding(.leading, 12 * zoom)
                .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 3 * zoom) }
        case .code(let text, let language):
            found(Theme.python(text, language: language, zoom: zoom), part)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10 * zoom)
                .background(Theme.fill, in: .rect(cornerRadius: 8 * zoom))
        case .table(let rows):
            let first = firstParts(rows.map(\.count))
            let numeric = markdownNumeric(rows)
            // As a table from the kernel: a band behind the names, lines between rows and columns, numbers ending together.
            TableFrame {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        if index > 0 {
                            Rectangle().fill(Theme.tableLine).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                        }
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { column, text in
                                // A column of its own between two columns, as high as the row.
                                if column > 0 {
                                    Rectangle().fill(Theme.tableLine).frame(width: 1).gridCellUnsizedAxes(.vertical)
                                }
                                inline(text, part + first[index] + column, size: 13, bold: index == 0).fontWeight(index == 0 ? .semibold : .regular)
                                    .padding(.horizontal, TableTextView.padding * zoom)
                                    .padding(.vertical, 6 * zoom)
                                    .background { if index == 0 { GeometryReader { Color.clear.preference(key: HeadingHeight.self, value: $0.size.height) } } }
                                    .gridColumnAlignment(column < numeric.count && numeric[column] ? .trailing : .leading)
                            }
                        }
                    }
                }
                .font(.system(size: 13 * zoom))
            }
        case .rule:
            Divider()
        case .math(let latex):
            MathBlock(latex: latex)
        case .image(let source, let alt, let width):
            MarkdownImage(found: images.find(source), alt: alt, width: width)
        }
    }
}

/// A picture in a Markdown cell: a file beside the notebook, one kept in the cell, or one from the web.
private struct MarkdownImage: View {
    let found: MarkdownImages.Found
    let alt: String
    let width: Double?
    @Environment(\.zoom) private var zoom

    var body: some View {
        switch found {
        case .data(let data): local(NSImage(data: data))
        case .file(let url): local(NSImage(contentsOf: url))
        case .web(let url):
            AsyncImage(url: url) { phase in
                if let image = phase.image { sized(image, natural: nil) }
                else if phase.error != nil { missing }
                else { ProgressView().controlSize(.small).frame(height: 40 * zoom) }
            }
        case .missing: missing
        }
    }

    @ViewBuilder private func local(_ image: NSImage?) -> some View {
        if let image, image.size.width > 0 { sized(Image(nsImage: image), natural: image.size.width) } else { missing }
    }

    /// As wide as it is, or as the notebook asked, but never wider than the page.
    private func sized(_ image: Image, natural: CGFloat?) -> some View {
        let wanted = width.map { CGFloat($0) } ?? natural
        return image.resizable().interpolation(.high).scaledToFit()
            .frame(maxWidth: wanted.map { $0 * zoom }, alignment: .leading)
            .accessibilityLabel(alt.isEmpty ? "Picture" : alt)
    }

    private var missing: some View {
        Label(alt.isEmpty ? "Picture not found" : "Picture not found: \(alt)", systemImage: "photo")
            .font(.system(size: 12 * zoom)).foregroundStyle(.secondary)
            .padding(.horizontal, 8 * zoom).padding(.vertical, 4 * zoom)
            .background(Theme.fill, in: .rect(cornerRadius: 6 * zoom))
    }
}
