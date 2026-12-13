import SwiftUI
import TiffTokCore

@main
struct TiffTokApp: App {
    @StateObject private var auth = AuthStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(auth)
                .preferredColorScheme(.dark)
                .tint(Theme.purple)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var auth: AuthStore

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if auth.isSignedIn {
                NavigationStack { HomeView() }
            } else {
                SignInView()
            }
        }
    }
}
