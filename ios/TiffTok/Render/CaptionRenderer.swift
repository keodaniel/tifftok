import CoreImage
import CoreText
import TiffTokCore
import UIKit

/// Draws caption lines and the hook title as transparent bands in 1080x1920 output space.
/// Everything stays inside the Reels safe zones (top 13%, bottom 22%, left 6%, right 17%).
/// Lines and the hook box are centred on the frame, like the OptiPlex renderer, so they use the
/// wider right margin on both sides (task 25: centring them in the safe zone put them ~97 px left).
/// Images are returned as CIImages already positioned for the compositor (Core Image, y up).
final class CaptionRenderer: @unchecked Sendable {
    static let outputWidth: CGFloat = 1080
    static let outputHeight: CGFloat = 1920
    private static let safeRight: CGFloat = 1080 * 0.17
    private static let safeTop: CGFloat = 1920 * 0.13
    private static let bandHeight: CGFloat = 360
    /// Caption centre line, as a fraction of the frame height from the top.
    private static let captionCentre: CGFloat = 0.62

    private let style: CaptionStyle
    private let lock = NSLock()
    private var cache: [String: CIImage] = [:]
    private var hookCache: [String: CIImage] = [:]

    init(style: CaptionStyle) {
        self.style = style
    }

    /// The widest a centred line or hook box can be: the right-hand safe margin on both sides (about 713 px).
    static var centredWidth: CGFloat { outputWidth - safeRight * 2 }
    private var safeWidth: CGFloat { Self.centredWidth }

    // MARK: Fonts and colours

    private func font(size: CGFloat) -> UIFont {
        if let f = UIFont(name: style.fontName, size: size) { return f }
        return UIFont.systemFont(ofSize: size, weight: .heavy)
    }

    static func color(hex: String, fallback: UIColor) -> UIColor {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return fallback }
        let hasAlpha = s.count == 8
        let a: CGFloat = hasAlpha ? CGFloat((v >> 24) & 0xFF) / 255 : 1
        let r: CGFloat = CGFloat((v >> 16) & 0xFF) / 255
        let g: CGFloat = CGFloat((v >> 8) & 0xFF) / 255
        let b: CGFloat = CGFloat(v & 0xFF) / 255
        return UIColor(red: r, green: g, blue: b, alpha: a)
    }

    // MARK: Caption line

    /// A caption line with the word at `highlight` (index within `words`, or -1) in the highlight colour.
    func lineImage(words: [Word], lineIndex: Int, highlight: Int) -> CIImage? {
        let key = "\(lineIndex)#\(highlight)"
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit }
        lock.unlock()
        guard let image = drawLine(words: words, highlight: highlight) else { return nil }
        lock.lock()
        if cache.count > 80 { cache.removeAll() }
        cache[key] = image
        lock.unlock()
        return image
    }

    private func attributedLine(words: [Word], highlight: Int, size: CGFloat) -> NSAttributedString {
        let base = font(size: size)
        let textColor = Self.color(hex: style.textHex, fallback: .white)
        let highlightColor = Self.color(hex: style.highlightHex, fallback: .systemPurple)
        let stroke = UIColor(white: 0, alpha: 0.9)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let out = NSMutableAttributedString()
        for (i, w) in words.enumerated() {
            let raw = style.uppercase ? w.text.uppercased() : w.text
            let piece = i == 0 ? raw : " " + raw
            let color: UIColor = i == highlight ? highlightColor : textColor
            let attrs: [NSAttributedString.Key: Any] = [
                .font: base,
                .foregroundColor: color,
                .strokeColor: stroke,
                .strokeWidth: -7.0,
                .paragraphStyle: para,
            ]
            out.append(NSAttributedString(string: piece, attributes: attrs))
        }
        return out
    }

    private func drawLine(words: [Word], highlight: Int) -> CIImage? {
        guard !words.isEmpty else { return nil }
        var size = CGFloat(style.fontSize)
        var text = attributedLine(words: words, highlight: highlight, size: size)
        var bounds = text.boundingRect(
            with: CGSize(width: 10000, height: 1000), options: [.usesLineFragmentOrigin], context: nil)
        // Shrink until the line and its outline fit the centred width. Each step jumps most of the way
        // to the size that fits (width grows with the font size), so a very long line fits too; ten
        // fixed 8% steps used to leave one wider than the frame, under the right-hand Reels buttons.
        var tries = 0
        while Self.inkWidth(bounds, size: size) > safeWidth && tries < 12 {
            let fit = safeWidth / Self.inkWidth(bounds, size: size)
            size *= min(0.97, fit)
            text = attributedLine(words: words, highlight: highlight, size: size)
            bounds = text.boundingRect(
                with: CGSize(width: 10000, height: 1000), options: [.usesLineFragmentOrigin], context: nil)
            tries += 1
        }
        let band = CGSize(width: Self.outputWidth, height: Self.bandHeight)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: band, format: format)
        let textWidth: CGFloat = bounds.width.rounded(.up) + 4
        let textHeight: CGFloat = bounds.height.rounded(.up) + 4
        let x: CGFloat = (Self.outputWidth - textWidth) / 2
        let y: CGFloat = (Self.bandHeight - textHeight) / 2
        let image = renderer.image { _ in
            text.draw(in: CGRect(x: x, y: y, width: textWidth, height: textHeight))
        }
        guard let cg = image.cgImage else { return nil }
        let centreY: CGFloat = Self.outputHeight * Self.captionCentre
        let topDown: CGFloat = centreY - Self.bandHeight / 2
        let originY: CGFloat = Self.outputHeight - (topDown + Self.bandHeight)
        return CIImage(cgImage: cg).transformed(by: CGAffineTransform(translationX: 0, y: originY))
    }

    /// How wide a line draws: its text, the black outline (7% of the font size, half of it outside
    /// the letters on each side) and the 4 px the line is drawn with.
    private static func inkWidth(_ bounds: CGRect, size: CGFloat) -> CGFloat {
        bounds.width.rounded(.up) + 4 + size * 0.07
    }

    // MARK: Hook title

    func hookImage(text: String) -> CIImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        if let hit = hookCache[trimmed] { lock.unlock(); return hit }
        lock.unlock()
        guard let image = drawHook(trimmed) else { return nil }
        lock.lock()
        hookCache[trimmed] = image
        lock.unlock()
        return image
    }

    private func drawHook(_ text: String) -> CIImage? {
        let size: CGFloat = CGFloat(style.fontSize) * 0.75
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let shown = style.uppercase ? text.uppercased() : text
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font(size: size),
            .foregroundColor: Self.color(hex: style.textHex, fallback: .white),
            .paragraphStyle: para,
        ]
        let padX: CGFloat = 30
        let padY: CGFloat = 22
        let maxTextWidth: CGFloat = safeWidth - padX * 2
        let attributed = NSAttributedString(string: shown, attributes: attrs)
        let bounds = attributed.boundingRect(
            with: CGSize(width: maxTextWidth, height: 600), options: [.usesLineFragmentOrigin], context: nil)
        let textWidth: CGFloat = min(maxTextWidth, bounds.width.rounded(.up) + 4)
        let textHeight: CGFloat = bounds.height.rounded(.up) + 4
        let boxWidth: CGFloat = textWidth + padX * 2
        let boxHeight: CGFloat = textHeight + padY * 2
        let bandHeight: CGFloat = 520
        let boxX: CGFloat = (Self.outputWidth - boxWidth) / 2
        let boxY: CGFloat = 28
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: Self.outputWidth, height: bandHeight), format: format)
        let boxColor = Self.color(hex: style.hookBoxHex, fallback: .systemPurple)
        let image = renderer.image { _ in
            boxColor.setFill()
            let box = CGRect(x: boxX, y: boxY, width: boxWidth, height: boxHeight)
            UIBezierPath(roundedRect: box, cornerRadius: 26).fill()
            attributed.draw(in: CGRect(x: boxX + padX, y: boxY + padY, width: textWidth, height: textHeight))
        }
        guard let cg = image.cgImage else { return nil }
        // The band starts at the top safe line (13%).
        let originY: CGFloat = Self.outputHeight - (Self.safeTop + bandHeight)
        return CIImage(cgImage: cg).transformed(by: CGAffineTransform(translationX: 0, y: originY))
    }
}
