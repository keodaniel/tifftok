import SwiftUI

enum Theme {
    static let purple = Color(red: 0x7A / 255, green: 0x12 / 255, blue: 0xD4 / 255)
    static let highlight = Color(red: 0x9B / 255, green: 0x1F / 255, blue: 0xF2 / 255)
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
