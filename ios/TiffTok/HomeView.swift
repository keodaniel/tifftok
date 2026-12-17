import PhotosUI
import SwiftUI
import TiffTokCore

@MainActor
final class EpisodesModel: ObservableObject {
    @Published var episodes: [EpisodeSummary] = []
    @Published var loaded = false
    @Published var errorMessage: String?

    /// Any episode the server is still working on (Home refreshes by itself while this is true).
    var hasActive: Bool {
        episodes.contains { StatusInfo.isActive(status: $0.status) }
    }

    func load(auth: AuthStore) async {
        do {
            episodes = try await auth.makeClient().listEpisodes()
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            auth.handle(error)
            errorMessage = friendlyMessage(for: error)
        }
        loaded = true
    }
}

struct HomeView: View {
    @EnvironmentObject var auth: AuthStore
    @StateObject private var model = EpisodesModel()
    @StateObject private var uploads = UploadCoordinator()
    @ObservedObject private var push = PushManager.shared
    @State private var deepLinked: EpisodeSummary?
    @State private var picked: PhotosPickerItem?
    @State private var showDiagnostics = false
    /// Demo mode writes its synthetic video once; until then Home says so.
    @State private var demoReady = !DemoMode.isOn

    @ViewBuilder private var newEpisodeButton: some View {
        if auth.readOnly {
            // The demo account can't upload; the button stays visible and says why when tapped.
            Button {
                _ = auth.blockedByReadOnly()
            } label: {
                Label("New episode", systemImage: "plus.circle.fill")
            }
            .buttonStyle(PrimaryButtonStyle())
            .opacity(0.45)
            .accessibilityIdentifier("newEpisode")
        } else if DemoMode.isOn {
            // Demo mode has no Photos library: the button uploads the synthetic video instead.
            Button {
                uploads.start(assetId: SyntheticVideo.fileURLString)
            } label: {
                Label("New episode", systemImage: "plus.circle.fill")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(uploads.state.isBusy || !demoReady)
            .accessibilityIdentifier("newEpisode")
        } else {
            PhotosPicker(selection: $picked, matching: .videos, photoLibrary: .shared()) {
                Label("New episode", systemImage: "plus.circle.fill")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(uploads.state.isBusy)
            .accessibilityIdentifier("newEpisode")
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                if auth.readOnly {
                    HStack {
                        ReadOnlyPill()
                        Spacer(minLength: 0)
                    }
                }
                newEpisodeButton

                if !demoReady {
                    Text("Preparing demo…").font(.footnote).foregroundStyle(Theme.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("demoPreparing")
                }

                UploadCard(uploads: uploads)

                if !model.loaded && model.episodes.isEmpty {
                    SkeletonList()
                } else if model.episodes.isEmpty, let message = model.errorMessage {
                    ErrorState(title: "Couldn't load your episodes", message: message,
                               retry: { Task { await model.load(auth: auth) } },
                               messageIdentifier: "homeError", retryIdentifier: "homeRetry")
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("homeErrorState")
                } else if model.episodes.isEmpty && model.loaded {
                    EmptyHome()
                } else if let message = model.errorMessage {
                    ErrorBanner(message: message, dismiss: { model.errorMessage = nil }, identifier: "homeError")
                }

                ForEach(model.episodes) { ep in
                    NavigationLink(value: ep) { EpisodeCard(episode: ep) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("episode.\(ep.id)")
                }
            }
            .padding(16)
        }
        .refreshable { await model.load(auth: auth) }
        .task {
            if DemoMode.isOn {
                _ = try? await SyntheticVideo.shared.ensure()
                demoReady = true
            }
        }
        .task(id: model.hasActive) {
            // Refresh by itself while something is processing; cancelled when the screen goes away.
            guard model.hasActive else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                if Task.isCancelled { break }
                await model.load(auth: auth)
            }
        }
        .task {
            uploads.attach(auth)
            push.attach(auth)
            await auth.loadMe()
            await auth.loadHosts()
            await model.load(auth: auth)
            await openDeepLink()
        }
        .onAppear {
            if model.loaded { Task { await model.load(auth: auth) } }
        }
        .onChange(of: uploads.state) { _, new in
            if case .done = new {
                Task { await model.load(auth: auth) }
                push.requestAndRegister()
            }
        }
        .onChange(of: push.openEpisodeId) { _, _ in
            Task { await openDeepLink() }
        }
        .navigationDestination(item: $deepLinked) { EpisodeView(summary: $0) }
        .navigationTitle("Episodes")
        .navigationDestination(for: EpisodeSummary.self) { EpisodeView(summary: $0) }
        .navigationDestination(isPresented: $showDiagnostics) { DiagnosticsView() }
        .toolbar {
            Menu {
                if !push.alertsOn && !auth.readOnly {
                    Button("Turn on alerts", systemImage: "bell.badge") { push.requestAndRegister() }
                }
                Button("Diagnostics", systemImage: "stethoscope") { showDiagnostics = true }
                    .accessibilityIdentifier("diagnosticsButton")
                Button("Sign out", role: .destructive) {
                    Task {
                        await push.unregister()
                        auth.signOut()
                    }
                }
            } label: {
                Image(systemName: "person.crop.circle")
            }
            .accessibilityIdentifier("accountMenu")
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            if let id = item.itemIdentifier {
                uploads.start(assetId: id)
            } else {
                uploads.fail("\(AppInfo.name) couldn't open that video. Allow access to your videos in Settings, then try again.")
            }
        }
    }
}

extension HomeView {
    /// Opens the episode a tapped notification was about.
    @MainActor func openDeepLink() async {
        guard let id = push.openEpisodeId else { return }
        if !model.episodes.contains(where: { $0.id == id }) { await model.load(auth: auth) }
        guard let hit = model.episodes.first(where: { $0.id == id }) else { return }
        push.openEpisodeId = nil
        deepLinked = hit
    }
}

/// Progress of the episode being prepared and uploaded, with Try again when something fails.
struct UploadCard: View {
    @ObservedObject var uploads: UploadCoordinator
    /// Held here, not in the list, so "Show steps" stays open as the card moves from step to step.
    @State private var stepsOpen = false
    @ObservedObject private var push = PushManager.shared

    /// What happens after the upload, so "Uploaded" doesn't read as the end.
    private var uploadedNext: String {
        let wait = "The server takes about 1 to 2 hours, then you review the script. You can close the app."
        return push.alertsOn ? wait + " You'll get an alert when it's your turn." : wait
    }

    var body: some View {
        switch uploads.state {
        case .idle:
            EmptyView()
        case .opening:
            progress("Opening the video", nil)
        case .downloading(let p):
            progress("Downloading from iCloud \(Int((p * 100).rounded()))%", p)
        case .preparingAudio(let p):
            progress("Preparing audio", p)
        case .findingHosts(let p):
            progress("Finding the hosts", p)
        case .measuring(let p):
            progress("Listening for who talks when", p)
        case .uploading(let p):
            progress("Uploading \(Int((p * 100).rounded()))%", p)
        case .done:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Uploaded").font(.headline)
                        Text(uploadedNext).font(.subheadline).foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("uploadDoneNext")
                    }
                    Spacer(minLength: 0)
                    Button("OK") { uploads.dismiss() }.font(.subheadline.weight(.semibold))
                }
                StepListView(log: uploads.steps, open: $stepsOpen)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("uploadDone")
        case .failed(let message):
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(message).font(.subheadline)
                }
                HStack(spacing: 16) {
                    Button("Try again") { uploads.retry() }.font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("uploadRetry")
                    Button("Dismiss") { uploads.dismiss() }.font(.subheadline).foregroundStyle(Theme.secondaryText)
                        .accessibilityIdentifier("uploadDismiss")
                }
                StepListView(log: uploads.steps, open: $stepsOpen)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("uploadFailed")
        }
    }

    /// `value` nil: nothing to measure yet, so only the spinner shows.
    private func progress(_ title: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProgressView()
                Text(title).font(.subheadline.weight(.semibold))
            }
            if let value {
                ProgressView(value: min(1, max(0, value))).tint(Theme.highlight)
            }
            Text("Keep \(AppInfo.name) open until it says Uploaded.")
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .accessibilityIdentifier("uploadKeepOpen")
            StepListView(log: uploads.steps, open: $stepsOpen)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("uploadProgress")
    }
}

struct EmptyHome: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "film.stack").font(.largeTitle).foregroundStyle(Theme.highlight)
            Text("No episodes yet").font(.headline)
            Text("Pick a recording and \(AppInfo.name) finds the best clips.")
                .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

struct SkeletonList: View {
    var body: some View {
        VStack(spacing: 14) {
            ForEach(0..<3, id: \.self) { _ in
                EpisodeCardSkeleton()
            }
        }
        .pulsing()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading your episodes")
        .accessibilityIdentifier("homeSkeleton")
    }
}

struct EpisodeCardSkeleton: View {
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.12))
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 8) {
                Text("Episode title goes here").font(.headline)
                Text("Status · 3 clips").font(.caption)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .redacted(reason: .placeholder)
    }
}

struct EpisodeCard: View {
    let episode: EpisodeSummary
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let info = StatusInfo(episode)
        HStack(alignment: .top, spacing: 14) {
            EpisodeThumbnail(episodeId: episode.id)
            VStack(alignment: .leading, spacing: 6) {
                Text(episode.title).font(.headline).lineLimit(2)
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 6) {
                        StatusBadge(info: info)
                        meta
                    }
                } else {
                    HStack(spacing: 8) {
                        StatusBadge(info: info)
                        meta
                    }
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    @ViewBuilder private var meta: some View {
        if let n = episode.clipCount, n > 0 {
            Text(n == 1 ? "1 clip" : "\(n) clips").font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
        }
        if let d = parseDate(episode.createdAt) {
            Text(d, style: .date).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
        }
    }
}
