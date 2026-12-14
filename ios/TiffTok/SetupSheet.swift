import SwiftUI
import TiffTokCore
import UIKit

@MainActor
final class SetupModel: ObservableObject {
    @Published var setup: Setup?
    @Published var swapped = false
    @Published var image: UIImage?
    @Published var busy = false
    @Published var loaded = false
    @Published var message: String?

    @Published var names = HostNames.placeholder

    var leftName: String { names.onScreen(swapped: swapped).left }
    var rightName: String { names.onScreen(swapped: swapped).right }

    func load(id: String, showId: String? = nil, auth: AuthStore) async {
        do {
            names = auth.hostNames(forShow: showId)
            let state = try await auth.makeClient().setupState(id)
            setup = state.setup
            swapped = (state.swapSpeakers ?? 0) == 1
            message = nil
        } catch is CancellationError {
            return
        } catch {
            auth.handle(error)
            message = "Couldn't load the speaker setup. Pull down to try again."
        }
        loaded = true
        if image == nil, let assetId = LocalStore.shared.assetId(forEpisode: id) {
            image = await FaceScanner.still(localId: assetId)
        }
    }

    /// Runs confirm or swap; returns true when it worked.
    func run(_ action: String, id: String, auth: AuthStore) async -> Bool {
        if auth.blockedByReadOnly() { return false }
        busy = true
        defer { busy = false }
        do {
            try await auth.makeClient().setupAction(id, action: action)
            if action == "swap" { swapped.toggle() }
            message = nil
            return true
        } catch {
            auth.handle(error)
            message = "That didn't go through. Check your connection and try again."
            return false
        }
    }
}

/// One still from the phone's own video with both hosts' boxes drawn, to confirm or swap.
struct SetupSheet: View {
    let episodeId: String
    var showId: String?
    var onDone: () -> Void

    @EnvironmentObject var auth: AuthStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = SetupModel()

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        Text("Is everyone on the right side?")
                            .font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(model.names.left) should be on the left and \(model.names.right) on the right, each inside their box.")
                            .font(.subheadline).foregroundStyle(Theme.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        stillView

                        if let message = model.message {
                            Text(message).font(.footnote).foregroundStyle(.red.opacity(0.9))
                        }

                        Button {
                            Task {
                                if await model.run("confirm", id: episodeId, auth: auth) {
                                    onDone()
                                    dismiss()
                                }
                            }
                        } label: { Label("Looks right", systemImage: "checkmark.circle.fill") }
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(model.busy || model.setup == nil)
                            .accessibilityIdentifier("setupConfirm")

                        Button {
                            Task { _ = await model.run("swap", id: episodeId, auth: auth) }
                        } label: {
                            Label("Swap \(model.names.left) and \(model.names.right)", systemImage: "arrow.left.arrow.right")
                                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                        }
                        .disabled(model.busy || model.setup == nil)
                        .accessibilityIdentifier("setupSwap")
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Speakers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.accessibilityIdentifier("setupClose") }
            }
            .task { await model.load(id: episodeId, showId: showId, auth: auth) }
        }
        .preferredColorScheme(.dark)
        .readOnlyToast()
        .measuresEditTime(.setup, episodeId: episodeId)
    }

    @ViewBuilder private var stillView: some View {
        let frame = model.setup?.frame ?? []
        let fw = frame.count == 2 && frame[0] > 0 ? frame[0] : 16
        let fh = frame.count == 2 && frame[1] > 0 ? frame[1] : 9
        ZStack {
            if let image = model.image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Theme.card
                if model.loaded {
                    VStack(spacing: 6) {
                        Image(systemName: "photo").font(.title).foregroundStyle(Theme.secondaryText)
                        Text("The video isn't on this phone")
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                } else {
                    ProgressView()
                }
            }
            GeometryReader { geo in
                ZStack {
                    boxView(model.setup?.hosts?.left, name: model.leftName, color: Theme.highlight,
                            frame: (fw, fh), size: geo.size)
                    boxView(model.setup?.hosts?.right, name: model.rightName, color: .green,
                            frame: (fw, fh), size: geo.size)
                }
            }
        }
        .aspectRatio(fw / fh, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.08)))
    }

    @ViewBuilder
    private func boxView(_ host: HostSetup?, name: String, color: Color, frame: (Double, Double), size: CGSize) -> some View {
        if let box = host?.box, box.count == 4 {
            let sx = size.width / frame.0
            let sy = size.height / frame.1
            let w = box[2] * sx
            let h = box[3] * sy
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(color, lineWidth: 3)
                    .frame(width: w, height: h)
                Text(name)
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(color, in: Capsule())
                    .foregroundStyle(.white)
                    .offset(x: 6, y: 6)
            }
            .frame(width: w, height: h, alignment: .topLeading)
            .position(x: box[0] * sx + w / 2, y: box[1] * sy + h / 2)
        }
    }
}
