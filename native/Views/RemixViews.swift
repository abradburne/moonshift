import SwiftUI

/// New covers made by changing this song's music. Each one opens as a cover of its own.
struct RemixMenu: View {
    var studio: Studio
    @State private var stitching = false
    @State private var shifting = false
    @State private var rewriting: RewriteSheet.Kind?

    var body: some View {
        let score = studio.remixScore(of: studio.project)
        let minor = Score.isMinor(score)
        Menu {
            if !studio.project.isOriginal {
                if score.isEmpty {
                    Text("Remixing changes the song's score. Listen to the song first.")
                }
                Button(minor == true ? "Make It Major" : "Make It Minor", systemImage: "theatermasks") { Task { await studio.remix(.mood) } }
                    .disabled(score.isEmpty || minor == nil)
                Button("Make It a Waltz", systemImage: "metronome") { Task { await studio.remix(.waltz) } }
                    .disabled(score.isEmpty || Score.isInThree(score))
                Menu("Extended Remix", systemImage: "dial.high") {
                    ForEach(Studio.RemixFlavour.all) { flavour in
                        Button(flavour.name) { Task { await studio.extendedRemix(flavour) } }
                    }
                }
                .disabled(score.isEmpty)
                Divider()
                Button("Frankensong…", systemImage: "bolt.heart") { stitching = true }
                    .disabled(studio.heardCovers.isEmpty || studio.chordCovers.isEmpty || studio.projects.count < 2)
                Divider()
            }
            Button("Write a Parody…", systemImage: "face.smiling") { rewriting = .parody }
                .disabled(!studio.project.hasWords || !LyricWriter.isAvailable)
            Button("Translate for Singing…", systemImage: "character.bubble") { rewriting = .translation }
                .disabled(!studio.project.hasWords || !LyricWriter.isAvailable)
            if !LyricWriter.isAvailable { Text(LyricWriter.unavailableReason) }
            Divider()
            Button("Night Shift…", systemImage: "moon.zzz") { shifting = true }
                .disabled(!studio.canCreate)
        } label: {
            Label("Remix", systemImage: "wand.and.stars")
        }
        .help("Make a new cover that changes this song's music: its mood, its rhythm, or its chords")
        .sheet(isPresented: $stitching) { FrankensongSheet(studio: studio) }
        .sheet(isPresented: $shifting) { NightShiftSheet(studio: studio) }
        .sheet(isPresented: Binding(get: { rewriting != nil }, set: { if !$0 { rewriting = nil } })) {
            if let rewriting { RewriteSheet(studio: studio, kind: rewriting) }
        }
    }
}

/// One song's melody, another's chords, and any cover's words.
struct FrankensongSheet: View {
    var studio: Studio
    @Environment(\.dismiss) private var dismiss
    @State private var melody = ""
    @State private var chords = ""
    @State private var lyrics = ""

    private func cover(_ id: String) -> Project? { studio.projects.first { $0.id == id }.map(studio.live) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Frankensong").font(.title2.weight(.bold))
                Text("Stitch one song's melody to another's chords. Each section takes the chords of the same section in the other song (verse from verse, chorus from chorus), moved into the melody's key.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                row("Melody from", $melody, studio.heardCovers)
                row("Chords from", $chords, studio.chordCovers)
                row("Words from", $lyrics, studio.lyricCovers)
            }
            if !melody.isEmpty, melody == chords {
                Callout(text: "Choose a different song for the chords, or the melody keeps its own.", symbol: "info.circle", tint: .secondary)
            }
            Text("The new cover keeps the melody song's style and singer, and sings the words over its sections.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.quiet).keyboardShortcut(.cancelAction)
                Button("Stitch It Together") {
                    guard let tune = cover(melody), let harmony = cover(chords), let words = cover(lyrics) else { return }
                    dismiss()
                    Task { await studio.frankensong(melody: tune, chords: harmony, lyrics: words) }
                }
                .buttonStyle(.primary).keyboardShortcut(.defaultAction)
                .disabled(cover(melody) == nil || cover(chords) == nil || cover(lyrics) == nil || melody == chords)
            }
        }
        .padding(24)
        .frame(width: 480)
        .onAppear {
            let open = studio.project.id
            melody = studio.heardCovers.first { $0.id == open }?.id ?? studio.heardCovers.first?.id ?? ""
            chords = studio.chordCovers.first { $0.id != melody }?.id ?? ""
            lyrics = studio.lyricCovers.first { $0.id == melody }?.id ?? studio.lyricCovers.first?.id ?? ""
        }
    }

    private func row(_ title: String, _ selection: Binding<String>, _ covers: [Project]) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Picker(title, selection: selection) {
                ForEach(covers) { cover in
                    let song = cover.songLabel
                    Text(song.isEmpty || song == studio.name(of: cover) ? studio.name(of: cover) : "\(studio.name(of: cover)) · \(song)").tag(cover.id)
                }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity)
        }
    }
}

/// Passes a take round a game of telephone.
struct TelephoneSheet: View {
    var studio: Studio
    var job: Job
    var track: AudioTrack
    @Environment(\.dismiss) private var dismiss
    @AppStorage("TelephoneRounds") private var rounds = 5
    @AppStorage("TelephoneNewStyles") private var newStyles = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Play Telephone").font(.title2.weight(.bold))
                Text("Moonshift listens to this take and covers what it hears, then listens to that cover, round after round. Every mishearing is passed on, so the song drifts a little further each time.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                Stepper("\(rounds) rounds", value: $rounds, in: 2...10)
                Toggle("A different style every round", isOn: $newStyles)
            }
            .card(padding: 14)
            Text(timing).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.quiet).keyboardShortcut(.cancelAction)
                Button("Start") {
                    dismiss()
                    Task { await studio.playTelephone(from: track, of: job, rounds: rounds, newStyles: newStyles) }
                }
                .buttonStyle(.primary).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
    }

    private var timing: String {
        let each = "Each round is a new take of a cover called “\(studio.title(of: job)) · Telephone”."
        guard let last = studio.lastTakeSeconds else { return each }
        let minutes = max(1, Int((last * Double(rounds) / 60).rounded()))
        return each + " At the pace of your last take, the game takes about \(minutes) min."
    }
}

/// Queues a take of the open cover in each chosen style, to be made while you are away.
struct NightShiftSheet: View {
    var studio: Studio
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<String> = []
    @State var chorus = false
    @AppStorage("NightShiftCount") private var count = 8

    private var chosenPresets: [CoverPreset] { studio.presets.presets.filter { chosen.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Night Shift").font(.title2.weight(.bold))
                Picker("Audition", selection: $chorus) {
                    Text("Whole song").tag(false)
                    Text("Chorus only").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                Text(chorus ? "Hear the first sung chorus in each style. Choose Make Full Song on a favorite to perform the complete arrangement." : "Queue one take per style, then play them together from the Takes list.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Stepper("\(count) styles", value: $count, in: 2...24).fixedSize()
                Button("Pick at Random") { pickRandom() }.buttonStyle(.quiet)
                Spacer()
                Button("Clear") { chosen = [] }.buttonStyle(.quiet).disabled(chosen.isEmpty)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(CoverPreset.families) { family in group(family.title, studio.presets.presets(in: family)) }
                    if !studio.presets.custom.isEmpty { group("Your presets", studio.presets.custom) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .frame(height: 320)
            .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.quiet).keyboardShortcut(.cancelAction)
                Button(chosen.isEmpty ? "Start" : "Start \(chosen.count) Takes") {
                    let styles = chosenPresets
                    dismiss()
                    Task { await studio.nightShift(styles, chorus: chorus) }
                }
                .buttonStyle(.primary).keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty || !(chorus ? studio.canAudition : studio.canCreate))
            }
        }
        .padding(24)
        .frame(width: 580)
        .onAppear { if chosen.isEmpty { pickRandom() } }
    }

    private func pickRandom() { chosen = Set(studio.presets.presets.shuffled().prefix(count).map(\.id)) }

    private func group(_ title: String, _ presets: [CoverPreset]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(presets) { preset in
                    Toggle(preset.name, isOn: Binding(get: { chosen.contains(preset.id) }, set: { on in
                        if on { chosen.insert(preset.id) } else { chosen.remove(preset.id) }
                    }))
                    .toggleStyle(.checkbox)
                }
            }
        }
    }

    private var note: String {
        guard (chorus ? studio.canAudition : studio.canCreate) else { return "Finish the song setup and wait for any current render to complete." }
        if chorus && studio.project.isOriginal { return "Each style composes a new setting for the first [Chorus], [Hook] or [Refrain]." }
        if chorus { return "Uses the score’s chorus, hook or refrain and its lyrics. YuE2 previews use Draft. The full performance may vary." }
        guard let last = studio.lastTakeSeconds, !chosen.isEmpty else { return "Each take uses the selected length and quality with its preset singer." }
        let minutes = Int((last * Double(chosen.count) / 60).rounded())
        let time = minutes >= 90 ? String(format: "%.1f hours", Double(minutes) / 60) : "\(max(1, minutes)) min"
        return "At the pace of your last take, \(chosen.count) takes need about \(time)."
    }
}

/// New words for the open cover, written to fit its melody: a parody, or a translation to sing.
struct RewriteSheet: View {
    enum Kind { case parody, translation }

    var studio: Studio
    var kind: Kind
    @Environment(\.dismiss) private var dismiss
    @State private var subject = ""
    @AppStorage("TranslationLanguage") private var language = "Spanish"
    @State private var progress: LyricWriter.Progress?
    @State private var result: LyricWriter.Result?
    @State private var failure: String?
    @State private var writing: Task<Void, Never>?

    private var goal: LyricWriter.Goal { kind == .parody ? .parody(subject.trimmed) : .translation(language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(kind == .parody ? "Write a Parody" : "Translate for Singing").font(.title2.weight(.bold))
                Text(kind == .parody
                     ? "New words about anything you like, line for line, each with as many syllables as the one it replaces, so they fit the melody."
                     : "The words in another language, each line with as many syllables as the original, so they can be sung to the same melody.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let result {
                review(result)
            } else {
                form
            }
            HStack {
                Text("Written on this Mac by Apple's language model.").font(.caption).foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel") { writing?.cancel(); dismiss() }.buttonStyle(.quiet).keyboardShortcut(.cancelAction)
                if let result {
                    Button("Write Again") { self.result = nil; write() }.buttonStyle(.quiet)
                    Button(studio.project.isOriginal ? "Make Original" : "Make the Cover") {
                        let lyrics = result.lyrics, goal = goal
                        dismiss()
                        Task { await studio.rewritten(lyrics, goal: goal) }
                    }
                    .buttonStyle(.primary).keyboardShortcut(.defaultAction)
                } else {
                    Button("Write") { write() }
                        .buttonStyle(.primary).keyboardShortcut(.defaultAction)
                        .disabled(writing != nil || (kind == .parody && subject.trimmed.isEmpty))
                }
            }
        }
        .padding(24)
        .frame(width: 620)
        .onDisappear { writing?.cancel() }
    }

    @ViewBuilder private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            if kind == .parody {
                TextField("What should it be about?", text: $subject, prompt: Text("My cat's war on the vacuum cleaner"))
                    .textFieldStyle(.plain).font(.title3)
                    .disabled(writing != nil)
            } else {
                Picker("Language", selection: $language) {
                    ForEach(LyricWriter.languages, id: \.self) { Text("\(Studio.nativeName(of: $0)) · \($0)").tag($0) }
                }
                .disabled(writing != nil)
            }
        }
        .card(padding: 14)
        if let progress {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(progress.done), total: Double(max(1, progress.total))).tint(Theme.accent)
                Text("Writing line \(min(progress.done + 1, progress.total)) of \(progress.total)…").font(.caption).foregroundStyle(.secondary)
            }
        }
        if let failure { Callout(text: failure) }
    }

    private func review(_ result: LyricWriter.Result) -> some View {
        let before = LyricWriter.blocks(of: studio.project.lyrics).blocks.flatMap(\.lines)
        let after = LyricWriter.blocks(of: result.lyrics).blocks.flatMap(\.lines)
        return VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    ForEach(Array(zip(before, after).enumerated()), id: \.offset) { _, pair in
                        let (old, new) = pair
                        let (was, now) = (LyricFit.syllables(old), LyricFit.syllables(new))
                        GridRow {
                            Text(old).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                            Text(new).frame(maxWidth: .infinity, alignment: .leading)
                            Text("\(now)/\(was)").font(.caption.monospacedDigit())
                                .foregroundStyle(abs(now - was) > 1 ? Theme.warning : Color.secondary)
                        }
                    }
                }
                .padding(12)
            }
            .frame(height: 320)
            .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if result.loose > 0 || result.kept > 0 {
                Callout(text: [result.loose > 0 ? "\(result.loose) lines are more than a syllable off; the singer will stretch or squeeze them." : nil,
                               result.kept > 0 ? "\(result.kept) sections could not be rewritten and keep their words." : nil]
                    .compactMap { $0 }.joined(separator: " "), symbol: "info.circle", tint: .secondary)
            }
            Text("You can still edit the words in the new project’s Song step.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func write() {
        failure = nil
        progress = LyricWriter.Progress(done: 0, total: 1)
        let lyrics = studio.project.lyrics, title = studio.name(of: studio.project), goal = goal
        writing = Task {
            do {
                let written = try await LyricWriter.rewrite(lyrics, title: title, goal: goal) { progress = $0 }
                result = written
            } catch is CancellationError {
            } catch {
                failure = error.localizedDescription
            }
            progress = nil
            writing = nil
        }
    }
}

/// Exports a take as a lyric video, its words timed to the singing.
struct LyricVideoSheet: View {
    var studio: Studio
    var job: Job
    var track: AudioTrack
    @Environment(\.dismiss) private var dismiss
    @AppStorage("LyricVideoFormat") private var format = LyricVideo.Format.landscape.rawValue
    @State private var progress: Studio.VideoProgress?
    @State private var finished: URL?
    @State private var failure: String?
    @State private var making: Task<Void, Never>?
    @State private var cancelled = Flag()

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var raised = false
        var isRaised: Bool { lock.withLock { raised } }
        func raise() { lock.withLock { raised = true } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Lyric Video").font(.title2.weight(.bold))
                Text(VocalListener.isAvailable
                     ? "The words appear as they are sung. Moonshift separates the vocals and listens to them on this Mac to time each line."
                     : "The words appear as the score has them sung. Their timing can drift from the singing; macOS 26 times them to the vocals themselves.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Picker("Shape", selection: $format) {
                ForEach(LyricVideo.Format.allCases) { Text($0.name).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .disabled(making != nil)
            if let progress {
                VStack(alignment: .leading, spacing: 6) {
                    if let fraction = progress.fraction { ProgressView(value: fraction).tint(Theme.accent) } else { ProgressView().progressViewStyle(.linear).tint(Theme.accent) }
                    Text(progress.stage + "…").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let finished {
                Callout(text: "Saved \(finished.lastPathComponent).", symbol: "checkmark.circle.fill", tint: Theme.accent)
            }
            if let failure { Callout(text: failure) }
            HStack {
                Spacer()
                if let finished {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([finished]) }.buttonStyle(.quiet)
                    Button("Done") { dismiss() }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { cancelled.raise(); making?.cancel(); dismiss() }.buttonStyle(.quiet).keyboardShortcut(.cancelAction)
                    Button("Export…") { export() }.buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(making != nil)
                }
            }
        }
        .padding(24)
        .frame(width: 480)
        .onDisappear { cancelled.raise() }
    }

    private func export() {
        let panel = NSSavePanel()
        let name = studio.title(of: job).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = "\(name) - Lyric Video.mp4"
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.directoryURL = UserDefaults.standard.url(forKey: "VideoFolder") ?? FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let target = panel.url else { return }
        UserDefaults.standard.set(target.deletingLastPathComponent(), forKey: "VideoFolder")
        failure = nil
        let flag = cancelled, shape = LyricVideo.Format(rawValue: format) ?? .landscape
        making = Task {
            do {
                try await studio.lyricVideo(of: track, in: job, format: shape, to: target, isCancelled: { flag.isRaised }) { progress = $0 }
                finished = target
            } catch is CancellationError {
            } catch {
                failure = error.localizedDescription
            }
            progress = nil
            making = nil
        }
    }
}
