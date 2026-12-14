import SwiftUI

/// A short message that slides in at the bottom, used to say why a read-only control did nothing.
struct ReadOnlyToast: ViewModifier {
    @EnvironmentObject var auth: AuthStore

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let text = auth.notice {
                HStack(spacing: 8) {
                    Image(systemName: auth.noticeIcon).font(.footnote)
                    Text(text).font(.footnote.weight(.semibold)).multilineTextAlignment(.leading)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.card, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.12)))
                .padding(.bottom, 24)
                .padding(.horizontal, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("toast")
            }
        }
        .animation(.easeInOut(duration: 0.2), value: auth.notice)
    }
}

extension View {
    /// Shows the read-only explanation toast over this view (add it to screens that open as sheets too).
    func readOnlyToast() -> some View { modifier(ReadOnlyToast()) }
}

/// "Demo account · read-only", shown on Home for the review account.
struct ReadOnlyPill: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "eye").font(.caption)
            Text("Demo account \u{00B7} read-only")
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Color.orange.opacity(0.22), in: Capsule())
        .foregroundStyle(Color.orange)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("readOnlyPill")
    }
}
