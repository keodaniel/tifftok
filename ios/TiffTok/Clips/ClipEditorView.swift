import SwiftUI
import TiffTokCore

/// One word of the transcript as the editor shows it.
private struct EditorWord: Identifiable {
    let id: Int          // index in the whole transcript
    let word: Word
    let clipIndex: Int?  // index within the clip's words, nil when outside the clip
}

struct ClipEditorView: View {
    @ObservedObject var model: ClipFeedModel
    let clipId: String

    @EnvironmentObject var auth: AuthStore
    @Environment(\.dismiss) private var dismiss

    @State private var settings: ClipSettings
    @State private var caption: String
    @State private var built: BuiltClip?
    @State private var muted = true
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var trimNote: String?
    @State private var editingIndex: Int?
    @State private var editingText = ""
    @AppStorage(ReelsOverlaySetting.key) private var showOverlay = false

    init(model: ClipFeedModel, clipId: String) {
        _model = ObservedObject(wrappedValue: model)
        self.clipId = clipId
        let state = model.clip(clipId)
        _settings = State(initialValue: state?.settings
            ?? ClipSettings(start: 0, end: 0, layout: "active_speaker", hook: "", overrides: [:]))
        _caption = State(initialValue: state?.caption ?? "")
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
                    preview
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
            .alert("Subtitle text", isPresented: Binding(
                get: { editingIndex != nil }, set: { if !$0 { editingIndex = nil } })
            ) {
                TextField("Word", text: $editingText)
                Button("Save") { commitSubtitle() }
                Button("Reset") { resetSubtitle() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Leave it empty to hide this word from the captions.")
            }
        }
        .preferredColorScheme(.dark)
        .readOnlyToast()
        .measuresEditTime(.clipEditor, episodeId: model.episodeId)
        .task(id: settings) {
            // Rebuild the preview shortly after the last change.
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { return }
            if let b = try? await model.build(settings) { built = b }
        }
    }

    // MARK: Pieces

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card)
            if let built {
                ClipPlayerView(built: built, isPlaying: true, isMuted: muted)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .onTapGesture { muted.toggle() }
                if showOverlay {
                    ReelsOverlay().clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                ReelsOverlayToggle(isOn: $showOverlay)
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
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

    private var editorWords: [EditorWord] {
        let all = model.bundle.transcript
        let lo = settings.start - 15
        let hi = settings.end + 15
        let inClip = CaptionLines.clipWords(all, start: settings.start, end: settings.end)
        var index: [String: Int] = [:]
        for (i, w) in inClip.enumerated() { index["\(w.start)-\(w.end)"] = i }
        var out: [EditorWord] = []
        for (i, w) in all.enumerated() where w.end >= lo && w.start <= hi {
            out.append(EditorWord(id: i, word: w, clipIndex: index["\(w.start)-\(w.end)"]))
        }
        return out
    }

    private var wordsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Words").font(.subheadline.weight(.semibold))
            Text("Tap a word to start or end the clip there. Press and hold to fix its subtitle.")
                .font(.caption).foregroundStyle(Theme.secondaryText)
            if let trimNote {
                Text(trimNote).font(.caption).foregroundStyle(.orange)
            }
            FlowLayout(spacing: 6, lineSpacing: 8) {
                ForEach(editorWords) { item in wordView(item) }
            }
        }
    }

    private func shownText(_ item: EditorWord) -> String {
        guard let o = settings.overrides[String(item.id)] else { return item.word.text }
        return o
    }

    private func wordView(_ item: EditorWord) -> some View {
        let inside = item.clipIndex != nil
        let hidden = settings.overrides[String(item.id)]?.isEmpty ?? false
        let edited = settings.overrides[String(item.id)] != nil
        let text = hidden ? item.word.text : shownText(item)
        return Menu {
            Button("Start here") { trimStart(item.id) }
            Button("End here") { trimEnd(item.id) }
            if inside {
                Button("Edit subtitle") { beginEdit(item.id, current: shownText(item)) }
            }
        } label: {
            Text(text)
                .font(.callout)
                .strikethrough(hidden)
                .foregroundStyle(inside ? Color.white : Theme.secondaryText.opacity(0.7))
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(
                    (edited ? Theme.highlight.opacity(0.35) : (inside ? Theme.card : Color.clear)),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
            if inside { beginEdit(item.id, current: shownText(item)) }
        })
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
        let all = model.bundle.transcript
        let trimmed = editingText.trimmingCharacters(in: .whitespaces)
        if i < all.count, trimmed == all[i].text {
            settings.overrides.removeValue(forKey: String(i))
        } else {
            settings.overrides[String(i)] = trimmed
        }
        editingIndex = nil
    }

    private func resetSubtitle() {
        if let i = editingIndex { settings.overrides.removeValue(forKey: String(i)) }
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
