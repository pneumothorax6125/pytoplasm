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
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: kind == .problem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(kind == .problem ? Color.orange : Color.secondary)
                .accessibilityHidden(true)
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: kind == .problem ? 460 : nil, alignment: .leading)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.borderless).fontWeight(.semibold).foregroundStyle(Theme.accent)
            }
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 18, height: 18).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .font(.system(size: 13))
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(kind == .problem ? "Problem" : "Notice")
    }
}

/// Shows a notice for a while, then takes it away.
struct FadingNotice: ViewModifier {
    let text: String?
    let seconds: Double
    let clear: () -> Void

    func body(content: Content) -> some View {
        content.task(id: text) {
            guard text != nil else { return }
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { clear() }
        }
    }
}
