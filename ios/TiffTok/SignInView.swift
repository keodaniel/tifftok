import SwiftUI
import WebKit

/// Cloudflare Access login in a web view. The user types their email code once; we keep the cookie.
/// A quiet link below opens the review-code sheet for the read-only demo account.
struct SignInView: View {
    @EnvironmentObject var auth: AuthStore
    @State private var showReviewCode = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text(AppInfo.name).font(.largeTitle.bold())
                Text("Sign in with your email code to continue.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            .padding(.vertical, 20)
            if DemoMode.isOn {
                // Demo mode has no Access page to load.
                VStack(spacing: 8) {
                    Image(systemName: "envelope.badge").font(.largeTitle).foregroundStyle(Theme.highlight)
                    Text("The email sign-in shows up here.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                AccessWebView(url: AuthStore.baseURL) { token in
                    auth.signIn(token: token)
                }
            }
            Button("Sign in with a review code") { showReviewCode = true }
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .padding(.vertical, 14)
                .accessibilityIdentifier("reviewCodeLink")
        }
        .sheet(isPresented: $showReviewCode) {
            ReviewCodeSheet().environmentObject(auth)
        }
    }
}

/// Two fields for the review account's Code ID and Code. They go in the Keychain once they work.
struct ReviewCodeSheet: View {
    @EnvironmentObject var auth: AuthStore
    @Environment(\.dismiss) private var dismiss
    @State private var codeId = ""
    @State private var code = ""
    @State private var busy = false
    @State private var message: String?

    private var canSubmit: Bool {
        !busy && !codeId.trimmingCharacters(in: .whitespaces).isEmpty && !code.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text("A review code lets you look around \(AppInfo.name) with a demo account. You can browse, play and export, but nothing can be changed.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
                TextField("Code ID", text: $codeId)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityIdentifier("reviewCodeId")
                SecureField("Code", text: $code)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { if canSubmit { Task { await submit() } } }
                    .padding(12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityIdentifier("reviewCodeSecret")
                if let message {
                    Text(message).font(.footnote).foregroundStyle(.red.opacity(0.9))
                        .accessibilityIdentifier("reviewCodeError")
                }
                Button {
                    Task { await submit() }
                } label: {
                    if busy { ProgressView() } else { Text("Sign in") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!canSubmit)
                .opacity(canSubmit ? 1 : 0.5)
                .accessibilityIdentifier("reviewCodeSubmit")
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Review code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.large])
        .preferredColorScheme(.dark)
    }

    private func submit() async {
        busy = true
        message = nil
        let failure = await auth.signIn(reviewCodeId: codeId, secret: code)
        busy = false
        if let failure {
            message = failure
        } else {
            dismiss()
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
