import SwiftUI
import TiffTokCore

struct ClipEditorView: View {
    @ObservedObject var model: ClipFeedModel
    let clipId: String

    @EnvironmentObject var auth: AuthStore
    @Environment(\.dismiss) private var dismiss

    @State private var settings: ClipSettings
    @State private var caption: String
    @State private var built: BuiltClip?
    @State private var muted = true
    @StateObject private var preview = ClipPreview()
    /// The first preview plays on its own; after an edit the new one waits paused (task 25, fix G).
    @State private var firstPreviewShown = false
    /// Where the next rebuilt preview waits, in clip seconds: just before a fixed word.
    @State private var resumeAt: Double?
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var trimNote: String?
    @State private var editingIndex: Int?
    @State private var editingText = ""
    /// The words around the clip, laid out once (task 24's shared editor).
    @State private var document: TranscriptDocument
    @State private var styleVersion = 0
    @State private var history = EditHistory<ClipSettings>()
    @StateObject private var noPlayback = EditorPlayback(player: nil)
    @AppStorage(ReelsOverlaySetting.key) private var showOverlay = false

    init(model: ClipFeedModel, clipId: String) {
        _model = ObservedObject(wrappedValue: model)
        self.clipId = clipId
        let state = model.clip(clipId)
        _settings = State(initialValue: state?.settings
            ?? ClipSettings(start: 0, end: 0, layout: "active_speaker", hook: "", overrides: [:]))
        _caption = State(initialValue: state?.caption ?? "")
        let start: Double = state?.settings.start ?? 0
        let end: Double = state?.settings.end ?? 0
        let lo: Double = max(0, start - 45)
        let hi: Double = end + 45
        _document = State(initialValue: TranscriptDocument(words: model.bundle.transcript, window: lo...hi))
    }

    private var original: ClipState? { model.clip(clipId) }
    private var changed: Bool {
        guard let original else { return false }
        return settings != original.settings || caption != original.caption
    }

    private struct LayoutChoice: Identifiable {
        let label: String
        let value: String
        var id: String { value }
    }

    private static let layouts: [LayoutChoice] = [
        LayoutChoice(label: "Speaker", value: "active_speaker"),
        LayoutChoice(label: "Split", value: "split"),
        LayoutChoice(label: "Wide", value: "wide"),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    previewSection
                    layoutPicker
                    fieldsSection
                    wordsSection
                    if let errorMessage {
                        Text(errorMessage).font(.footnote).foregroundStyle(.red.opacity(0.9))
                    }
                }
                .padding(16)
            }
            .background(Theme.background)
            .navigationTitle("Edit clip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving).accessibilityIdentifier("clipEditorCancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving" : "Save") { Task { await save() } }
                        .disabled(!changed || saving)
                        .accessibilityIdentifier("clipEditorSave")
                }
            }
            .alert("Caption for this word", isPresented: Binding(
                get: { editingIndex != nil }, set: { if !$0 { editingIndex = nil } })
            ) {
                TextField("Word", text: $editingText)
                Button("Save") { commitSubtitle() }
                Button("Reset") { resetSubtitle() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Changes how the word reads in the clip's captions; the timing stays. Leave it empty to hide the word.")
            }
        }
        .preferredColorScheme(.dark)
        .readOnlyToast()
        .measuresEditTime(.clipEditor, episodeId: model.episodeId)
        .onChange(of: settings) { _, _ in styleVersion &+= 1 }
        .task(id: settings) {
            // Rebuild the preview shortly after the last change.
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { return }
            if let b = try? await model.build(settings) {
                built = b
                preview.load(b, at: resumeAt ?? 0, play: !firstPreviewShown)
                firstPreviewShown = true
                resumeAt = nil
            }
        }
        .onDisappear { preview.stop() }
    }

    // MARK: Pieces

    private var previewSection: some View {
        VStack(spacing: 8) {
            previewVideo
            if built != nil {
                ClipPreviewControls(preview: preview, muted: $muted)
                    .frame(maxWidth: 320)
                    .frame(maxWidth: .infinity)
            }
        }
        // One name for the editor's preview and its controls, apart from the feed card's under the sheet.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("clipEditorPreview")
    }

    private var previewVideo: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card)
            if built != nil {
                ClipPlayerView(preview: preview)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .onTapGesture { preview.toggle() }
                    .accessibilityIdentifier("clipPreview")
                if showOverlay {
                    ReelsOverlay().clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                ReelsOverlayToggle(isOn: $showOverlay)
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ProgressView()
            }
        }
        .aspectRatio(9.0 / 16.0, contentMode: .fit)
        .frame(maxWidth: 260)
        .frame(maxWidth: .infinity)
    }

    private var layoutPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Layout").font(.subheadline.weight(.semibold))
            Picker("Layout", selection: $settings.layout) {
                ForEach(Self.layouts) { choice in Text(choice.label).tag(choice.value) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("clipLayoutPicker")
        }
    }

    private var fieldsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Title on screen").font(.subheadline.weight(.semibold))
                TextField("Hook shown for the first seconds", text: $settings.hook, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...3)
                    .accessibilityIdentifier("clipHookField")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Caption").font(.subheadline.weight(.semibold))
                TextEditor(text: $caption)
                    .frame(minHeight: 90)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text("Copied to the clipboard when you export.").font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
    }

    // MARK: Words

    private var wordsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Words").font(.subheadline.weight(.semibold))
            Text("Tap a word to change its caption or start or end the clip there. Press and drag to select more words and use them as the whole clip.")
                .font(.caption).foregroundStyle(Theme.secondaryText)
            if let trimNote {
                Text(trimNote).font(.caption).foregroundStyle(.orange)
            }
            TranscriptEditor(
                document: document,
                styleVersion: styleVersion,
                look: look,
                actions: actions,
                playback: noPlayback,
                undo: EditorUndo(canUndo: history.canUndo, canRedo: history.canRedo, undo: undo, redo: redo),
                initialToken: document.tokenAt(time: settings.start),
                onTapToken: { _ in },
                selectOnTap: { _ in true })
            .frame(height: 380)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.08)))
        }
    }

    private func look(_ t: EditorToken) -> TokenLook {
        let inside = t.mid >= settings.start && t.mid < settings.end
        let key = t.wordIndex.map(String.init) ?? ""
        let override = settings.overrides[key]
        return TokenLook(mark: .kept, dimmed: !inside, edited: override != nil && override != "", hidden: override == "")
    }

    private func actions(_ r: ClosedRange<Int>) -> [EditorAction] {
        let words = document.words(in: r)
        guard let first = words.first, let last = words.last,
              let a = first.wordIndex, let b = last.wordIndex else { return [] }
        var out: [EditorAction] = [
            EditorAction(id: "start", title: "Start here", icon: "arrow.right.to.line") { change { trimStart(a) } },
            EditorAction(id: "end", title: "End here", icon: "arrow.left.to.line") { change { trimEnd(b) } },
        ]
        let length: Double = last.end - first.start
        if words.count > 1, length >= ClipTrim.minLength, length <= ClipTrim.maxLength {
            out.append(EditorAction(id: "use", title: "Use as clip", icon: "crop", tint: Theme.highlight) {
                change {
                    settings.start = first.start
                    settings.end = last.end
                    trimNote = nil
                }
            })
        }
        if words.count == 1, first.mid >= settings.start, first.mid < settings.end {
            out.append(EditorAction(id: "fix", title: "Edit caption", icon: "captions.bubble") {
                beginEdit(a, current: shownText(a))
            })
        }
        return out
    }

    /// Runs a change to the settings so it can be undone.
    private func change(_ body: () -> Void) {
        let before = settings
        body()
        if settings != before { history.record(before) }
    }

    private func undo() {
        if let prev = history.undo(from: settings) { settings = prev }
    }

    private func redo() {
        if let next = history.redo(from: settings) { settings = next }
    }

    private func shownText(_ index: Int) -> String {
        if let o = settings.overrides[String(index)] { return o }
        let all = model.bundle.transcript
        return index < all.count ? all[index].text : ""
    }

    private func trimStart(_ i: Int) {
        if let r = ClipTrim.startAt(i, words: model.bundle.transcript, currentEnd: settings.end) {
            settings.start = r.start
            settings.end = r.end
            trimNote = nil
        } else {
            trimNote = "That would make the clip shorter than \(Int(ClipTrim.minLength)) or longer than \(Int(ClipTrim.maxLength)) seconds."
        }
    }

    private func trimEnd(_ i: Int) {
        if let r = ClipTrim.endAt(i, words: model.bundle.transcript, currentStart: settings.start) {
            settings.start = r.start
            settings.end = r.end
            trimNote = nil
        } else {
            trimNote = "That would make the clip shorter than \(Int(ClipTrim.minLength)) or longer than \(Int(ClipTrim.maxLength)) seconds."
        }
    }

    /// `index` is the word's index in the whole transcript: the key subtitle_overrides uses on the server and web.
    private func beginEdit(_ index: Int, current: String) {
        editingText = current
        editingIndex = index
    }

    private func commitSubtitle() {
        guard let i = editingIndex else { return }
        let before = settings
        history.record(settings)
        let all = model.bundle.transcript
        let trimmed = editingText.trimmingCharacters(in: .whitespaces)
        if i < all.count, trimmed == all[i].text {
            settings.overrides.removeValue(forKey: String(i))
        } else {
            settings.overrides[String(i)] = trimmed
        }
        if settings != before { waitBefore(word: i) }
        editingIndex = nil
    }

    /// The rebuilt preview waits paused half a second before word `index`, so the fix shows on play.
    private func waitBefore(word index: Int) {
        let all = model.bundle.transcript
        guard index < all.count else { return }
        resumeAt = max(0, all[index].start - settings.start - 0.5)
    }

    private func resetSubtitle() {
        if let i = editingIndex, settings.overrides[String(i)] != nil {
            waitBefore(word: i)
            history.record(settings)
            settings.overrides.removeValue(forKey: String(i))
        }
        editingIndex = nil
    }

    // MARK: Save

    private func save() async {
        saving = true
        errorMessage = nil
        let failure = await model.save(clipId, settings: settings, caption: caption, auth: auth)
        saving = false
        if let failure {
            errorMessage = failure
        } else {
            dismiss()
        }
    }
}
