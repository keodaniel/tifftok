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
    @State private var picked: PhotosPickerItem?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                PhotosPicker(selection: $picked, matching: .videos) {
                    Label("New episode", systemImage: "plus.circle.fill")
                }
                .buttonStyle(PrimaryButtonStyle())

                if case .preparing(let text) = uploads.state {
                    HStack(spacing: 10) { ProgressView(); Text(text).foregroundStyle(Theme.secondaryText) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card()
                }

                if let message = model.errorMessage {
                    Text(message).font(.footnote).foregroundStyle(.red.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if model.episodes.isEmpty && model.loaded {
                    EmptyHome()
                }

                ForEach(model.episodes) { ep in
                    NavigationLink(value: ep) { EpisodeCard(episode: ep) }
                        .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .refreshable { await model.load(auth: auth) }
        .task { await model.load(auth: auth) }
        .navigationTitle("Episodes")
        .navigationDestination(for: EpisodeSummary.self) { EpisodeView(summary: $0) }
        .toolbar {
            Menu {
                Button("Sign out", role: .destructive) { auth.signOut() }
            } label: {
                Image(systemName: "person.crop.circle")
            }
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task { await uploads.start(item) }
        }
    }
}

struct EmptyHome: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "film.stack").font(.largeTitle).foregroundStyle(Theme.highlight)
            Text("No episodes yet").font(.headline)
            Text("Pick a recording and TiffTok finds the best clips.")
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
