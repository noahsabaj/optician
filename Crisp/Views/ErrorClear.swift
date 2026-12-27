import SwiftUI

/// Runs `clear` once the 3 s an inline error stays on screen are up.
@MainActor
func clearErrorLater(_ clear: @escaping @MainActor () -> Void) {
    Task { @MainActor in
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        clear()
    }
}

/// Shows an inline error for 3 s, unless a newer one takes its place.
@MainActor
func showError(_ text: String, in error: Binding<String?>, animation: Animation? = nil) {
    withAnimation(animation) { error.wrappedValue = text }
    clearErrorLater {
        guard error.wrappedValue == text else { return }
        withAnimation(animation) { error.wrappedValue = nil }
    }
}

extension Binding {
    /// A controller's published property.
    @MainActor
    init<Owner: AnyObject>(_ owner: Owner, _ path: ReferenceWritableKeyPath<Owner, Value>) {
        self.init(get: { owner[keyPath: path] }, set: { owner[keyPath: path] = $0 })
    }
}

/// An inline error; nothing without a text.
struct ErrorText: View {
    let text: String?

    var body: some View {
        if let text { Text(text).font(.caption).foregroundColor(.red) }
    }
}

/// An inline error under a row of the panel.
struct RowError: View {
    let text: String?
    var inset: CGFloat = 12

    var body: some View {
        if text != nil {
            ErrorText(text: text).padding(.horizontal, inset).padding(.bottom, 4)
        }
    }
}

/// A line with a symbol at the end of a list in the panel.
struct NoticeLine: View {
    let symbol: String
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.caption2)
                .foregroundColor(color)
            Text(text)
                .font(.caption2)
                .foregroundColor(color)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .transition(.opacity)
    }
}
