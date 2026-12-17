import Foundation

/// iPhone sign-in through Apple's system sign-in sheet (ASWebAuthenticationSession), where Google sign-in works.
/// The sheet opens `startURL`; Cloudflare Access signs the person in; the Worker (`GET /api/auth/app`) then
/// redirects to `tifftok://signed-in?token=…&state=…`, which the sheet hands back to the app.
public enum AccessSignIn {
    /// Must match `APP_CALLBACK_SCHEME` in the Worker.
    public static let callbackScheme = "tifftok"

    /// A fresh one-time nonce: 32 URL-safe characters from the system's secure random source.
    public static func makeState() -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        return String((0..<32).map { _ in chars.randomElement()! })
    }

    /// The page the sign-in sheet opens.
    public static func startURL(base: URL, state: String) -> URL {
        var c = URLComponents(url: base.appendingPathComponent("api/auth/app"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "state", value: state)]
        return c.url!
    }

    /// The Access token from the callback, or nil when the URL isn't the answer to this sign-in.
    public static func token(from url: URL, expectedState: String) -> String? {
        guard !expectedState.isEmpty,
              url.scheme?.lowercased() == callbackScheme, url.host == "signed-in",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.first(where: { $0.name == "state" })?.value == expectedState,
              let token = items.first(where: { $0.name == "token" })?.value,
              token.split(separator: ".", omittingEmptySubsequences: false).count == 3,
              !token.contains(where: { $0.isWhitespace || $0 == ";" })
        else { return nil }
        return token
    }
}
