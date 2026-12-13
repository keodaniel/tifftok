import Foundation
import TiffTokCore

/// Holds the Cloudflare Access cookie (CF_Authorization) and builds the API client.
@MainActor
final class AuthStore: ObservableObject {
    static let baseURL = URL(string: "https://clips.tanktiff.com")!
    private static let account = "CF_Authorization"

    @Published private(set) var token: String?

    var isSignedIn: Bool { token != nil }

    init() {
        token = KeychainStore.read(Self.account)
    }

    func signIn(token: String) {
        KeychainStore.write(Self.account, value: token)
        self.token = token
    }

    func signOut() {
        KeychainStore.delete(Self.account)
        token = nil
    }

    private func headers() -> [String: String] {
        guard let token else { return [:] }
        return ["Cookie": "CF_Authorization=\(token)"]
    }

    /// Client whose auth header is read at request time, so a fresh sign-in is picked up.
    func makeClient() -> APIClient {
        APIClient(baseURL: Self.baseURL) { [weak self] in
            await self?.headers() ?? [:]
        }
    }

    /// Call from any catch block: signs out when the server says the session ended.
    func handle(_ error: Error) {
        if let api = error as? APIError, api == .signedOut { signOut() }
    }
}
