import Foundation

/// Caption and hook look (mirrors podclip's Captions defaults and the brand purple).
public struct CaptionStyle: Equatable, Sendable {
    public var fontName: String
    public var fontSize: Double
    public var textHex: String
    public var highlightHex: String
    public var hookBoxHex: String
    public var uppercase: Bool
    public var hookSeconds: Double

    public init(fontName: String, fontSize: Double, textHex: String, highlightHex: String,
                hookBoxHex: String, uppercase: Bool, hookSeconds: Double) {
        self.fontName = fontName; self.fontSize = fontSize; self.textHex = textHex
        self.highlightHex = highlightHex; self.hookBoxHex = hookBoxHex
        self.uppercase = uppercase; self.hookSeconds = hookSeconds
    }

    public static let standard = CaptionStyle(
        fontName: "Anton", fontSize: 112, textHex: "#FFFFFF", highlightHex: "#9B1FF2",
        hookBoxHex: "#7A12D4", uppercase: true, hookSeconds: 2.5)
}

extension CaptionStyle {
    /// "9b1ff2", "#9B1FF2" -> "#9B1FF2"; nil or empty -> nil.
    static func hex(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var t: String = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("#") { t.removeFirst() }
        if t.isEmpty { return nil }
        return "#" + t.uppercased()
    }

    /// A show's brand on top of the neutral defaults; nil fields keep `standard`. `hook_title` false turns the hook off.
    public init(brand: ShowBrand?) {
        let base = CaptionStyle.standard
        var font: String = base.fontName
        if let f = brand?.captionFont?.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty { font = f }
        let hookOn: Bool = brand?.hookTitle ?? true
        self.init(
            fontName: font,
            fontSize: base.fontSize,
            textHex: CaptionStyle.hex(brand?.captionColor) ?? base.textHex,
            highlightHex: CaptionStyle.hex(brand?.captionHighlight) ?? base.highlightHex,
            hookBoxHex: CaptionStyle.hex(brand?.hookBox) ?? base.hookBoxHex,
            uppercase: brand?.captionUppercase ?? base.uppercase,
            hookSeconds: hookOn ? base.hookSeconds : 0)
    }
}
