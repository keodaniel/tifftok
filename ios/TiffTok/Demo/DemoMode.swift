import Foundation

/// What the demo server does to every request (env `PODCLIP_DEMO_FAULT`).
enum DemoFault: String {
    case none
    case offline
    case server500
    case slow
    /// Everything works except uploading file parts, which answer 500.
    case uploadfail
}

/// Demo mode runs the app end to end with no real server, Photos library or sign-in (task 18).
/// It is on only when the launch arguments contain `-demo` (or the env has `PODCLIP_DEMO=1`);
/// every other launch takes the real paths.
enum DemoMode {
    static let isOn: Bool = {
        let info = ProcessInfo.processInfo
        return info.arguments.contains("-demo") || info.environment["PODCLIP_DEMO"] == "1"
    }()

    static let fault: DemoFault = {
        guard isOn else { return .none }
        let raw = ProcessInfo.processInfo.environment["PODCLIP_DEMO_FAULT"] ?? "none"
        return DemoFault(rawValue: raw) ?? .none
    }()

    /// Wipes the saved upload state at launch, so every test run starts clean.
    static let resetStore: Bool = {
        guard isOn else { return false }
        let info = ProcessInfo.processInfo
        return info.arguments.contains("-demo-reset") || info.environment["PODCLIP_DEMO_RESET"] == "1"
    }()
}

extension DemoMode {
    /// Starts signed out, so the sign-in screen can be reached (`-demo-signed-out`).
    static let startSignedOut: Bool = {
        guard isOn else { return false }
        return ProcessInfo.processInfo.arguments.contains("-demo-signed-out")
    }()

    /// Clip previews wait paused instead of starting by themselves (`-demo-no-autoplay`).
    /// UI tests on transcript screens use it: a looping video keeps the app from ever going idle,
    /// so every accessibility query waits and the tests crawl on CI.
    static let noAutoplay: Bool = {
        guard isOn else { return false }
        return ProcessInfo.processInfo.arguments.contains("-demo-no-autoplay")
    }()

    /// `PODCLIP_DEMO_ROLE=reviewer`: the server answers as the read-only review account.
    static let isReviewer: Bool = {
        guard isOn else { return false }
        return ProcessInfo.processInfo.environment["PODCLIP_DEMO_ROLE"] == "reviewer"
    }()
}
