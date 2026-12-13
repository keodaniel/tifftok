import SwiftUI
import TiffTokCore

@MainActor
final class EpisodeModel: ObservableObject {
    @Published var detail: EpisodeDetail?
    @Published var bundle: EditBundle?
    @Published var errorMessage: String?

    func load(id: String, auth: AuthStore) async {
        let api = auth.makeClient()
        do {
            detail = try await api.episode(id)
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            auth.handle(error)
            errorMessage = error.localizedDescription
        }
        // The bundle only exists for audio episodes once the OptiPlex has finished (404 before).
        bundle = try? await api.bundle(id)
    }
}

struct EpisodeView: View {
    enum Tab: String, CaseIterable { case clips = "Clips", full = "Full episode" }

    let summary: EpisodeSummary
    @EnvironmentObject var auth: AuthStore
    @StateObject private var model = EpisodeModel()
    @State private var tab: Tab = .clips

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                Picker("View", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                if let message = model.errorMessage {
                    Text(message).font(.footnote).foregroundStyle(.red.opacity(0.9))
                }
                switch tab {
                case .clips: clipsGrid
                case .full: FullEpisodeSection(meta: model.bundle?.meta)
                }
            }
            .padding(16)
        }
        .refreshable { await model.load(id: summary.id, auth: auth) }
        .task { await model.load(id: summary.id, auth: auth) }
        .navigationBarTitleDisplayMode(.inline)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.detail?.episode.title ?? summary.title).font(.title2.bold())
            HStack(spacing: 8) {
                let info = StatusInfo(summary)
                Pill(text: info.label, color: info.color)
                if let d = model.bundle?.episode.duration ?? model.bundle?.edit?.sourceDuration {
                    Text(formatDuration(d)).font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
        }
    }

    @ViewBuilder private var clipsGrid: some View {
        let clips = model.detail?.clips ?? []
        if clips.isEmpty {
            EmptyState(icon: "scissors", title: "No clips yet",
                       message: "Clips show up here as soon as the episode finishes processing.")
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(clips) { ClipCard(clip: $0) }
            }
            // M3: tap a clip to open the live-preview editor (trim by words, layout, captions)
        }
    }
}

struct ClipCard: View {
    let clip: Clip

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Theme.gradient)
                    .opacity(0.8)
                    .aspectRatio(9.0 / 16.0, contentMode: .fit)
                    .overlay(Image(systemName: "play.fill").font(.title2).foregroundStyle(.white.opacity(0.9)))
                    // M1: server-rendered clip video; M3: live preview from the original
                if let score = clip.score {
                    Text("\(Int(score))")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Theme.purple, in: Capsule())
                        .padding(8)
                }
            }
            Text(clip.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            if let hook = clip.hook, !hook.isEmpty {
                Text(hook).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
            }
            Text(formatDuration(clip.duration)).font(.caption2).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

struct FullEpisodeSection: View {
    let meta: EpisodeMeta?

    var body: some View {
        if let meta, meta.title != nil || meta.summary != nil {
            VStack(alignment: .leading, spacing: 14) {
                if let title = meta.title { Text(title).font(.headline) }
                if let summary = meta.summary { Text(summary).foregroundStyle(Theme.secondaryText) }
                if let chapters = meta.chapters, !chapters.isEmpty {
                    Text("Chapters").font(.subheadline.weight(.semibold)).padding(.top, 4)
                    ForEach(Array(chapters.enumerated()), id: \.offset) { _, c in
                        HStack {
                            Text(formatDuration(c.at)).font(.caption.monospacedDigit()).foregroundStyle(Theme.highlight)
                            Text(c.title)
                            Spacer()
                        }
                    }
                }
                // M4: transcript with struck-through cuts (tap to restore), live preview, export
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        } else {
            EmptyState(icon: "text.alignleft", title: "Full episode isn't ready",
                       message: "The title, summary and chapters appear here once processing finishes.")
        }
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.largeTitle).foregroundStyle(Theme.highlight)
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}
