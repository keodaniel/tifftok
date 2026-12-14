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
    private static let reviewIdAccount = "CF_Access_Client_Id"
    private static let reviewSecretAccount = "CF_Access_Client_Secret"

    @Published private(set) var token: String?
    /// The current show's host names; placeholders until the server answers.
    @Published private(set) var hosts = HostNames.placeholder

    /// Shows from the server (nil when it has none yet).
    @Published private(set) var showList: ShowList?

    /// A review code (Access service token) used instead of the cookie.
    @Published private(set) var reviewCode: ReviewCode?
    /// Who the server says this is; nil until the first answer.
    @Published private(set) var me: Me?
    /// A short message shown as a toast (why a control is read-only).
    @Published var notice: String?
    @Published var noticeIcon: String = "lock.fill"

    var isSignedIn: Bool { token != nil || reviewCode != nil }
    /// True for the demo (review) account: it can look and export, nothing else.
    var readOnly: Bool { me?.readOnly ?? false }

    static let readOnlyMessage = "This demo account can't change anything."
    private var noticeTask: Task<Void, Never>?

    init() {
        // Demo mode starts signed in with a fake token; the real Keychain is never touched.
        if DemoMode.isOn {
            token = DemoMode.startSignedOut ? nil : "demo-token"
        } else {
            token = KeychainStore.read(Self.account)
            if let id = KeychainStore.read(Self.reviewIdAccount), let secret = KeychainStore.read(Self.reviewSecretAccount),
               !id.isEmpty, !secret.isEmpty {
                reviewCode = ReviewCode(id: id, secret: secret)
            }
        }
    }

    func signIn(token: String) {
        if !DemoMode.isOn { KeychainStore.write(Self.account, value: token) }
        self.token = token
    }

    /// Signs in with a review code. Returns nil on success, or a message to show.
    func signIn(reviewCodeId: String, secret: String) async -> String? {
        let id = reviewCodeId.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !code.isEmpty else { return "Enter both the Code ID and the Code." }
        let candidate = ReviewCode(id: id, secret: code)
        let session: URLSession = DemoMode.isOn ? Self.demoSession : .shared
        let client = APIClient(baseURL: Self.baseURL, session: session) { candidate.headers }
        do {
            let answer = try await client.me()
            guard answer.readOnly else {
                return "That code isn't a review code."
            }
            if !DemoMode.isOn {
                KeychainStore.write(Self.reviewIdAccount, value: id)
                KeychainStore.write(Self.reviewSecretAccount, value: code)
            }
            me = answer
            reviewCode = candidate
            return nil
        } catch let error as APIError {
            if error == .signedOut { return "That code didn't work. Check the Code ID and the Code and try again." }
            return friendlyMessage(for: error)
        } catch {
            return friendlyMessage(for: error)
        }
    }

    /// Asks the server who this is. A failed call keeps what was known before.
    func loadMe() async {
        do {
            me = try await makeClient().me()
        } catch {
            handle(error)
        }
    }

    /// Call at the top of every write. When this is the read-only demo account it shows why and returns true.
    func blockedByReadOnly() -> Bool {
        guard readOnly else { return false }
        showNotice(Self.readOnlyMessage, icon: "lock.fill")
        return true
    }

    /// A short toast at the bottom of the screen.
    func showNotice(_ text: String, icon: String = "checkmark.circle.fill", seconds: Double = 3.5) {
        notice = text
        noticeIcon = icon
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if Task.isCancelled { return }
            self?.notice = nil
        }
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
        if !DemoMode.isOn {
            KeychainStore.delete(Self.account)
            KeychainStore.delete(Self.reviewIdAccount)
            KeychainStore.delete(Self.reviewSecretAccount)
        }
        token = nil
        reviewCode = nil
        me = nil
        notice = nil
    }

    private func headers() -> [String: String] {
        if let reviewCode { return reviewCode.headers }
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

/// A Cloudflare Access service token: the app sends it on every request instead of the cookie.
struct ReviewCode: Equatable, Sendable {
    let id: String
    let secret: String

    var headers: [String: String] {
        ["CF-Access-Client-Id": id, "CF-Access-Client-Secret": secret]
    }
}
