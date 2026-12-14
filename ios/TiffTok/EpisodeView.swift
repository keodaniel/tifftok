import SwiftUI
import TiffTokCore

@MainActor
final class EpisodeModel: ObservableObject {
    @Published var detail: EpisodeDetail?
    @Published var bundle: EditBundle?
    @Published var errorMessage: String?
    /// The server answered 404: the OptiPlex has not finished this audio episode yet.
    @Published var bundleNotReady = false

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
        do {
            bundle = try await api.bundle(id)
            bundleNotReady = false
        } catch let error as APIError {
            if case .server(let status, _) = error, status == 404 {
                bundle = nil
                bundleNotReady = true
            } else {
                auth.handle(error)
            }
        } catch {
            // Offline or cancelled: keep what is on screen.
        }
    }
}

struct EpisodeView: View {
    enum Tab: String, CaseIterable { case clips = "Clips", full = "Full episode" }

    let summary: EpisodeSummary
    @EnvironmentObject var auth: AuthStore
    @StateObject private var model = EpisodeModel()
    @State private var tab: Tab = .clips
    @State private var showSetup = false
    @State private var showScript = false
    @State private var showRename = false
    @State private var renameText = ""
    @State private var reprocessMode: String?
    @State private var confirmDelete = false
    @State private var actionError: String?
    @State private var actionBusy = false
    @Environment(\.dismiss) private var dismiss

    private var isAudio: Bool { (model.detail?.episode.sourceKind ?? summary.sourceKind) == "audio" }
    /// The original recording is gone: only actions that re-read it are blocked.
    private var sourceMissing: Bool { model.detail?.episode.sourceMissing ?? summary.sourceMissing }
    private var setupStatus: String? { model.detail?.episode.setupStatus ?? summary.setupStatus }
    private var needsSpeakerCheck: Bool { !sourceMissing && SetupStatus.needsCheck(setupStatus) }

    private var showId: String? { model.detail?.episode.showId ?? summary.showId }
    private var hostNames: HostNames { auth.hostNames(forShow: showId) }

    private var assetId: String? { LocalStore.shared.assetId(forEpisode: summary.id) }

    /// Audio episodes with clips and the original video on this phone get the full-height paging feed.
    private var feedMode: Bool {
        guard tab == .clips, isAudio, model.bundle != nil, assetId != nil else { return false }
        let clips = model.detail?.clips ?? model.bundle?.clips ?? []
        return !clips.isEmpty
    }

    private var episodeStatus: String { model.detail?.episode.status ?? summary.status }
    private var scriptStatus: String? { model.detail?.episode.scriptStatus ?? summary.scriptStatus }
    private var needsScriptReview: Bool { episodeStatus == "waiting_review" || scriptStatus == "proposed" }

    @ViewBuilder private var scriptBanner: some View {
        if needsScriptReview {
            Button { showScript = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "text.badge.checkmark").font(.title3).foregroundStyle(Theme.highlight)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Review the script").font(.headline)
                        Text("See what the AI wants to cut and which Reels it picked, then approve.")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var sourceNotice: some View {
        if sourceMissing {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "externaldrive.badge.xmark").font(.title3).foregroundStyle(Theme.highlight)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Original recording deleted").font(.headline)
                    Text("Your finished clips are kept. Making new clips or the full episode needs the original recording.")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        }
    }

    private var reprocessTitle: String {
        switch reprocessMode {
        case "clips": return "Pick new clips?"
        case "full": return "Start over?"
        default: return "Re-render clips?"
        }
    }

    private var reprocessMessage: String {
        switch reprocessMode {
        case "clips": return "The AI picks clips again. Your current clips are replaced, including any edits you made to them."
        case "full": return "Everything is processed again from the start. Your current clips and edits are replaced."
        default: return "The server renders every clip again. Your clip edits are kept."
        }
    }

    @MainActor private func runAction(_ work: @escaping (APIClient) async throws -> Void, then done: @escaping () -> Void = {}) {
        guard !actionBusy else { return }
        actionBusy = true
        Task {
            do {
                try await work(auth.makeClient())
                actionBusy = false
                done()
            } catch {
                auth.handle(error)
                actionBusy = false
                actionError = error.localizedDescription
            }
        }
    }

    private func reload() {
        Task { await model.load(id: summary.id, auth: auth) }
    }

    @ToolbarContentBuilder private var menuToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Rename", systemImage: "pencil") {
                    renameText = model.detail?.episode.title ?? summary.title
                    showRename = true
                }
                if !sourceMissing {
                    Button("Check speakers", systemImage: "person.2.crop.square.stack") { showSetup = true }
                }
                Menu("Run again", systemImage: "arrow.clockwise") {
                    Button("Pick new clips") { reprocessMode = "clips" }
                    Button("Start over") { reprocessMode = "full" }
                    if !isAudio {
                        Button("Re-render clips") { reprocessMode = "render" }
                    }
                }
                .disabled(sourceMissing)
                Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .disabled(actionBusy)
        }
    }

    private var tabPicker: some View {
        Picker("View", selection: $tab) {
            ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder private var speakerCheck: some View {
        if needsSpeakerCheck {
            Button { showSetup = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "person.2.crop.square.stack").font(.title3).foregroundStyle(Theme.highlight)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Check speakers").font(.headline)
                        Text("Make sure \(hostNames.left) and \(hostNames.right) are on the right sides.")
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
            }
            .buttonStyle(.plain)
        }
    }

    var body: some View {
        Group {
            if feedMode, let bundle = model.bundle, let assetId {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    tabPicker
                    if let message = model.errorMessage {
                        Text(message).font(.footnote).foregroundStyle(.red.opacity(0.9))
                    }
                    sourceNotice
                    scriptBanner
                    speakerCheck
                    ClipFeedView(episodeId: summary.id, assetId: assetId, bundle: bundle,
                                 serverClips: model.detail?.clips ?? [],
                                 style: auth.captionStyle(forShow: showId))
                        .id(summary.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(16)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        tabPicker
                        if let message = model.errorMessage {
                            Text(message).font(.footnote).foregroundStyle(.red.opacity(0.9))
                        }
                        sourceNotice
                        scriptBanner
                        speakerCheck
                        switch tab {
                        case .clips: clipsGrid
                        case .full: fullTab
                        }
                    }
                    .padding(16)
                }
                .refreshable { await model.load(id: summary.id, auth: auth) }
            }
        }
        .task { await model.load(id: summary.id, auth: auth) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { menuToolbar }
        .navigationDestination(isPresented: $showScript) {
            ScriptReviewView(episodeId: summary.id, bundleWords: model.bundle?.transcript) { reload() }
        }
        .alert("Rename episode", isPresented: $showRename) {
            TextField("Title", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return }
                runAction({ try await $0.renameEpisode(summary.id, title: title) }) { reload() }
            }
        }
        .confirmationDialog(reprocessTitle, isPresented: Binding(
            get: { reprocessMode != nil },
            set: { if !$0 { reprocessMode = nil } }
        ), titleVisibility: .visible) {
            Button("Run again", role: .destructive) {
                if let mode = reprocessMode {
                    runAction({ try await $0.reprocess(summary.id, mode: mode) }) { reload() }
                }
                reprocessMode = nil
            }
            Button("Cancel", role: .cancel) { reprocessMode = nil }
        } message: {
            Text(reprocessMessage)
        }
        .confirmationDialog("Delete this episode?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                let id = summary.id
                runAction({ try await $0.deleteEpisode(id) }) {
                    LocalStore.shared.removeEpisode(id)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The episode, its transcript and all its clips are removed from the server. This can't be undone.")
        }
        .alert("That didn't work", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .sheet(isPresented: $showSetup) {
            SetupSheet(episodeId: summary.id, showId: showId) {
                Task { await model.load(id: summary.id, auth: auth) }
            }
            .environmentObject(auth)
        }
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

    @ViewBuilder private var fullTab: some View {
        if isAudio, let bundle = model.bundle {
            FullEpisodeView(episodeId: summary.id, assetId: assetId, bundle: bundle, showId: showId,
                            names: hostNames)
                .id(summary.id)
        } else if isAudio && model.bundleNotReady {
            EmptyState(icon: "waveform", title: "The full episode is on the way",
                       message: "The transcript and edit show up here when processing finishes. Pull down to refresh in a few minutes.")
        } else {
            FullEpisodeSection(meta: model.bundle?.meta)
        }
    }

    @ViewBuilder private var clipsGrid: some View {
        let clips = (isAudio ? model.bundle?.clips : nil) ?? model.detail?.clips ?? []
        if isAudio && model.bundle != nil && !clips.isEmpty && assetId == nil {
            EmptyState(icon: "iphone.slash", title: "The original video isn't on this phone",
                       message: "Clips are previewed and exported from the video you picked when you uploaded this episode. Open this episode on the phone that has it.")
        } else if clips.isEmpty {
            if isAudio && model.bundleNotReady {
                EmptyState(icon: "waveform", title: "Your clips are on the way",
                           message: "The server is listening to the episode. Pull down to refresh in a few minutes.")
            } else {
                EmptyState(icon: "scissors", title: "No clips yet",
                           message: "Clips show up here as soon as the episode finishes processing.")
            }
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(clips) { ClipCard(clip: $0) }
            }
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
