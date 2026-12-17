import SwiftUI
import TiffTokCore

@MainActor
final class EpisodeModel: ObservableObject {
    @Published var detail: EpisodeDetail?
    @Published var bundle: EditBundle?
    @Published var errorMessage: String?
    /// The server answered 404: the OptiPlex has not finished this audio episode yet.
    @Published var bundleNotReady = false
    /// The first load has finished (successfully or not); until then the screen shows placeholders.
    @Published var loaded = false
    /// Seconds already sent to the server when `detail` was fetched (so the time line doesn't count them twice).
    var sentAtLoad: Double = 0

    func load(id: String, auth: AuthStore) async {
        let api = auth.makeClient()
        defer { loaded = true }
        do {
            let sentBefore: Double = EditTimer.shared.sentSeconds(episodeId: id)
            detail = try await api.episode(id)
            sentAtLoad = sentBefore
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            auth.handle(error)
            errorMessage = friendlyMessage(for: error)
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
    /// Both tabs' work, kept while the screen is open so the full episode gets ready alongside the clips (task 28).
    @StateObject private var work = EpisodeWork()
    @State private var tab: Tab = .clips
    @State private var showSetup = false
    @State private var showScript = false
    @State private var showRename = false
    @State private var renameText = ""
    @State private var reprocessMode: String?
    @State private var confirmDelete = false
    @State private var actionError: String?
    @State private var actionBusy = false
    @ObservedObject private var editTimer = EditTimer.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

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
    private var episodeStage: String? { model.detail?.episode.stage ?? summary.stage }
    private var statusInfo: StatusInfo { StatusInfo(status: episodeStatus, stage: episodeStage) }
    private var isFailed: Bool { statusInfo.kind == .failed }
    private var isWorking: Bool { statusInfo.kind == .processing || statusInfo.kind == .queued }
    /// Refresh by itself while the episode is being worked on, or its clips haven't shown up yet.
    private var autoRefresh: Bool {
        if isWorking { return true }
        return isAudio && model.bundleNotReady && statusInfo.kind == .ready
    }
    private var scriptStatus: String? { model.detail?.episode.scriptStatus ?? summary.scriptStatus }
    private var needsScriptReview: Bool {
        !isFailed && (episodeStatus == "waiting_review" || scriptStatus == "proposed")
    }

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
            .accessibilityIdentifier("scriptBanner")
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
        default: return "Every clip is rendered again. Your clip edits are kept."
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
                actionError = friendlyMessage(for: error)
            }
        }
    }

    private func askReprocess(_ mode: String) {
        if auth.blockedByReadOnly() { return }
        reprocessMode = mode
    }

    private func reload() {
        Task { await model.load(id: summary.id, auth: auth) }
    }

    @ToolbarContentBuilder private var menuToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Rename", systemImage: "pencil") {
                    if auth.blockedByReadOnly() { return }
                    renameText = model.detail?.episode.title ?? summary.title
                    showRename = true
                }
                if !sourceMissing {
                    Button("Check speakers", systemImage: "person.2.crop.square.stack") { showSetup = true }
                }
                Menu("Run again", systemImage: "arrow.clockwise") {
                    Button("Pick new clips") { askReprocess("clips") }
                    Button("Start over") { askReprocess("full") }
                    if !isAudio {
                        Button("Re-render clips") { askReprocess("render") }
                    }
                }
                .disabled(sourceMissing)
                Button("Delete", systemImage: "trash", role: .destructive) {
                    if !auth.blockedByReadOnly() { confirmDelete = true }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .disabled(actionBusy)
            .accessibilityIdentifier("episodeMenu")
        }
    }

    private var videoTaskKey: String { "\(model.bundle != nil)-\(assetId ?? "")-\(work.attempt)" }

    private func clipsModel(_ bundle: EditBundle, _ assetId: String) -> ClipFeedModel {
        work.clipsModel(episodeId: summary.id, assetId: assetId, bundle: bundle,
                        serverClips: model.detail?.clips ?? [],
                        style: auth.captionStyle(forShow: showId),
                        showName: auth.show(id: showId)?.name ?? "")
    }

    private func fullModel(_ bundle: EditBundle) -> FullEpisodeModel {
        work.fullModel(episodeId: summary.id, assetId: assetId, bundle: bundle, names: hostNames)
    }

    /// Makes both tabs' models once the edit bundle is here, whichever tab is showing (task 28).
    private func prepareWork() {
        guard isAudio, let bundle = model.bundle else { return }
        let hadFull = work.full != nil
        if let assetId { _ = clipsModel(bundle, assetId) }
        _ = fullModel(bundle)
        if !hadFull { work.objectWillChange.send() }
    }

    /// The full episode's own progress, on the Clips tab (task 28).
    @ViewBuilder private var fullEpisodeStatus: some View {
        if tab == .clips, let full = work.full {
            FullEpisodeStatusLine(model: full) { tab = .full }
        }
    }

    private var tabPicker: some View {
        Picker("View", selection: $tab) {
            ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("episodeTabs")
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
            .accessibilityIdentifier("speakerCheck")
        }
    }

    var body: some View {
        Group {
            if feedMode, let bundle = model.bundle, let assetId {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    tabPicker
                    fullEpisodeStatus
                    if let message = model.errorMessage {
                        ErrorBanner(message: message, dismiss: { model.errorMessage = nil }, identifier: "episodeError")
                    }
                    sourceNotice
                    scriptBanner
                    speakerCheck
                    ClipFeedView(model: clipsModel(bundle, assetId))
                        .id(summary.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(16)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        content
                    }
                    .padding(16)
                }
                .refreshable { await model.load(id: summary.id, auth: auth) }
            }
        }
        .task { await model.load(id: summary.id, auth: auth) }
        // Task 28: open the original once for both tabs and get the full episode ready alongside
        // the clips, whichever tab is showing. Runs again after Try again on either tab.
        .task(id: videoTaskKey) {
            prepareWork()
            await work.openVideos()
        }
        .task(id: model.bundle != nil) {
            prepareWork()
            await work.full?.load(auth: auth)
        }
        .onChange(of: model.detail?.clips ?? []) { clips in
            // Here rather than in the feed, so clips that arrive while the Full episode tab shows aren't missed.
            if let bundle = model.bundle { work.clips?.update(bundle: bundle, serverClips: clips) }
        }
        .task(id: autoRefresh) {
            // Update by itself while processing; cancelled when the screen goes away.
            guard autoRefresh else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if Task.isCancelled { break }
                await model.load(id: summary.id, auth: auth)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { menuToolbar }
        .navigationDestination(isPresented: $showScript) {
            ScriptReviewView(episodeId: summary.id, bundleWords: model.bundle?.transcript, assetId: assetId) { reload() }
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
                    ThumbnailStore.forget(episodeId: id)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The episode, its transcript and all its clips are deleted. This can't be undone.")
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
                StatusBadge(info: statusInfo)
                if let d = model.bundle?.episode.duration ?? model.bundle?.edit?.sourceDuration {
                    Text(formatDuration(d)).font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            if let line = timeSpentLine {
                Label(line, systemImage: "clock")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("timeSpent")
            }
        }
    }

    /// "You've spent 34 min on this episode" once the total is at least a minute.
    private var timeSpentLine: String? {
        guard EditTimer.enabled, !auth.readOnly, let episode = model.detail?.episode else { return nil }
        _ = editTimer.revision
        let server: Double = episode.totalEditSeconds
        let sentSince: Double = max(0, editTimer.sentSeconds(episodeId: summary.id) - model.sentAtLoad)
        let waiting: Double = editTimer.unsentSeconds(episodeId: summary.id)
        let total: Double = server + sentSince + waiting
        return EditTimeText.line(seconds: total)
    }

    /// Everything under the header: placeholders, a failure, a progress state, or the tabs.
    @ViewBuilder private var content: some View {
        if !model.loaded && model.detail == nil {
            EpisodeSkeleton()
        } else if model.detail == nil, let message = model.errorMessage {
            ErrorState(title: "Couldn't load this episode", message: message,
                       retry: { reload() }, messageIdentifier: "episodeError", retryIdentifier: "episodeRetry")
        } else if isFailed && !sourceMissing {
            // With the original deleted, "Try again" can't work: show the kept clips and the notice instead.
            failedState
        } else {
            tabbedContent
        }
    }

    @ViewBuilder private var tabbedContent: some View {
        tabPicker
        fullEpisodeStatus
        if let message = model.errorMessage {
            ErrorBanner(message: message, dismiss: { model.errorMessage = nil }, identifier: "episodeError")
        }
        sourceNotice
        scriptBanner
        speakerCheck
        if !model.loaded {
            EpisodeSkeleton()
        } else {
            switch tab {
            case .clips: clipsGrid
            case .full: fullTab
            }
        }
    }

    private var failedState: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.orange)
            Text("This episode didn't finish").font(.headline).multilineTextAlignment(.center)
            Text(StatusInfo.failureMessage(model.detail?.episode.error ?? summary.error))
                .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                .accessibilityIdentifier("failedMessage")
            Button { askReprocess("full") } label: {
                Label("Try again", systemImage: "arrow.clockwise")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(actionBusy)
            .padding(.top, 6)
            .accessibilityIdentifier("failedRetry")
            Button("Delete", role: .destructive) { if !auth.blockedByReadOnly() { confirmDelete = true } }
                .font(.subheadline.weight(.semibold))
                .disabled(actionBusy)
                .accessibilityIdentifier("failedDelete")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    private var workingState: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large)
            Text(StatusInfo.stageSentence(episodeStage)).font(.headline).multilineTextAlignment(.center)
                .accessibilityIdentifier("processingStage")
            Text(StatusInfo.waitSentence(episodeStage))
                .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    @ViewBuilder private var fullTab: some View {
        if isAudio, let bundle = model.bundle {
            FullEpisodeView(model: fullModel(bundle), showId: showId, onClipsChanged: { reload() })
                .id(summary.id)
        } else if isAudio && model.bundleNotReady {
            if needsScriptReview {
                EmptyState(icon: "text.badge.checkmark", title: "Approve the script first",
                           message: "Once you approve it, the full episode gets edited and shows up here.")
            } else {
                EmptyState(icon: "waveform", title: "The full episode is on the way",
                           message: "The transcript and edit show up here as soon as they're ready. This updates on its own.")
            }
        } else {
            FullEpisodeSection(meta: model.bundle?.meta)
        }
    }

    private var gridColumns: [GridItem] {
        if typeSize.isAccessibilitySize { return [GridItem(.flexible())] }
        return [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    }

    @ViewBuilder private var clipsGrid: some View {
        let clips = (isAudio ? model.bundle?.clips : nil) ?? model.detail?.clips ?? []
        if isAudio && model.bundle != nil && !clips.isEmpty && assetId == nil {
            EmptyState(icon: "iphone.slash", title: "The original video isn't on this phone",
                       message: "Clips are previewed and exported from the video you picked when you uploaded this episode. Open this episode on the phone that has it.")
        } else if clips.isEmpty {
            if needsScriptReview {
                EmptyState(icon: "text.badge.checkmark", title: "Approve the script and your clips get made",
                           message: "Tap Review the script above to look it over first.")
            } else if isWorking {
                workingState
            } else if isAudio && model.bundleNotReady {
                EmptyState(icon: "waveform", title: "Your clips are almost ready",
                           message: "They show up here as soon as they're done. This updates on its own.")
            } else {
                EmptyState(icon: "scissors", title: "No clips yet",
                           message: "Clips show up here as soon as the episode finishes processing.")
            }
        } else {
            LazyVGrid(columns: gridColumns, spacing: 12) {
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

/// Placeholder shapes shown while an episode loads for the first time.
struct EpisodeSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.10)).frame(height: 32)
            HStack(spacing: 12) {
                ForEach(0..<2, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white.opacity(0.12))
                            .aspectRatio(9.0 / 16.0, contentMode: .fit)
                        Text("Clip title goes here").font(.subheadline.weight(.semibold))
                        Text("0:30").font(.caption2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
                    .redacted(reason: .placeholder)
                }
            }
        }
        .pulsing()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
        .accessibilityIdentifier("episodeSkeleton")
    }
}
