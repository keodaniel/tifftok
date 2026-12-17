import AVFoundation
import SwiftUI
import TiffTokCore
import UIKit

/// Plays the media behind an editor and reports where it is, in source seconds.
/// `toSource` / `toPlayer` map between the transcript's times and the player's (the full episode
/// plays the edited cut, so its clock runs on edited time). Without a player it does nothing.
@MainActor
final class EditorPlayback: ObservableObject {
    let player: AVPlayer?
    var toSource: (Double) -> Double
    var toPlayer: (Double) -> Double
    @Published private(set) var sourceTime: Double = 0
    @Published private(set) var playerTime: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var rate: Float = 1
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?

    static let rates: [Float] = [1, 1.25, 1.5, 2]

    init(player: AVPlayer?, toSource: @escaping (Double) -> Double = { $0 }, toPlayer: @escaping (Double) -> Double = { $0 }) {
        self.player = player
        self.toSource = toSource
        self.toPlayer = toPlayer
    }

    var hasPlayer: Bool { player != nil }

    /// Starts listening to the player; call when the editor appears.
    func attach() {
        guard let player, timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                let t = time.seconds.isFinite ? time.seconds : 0
                self.playerTime = t
                self.sourceTime = self.toSource(t)
            }
        }
        statusObserver = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] p, _ in
            let playing = p.timeControlStatus != .paused
            DispatchQueue.main.async { self?.isPlaying = playing }
        }
    }

    /// Stops listening and pauses; call when the editor goes away.
    func detach() {
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObserver = nil
    }

    func toggle() {
        guard let player else { return }
        if isPlaying { player.pause() } else { player.playImmediately(atRate: rate) }
    }

    func seek(source t: Double) {
        guard let player else { return }
        let p = max(0, toPlayer(t))
        player.seek(to: CMTime(seconds: p, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        playerTime = p
        sourceTime = t
    }

    func skip(_ seconds: Double) {
        guard let player else { return }
        let now = player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0
        let p = max(0, now + seconds)
        player.seek(to: CMTime(seconds: p, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        playerTime = p
        sourceTime = toSource(p)
    }

    func cycleRate() {
        let i = Self.rates.firstIndex(of: rate) ?? 0
        rate = Self.rates[(i + 1) % Self.rates.count]
        if isPlaying { player?.rate = rate }
    }
}

/// One thing you can do with the selected words.
struct EditorAction: Identifiable {
    let id: String
    let title: String
    let icon: String
    var tint: Color = .white
    let run: () -> Void
}

/// Undo and redo as the editor's buttons see them.
struct EditorUndo {
    var canUndo: Bool
    var canRedo: Bool
    var undo: () -> Void
    var redo: () -> Void
}

/// The one transcript editor (task 24): Script, Full episode and the clip editor all use it.
/// Text you select like any text on the phone, a bar of actions for the selection, the playhead
/// following playback, search, undo and redo. Screens decide what tokens look like and what the
/// actions do.
struct TranscriptEditor: View {
    let document: TranscriptDocument
    let styleVersion: Int
    let look: (EditorToken) -> TokenLook
    let actions: (ClosedRange<Int>) -> [EditorAction]
    @ObservedObject var playback: EditorPlayback
    var undo: EditorUndo?
    /// Scrolled to when the editor first appears.
    var initialToken: Int?
    /// What a tap on a word does; by default playback jumps there.
    var onTapToken: ((Int) -> Void)?
    /// Tokens a tap selects (showing the action bar, as a long press does) instead of `onTapToken`.
    /// The clip editor selects every word on a tap, since a tap there has nothing else to do.
    var selectOnTap: ((Int) -> Bool)?
    /// A line over the selection's actions, such as "12 words · 0:08".
    var selectionNote: ((ClosedRange<Int>) -> String)?

    @State private var selection: ClosedRange<Int>?
    @State private var controller = TranscriptTextController()
    @State private var lastUserScroll = Date.distantPast
    @State private var didInitialScroll = false

    private var playhead: Int? {
        guard playback.hasPlayer else { return nil }
        return document.tokenAt(time: playback.sourceTime + 0.02)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                TranscriptTextView(
                    document: document, styleVersion: styleVersion, look: look, playhead: playhead,
                    selection: $selection, controller: controller,
                    onTap: { i in
                        if selectOnTap?(i) == true { select(i) }
                        else if let onTapToken { onTapToken(i) } else { playback.seek(source: document.tokens[i].start) }
                    },
                    onTapWhileSelected: selectOnTap == nil ? nil : { (i: Int, _: ClosedRange<Int>) in
                        if selectOnTap?(i) == true { select(i) } else { clearSelection() }
                    },
                    onUserScroll: { lastUserScroll = Date() },
                    bottomInset: selection == nil ? 0 : 120)
                if let selection {
                    SelectionBar(
                        note: selectionNote?(selection) ?? defaultNote(selection),
                        actions: actions(selection),
                        done: clearSelection)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.9), value: selection == nil)
            TransportBar(playback: playback, undo: undo, find: { controller.showFind() })
        }
        .background(Theme.background)
        .onAppear {
            playback.attach()
            guard !didInitialScroll, let initialToken else { return }
            didInitialScroll = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { controller.scroll(to: initialToken, animated: false) }
        }
        .onDisappear { playback.detach() }
        .onChange(of: playhead) { _, new in
            guard let new, playback.isPlaying, Date().timeIntervalSince(lastUserScroll) > 4,
                  selection == nil, !controller.isVisible(new) else { return }
            controller.scroll(to: new)
        }
        .onChange(of: styleVersion) { _, _ in
            // An action (or undo) changed the text's look: the old selection no longer means much.
            clearSelection()
        }
    }

    /// Selects one word after the text view has handled the tap itself (which would clear a selection).
    private func select(_ i: Int) {
        guard i >= 0, i < document.tokens.count, document.tokens[i].kind == .word else { return }
        DispatchQueue.main.async {
            controller.select(i)
            selection = i...i
        }
    }

    private func clearSelection() {
        selection = nil
        controller.clearSelection()
    }

    private func defaultNote(_ r: ClosedRange<Int>) -> String {
        let n = document.words(in: r).count
        let words = n == 1 ? "1 word" : "\(n) words"
        guard let span = document.timeRange(r) else { return words }
        return "\(words) · \(spanText(span.end - span.start))"
    }
}

/// A selection's length: "0.4 s" under a minute, "1:05" above.
func spanText(_ seconds: Double) -> String {
    seconds < 60 ? String(format: "%.1f s", max(0, seconds)) : clockText(seconds)
}

/// The actions for the selected words, above the transport bar.
private struct SelectionBar: View {
    let note: String
    let actions: [EditorAction]
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(note)
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("selectionNote")
                Spacer(minLength: 0)
                Button(action: done) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Theme.secondaryText)
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear selection")
            }
            if actions.isEmpty {
                Text("Nothing to do with this selection.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 8) { ForEach(row) { a in button(a) } }
                    }
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.white.opacity(0.08)))
        .shadow(color: .black.opacity(0.4), radius: 18, y: 6)
    }

    /// Up to four actions on one row; more go on two rows, so labels stay readable.
    private var rows: [[EditorAction]] {
        guard actions.count > 4 else { return [actions] }
        let half: Int = (actions.count + 1) / 2
        return [Array(actions.prefix(half)), Array(actions.dropFirst(half))]
    }

    private func button(_ a: EditorAction) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            a.run()
        } label: {
            VStack(spacing: 5) {
                Image(systemName: a.icon).font(.system(size: 19, weight: .semibold))
                Text(a.title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(a.tint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("editorAction-\(a.id)")
    }
}

/// Undo, redo, playback and search, along the bottom.
private struct TransportBar: View {
    @ObservedObject var playback: EditorPlayback
    let undo: EditorUndo?
    let find: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let undo {
                iconButton("arrow.uturn.backward", label: "Undo", enabled: undo.canUndo, id: "editorUndo", action: undo.undo)
                iconButton("arrow.uturn.forward", label: "Redo", enabled: undo.canRedo, id: "editorRedo", action: undo.redo)
            }
            Spacer(minLength: 0)
            if playback.hasPlayer {
                iconButton("gobackward.5", label: "Back 5 seconds", enabled: true, id: "editorBack") { playback.skip(-5) }
                Button { playback.toggle() } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 54, height: 54)
                        .background(Theme.gradient, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
                .accessibilityIdentifier("editorPlay")
                Button { playback.cycleRate() } label: {
                    Text(rateLabel)
                        .font(.footnote.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Playback speed \(rateLabel)")
            }
            Spacer(minLength: 0)
            if playback.hasPlayer {
                Text(clockText(playback.playerTime))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.secondaryText)
                    .frame(minWidth: 44)
            }
            iconButton("magnifyingglass", label: "Search", enabled: true, id: "editorSearch", action: find)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    private var rateLabel: String {
        let r = playback.rate
        return r == r.rounded() ? "\(Int(r))x" : String(format: "%.2gx", r)
    }

    private func iconButton(_ name: String, label: String, enabled: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(enabled ? Color.white : Color.white.opacity(0.25))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}
