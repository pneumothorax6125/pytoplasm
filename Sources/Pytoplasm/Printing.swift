import AppKit
import NotebookKit

/// Page Setup and Print, with the system's own sheets.
@MainActor
enum Printing {
    private static let paperKey = "PrintPaper"

    /// The paper chosen in Page Setup, also from the last time.
    static let info: NSPrintInfo = {
        let info = NSPrintInfo.shared
        if let saved = UserDefaults.standard.dictionary(forKey: paperKey) {
            if let name = saved["name"] as? String { info.paperName = NSPrinter.PaperName(name) }
            if let width = saved["width"] as? Double, let height = saved["height"] as? Double, width > 100, height > 100 {
                info.paperSize = CGSize(width: width, height: height)
            }
            info.orientation = saved["landscape"] as? Bool == true ? .landscape : .portrait
            if let scale = saved["scale"] as? Double, (0.1...10).contains(scale) { info.scalingFactor = scale }
        }
        return info
    }()

    private static func save() {
        var saved: [String: Any] = ["width": Double(info.paperSize.width), "height": Double(info.paperSize.height),
                                    "landscape": info.orientation == .landscape, "scale": Double(info.scalingFactor)]
        if let name = info.paperName { saved["name"] = name.rawValue }
        UserDefaults.standard.set(saved, forKey: paperKey)
    }

    /// Settings and others are not for printing from.
    private static var window: NSWindow? {
        let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }
        return window?.attachedSheet == nil ? window : nil
    }

    static func pageSetup() {
        let layout = NSPageLayout()
        guard let window else { return }
        layout.beginSheet(using: info, on: window) { result in
            if result == .changed { save() }
        }
    }

    static func print(_ notebook: Notebook) {
        guard let window else { return }
        operation(PrintJob(notebook), info: info).runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// The printed pages, written to a PDF file without the print sheet.
    @discardableResult
    static func pdf(_ notebook: Notebook, to url: URL) -> Bool {
        let info = Self.info.copy() as! NSPrintInfo
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        let operation = operation(PrintJob(notebook), info: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        return operation.run()
    }

    static func operation(_ job: PrintJob, info shared: NSPrintInfo, options: PrintOptions? = nil) -> NSPrintOperation {
        let info = shared.copy() as! NSPrintInfo
        // The pages have their own margins, which hold the header and the footer.
        (info.topMargin, info.bottomMargin, info.leftMargin, info.rightMargin) = (0, 0, 0, 0)
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.horizontalPagination = .clip
        info.verticalPagination = .clip
        // AppKit does not scale pages that a view divides itself. The view scales, from Page Setup's on.
        var options = options ?? PrintSettings.saved
        if options.scale == 1, (0.1...10).contains(info.scalingFactor) { options.scale = info.scalingFactor }
        info.scalingFactor = 1
        let view = PrintView(job, options)
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = job.name
        operation.showsProgressPanel = true
        operation.printPanel.options = [.showsCopies, .showsPageRange, .showsPaperSize, .showsOrientation, .showsPreview]
        operation.printPanel.addAccessoryController(PrintSettings(view))
        return operation
    }
}

/// Draws the pages, one below the other.
final class PrintView: NSView {
    let job: PrintJob
    var options: PrintOptions

    private struct Paper: Equatable {
        var size = CGSize.zero
        var margins = NSEdgeInsets()
        static func == (a: Paper, b: Paper) -> Bool { a.size == b.size && NSEdgeInsetsEqual(a.margins, b.margins) }
    }

    private var paper = Paper()
    private var laidOut: (paper: Paper, options: PrintOptions, layout: PrintLayout)?

    init(_ job: PrintJob, _ options: PrintOptions) {
        self.job = job
        self.options = options
        super.init(frame: NSRect(x: 0, y: 0, width: 595, height: 842))
        // Paper is white in dark mode too.
        appearance = NSAppearance(named: .aqua)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    var pageCount: Int { layout.pages.count }
    private var pageSize: CGSize { paper.size }
    private var content: CGRect {
        CGRect(x: paper.margins.left, y: paper.margins.top, width: max(100, pageSize.width - paper.margins.left - paper.margins.right),
               height: max(100, pageSize.height - paper.margins.top - paper.margins.bottom))
    }

    private var layout: PrintLayout {
        if let laidOut, laidOut.paper == paper, laidOut.options == options { return laidOut.layout }
        let layout = PrintLayout(job, options: options,
                                 size: CGSize(width: content.width / options.scale, height: content.height / options.scale))
        laidOut = (paper, options, layout)
        return layout
    }

    /// Takes the paper from the print sheet, where it can change at any time.
    func read(_ info: NSPrintInfo) {
        let size = info.paperSize, printable = info.imageablePageBounds
        // A margin, and no less than the printer needs. The header and the footer lie in it.
        func margin(_ least: CGFloat, _ edge: CGFloat) -> CGFloat { max(least, min(edge, least + 40) + (options.header ? 22 : 0)) }
        let valid = printable.width > 100 && printable.height > 100
        paper = Paper(size: size, margins: NSEdgeInsets(
            top: margin(54, valid ? size.height - printable.maxY : 0), left: max(50, valid ? printable.minX : 0),
            bottom: margin(54, valid ? printable.minY : 0), right: max(50, valid ? size.width - printable.maxX : 0)))
        setFrameSize(CGSize(width: pageSize.width, height: pageSize.height * CGFloat(max(1, layout.pages.count))))
    }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        if let info = NSPrintOperation.current?.printInfo { read(info) }
        range.pointee = NSRange(location: 1, length: layout.pages.count)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        NSRect(x: 0, y: pageSize.height * CGFloat(page - 1), width: pageSize.width, height: pageSize.height)
    }

    override func locationOfPrintRect(_ rect: NSRect) -> NSPoint { .zero }

    override func draw(_ dirtyRect: NSRect) {
        let layout = layout
        // Rounding must not bring in the edge of the next page.
        let shown = dirtyRect.insetBy(dx: 0, dy: 1)
        for (index, page) in layout.pages.enumerated() {
            let rect = rectForPage(index + 1)
            guard rect.intersects(shown), let context = NSGraphicsContext.current?.cgContext else { continue }
            if options.header { drawHeader(rect, index + 1, layout.pages.count) }
            context.saveGState()
            context.translateBy(x: rect.minX + content.minX, y: rect.minY + content.minY)
            context.scaleBy(x: options.scale, y: options.scale)
            page.drawings.forEach { $0() }
            context.restoreGState()
        }
    }

    private func drawHeader(_ rect: NSRect, _ page: Int, _ count: Int) {
        let font = NSFont.systemFont(ofSize: 8)
        let gray = NSColor(srgbRed: 0.4, green: 0.4, blue: 0.42, alpha: 1)
        func line(_ text: String) -> NSAttributedString { NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: gray]) }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let name = NSMutableAttributedString(attributedString: line(job.name))
        name.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: name.length))
        let area = content.offsetBy(dx: rect.minX, dy: rect.minY)
        name.draw(with: NSRect(x: area.minX, y: area.minY - 22, width: area.width, height: 12), options: .usesLineFragmentOrigin)
        line(job.date.formatted(date: .long, time: .omitted)).draw(at: NSPoint(x: area.minX, y: area.maxY + 10))
        let number = line("Page \(page) of \(count)")
        number.draw(at: NSPoint(x: area.maxX - number.size().width, y: area.maxY + 10))
    }
}

/// The app's part of the print sheet.
final class PrintSettings: NSViewController, NSPrintPanelAccessorizing {
    private static let contentKey = "PrintContent", numbersKey = "PrintNumbers", headerKey = "PrintHeader"

    /// From the last time. A single cell is only meant once.
    static var saved: PrintOptions {
        let defaults = UserDefaults.standard
        return PrintOptions(content: defaults.integer(forKey: contentKey) == 1 ? .withoutOutputs : .everything,
                            numbers: defaults.object(forKey: numbersKey) as? Bool ?? true, header: defaults.object(forKey: headerKey) as? Bool ?? true)
    }

    private let printView: PrintView
    /// The sheet watches these to draw its preview again.
    @objc dynamic private(set) var content: Int
    @objc dynamic private(set) var numbers: Bool
    @objc dynamic private(set) var header: Bool
    @objc dynamic private(set) var scale: Double

    private let popUp = NSPopUpButton()
    private let scalePopUp = NSPopUpButton()
    private lazy var scales: [Double] = Set([0.5, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 2, scale]).sorted()
    private lazy var numbersBox = NSButton(checkboxWithTitle: "Cell numbers", target: self, action: #selector(change))
    private lazy var headerBox = NSButton(checkboxWithTitle: "Header and footer", target: self, action: #selector(change))

    init(_ view: PrintView) {
        printView = view
        content = view.options.content.rawValue
        numbers = view.options.numbers
        header = view.options.header
        scale = Double(view.options.scale)
        super.init(nibName: nil, bundle: nil)
        title = "Pytoplasm"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        popUp.addItems(withTitles: ["Everything", "Without Outputs", "Selected Cell"])
        popUp.autoenablesItems = false
        popUp.item(at: 2)?.isEnabled = printView.job.hasSelection
        popUp.selectItem(at: content)
        popUp.target = self
        popUp.action = #selector(change)
        scalePopUp.addItems(withTitles: scales.map { $0.formatted(.percent.precision(.fractionLength(0...1))) })
        scalePopUp.selectItem(at: scales.firstIndex(of: scale) ?? 0)
        scalePopUp.target = self
        scalePopUp.action = #selector(change)
        popUp.setAccessibilityLabel("Print")
        scalePopUp.setAccessibilityLabel("Scale")
        numbersBox.state = numbers ? .on : .off
        headerBox.state = header ? .on : .off
        let grid = NSGridView(views: [[NSTextField(labelWithString: "Print:"), popUp],
                                      [NSTextField(labelWithString: "Scale:"), scalePopUp],
                                      [NSGridCell.emptyContentView, numbersBox], [NSGridCell.emptyContentView, headerBox]])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.translatesAutoresizingMaskIntoConstraints = false
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 132))
        view.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            grid.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            grid.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
            grid.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
        ])
        self.view = view
    }

    @objc func change() {
        let options = PrintOptions(content: PrintOptions.Content(rawValue: popUp.indexOfSelectedItem) ?? .everything,
                                   numbers: numbersBox.state == .on, header: headerBox.state == .on,
                                   scale: CGFloat(scales.indices.contains(scalePopUp.indexOfSelectedItem) ? scales[scalePopUp.indexOfSelectedItem] : 1))
        // Before the sheet hears of it.
        printView.options = options
        let defaults = UserDefaults.standard
        if options.content != .selectedCell { defaults.set(options.content.rawValue, forKey: Self.contentKey) }
        defaults.set(options.numbers, forKey: Self.numbersKey)
        defaults.set(options.header, forKey: Self.headerKey)
        content = options.content.rawValue
        numbers = options.numbers
        header = options.header
        scale = Double(options.scale)
    }

    func localizedSummaryItems() -> [[NSPrintPanel.AccessorySummaryKey: String]] {
        let options = printView.options
        let content = switch options.content { case .everything: "Everything"; case .withoutOutputs: "Without Outputs"; case .selectedCell: "Selected Cell" }
        return [[.itemName: "Print", .itemDescription: content],
                [.itemName: "Scale", .itemDescription: Double(options.scale).formatted(.percent)],
                [.itemName: "Cell numbers", .itemDescription: options.numbers ? "On" : "Off"],
                [.itemName: "Header and footer", .itemDescription: options.header ? "On" : "Off"]]
    }

    func keyPathsForValuesAffectingPreview() -> Set<String> { ["content", "numbers", "header", "scale"] }
}
