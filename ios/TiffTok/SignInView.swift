import SwiftUI
import WebKit

/// Cloudflare Access login in a web view. The user types their email code once; we keep the cookie.
struct SignInView: View {
    @EnvironmentObject var auth: AuthStore

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text(AppInfo.name).font(.largeTitle.bold())
                Text("Sign in with your email code to continue.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            .padding(.vertical, 20)
            AccessWebView(url: AuthStore.baseURL) { token in
                auth.signIn(token: token)
            }
        }
    }
}

struct AccessWebView: UIViewRepresentable {
    let url: URL
    let onToken: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onToken: onToken) }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.isOpaque = false
        web.backgroundColor = .clear
        web.navigationDelegate = context.coordinator
        web.configuration.websiteDataStore.httpCookieStore.add(context.coordinator)
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
    }

    final class Coordinator: NSObject, WKHTTPCookieStoreObserver, WKNavigationDelegate {
        let onToken: (String) -> Void
        private var delivered = false

        init(onToken: @escaping (String) -> Void) { self.onToken = onToken }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { check(cookieStore) }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            check(webView.configuration.websiteDataStore.httpCookieStore)
        }

        private func check(_ store: WKHTTPCookieStore) {
            store.getAllCookies { [weak self] cookies in
                guard let self, !self.delivered else { return }
                let host = AuthStore.baseURL.host ?? ""
                if let c = cookies.first(where: { $0.name == "CF_Authorization" && host.hasSuffix($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) }),
                   !c.value.isEmpty {
                    self.delivered = true
                    DispatchQueue.main.async { self.onToken(c.value) }
                }
            }
        }
    }
}
