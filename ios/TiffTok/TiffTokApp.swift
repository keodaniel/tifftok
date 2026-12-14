import SwiftUI
import TiffTokCore

@main
struct TiffTokApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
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
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if auth.isSignedIn {
                NavigationStack { HomeView() }
            } else {
                SignInView()
            }
        }
        .background(TouchSpyInstaller())
        .readOnlyToast()
        .onAppear { EditTimer.shared.attach(auth) }
        .onChange(of: scenePhase) { _, phase in
            EditTimer.shared.setAppActive(phase == .active)
        }
    }
}
