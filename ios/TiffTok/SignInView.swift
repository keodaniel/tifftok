import AuthenticationServices
import SwiftUI
import TiffTokCore

/// Cloudflare Access sign-in in Apple's system sign-in sheet (ASWebAuthenticationSession). Google blocks its
/// sign-in inside in-app web views, so the sheet is what lets Google, GitHub and email codes all work.
/// The sheet opens `/api/auth/app` on the server; after Access signs the person in, the Worker hands the
/// Access token back on `tifftok://signed-in`, and we keep it in the Keychain as before.
/// A quiet link below opens the review-code sheet for the read-only demo account.
struct SignInView: View {
    @EnvironmentObject var auth: AuthStore
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var showReviewCode = false
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text(AppInfo.name).font(.largeTitle.bold())
                Text("Sign in with your email to continue.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            .padding(.vertical, 20)
            Spacer(minLength: 0)
            VStack(spacing: 12) {
                Image(systemName: "envelope.badge").font(.largeTitle).foregroundStyle(Theme.highlight)
                if DemoMode.isOn {
                    // Demo mode has no Access page to open.
                    Text("The email sign-in shows up here.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                } else {
                    Button {
                        Task { await signIn() }
                    } label: {
                        if busy { ProgressView() } else { Text("Sign in") }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy)
                    .accessibilityIdentifier("signInButton")
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.red.opacity(0.9))
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("signInError")
                    }
                }
            }
            .padding(.horizontal, 24)
            Spacer(minLength: 0)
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

    private func signIn() async {
        busy = true
        message = nil
        defer { busy = false }
        let state = AccessSignIn.makeState()
        do {
            let callback = try await webAuthenticationSession.authenticate(
                using: AccessSignIn.startURL(base: AuthStore.baseURL, state: state),
                callbackURLScheme: AccessSignIn.callbackScheme,
                preferredBrowserSession: .shared
            )
            guard let token = AccessSignIn.token(from: callback, expectedState: state) else {
                message = "That sign-in didn't come back right. Try again."
                return
            }
            auth.signIn(token: token)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // Closed the sheet: nothing to say.
        } catch {
            message = "Couldn't sign in. Check your connection and try again."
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
