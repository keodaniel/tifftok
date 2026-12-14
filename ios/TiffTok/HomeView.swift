import PhotosUI
import SwiftUI
import TiffTokCore

@MainActor
final class EpisodesModel: ObservableObject {
    @Published var episodes: [EpisodeSummary] = []
    @Published var loaded = false
    @Published var errorMessage: String?

    func load(auth: AuthStore) async {
        do {
            episodes = try await auth.makeClient().listEpisodes()
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            auth.handle(error)
            errorMessage = error.localizedDescription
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
    /// Demo mode writes its synthetic video once; until then Home says so.
    @State private var demoReady = !DemoMode.isOn

    @ViewBuilder private var newEpisodeButton: some View {
        if DemoMode.isOn {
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
                newEpisodeButton

                if !demoReady {
                    Text("Preparing demo…").font(.footnote).foregroundStyle(Theme.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("demoPreparing")
                }

                UploadCard(uploads: uploads)

                if let message = model.errorMessage {
                    Text(message).font(.footnote).foregroundStyle(.red.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("homeError")
                }

                if model.episodes.isEmpty && model.loaded {
                    EmptyHome()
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
        .task {
            uploads.attach(auth)
            push.attach(auth)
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
        .toolbar {
            Menu {
                if !push.alertsOn {
                    Button("Turn on alerts", systemImage: "bell.badge") { push.requestAndRegister() }
                }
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

    var body: some View {
        switch uploads.state {
        case .idle:
            EmptyView()
        case .preparingAudio(let p):
            progress("Preparing audio", p)
        case .findingHosts(let p):
            progress("Finding the hosts", p)
        case .measuring(let p):
            progress("Listening for who talks when", p)
        case .uploading(let p):
            progress("Uploading \(Int((p * 100).rounded()))%", p)
        case .done:
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Uploaded").font(.headline)
                    Text("\(AppInfo.name) is finding your clips.").font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 0)
                Button("OK") { uploads.dismiss() }.font(.subheadline.weight(.semibold))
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
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("uploadFailed")
        }
    }

    private func progress(_ title: String, _ value: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProgressView()
                Text(title).font(.subheadline.weight(.semibold))
            }
            ProgressView(value: min(1, max(0, value))).tint(Theme.highlight)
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

struct StatusInfo {
    let label: String
    let color: Color

    init(_ ep: EpisodeSummary) {
        switch ep.status {
        case "ready": label = "Ready"; color = .green
        case "failed": label = "Failed"; color = .red
        case "uploading": label = "Uploading"; color = .orange
        case "waiting_setup": label = "Needs you"; color = .yellow
        case "queued": label = "Queued"; color = Theme.highlight
        case "processing":
            label = (ep.stage?.isEmpty == false) ? ep.stage!.capitalized : "Processing"
            color = Theme.highlight
        default: label = ep.status.capitalized; color = Theme.purple
        }
    }
}

struct EpisodeCard: View {
    let episode: EpisodeSummary

    var body: some View {
        let info = StatusInfo(episode)
        HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.gradient)
                .frame(width: 56, height: 56)
                .overlay(Image(systemName: "waveform").foregroundStyle(.white))
            VStack(alignment: .leading, spacing: 6) {
                Text(episode.title).font(.headline).lineLimit(2)
                HStack(spacing: 8) {
                    Pill(text: info.label, color: info.color)
                    if let n = episode.clipCount, n > 0 {
                        Text("\(n) clips").font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    if let d = parseDate(episode.createdAt) {
                        Text(d, style: .date).font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}
