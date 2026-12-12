import SwiftUI

/// A message at the top of the page that does not stop the work, unlike an alert: something that went wrong,
/// or a change that can be taken back.
struct NoticeBar: View {
    enum Kind { case problem, done }

    let kind: Kind
    let text: String
    /// Such as "Undo".
    var actionTitle: String?
    var action: (() -> Void)?
    /// It goes by itself after this long, not counting while the pointer is on it.
    var fadesAfter: Double?
    let dismiss: () -> Void
    @State private var fade = NoticeFade()

    private var title: String { kind == .problem ? "Problem" : "Notice" }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: kind == .problem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(kind == .problem ? Color.orange : Color.secondary)
                .accessibilityHidden(true)
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: kind == .problem ? Theme.size(460) : nil, alignment: .leading)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.borderless).fontWeight(.semibold).foregroundStyle(Theme.accent)
            }
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: Theme.size(10), weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: Theme.size(18), height: Theme.size(18)).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .font(.system(size: Theme.size(13)))
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 9)
        .glassEffect(.regular, in: Theme.floatingShape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .onHover { fade.hovering = $0 }
        // Read out when it comes, or VoiceOver would not know it is there.
        .onChange(of: text, initial: true) { Announcer.post("\(title): \(text)") }
        .task(id: text) {
            guard let fadesAfter else { return }
            if (try? await fade.wait(seconds: fadesAfter)) != nil { dismiss() }
        }
    }
}

/// Counts the time a notice is shown, stopping while the pointer is on it.
@MainActor final class NoticeFade {
    var hovering = false

    /// Throws when cancelled, as when the notice changes or goes.
    func wait(seconds: Double) async throws {
        let step = 0.1
        var left = seconds
        while left > 0 {
            try await Task.sleep(for: .seconds(min(step, left)))
            if !hovering { left -= step }
        }
    }
}
