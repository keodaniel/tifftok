import SwiftUI

enum Theme {
    static let purple = Color(red: 0x7A / 255, green: 0x12 / 255, blue: 0xD4 / 255)
    static let highlight = Color(red: 0x9B / 255, green: 0x1F / 255, blue: 0xF2 / 255)
    /// Light purple for text buttons on system grey (alerts), where the brand purple is too dark to read.
    static let alertTint = Color(red: 0xC9 / 255, green: 0x9B / 255, blue: 0xFF / 255)
    static let background = Color(red: 0.05, green: 0.04, blue: 0.08)
    static let card = Color(red: 0.11, green: 0.09, blue: 0.16)
    static let secondaryText = Color.white.opacity(0.62)
    static let radius: CGFloat = 18

    static var gradient: LinearGradient {
        LinearGradient(colors: [purple, highlight], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).stroke(Color.white.opacity(0.06)))
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }
}

struct Pill: View {
    let text: String
    var color: Color = Theme.purple

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color.opacity(0.28), in: Capsule())
            .foregroundStyle(Color.white)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(Theme.gradient, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

func formatDuration(_ seconds: Double) -> String {
    let s = Int(seconds.rounded())
    return s >= 3600
        ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        : String(format: "%d:%02d", s / 60, s % 60)
}

func parseDate(_ iso: String?) -> Date? {
    guard let iso else { return nil }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: iso) { return d }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: iso)
}

/// A gentle pulse for placeholder content while something loads.
struct Pulse: ViewModifier {
    @State private var dim = false

    func body(content: Content) -> some View {
        content
            .opacity(dim ? 0.45 : 1)
            .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = true }
    }
}

extension View {
    func pulsing() -> some View { modifier(Pulse()) }
}

/// Friendly full-area state for something that failed to load, with a way forward.
struct ErrorState: View {
    var title: String = "Something went wrong"
    let message: String
    var retryTitle: String = "Try again"
    let retry: () -> Void
    var messageIdentifier: String = "errorMessage"
    var retryIdentifier: String = "errorRetry"

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(Theme.highlight)
            Text(title).font(.headline).multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                .accessibilityIdentifier(messageIdentifier)
            Button(action: retry) {
                Text(retryTitle).frame(maxWidth: 220)
            }
            .buttonStyle(PrimaryButtonStyle())
            .frame(maxWidth: 220)
            .padding(.top, 6)
            .accessibilityIdentifier(retryIdentifier)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

/// A dismissable one-line banner for a failed refresh when content is already on screen.
struct ErrorBanner: View {
    let message: String
    let dismiss: () -> Void
    var identifier: String = "errorBanner"

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier(identifier)
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.footnote.weight(.semibold))
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(12)
        .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
