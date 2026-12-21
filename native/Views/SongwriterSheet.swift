import SwiftUI

/// Drafts live in this sheet until the writer chooses one for the song.
struct SongwriterSheet: View {
    private struct Draft: Identifiable {
        let id = UUID()
        var title: String
        var language: String
        var idea = ""
        var structure = "Full song"
        var lyrics = ""
    }

    let studio: Studio
    private let languages: [String]
    @Environment(\.dismiss) private var dismiss
    @State private var original: Project
    @State private var target: UUID
    @State private var drafts: [Draft]
    @State private var selected = 0
    @State private var writing: Task<Void, Never>?
    @State private var status = ""
    @State private var failure: String?
    @State private var confirmingReplace = false

    init(studio: Studio) {
        self.studio = studio
        let project = studio.project
        _original = State(initialValue: project)
        _target = State(initialValue: studio.lookupToken)
        let supported = LyricWriter.languages
        languages = supported.isEmpty ? ["English"] : supported
        let preferred = languages.first { $0.caseInsensitiveCompare(project.language) == .orderedSame }
        let title = project.title == Project.untitledOriginal ? "" : project.title
        let language = preferred ?? (languages.contains("English") ? "English" : languages[0])
        _drafts = State(initialValue: [Draft(title: title, language: language)])
    }

    /// An initial autosave may assign an ID while this sheet is open.
    private var current: Bool {
        studio.lookupToken == target && studio.project.isOriginal && studio.project.content == original.content
    }

    private var draft: Draft { drafts[selected] }
    private var editable: Bool { current && studio.isReady && !studio.locked && writing == nil }
    private var hasLyrics: Bool { !original.lyrics.trimmed.isEmpty }
    private var hasDraft: Bool { !LyricFit.unlabelled(draft.lyrics).isEmpty }
    private var canWrite: Bool { editable && !draft.title.trimmed.isEmpty && LyricWriter.isAvailable }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").font(.title2).foregroundStyle(Theme.accent)
                Text("Write Lyrics").font(.title2.bold())
                Spacer()
                Text("Apple Intelligence · On this Mac").font(.callout).foregroundStyle(.secondary)
            }
            brief.disabled(!editable)
            draftToolbar
            LyricsEditor(text: $drafts[selected].lyrics)
                .id(draft.id) // Each version gets a fresh text view and undo history.
                .disabled(writing != nil)
                .accessibilityLabel("Lyric draft")
                .overlay(alignment: .topLeading) {
                    if draft.lyrics.isEmpty && writing == nil {
                        Text("Generate lyrics or write here. You can edit each draft before choosing one.")
                            .foregroundStyle(.secondary).padding(.horizontal, 19).padding(.vertical, 16)
                            .allowsHitTesting(false)
                    }
                }
                .card(padding: 0)
            if let message {
                Text(message).font(.callout).foregroundStyle(Theme.warning).lineLimit(3)
                    .textSelection(.enabled).help(message)
            }
            actions
        }
        .padding(22)
        .frame(width: 620, height: 510)
        .onDisappear { stop() }
    }

    private var brief: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                TextField("Song title", text: $drafts[selected].title)
                    .textFieldStyle(.roundedBorder)
                Picker("Language", selection: $drafts[selected].language) {
                    ForEach(languages, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .fixedSize()
            }
            TextField("Story or mood (optional)", text: $drafts[selected].idea, axis: .vertical)
                .lineLimit(2...3).textFieldStyle(.roundedBorder)
            Picker("Structure", selection: $drafts[selected].structure) {
                ForEach(["Full song", "Short song", "Chorus"], id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    private var draftToolbar: some View {
        HStack(spacing: 10) {
            if writing != nil {
                ProgressView().controlSize(.small)
                Text(status).lineLimit(1).help(status)
                Spacer()
                Button("Stop") { stop() }
            } else {
                if drafts.count > 1 {
                    Button { select(selected - 1) } label: { Image(systemName: "chevron.left") }
                        .keyboardShortcut("[").disabled(selected == 0)
                        .accessibilityLabel("Previous draft").help("Previous draft (⌘[)")
                    Text("Draft \(selected + 1) of \(drafts.count)").font(.headline.monospacedDigit())
                    Button { select(selected + 1) } label: { Image(systemName: "chevron.right") }
                        .keyboardShortcut("]").disabled(selected == drafts.count - 1)
                        .accessibilityLabel("Next draft").help("Next draft (⌘])")
                } else {
                    Text("Draft").font(.headline)
                }
                Spacer()
                Button(draft.lyrics.isEmpty ? "Generate Lyrics" : "Write Again", systemImage: "sparkles") { write() }
                    .disabled(!canWrite)
                    .help(draft.title.trimmed.isEmpty ? "Give your song a title first" : "Generate another draft and keep the current one in this window")
            }
        }
        .frame(height: 24)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button("Cancel") { stop(); dismiss() }.keyboardShortcut(.cancelAction)
            Spacer()
            Group {
                if hasLyrics {
                    Button("Replace Lyrics…") { confirmingReplace = true }
                        .confirmationDialog("Replace the lyrics in this song?", isPresented: $confirmingReplace, titleVisibility: .visible) {
                            Button("Replace Lyrics", role: .destructive) { apply(append: false) }
                        } message: {
                            Text("The current lyrics will be removed. Choose Append Lyrics to keep them and add this draft at the end.")
                        }
                }
                Button(hasLyrics ? "Append Lyrics" : "Use Lyrics") { apply(append: hasLyrics) }
                Button(hasLyrics ? "Append & Choose Style" : "Use & Choose Style") {
                    apply(append: hasLyrics, chooseStyle: true)
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .help("Add this draft and choose a style (⇧⌘Return)")
            }
            .disabled(!editable || !hasDraft)
        }
    }

    private var message: String? {
        if !current { return "The song changed. Copy this draft and reopen the writer to use it." }
        if studio.locked { return "You can add this draft when the current job finishes." }
        if let failure { return failure }
        if !LyricWriter.isAvailable { return LyricWriter.unavailableReason }
        return nil
    }

    private func select(_ index: Int) {
        guard writing == nil, drafts.indices.contains(index) else { return }
        failure = nil
        selected = index
    }

    private func write() {
        guard canWrite else { return }
        failure = nil
        status = "Starting a new draft…"
        let input = draft
        writing = Task {
            defer { if !Task.isCancelled { writing = nil } }
            do {
                let words = try await LyricWriter.compose(
                    title: input.title.trimmed, idea: input.idea.trimmed, language: input.language,
                    style: original.style, structure: input.structure, progress: { text in
                        if !Task.isCancelled { status = text }
                    })
                guard !Task.isCancelled else { return }
                guard !LyricFit.unlabelled(words).isEmpty else {
                    failure = "No lyrics came back. Add a story idea and try again."
                    return
                }
                let result = Draft(title: input.title, language: input.language, idea: input.idea,
                                   structure: input.structure, lyrics: words)
                // Only the initial empty placeholder can be replaced. Regenerating
                // from the middle of the history preserves all later drafts too.
                if drafts.count == 1 && draft.lyrics.isEmpty {
                    drafts[0] = result
                } else {
                    drafts.append(result)
                    selected = drafts.count - 1
                }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private func stop() {
        writing?.cancel()
        writing = nil
    }

    private func apply(append: Bool, chooseStyle: Bool = false) {
        guard editable, hasDraft else { return }
        var song = studio.project
        if !draft.title.trimmed.isEmpty { song.title = draft.title.trimmed }
        song.language = draft.language
        if append {
            song.lyrics += (song.lyrics.hasSuffix("\n") ? "\n" : "\n\n") + draft.lyrics.trimmed
        } else {
            song.lyrics = draft.lyrics.trimmed
            song.lyrics_timed = ""
            song.lyrics_source = ""
        }
        song.lyrics_labels = ""
        do {
            try song.validate()
            studio.project = song
            dismiss()
            if chooseStyle { studio.navigate(to: .style) }
        } catch {
            failure = error.localizedDescription
        }
    }
}
