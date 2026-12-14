import SwiftUI
import TiffTokCore
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Counts the time spent actively editing each episode, per screen: only while the app is in the
/// foreground and the user touched the screen in the last 60 s. The seconds go to the Worker when a
/// screen goes away, when the app goes to the background and every 60 s (task 19, section 2).
@MainActor
final class EditTimer: ObservableObject {
    static let shared = EditTimer()

    /// Info.plist `MeasureEditTime`: a public build sets it false until a privacy label exists.
    static let enabled: Bool = (Bundle.main.object(forInfoDictionaryKey: "MeasureEditTime") as? Bool) ?? false

    private struct Key: Hashable {
        let episodeId: String
        let screen: EditScreen
    }

    private var counters: [Key: ActiveTimeCounter] = [:]
    private var shown: Set<Key> = []
    private var appActive = true
    private weak var auth: AuthStore?
    private var flushTask: Task<Void, Never>?
    /// Seconds already sent per episode during this launch.
    private var sent: [String: Double] = [:]
    /// Bumped whenever totals may have changed, so a view showing them redraws.
    @Published private(set) var revision = 0

    private init() {}

    func attach(_ auth: AuthStore) { self.auth = auth }

    private var measuring: Bool { Self.enabled && !(auth?.readOnly ?? false) }

    private static func clock() -> Double { ProcessInfo.processInfo.systemUptime }

    /// A higher-ranked screen on the same episode takes over the clock, so nothing counts twice.
    private static func rank(_ screen: EditScreen) -> Int {
        switch screen {
        case .export: return 2
        case .clipEditor, .setup: return 1
        default: return 0
        }
    }

    // MARK: Screens

    func screenAppeared(episodeId: String, screen: EditScreen) {
        guard measuring else { return }
        shown.insert(Key(episodeId: episodeId, screen: screen))
        refresh()
        startFlushLoop()
    }

    func screenDisappeared(episodeId: String, screen: EditScreen) {
        let key = Key(episodeId: episodeId, screen: screen)
        guard shown.contains(key) else { return }
        shown.remove(key)
        refresh()
        send(key)
        if shown.isEmpty { stopFlushLoop() }
    }

    func setAppActive(_ active: Bool) {
        appActive = active
        refresh()
        if !active { flushAll() }
    }

    /// Any touch anywhere in the app.
    func touch() {
        let now = Self.clock()
        for (key, counter) in counters where counter.isRunning {
            var c = counter
            c.touch(now: now)
            counters[key] = c
        }
    }

    private func refresh() {
        let now = Self.clock()
        var top: [String: Int] = [:]
        for key in shown {
            let r = Self.rank(key.screen)
            top[key.episodeId] = max(top[key.episodeId] ?? 0, r)
        }
        let all: Set<Key> = Set(counters.keys).union(shown)
        for key in all {
            var c = counters[key] ?? ActiveTimeCounter()
            let leader: Bool = Self.rank(key.screen) >= (top[key.episodeId] ?? 0)
            let want: Bool = appActive && shown.contains(key) && leader
            if want && !c.isRunning {
                c.begin(now: now)
            } else if !want && c.isRunning {
                c.pause(now: now)
            }
            counters[key] = c
        }
        revision += 1
    }

    // MARK: Sending

    private func startFlushLoop() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                if Task.isCancelled { break }
                self?.flushAll()
            }
        }
    }

    private func stopFlushLoop() {
        flushTask?.cancel()
        flushTask = nil
    }

    func flushAll() {
        for key in Array(counters.keys) { send(key) }
    }

    private func send(_ key: Key) {
        guard var c = counters[key], let auth = self.auth, !auth.readOnly else { return }
        if c.isRunning { c.account(now: Self.clock()) }
        let all: Double = c.take()
        let whole: Double = min(3600, all.rounded(.down))
        c.giveBack(all - whole)
        counters[key] = c
        guard whole >= 1 else { return }
        let client = auth.makeClient()
        Task { [weak self] in
            do {
                try await client.addEditTime(key.episodeId, screen: key.screen, seconds: whole)
                self?.sent[key.episodeId, default: 0] += whole
                self?.revision += 1
            } catch {
                // Keep the seconds for the next flush.
                self?.counters[key]?.giveBack(whole)
                auth.handle(error)
            }
        }
    }

    // MARK: Totals

    /// Seconds sent to the Worker for this episode since the app started.
    func sentSeconds(episodeId: String) -> Double { sent[episodeId] ?? 0 }

    /// Seconds counted but not yet sent for this episode.
    func unsentSeconds(episodeId: String) -> Double {
        let now = Self.clock()
        var total: Double = 0
        for (key, counter) in counters where key.episodeId == episodeId {
            total += counter.peek(now: now)
        }
        return total
    }
}

// MARK: Screen hook

private struct MeasuredScreen: ViewModifier {
    let episodeId: String
    let screen: EditScreen

    func body(content: Content) -> some View {
        content
            .onAppear { EditTimer.shared.screenAppeared(episodeId: episodeId, screen: screen) }
            .onDisappear { EditTimer.shared.screenDisappeared(episodeId: episodeId, screen: screen) }
    }
}

extension View {
    /// Counts the time spent on this screen of an episode (when edit-time measuring is on).
    func measuresEditTime(_ screen: EditScreen, episodeId: String) -> some View {
        modifier(MeasuredScreen(episodeId: episodeId, screen: screen))
    }
}

// MARK: Touch detection

/// Sees every touch in the window without taking part in any gesture.
private final class TouchSpy: UIGestureRecognizer, UIGestureRecognizerDelegate {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        Task { @MainActor in EditTimer.shared.touch() }
        state = .failed
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

private final class SpyHostView: UIView {
    private var installedOn: UIWindow?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window, installedOn !== window else { return }
        installedOn = window
        window.addGestureRecognizer(TouchSpy(target: nil, action: nil))
    }
}

/// Add once, in the root view: it hooks the window so touches reset the idle clock.
struct TouchSpyInstaller: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = SpyHostView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
