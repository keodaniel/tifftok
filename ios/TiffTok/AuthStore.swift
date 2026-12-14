import Foundation
import TiffTokCore

/// Holds the Cloudflare Access cookie (CF_Authorization) and builds the API client.
@MainActor
final class AuthStore: ObservableObject {
    /// The server this build talks to: `ServerURL` in Info.plist (set per deployment in project.yml),
    /// so nothing show-specific is compiled into the app.
    static let baseURL: URL = {
        if let s = Bundle.main.object(forInfoDictionaryKey: "ServerURL") as? String,
           let url = URL(string: s), url.scheme == "https" {
            return url
        }
        return URL(string: "https://localhost")!
    }()
    private static let account = "CF_Authorization"

    @Published private(set) var token: String?
    /// The current show's host names; placeholders until the server answers.
    @Published private(set) var hosts = HostNames.placeholder

    /// Shows from the server (nil when it has none yet).
    @Published private(set) var showList: ShowList?

    var isSignedIn: Bool { token != nil }

    init() {
        // Demo mode starts signed in with a fake token; the real Keychain is never touched.
        token = DemoMode.isOn ? "demo-token" : KeychainStore.read(Self.account)
    }

    func signIn(token: String) {
        if !DemoMode.isOn { KeychainStore.write(Self.account, value: token) }
        self.token = token
    }

    func loadHosts() async {
        let client = makeClient()
        do {
            showList = try await client.shows()
        } catch {
            handle(error)
        }
        if let show = show(id: nil) {
            hosts = show.hostNames
            return
        }
        do {
            hosts = try await client.hostNames()
        } catch {
            handle(error)
        }
    }

    /// The show with this id, or the default show (or the only one) when `id` is nil or unknown.
    func show(id: String?) -> Show? {
        guard let list = showList, !list.shows.isEmpty else { return nil }
        if let id, let hit = list.shows.first(where: { $0.id == id }) { return hit }
        if let def = list.defaultId, let hit = list.shows.first(where: { $0.id == def }) { return hit }
        return list.shows.first
    }

    /// Host names for an episode's show; the default show's (or settings) when unknown.
    func hostNames(forShow id: String?) -> HostNames {
        show(id: id)?.hostNames ?? hosts
    }

    /// Caption and hook look for an episode's show; neutral defaults without one.
    func captionStyle(forShow id: String?) -> CaptionStyle {
        guard let show = show(id: id) else { return .standard }
        return CaptionStyle(brand: show.brand)
    }

    func signOut() {
        if !DemoMode.isOn { KeychainStore.delete(Self.account) }
        token = nil
    }

    private func headers() -> [String: String] {
        guard let token else { return [:] }
        return ["Cookie": "CF_Authorization=\(token)"]
    }

    /// In demo mode every API call is answered by `DemoServer` instead of the network.
    private static let demoSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DemoServer.self]
        return URLSession(configuration: config)
    }()

    /// Client whose auth header is read at request time, so a fresh sign-in is picked up.
    func makeClient() -> APIClient {
        let session: URLSession = DemoMode.isOn ? Self.demoSession : .shared
        return APIClient(baseURL: Self.baseURL, session: session) { [weak self] in
            await self?.headers() ?? [:]
        }
    }

    /// Call from any catch block: signs out when the server says the session ended.
    func handle(_ error: Error) {
        if let api = error as? APIError, api == .signedOut { signOut() }
    }
}
