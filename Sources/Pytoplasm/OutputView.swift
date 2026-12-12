import AppKit
import NotebookKit
import SwiftUI
import Synchronization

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
            if item.isError { error(terminal(.stream(stream)), padding: 8) } else { terminal(.stream(stream)) }
        case .text(let text, let isError):
            if isError { error(terminal(.text(text)), padding: 10) } else { terminal(.text(text)) }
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

    /// A traceback or stderr: a mark beside it as well as the tint, and said to be an error.
    private func error(_ content: some View, padding: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 6 * zoom) {
            Image(systemName: "exclamationmark.octagon.fill")
                .font(.system(size: 11 * zoom)).foregroundStyle(.red)
                .padding(.top, 1 * zoom)
                .accessibilityHidden(true)
            content
        }
        .padding(padding * zoom)
        .background(Color.red.opacity(0.08), in: .rect(cornerRadius: Theme.Radius.well * zoom))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Error output")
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

/// A plot or picture from the kernel, ready to show.
/// Only the pixels are kept: the file is in the notebook, and saving takes it from there.
struct OutputPicture {
    let image: NSImage
    /// What kind of file the picture is: png, jpg, gif or svg.
    let kind: String

    static func data(_ source: String, base64: Bool) -> Data? {
        base64 ? Data(base64Encoded: source, options: .ignoreUnknownCharacters) : Data(source.utf8)
    }

    /// Away from the main thread, as a notebook opens with many.
    @concurrent static func load(_ source: String, base64: Bool, width: Double?) async -> sending OutputPicture? {
        guard let data = data(source, base64: base64),
              let image = base64 ? outputImage(data, width: width) : decodedImage(data) else { return nil }
        let kind = !base64 ? "svg" : data.starts(with: [0x47, 0x49, 0x46]) ? "gif" : data.starts(with: [0xFF, 0xD8]) ? "jpg" : "png"
        return OutputPicture(image: image, kind: kind)
    }
}

private struct ImageOutput: View {
    let source: String
    let base64: Bool
    let width: Double?
    @State private var picture: OutputPicture?
    @Environment(\.zoom) private var zoom

    private var image: NSImage? { picture?.image }
    private var data: Data? { OutputPicture.data(source, base64: base64) }
    private var kind: String { picture?.kind ?? "png" }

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
                // What the menu and a double click do, for VoiceOver too.
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isImage)
                .accessibilityLabel("Figure")
                .accessibilityAction(named: "Open in Preview") { openLarge() }
                .accessibilityAction(named: "Copy Image") { copy(image) }
                .contextMenu {
                    Button("Copy Image") { copy(image) }
                    Button("Save Image…") { save() }
                    Button("Open in Preview") { openLarge() }
                }
                // A double click shows it large, in Preview.
                .onTapGesture(count: 2) { openLarge() }
            } else {
                Color.clear.frame(height: 1)
            }
        }
        .task(id: source) { picture = await OutputPicture.load(source, base64: base64, width: width) }
    }

    private func copy(_ image: NSImage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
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
    guard let image = data.flatMap(decodedImage), let rep = image.representations.first,
          rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return nil }
    let shown = width.flatMap { $0 > 0 ? $0 : nil } ?? Double(rep.pixelsWide)
    image.size = CGSize(width: shown, height: shown * Double(rep.pixelsHigh) / Double(rep.pixelsWide))
    return image
}

/// Called where a picture is decoded, for tests. Behind a lock, as pictures are decoded off the main thread.
var decodingImage: (() -> Void)? {
    get { decodingHook.withLock { $0 } }
    set { decodingHook.withLock { $0 = newValue } }
}
private let decodingHook = Mutex<(() -> Void)?>(nil)

/// A picture with its pixels decoded now, so that drawing it does not, and without the file it came from.
/// Moving pictures and drawings stay as they are.
func decodedImage(_ data: Data) -> NSImage? {
    decodingImage?()
    guard let image = NSImage(data: data) else { return nil }
    guard image.representations.first is NSBitmapImageRep,
          let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1,
          let pixels = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    else { return image }
    return NSImage(cgImage: pixels, size: image.size)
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

/// A Markdown text as the page shows it, made once: views ask again whenever they update.
@MainActor final class MarkdownPage {
    struct Block: Identifiable {
        /// The same when a block is added above, so that a picture or table keeps its state.
        let id: ID
        let block: MarkdownBlock
        /// The number of its first piece, for find.
        let part: Int
    }
    /// The block, and how many the same came before it.
    struct ID: Hashable {
        let block: MarkdownBlock
        let copy: Int
    }
    let blocks: [Block]
    /// How often inline Markdown was read or code colored, for tests.
    private(set) var made = 0

    private init(_ source: String) {
        let blocks = MarkdownBlock.parse(source)
        let parts = firstParts(blocks.map(\.shownCount))
        var copies: [MarkdownBlock: Int] = [:]
        self.blocks = blocks.enumerated().map { index, block in
            defer { copies[block, default: 0] += 1 }
            return Block(id: ID(block: block, copy: copies[block] ?? 0), block: block, part: parts[index])
        }
    }

    private static let cache: NSCache<NSString, MarkdownPage> = {
        let cache = NSCache<NSString, MarkdownPage>()
        cache.countLimit = 300
        return cache
    }()

    static func of(_ source: String) -> MarkdownPage {
        if let known = cache.object(forKey: source as NSString) { return known }
        let page = MarkdownPage(source)
        cache.setObject(page, forKey: source as NSString)
        return page
    }

    private var pieces: [String: [MarkdownBlock.Piece]] = [:]

    func pieces(_ text: String) -> [MarkdownBlock.Piece] {
        if let known = pieces[text] { return known }
        made += 1
        let new = MarkdownBlock.pieces(text)
        pieces[text] = new
        return new
    }

    /// Styled text is kept for one zoom, code font and theme at a time.
    private struct Look: Equatable {
        let zoom: CGFloat
        let family: String
        let theme: SyntaxTheme
    }
    private struct Style: Hashable {
        let text: String
        let size: CGFloat
        let bold: Bool
        let language: String?
    }
    private var look: Look?
    private var styled: [Style: AttributedString] = [:]

    private func styled(_ style: Style, zoom: CGFloat, _ make: () -> AttributedString) -> AttributedString {
        // Reading them also tells SwiftUI that the view depends on them.
        let look = Look(zoom: zoom, family: CodeFont.shared.family, theme: SyntaxStyle.shared.theme)
        if look != self.look {
            self.look = look
            styled = [:]
        }
        if let known = styled[style] { return known }
        made += 1
        let new = make()
        styled[style] = new
        return new
    }

    /// Text without math in it.
    func inline(_ text: String, size: CGFloat, bold: Bool, zoom: CGFloat) -> AttributedString {
        styled(Style(text: text, size: size, bold: bold, language: nil), zoom: zoom) {
            // Without math, the only piece is the whole text, already read.
            let pieces = pieces(text)
            guard pieces.count == 1, case .text(let read) = pieces[0] else {
                return Theme.inlineCode(MarkdownBlock.inline(text), size: size * zoom, bold: bold)
            }
            return Theme.inlineCode(read, size: size * zoom, bold: bold)
        }
    }

    func code(_ text: String, language: String, zoom: CGFloat) -> AttributedString {
        styled(Style(text: text, size: 0, bold: false, language: language), zoom: zoom) {
            Theme.python(text, language: language, zoom: zoom)
        }
    }
}

struct MarkdownView: View {
    let source: String
    let place: FindPlace
    let finder: NotebookFinder
    @Environment(\.zoom) private var zoom
    @Environment(\.markdownImages) private var images

    var body: some View {
        let page = MarkdownPage.of(source)
        VStack(alignment: .leading, spacing: 8 * zoom) {
            ForEach(page.blocks) { view($0.block, $0.part, page) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func inline(_ text: String, _ part: Int, _ page: MarkdownPage, size: CGFloat = 14, bold: Bool = false) -> some View {
        let pieces = page.pieces(text)
        if pieces.contains(where: { if case .math = $0 { true } else { false } }) {
            MathInlineText(pieces: pieces, size: size, bold: bold, marks: finder.marks(in: place.part(part)), finder: finder)
        } else {
            found(page.inline(text, size: size, bold: bold, zoom: zoom), part)
        }
    }

    private func found(_ text: AttributedString, _ part: Int) -> FoundText {
        FoundText(text: text, marks: finder.marks(in: place.part(part)), finder: finder)
    }

    private func headingSize(_ level: Int) -> CGFloat {
        let sizes: [CGFloat] = [26, 21, 17, 15, 14, 13]
        return sizes[level - 1]
    }

    private static func headingLevel(_ level: Int) -> AccessibilityHeadingLevel {
        [.h1, .h2, .h3, .h4, .h5, .h6][min(max(level, 1), 6) - 1]
    }

    @ViewBuilder private func view(_ block: MarkdownBlock, _ part: Int, _ page: MarkdownPage) -> some View {
        switch block {
        case .heading(let level, let text):
            inline(text, part, page, size: headingSize(level), bold: true).font(.system(size: headingSize(level) * zoom, weight: .bold)).padding(.top, level < 3 ? 4 * zoom : 0)
                // So that VoiceOver's rotor moves between them, by level.
                .accessibilityAddTraits(.isHeader)
                .accessibilityHeading(Self.headingLevel(level))
        case .paragraph(let text):
            inline(text, part, page).font(.system(size: 14 * zoom)).lineSpacing(3 * zoom)
        case .item(let indent, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8 * zoom) {
                Text(marker).foregroundStyle(.secondary).frame(minWidth: 14 * zoom, alignment: .trailing)
                inline(text, part, page)
            }
            .font(.system(size: 14 * zoom))
            .padding(.leading, CGFloat(indent) * 20 * zoom)
        case .quote(let text):
            inline(text, part, page).font(.system(size: 14 * zoom)).foregroundStyle(.secondary)
                .padding(.leading, 12 * zoom)
                .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 3 * zoom) }
        case .code(let text, let language):
            found(page.code(text, language: language, zoom: zoom), part)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10 * zoom)
                .background(Theme.fill, in: .rect(cornerRadius: Theme.Radius.well * zoom))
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
                                inline(text, part + first[index] + column, page, size: 13, bold: index == 0).fontWeight(index == 0 ? .semibold : .regular)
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
            MarkdownImage(images: images, source: source, alt: alt, width: width)
        }
    }
}

/// A picture in a Markdown cell: a file beside the notebook, one kept in the cell, or one from the web.
private struct MarkdownImage: View {
    let images: MarkdownImages
    let source: String
    let alt: String
    let width: Double?
    @State private var loaded: Loaded?
    @Environment(\.zoom) private var zoom

    /// Where the picture is, with one of the notebook's own already decoded.
    private enum Loaded {
        case image(NSImage)
        case web(URL)
        case missing
    }

    private struct Request: Equatable {
        let images: MarkdownImages
        let source: String
    }

    var body: some View {
        Group {
            switch loaded {
            case .image(let image): sized(Image(nsImage: image), natural: image.size.width)
            case .web(let url):
                AsyncImage(url: url) { phase in
                    if let image = phase.image { sized(image, natural: nil) }
                    else if phase.error != nil { missing }
                    else { ProgressView().controlSize(.small).frame(height: 40 * zoom) }
                }
            case .missing: missing
            case nil: Color.clear.frame(height: 1)
            }
        }
        .task(id: Request(images: images, source: source)) { loaded = await Self.load(images, source) }
    }

    /// Away from the main thread: an attachment is in base64, and a file is read from disk.
    @concurrent private static func load(_ images: MarkdownImages, _ source: String) async -> sending Loaded {
        func local(_ image: NSImage?) -> Loaded {
            guard let image, image.size.width > 0 else { return .missing }
            return .image(image)
        }
        switch images.find(source) {
        case .data(let data): return local(decodedImage(data))
        case .file(let url): return local((try? Data(contentsOf: url)).flatMap(decodedImage))
        case .web(let url): return .web(url)
        case .missing: return .missing
        }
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
            .background(Theme.fill, in: .rect(cornerRadius: Theme.Radius.chip * zoom))
    }
}
