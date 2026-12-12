import NotebookKit
import SwiftUI

/// The first question of an earlier conversation.
struct EarlierRow: View {
    let conversation: Tutor.Conversation
    let open: () -> Void
    @State private var hovering = false

    private var date: String {
        let day = conversation.started, calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        let sameYear = calendar.isDate(day, equalTo: .now, toGranularity: .year)
        return day.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.year().month(.abbreviated).day())
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                Text(conversation.exchanges.first?.question ?? "").lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Unknown in a file that was changed by hand.
                if conversation.started != .distantPast { Text(date).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Color.primary.opacity(hovering ? 0.06 : 0), in: .rect(cornerRadius: Theme.Radius.chip))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -8)
        .onHover { hovering = $0 }
        .help("Show this conversation")
    }
}

struct ExchangeView: View {
    let exchange: Tutor.Exchange
    let waiting: Bool
    let activity: Tutor.Activity?
    let retry: (() -> Void)?
    let undo: (() -> Void)?
    /// Opens a notebook or shows a folder that the tutor made.
    var show: (Tutor.Made) -> Void = { _ in }
    var remove: ((Tutor.Made) -> Void)?
    /// The tutor is answering, and may still be writing into what Undo and Move to Trash act on. They stay, only disabled:
    /// gone, the answers above a new question would be shorter while it is answered and push it down when they came back.
    var busy = false
    /// Not the last any more: shown whole at once, so that it does not grow above a new question and push it down.
    var settled = false
    @Environment(\.zoom) private var zoom
    @State private var pacer = AnswerPacer()

    static func text(_ item: Tutor.Made) -> String {
        switch item.kind {
        case .notebook: "Made the notebook \(item.name)."
        case .folder: "Made the folder \(item.name)."
        case .changed: "Wrote into the notebook \(item.name)."
        }
    }

    /// What is shown while waiting: a tool, or else thinking until the first word.
    private var shown: Tutor.Activity? {
        guard waiting else { return nil }
        return activity ?? (pacer.text.isEmpty ? .thinking : nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let code = exchange.code { CodeSnippet(code: code, lines: 8) }
            TutorText(question: exchange.question, answer: pacer.text, zoom: zoom, family: CodeFont.shared.family)
                // An answer that is there already, as from the file, is shown whole. One that arrives is let out evenly.
                .onAppear { pacer.start(exchange.answer, streaming: waiting && !settled) }
                .onChange(of: exchange.answer) { _, answer in pacer.follow(answer) }
                .onChange(of: settled) { if settled { pacer.finish() } }
                // Its box grows at once. Animated, as when the activity row goes, it would lag behind the text and cut it off.
                .transaction { $0.animation = nil }
            if let shown { ActivityRow(activity: shown).transition(.opacity) }
            if exchange.wrote {
                Note("Written into the notebook.", "checkmark.circle.fill", tint: Theme.accent) {
                    if let undo {
                        NoteButton("Undo", "arrow.uturn.backward", action: undo).help("Put the cells back as they were").disabled(busy)
                    }
                }
            }
            ForEach(exchange.made) { item in
                Note(Self.text(item), "checkmark.circle.fill", tint: Theme.accent) {
                    HStack(spacing: 6) {
                        NoteButton(item.kind == .folder ? "Show" : "Open", "arrow.up.forward") { show(item) }
                        // Not what was theirs before.
                        if item.kind != .changed, let remove {
                            NoteButton("Move to Trash", "trash") { remove(item) }.help("Asks first. It can be put back from the Trash.").disabled(busy)
                        }
                    }
                }
            }
            if exchange.cutOff {
                Note("The answer got too long and stops here.", "scissors", tint: .secondary) { EmptyView() }
            }
            if let problem = exchange.problem {
                Note(problem, "exclamationmark.triangle.fill", tint: .orange, selectable: true) {
                    if let retry { NoteButton("Try Again", "arrow.clockwise", action: retry) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.2), value: shown)
    }
}

/// Lets out an answer that arrives in bursts at an even pace, a word at a time,
/// faster the further behind it is, so that it reads as typed rather than jumping.
@MainActor @Observable
final class AnswerPacer {
    private(set) var text = ""
    @ObservationIgnored private var target = ""
    @ObservationIgnored private var task: Task<Void, Never>?
    static let tick: Duration = .milliseconds(30)

    func start(_ answer: String, streaming: Bool) {
        // SwiftUI can tell of more of the answer before the view appears with what it was made with: keep the more.
        let answer = target.hasPrefix(answer) ? target : answer
        target = answer
        if !streaming { show(answer) }
        follow(answer)
    }

    func follow(_ answer: String) {
        target = answer
        // Started over, as when tried again.
        if !answer.hasPrefix(text) { show(String(answer.prefix(Self.common(text, answer)))) }
        guard task == nil, text.utf8.count < target.utf8.count else { return }
        task = Task { [weak self] in
            while let self, !Task.isCancelled {
                let next = Self.next(shown: text.utf8.count, in: target)
                if next != text.utf8.count { show(String(target[..<target.utf8.index(target.startIndex, offsetBy: next)])) }
                if next >= target.utf8.count { break }
                try? await Task.sleep(for: Self.tick)
            }
            self?.task = nil
        }
    }

    /// All of it at once.
    func finish() {
        task?.cancel()
        task = nil
        show(target)
    }

    private func show(_ new: String) { if text != new { text = new } }

    private static func common(_ a: String, _ b: String) -> Int { zip(a, b).prefix { $0 == $1 }.count }

    /// How far to show at the next tick, in UTF-8 bytes: at least a few characters, a fifth of what is waiting,
    /// and then to the end of the word, so that words come whole. Looks only at what it lets out.
    static func next(shown: Int, in target: String) -> Int {
        let total = target.utf8.count
        guard shown < total else { return total }
        var step = max(3, Int((Double(total - shown) * 0.2).rounded(.up)))
        var end = target.utf8.index(target.startIndex, offsetBy: shown)
        while end < target.endIndex, step > 0 { end = target.index(after: end); step -= 1 }
        var limit = 16
        while end < target.endIndex, !target[end].isWhitespace, limit > 0 { end = target.index(after: end); limit -= 1 }
        return target.utf8.distance(from: target.startIndex, to: end)
    }
}

/// What the tutor is doing, with a symbol for each kind, so that thinking does not look like writing.
struct ActivityRow: View {
    let activity: Tutor.Activity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: activity.symbol)
                .font(.system(size: Theme.size(14), weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 20)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.breathe, options: .repeating, isActive: !reduceMotion && activity == .thinking)
                .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion && activity != .thinking)
            Text(activity.text).foregroundStyle(.secondary).contentTransition(.opacity)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// A line under an answer: what happened to it, with what can be done about it.
private struct Note<Actions: View>: View {
    let text: String
    let symbol: String
    let tint: Color
    let selectable: Bool
    @ViewBuilder let actions: Actions

    init(_ text: String, _ symbol: String, tint: Color, selectable: Bool = false, @ViewBuilder actions: () -> Actions) {
        self.text = text
        self.symbol = symbol
        self.tint = tint
        self.selectable = selectable
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 20)
                Group {
                    if selectable { Text(text).textSelection(.enabled) } else { Text(text) }
                }
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            actions.padding(.leading, 28)
        }
        .font(.system(size: Theme.size(14)))
    }
}

/// A small action under an answer, lighter than a bordered button.
private struct NoteButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, _ symbol: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: Theme.size(13), weight: .medium))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 10).padding(.vertical, 4)
                // Clear at rest, so that a row of them reads as words, not chips. The bed comes with the pointer.
                .background(Theme.accent.opacity(hovering ? 0.12 : 0), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct CodeSnippet: View {
    let code: String
    let lines: Int
    var boxed = true

    var body: some View {
        Text(Theme.python(code.trimmingCharacters(in: .newlines), zoom: 1.08))
            .lineLimit(lines)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(boxed ? 8 : 0)
            .background(boxed ? Theme.fill : .clear, in: .rect(cornerRadius: Theme.Radius.well))
            .overlay { if boxed { RoundedRectangle(cornerRadius: Theme.Radius.well).strokeBorder(Theme.line) } }
            .accessibilityLabel("Selected code")
            .accessibilityValue(code)
    }
}

struct PanelButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    private let filled: Bool

    init(_ title: String, _ symbol: String, filled: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.filled = filled
        self.action = action
    }

    private var bed: Color {
        // Dark enough for the white symbol on it.
        if filled { return enabled ? Theme.accent.opacity(hovering ? 0.85 : 1) : Color.primary.opacity(0.06) }
        return Color.primary.opacity(hovering && enabled ? 0.08 : 0)
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: Theme.size(12), weight: .semibold))
                .foregroundStyle(filled && enabled ? Color.white : .secondary.opacity(enabled ? 1 : 0.6))
                .frame(width: Theme.size(26), height: Theme.size(26))
                .background(bed, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(title)
        .accessibilityLabel(title)
    }
}
