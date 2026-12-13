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
