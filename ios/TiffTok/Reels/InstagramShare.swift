import TiffTokCore
import UIKit

/// Hands a saved Reel to Instagram (task 23).
///
/// With a Meta App ID (`MetaAppID` in Info.plist) Meta's Sharing to Reels opens Instagram's Reels composer
/// with the video already loaded. Without one, the Reel is already in Photos: the caption is copied and
/// Instagram opens on its library.
@MainActor
enum InstagramShare {
    static var metaAppId: String? {
        let id = (Bundle.main.object(forInfoDictionaryKey: "MetaAppID") as? String)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        // An unexpanded build setting means nobody set one.
        return id.isEmpty || id.hasPrefix("$(") ? nil : id
    }

    private static let reelsURL = URL(string: "instagram-reels://share")!
    private static let appURL = URL(string: "instagram://app")!

    static var canOpenReels: Bool { UIApplication.shared.canOpenURL(reelsURL) }
    static var canOpenInstagram: Bool { UIApplication.shared.canOpenURL(appURL) }

    static func route(for file: URL?, duration: Double) -> ReelPostRoute {
        let bytes = (file.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? NSNumber })?
            .int64Value ?? 0
        return ReelPostRoute.decide(duration: duration, fileBytes: bytes, metaAppId: metaAppId,
                                    canOpenReels: canOpenReels, canOpenInstagram: canOpenInstagram)
    }

    /// Opens Instagram. Returns false when it couldn't (the caller then shows the share sheet).
    @discardableResult
    static func open(_ route: ReelPostRoute, file: URL?, videoAssetId: String?, caption: String) async -> Bool {
        switch route {
        case .instagramReels:
            guard let file, let appId = metaAppId, let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
                return false
            }
            var item: [String: Any] = [
                "com.instagram.sharedSticker.backgroundVideo": data,
                "com.instagram.sharedSticker.appID": appId,
            ]
            // The caption rides on the same pasteboard item, so a long-press Paste in Instagram's caption works.
            if !caption.isEmpty { item["public.utf8-plain-text"] = caption }
            UIPasteboard.general.setItems([item], options: [.expirationDate: Date().addingTimeInterval(300)])
            var parts = URLComponents(string: "instagram-reels://share")!
            parts.queryItems = [URLQueryItem(name: "source_application", value: appId)]
            return await UIApplication.shared.open(parts.url ?? reelsURL)
        case .instagramLibrary:
            if !caption.isEmpty { UIPasteboard.general.string = caption }
            if let id = videoAssetId,
               let url = URL(string: "instagram://library?LocalIdentifier=\(id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? id)"),
               await UIApplication.shared.open(url) {
                return true
            }
            return await UIApplication.shared.open(appURL)
        case .shareSheet:
            if !caption.isEmpty { UIPasteboard.general.string = caption }
            return false
        }
    }
}
