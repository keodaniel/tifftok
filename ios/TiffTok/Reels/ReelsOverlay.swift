import SwiftUI
import TiffTokCore

/// Instagram's Reels screen drawn over a 9:16 preview: its header, action buttons and caption area,
/// plus a dashed frame around what stays visible. Anything outside the frame sits under Instagram's UI.
struct ReelsOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let safe = ReelsSafeZone.safeRect(width: Double(w), height: Double(h))
            let unit = w / 100
            ZStack(alignment: .topLeading) {
                // Shade what Instagram covers.
                Path { p in
                    p.addRect(CGRect(x: 0, y: 0, width: w, height: h))
                    p.addRect(CGRect(x: safe.x, y: safe.y, width: safe.width, height: safe.height))
                }
                .fill(Color.black.opacity(0.28), style: FillStyle(eoFill: true))

                RoundedRectangle(cornerRadius: unit * 1.5)
                    .stroke(Color.white.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .frame(width: safe.width, height: safe.height)
                    .offset(x: safe.x, y: safe.y)

                header(unit: unit).frame(width: w, height: h * ReelsSafeZone.top, alignment: .center)

                actions(unit: unit)
                    .frame(width: w * ReelsSafeZone.right)
                    .offset(x: w * (1 - ReelsSafeZone.right), y: h * 0.50)

                caption(unit: unit)
                    .frame(width: w * (1 - ReelsSafeZone.right) - unit * 4, alignment: .leading)
                    .offset(x: unit * 4, y: h * (1 - ReelsSafeZone.bottom) + unit * 3)
            }
            .foregroundStyle(Color.white.opacity(0.88))
            .shadow(color: .black.opacity(0.5), radius: 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func header(unit: CGFloat) -> some View {
        HStack {
            Text("Reels").font(.system(size: unit * 6, weight: .bold))
            Spacer()
            Image(systemName: "camera").font(.system(size: unit * 5.5))
        }
        .padding(.horizontal, unit * 4)
    }

    private func actions(unit: CGFloat) -> some View {
        VStack(spacing: unit * 4.5) {
            action("heart", "1.2K", unit: unit)
            action("bubble.right", "48", unit: unit)
            action("paperplane", "96", unit: unit)
            Image(systemName: "ellipsis").font(.system(size: unit * 5))
            RoundedRectangle(cornerRadius: unit * 1.2)
                .stroke(Color.white.opacity(0.9), lineWidth: 1.5)
                .frame(width: unit * 7, height: unit * 7)
        }
    }

    private func action(_ icon: String, _ count: String, unit: CGFloat) -> some View {
        VStack(spacing: unit * 0.8) {
            Image(systemName: icon).font(.system(size: unit * 6.5))
            Text(count).font(.system(size: unit * 3, weight: .semibold))
        }
    }

    private func caption(unit: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: unit * 2) {
            HStack(spacing: unit * 2) {
                Circle().fill(Color.white.opacity(0.85)).frame(width: unit * 7, height: unit * 7)
                Text("yourshow").font(.system(size: unit * 3.6, weight: .semibold))
                Text("Follow")
                    .font(.system(size: unit * 3.2, weight: .semibold))
                    .padding(.horizontal, unit * 2.4).padding(.vertical, unit * 0.8)
                    .overlay(RoundedRectangle(cornerRadius: unit * 1.5).stroke(Color.white.opacity(0.85), lineWidth: 1))
            }
            Capsule().fill(Color.white.opacity(0.7)).frame(width: unit * 56, height: unit * 2.4)
            Capsule().fill(Color.white.opacity(0.5)).frame(width: unit * 38, height: unit * 2.4)
            HStack(spacing: unit * 1.5) {
                Image(systemName: "music.note").font(.system(size: unit * 3.2))
                Text("Original audio").font(.system(size: unit * 3.2))
            }
        }
    }
}

/// The small "Instagram view" pill that turns the overlay on and off. Remembered across launches.
struct ReelsOverlayToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Label("Instagram view", systemImage: isOn ? "eye.fill" : "eye")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(isOn ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(Color.black.opacity(0.45)), in: Capsule())
                .foregroundStyle(Color.white)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityHint("Shows where Instagram's buttons and caption will cover the Reel")
        .accessibilityIdentifier("reelsOverlayToggle")
    }
}

enum ReelsOverlaySetting {
    static let key = "reelsOverlay"
}
