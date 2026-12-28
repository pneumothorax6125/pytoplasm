import AppKit
import NotebookKit
import SwiftUI

@MainActor
enum TutorAsk {
    /// Where the panel keeps whether it is open.
    static let key = "TutorPanel"

    /// A text view with selected text, in a cell or its output.
    static func selection(in window: NSWindow?) -> NSTextView? {
        guard let view = window?.firstResponder as? NSTextView, isOfCell(view), view.selectedRange().length > 0 else { return nil }
        return view
    }

    static func isOfCell(_ view: NSTextView) -> Bool { view is CellTextView || view is OutputTextView }

    /// The cell whose code or output this shows.
    static func cell(of view: NSTextView, in notebook: Notebook) -> Cell? {
        var id = (view as? CellTextView)?.cell?.id
        var parent = view.superview
        while id == nil, let here = parent {
            id = (here as? OutputScrollView)?.cell ?? (here as? TableTextView)?.cell
            parent = here.superview
        }
        return notebook.cells.first { $0.id == id }
    }

    /// About the selected text. Otherwise the whole selected cell.
    static func open(_ notebook: Notebook) {
        if let view = selection(in: NSApp.mainWindow) { openSelection(notebook, in: view) }
        else if let cell = notebook.selectedCell { openCell(notebook, cell) }
        else { show() }
    }

    static func openSelection(_ notebook: Notebook, in view: NSTextView) {
        guard cell(of: view, in: notebook) != nil else { return }
        notebook.tutor.begin((view.string as NSString).substring(with: view.selectedRange()))
        show()
    }

    static func openCell(_ notebook: Notebook, _ cell: Cell) {
        notebook.selection = cell.id
        notebook.tutor.begin(cell.source, cell: cell.id)
        show()
    }

    private static func show() { UserDefaults.standard.set(true, forKey: key) }
}

/// What the student is looking at: the text they selected, or else the selected cell.
@MainActor @Observable
final class TutorFocus {
    /// The cell with the selected text.
    private(set) var textCell: Cell.ID?
    @ObservationIgnored private weak var view: NSTextView?
    @ObservationIgnored private var pending: Task<Void, Never>?

    func cell(in notebook: Notebook) -> Cell? {
        // Output can be selected without selecting its cell.
        textCell.flatMap { id in notebook.cells.first { $0.id == id } } ?? notebook.selectedCell
    }

    /// Takes what is selected already.
    func start(_ notebook: Notebook, in window: NSWindow?) {
        view = TutorAsk.selection(in: window)
        update(notebook)
    }

    func textSelectionChanged(_ view: NSTextView, in notebook: Notebook) {
        // Views that lost the keyboard still change their selection, as with new output.
        guard TutorAsk.isOfCell(view), view.window?.firstResponder === view, TutorAsk.cell(of: view, in: notebook) != nil else { return }
        self.view = view
        updateSoon(notebook)
    }

    func cellSelectionChanged(_ notebook: Notebook) {
        if let view, TutorAsk.cell(of: view, in: notebook)?.id != notebook.selection { self.view = nil }
        update(notebook)
    }

    /// Not at every step of a drag, or every typed letter.
    func updateSoon(_ notebook: Notebook) {
        pending?.cancel()
        pending = Task { [weak self, weak notebook] in
            try? await Task.sleep(for: .milliseconds(120))
            if !Task.isCancelled, let self, let notebook { update(notebook) }
        }
    }

    func update(_ notebook: Notebook) {
        pending?.cancel()
        pending = nil
        if let view, view.window != nil, view.selectedRange().length > 0, let cell = TutorAsk.cell(of: view, in: notebook) {
            if textCell != cell.id { textCell = cell.id }
            return notebook.tutor.follow((view.string as NSString).substring(with: view.selectedRange()))
        }
        view = nil
        if textCell != nil { textCell = nil }
        if let cell = notebook.selectedCell { notebook.tutor.follow(cell.source, cell: cell.id) }
    }
}

/// Tells VoiceOver what happened, as when an answer is done. Tests listen in.
@MainActor
enum Announcer {
    static var post: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
}

/// The conversation with the tutor, in the window's inspector.
struct TutorPanel: View {
    /// A pill with one line, and still the same corners with more.
    private static let pill = RoundedRectangle(cornerRadius: 20, style: .circular)

    @Bindable var notebook: Notebook
    @State private var focus = TutorFocus()
    /// The question just asked. It stays at the top, with its answer growing below it.
    @State private var pinned: Tutor.Exchange.ID?
    @State private var viewport: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var window = WindowReader()
    @FocusState private var focused: Bool

    private var cell: Cell? { focus.cell(in: notebook) }
    /// One for the notebook. What is selected goes along with a question, so there is nothing to choose.
    private var tutor: Tutor { notebook.tutor }

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                if tutor.exchanges.isEmpty, tutor.earlier.isEmpty { empty } else { conversation(tutor) }
            }
            // The conversation goes on below the glass.
            .safeAreaInset(edge: .bottom, spacing: 0) { QuestionBar(notebook: notebook, focused: $focused, send: send) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // With the text size chosen for the whole Mac, as the page.
        .font(.system(size: 15 * SystemText.shared.scale))
        .background { WindowView(reader: window) }
        .background { SourceWatch(cell: cell) { focus.updateSoon(notebook) } }
        .onAppear { focus.start(notebook, in: window.view.window ?? NSApp.mainWindow) }
        .onChange(of: notebook.selection) { focus.cellSelectionChanged(notebook) }
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in
            guard let view = note.object as? NSTextView, view.window === window.view.window else { return }
            focus.textSelectionChanged(view, in: notebook)
        }
        .task(id: tutor.wantsFocus) {
            guard tutor.wantsFocus else { return }
            // After a panel that just opened has its field.
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            focused = true
            tutor.wantsFocus = false
        }
        // VoiceOver does not see the answer arrive, so it hears when it is done.
        .onChange(of: tutor.isBusy) { _, busy in
            guard !busy, let last = tutor.exchanges.last else { return }
            Announcer.post(last.problem.map { "The tutor could not answer: \($0)" } ?? "The tutor answered.")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tutor")
    }

    private var header: some View {
        HStack(spacing: 2) {
            Label("Tutor", systemImage: "eyeglasses").fontWeight(.semibold).foregroundStyle(Theme.accent)
            Spacer(minLength: 8)
            if !tutor.exchanges.isEmpty {
                // A round button of clear glass, without the accent that a glass button style takes from the tint.
                Button { tutor.restart() } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: Theme.size(12), weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: Theme.size(28), height: Theme.size(28))
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(.clear.interactive(), in: .circle)
                .help("New Conversation")
                .accessibilityLabel("New Conversation")
            }
        }
        .padding(.leading, 16).padding([.trailing, .vertical], 9)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "eyeglasses").font(.system(size: Theme.size(26), weight: .light)).foregroundStyle(Theme.accent)
            Text("Ask the tutor").fontWeight(.semibold)
            Text("About the notebook, or about the cell you are in. Select code or output to ask about just that part.")
                .font(.system(size: Theme.size(14))).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func conversation(_ tutor: Tutor) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !tutor.earlier.isEmpty { earlier(tutor) }
                    ForEach(tutor.exchanges) { exchange in
                        let last = exchange.id == tutor.exchanges.last?.id
                        ExchangeView(exchange: exchange, waiting: last && tutor.isBusy, activity: last ? tutor.activity : nil,
                                     retry: last && !tutor.isBusy ? { retry(tutor) } : nil,
                                     undo: exchange.canUndo ? { tutor.undo(exchange.id, in: notebook) } : nil,
                                     show: { AppState.shared.show($0) },
                                     remove: { AppState.shared.remove($0) },
                                     busy: tutor.isBusy,
                                     settled: !last)
                            // Room below a short answer, so that the question can be at the top. Less than all, for the space above it.
                            .frame(minHeight: last && exchange.id == pinned ? max(0, viewport - 16) : nil, alignment: .top)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
            // On each question sent, also one asked again: that keeps its place, so a change of `pinned` would miss it.
            .onChange(of: tutor.sent) {
                guard let last = tutor.exchanges.last?.id else { return }
                pinned = last
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { scroll.scrollTo(last, anchor: .top) }
            }
        }
        .scrollIndicators(.never)
        // Only at first: a growing answer must not push its question away.
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .sizeChanges)
        .defaultScrollAnchor(.top, for: .alignment)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        // Another cell starts at its own end.
        .id(ObjectIdentifier(tutor))
        .environment(\.zoom, 1.08 * SystemText.shared.scale)
    }

    private func earlier(_ tutor: Tutor) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Earlier").font(.system(size: Theme.size(14))).foregroundStyle(.secondary).padding(.bottom, 4)
            ForEach(tutor.earlier) { conversation in
                EarlierRow(conversation: conversation) { tutor.open(conversation.id) }
                    .disabled(tutor.isBusy)
                    .contextMenu {
                        Button("Delete", role: .destructive) { tutor.remove(conversation.id, in: notebook) }
                    }
            }
            if !tutor.exchanges.isEmpty { Divider().padding(.top, 10) }
        }
    }

    /// Apart, so that typing updates only the field, not the conversation above it.
    private struct QuestionBar: View {
        @Bindable var notebook: Notebook
        var focused: FocusState<Bool>.Binding
        let send: () -> Void

        private var tutor: Tutor { notebook.tutor }

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                if let code = tutor.attached {
                    HStack(alignment: .top, spacing: 0) {
                        CodeSnippet(code: code, lines: 3, boxed: false).padding(.vertical, 6).padding(.leading, 10)
                        PanelButton("Remove Code", "xmark") { tutor.detach() }
                    }
                    // Not a token: the pill's 20 less the 5 around it, so that the corners are concentric.
                    .background(Theme.fill, in: .rect(cornerRadius: 15))
                    .padding([.horizontal, .top], 5)
                }
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Ask the tutor", text: $notebook.question, axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(1...8).focused(focused)
                        .onSubmit(send)
                        // Gives the keys back to the notebook.
                        .onExitCommand { focused.wrappedValue = false }
                        .padding(.vertical, 5)
                        .frame(minHeight: 30)
                    Group {
                        if tutor.isBusy {
                            PanelButton("Stop", "stop.fill", filled: true) { tutor.stop() }
                        } else {
                            PanelButton("Send", "arrow.up", filled: true, action: send).disabled(TutorPanel.isBlank(notebook.question))
                        }
                    }
                    // As high as one line, so that it is in its middle, and beside the last of several.
                    .frame(height: 30)
                }
                // The button is 26 wide and high, so this leaves 7 on three sides of it.
                .padding(.leading, 14).padding(.trailing, 7).padding(.bottom, 5).padding(.top, tutor.attached == nil ? 5 : 0)
            }
            // One box, with the code in it as in a message.
            .glassEffect(.regular.interactive(), in: TutorPanel.pill)
            .overlay {
                // The glass has its own edge, so only for the keyboard.
                if focused.wrappedValue { TutorPanel.pill.strokeBorder(Theme.accent.opacity(0.6), lineWidth: 2).allowsHitTesting(false) }
            }
            .padding(8)
        }
    }

    private static func isBlank(_ question: String) -> Bool { question.allSatisfy(\.isWhitespace) }

    private func send() {
        // What was selected a moment ago.
        focus.update(notebook)
        guard !Self.isBlank(notebook.question), !tutor.isBusy else { return }
        tutor.ask(notebook.question, in: notebook)
        pinned = tutor.exchanges.last?.id
        notebook.question = ""
        tutor.wantsFocus = true
    }

    private func retry(_ tutor: Tutor) {
        tutor.retry(in: notebook)
        pinned = tutor.exchanges.last?.id
    }

    private final class WindowReader { let view = PassiveView() }

    private final class PassiveView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private struct WindowView: NSViewRepresentable {
        let reader: WindowReader
        func makeNSView(context: Context) -> NSView { reader.view }
        func updateNSView(_ view: NSView, context: Context) {}
    }

    /// Apart, so that typing does not update the panel.
    private struct SourceWatch: View {
        let cell: Cell?
        let changed: () -> Void
        var body: some View { Color.clear.onChange(of: cell?.source) { changed() } }
    }
}
