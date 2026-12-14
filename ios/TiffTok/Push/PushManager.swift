import SwiftUI
import TiffTokCore
import UIKit
import UserNotifications

/// Native push (APNs): asks permission, registers the device token with the server, and turns a tap
/// on a notification into an episode to open.
@MainActor
final class PushManager: ObservableObject {
    static let shared = PushManager()

    /// Set when a notification is tapped; Home consumes it and clears it.
    @Published var openEpisodeId: String?
    @Published private(set) var alertsOn = false

    private weak var auth: AuthStore?
    private var pendingToken: String?
    private let tokenKey = "apnsToken"

    private init() {}

    /// Called when Home appears. Re-registers when alerts were already allowed (the token can change).
    func attach(_ auth: AuthStore) {
        self.auth = auth
        if DemoMode.isOn { return }  // no notification permission in demo mode
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            alertsOn = allowed
            if allowed { UIApplication.shared.registerForRemoteNotifications() }
            if let token = pendingToken { await send(token) }
        }
    }

    /// Asks for permission (the system shows its prompt once) and registers for remote notifications.
    func requestAndRegister() {
        if DemoMode.isOn { alertsOn = true; return }  // no system prompt in demo mode
        Task {
            let center = UNUserNotificationCenter.current()
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            alertsOn = granted
            if granted { UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    func didRegister(deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { await send(hex) }
    }

    func open(episodeId: String) {
        openEpisodeId = episodeId
    }

    private func send(_ hex: String) async {
        guard let auth, auth.isSignedIn else {
            pendingToken = hex
            return
        }
        do {
            try await auth.makeClient().registerPush(token: hex)
            pendingToken = nil
            UserDefaults.standard.set(hex, forKey: tokenKey)
        } catch {
            auth.handle(error)
            pendingToken = hex
        }
    }

    /// Tells the server to stop sending to this phone (used before signing out).
    func unregister() async {
        guard let auth, let token = UserDefaults.standard.string(forKey: tokenKey) else { return }
        do {
            try await auth.makeClient().unregisterPush(token: token)
            UserDefaults.standard.removeObject(forKey: tokenKey)
        } catch {
            // Best effort: the server drops dead tokens when Apple reports them.
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        BackgroundExport.register()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in PushManager.shared.didRegister(deviceToken: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Happens on the simulator and unsigned builds; alerts just stay off.
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let id = info["episode_id"] as? String, !id.isEmpty else { return }
        await MainActor.run { PushManager.shared.open(episodeId: id) }
    }
}
