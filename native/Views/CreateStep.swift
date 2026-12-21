import SwiftUI

/// Step three: make the cover, watch it happen, and keep the takes.
struct CreateStep: View {
    @Bindable var studio: Studio
    @State private var installing = false
    @State private var art = false
    @State private var ranked = true

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            identity
            if let job = studio.activeJob {
                JobProgressCard(studio: studio, job: job)
            } else if studio.locked {
                HStack(spacing: 12) { ProgressView().controlSize(.small); Text("Getting ready…") }.frame(maxWidth: .infinity, alignment: .leading).card()
            } else if let job = studio.setback {
                SetbackCard(studio: studio, job: job)
            }
            if studio.isReady, studio.health != nil, !studio.modelsReady { missingModels }
            if let estimate = studio.estimate, !estimate.allowed || estimate.memoryWarning != nil,
               studio.modelsReady, !studio.locked,
               (studio.project.isOriginal || studio.project.hasSong) && studio.project.hasWords && studio.project.hasStyle {
                HStack {
                    Callout(text: estimate.memoryWarning ?? estimate.reason)
                    Spacer()
                    if estimate.waitingForMemory == true {
                        Button("Recheck") { Task { await studio.refreshEstimate() } }.buttonStyle(.quiet)
                    }
                }
            }
            settings.disabled(studio.locked)
            MelodyShelf(studio: studio)
            takes
            if !studio.project.isOriginal { ScoreSection(studio: studio) }
            if let fit = studio.lyricFit { LyricFitSection(studio: studio, fit: fit) }
        }
        .task { await studio.refreshEstimate() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await studio.refreshEstimate() }
        }
        .sheet(isPresented: $art) { LocalArtwork(studio: studio) }
        .sheet(isPresented: $installing) { SetupSheet(studio: studio, quality: studio.project.quality) }
    }

    // MARK: Summary and options

    private var identity: some View {
        HStack(spacing: 16) {
            ArtworkWell(studio: studio, size: 68).disabled(studio.locked)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField("Project name", text: $studio.project.title)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                        .textFieldStyle(.plain).disabled(studio.locked)
                    Button("Cover Art…", systemImage: "photo") { art = true }
                        .buttonStyle(.quiet).disabled(studio.locked)
                }
                HStack(spacing: 12) {
                    Button { studio.navigate(to: .song) } label: {
                        if studio.project.isOriginal {
                            Label("Original · Edit lyrics", systemImage: "pencil.line")
                        } else {
                            Label(studio.project.songLabel.isEmpty ? "Add song" : studio.project.songLabel, systemImage: "waveform")
                        }
                    }.foregroundStyle(Theme.cool).help("Edit song and lyrics")
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                    Button { studio.navigate(to: .style) } label: {
                        Label(studio.project.cover_preset.isEmpty ? "Custom style" : studio.project.cover_preset,
                              systemImage: "music.mic")
                    }.foregroundStyle(Theme.accent).help("Edit style and singer")
                }
                .buttonStyle(.plain).font(.callout.weight(.medium)).lineLimit(1)
            }
        }
        .padding(.top, 6)
    }

    /// Keep all applicable controls in place when a render starts or finishes.
    private var settings: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
            GridRow {
                Text("Model").foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Picker("Model", selection: Binding(get: { studio.project.quality }, set: { studio.project.engine = $0.rawValue })) {
                        Text("YuE2 · 4-bit").tag(Quality.standard)
                        Text("YuE2 · 8-bit").tag(Quality.high)
                        Text("YuE2 RS · 4.6B").tag(Quality.rs)
                        Text("ACE Flash").tag(Quality.flash)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .help(studio.project.quality.detail)
                    if studio.modelsReady, let estimate = studio.estimate {
                        Text(String(format: "Est. peak %.1f GiB", estimate.peak_high_gib))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            GridRow {
                Text("Length").foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Picker("Length", selection: $studio.project.max_tokens) {
                        ForEach(CoverLength.allCases) { Text($0.name).tag($0.rawValue) }
                        if CoverLength(rawValue: studio.project.max_tokens) == nil { Text("Custom").tag(studio.project.max_tokens) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Text(durationLabel).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(lengthNote)
            }
            if studio.project.quality != .flash {
                GridRow {
                    Text("Render").foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Picker("Render", selection: $studio.project.ode_steps) {
                            Text("Draft · 8 steps").tag(8)
                            Text("Full · 32 steps").tag(32)
                            if ![8, 32].contains(studio.project.ode_steps) {
                                Text("\(studio.project.ode_steps) steps").tag(studio.project.ode_steps)
                            }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        Text(studio.project.isDraftRender ? "Faster preview" : "More detail")
                            .font(.caption).foregroundStyle(.secondary)
                    }.help("Finish a draft at 32 steps using the same arrangement.")
                }
                GridRow {
                    Text("Guidance").foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Picker("Guidance", selection: $studio.project.cfg_scale) {
                            ForEach(Guidance.allCases) { Text($0.name).tag($0.rawValue) }
                            if Guidance(rawValue: studio.project.cfg_scale) == nil { Text("Custom").tag(studio.project.cfg_scale) }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        Text(studio.project.cfg_scale == 1 ? "Faster composition" : "Closer to lyrics and style · slower")
                            .font(.caption).foregroundStyle(.secondary)
                    }.help("Guidance helps the singer follow the lyrics and style. Writing takes about twice as long.")
                }
            }
            if !studio.project.isOriginal {
                GridRow {
                    Text("Tempo").foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Slider(value: $studio.project.tempo, in: 0.7...1.3, step: 0.05)
                            .frame(minWidth: 110, idealWidth: 200, maxWidth: 220)
                            .accessibilityLabel("Tempo").accessibilityValue(tempoNote)
                        Text(tempoNote).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        if studio.project.tempo != 1 {
                            Button("Reset") { studio.project.tempo = 1 }.buttonStyle(.link).controlSize(.small)
                        }
                    }
                }
            }
            GridRow {
                Text("After render").foregroundStyle(.secondary)
                AutoEnhanceSettings(studio: studio)
            }
            if let pinned = studio.pinnedSeed {
                GridRow {
                    Text("Seed").foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Label("\(pinned.seed) from \(pinned.take)", systemImage: "dice").lineLimit(1)
                        Button("Use New Seeds") { studio.pinnedSeed = nil }.buttonStyle(.link).controlSize(.small)
                    }.help(seedNote)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 16)
    }

    private var durationLabel: String {
        let p = studio.project
        let seconds = min(p.quality == .flash ? 600 : 640, Double(p.max_tokens) / 25)
        if p.isOriginal && p.quality == .flash { return "Target " + clockText(seconds) }
        let duration = studio.songDuration / p.tempo
        if !p.isOriginal && duration > seconds {
            return "Limit " + clockText(seconds) + " · song " + clockText(duration)
        }
        return "Up to " + clockText(seconds)
    }

    private var tempoNote: String {
        // An edited score, such as a waltz, has a tempo of its own.
        let edited = studio.project.hasEditedScore
        let marked = edited ? studio.project.abc.firstMatch(of: #/(?m)^Q:\s*(?:\d+/\d+\s*=\s*)?(\d+)/#).flatMap { Double($0.1) } : nil
        guard let bpm = marked ?? studio.originalTempo(of: studio.project.cover_source) else { return studio.project.tempoLabel }
        let new = Int((bpm * studio.project.tempo).rounded())
        let base = marked != nil ? "Score tempo" : "Original tempo"
        return studio.project.tempo == 1 ? "\(base) · \(Int(bpm)) BPM" : "\(studio.project.tempoLabel) · \(Int(bpm)) → \(new) BPM"
    }

    private var lengthNote: String {
        if studio.project.quality == .flash {
            if studio.project.isOriginal { return "Target duration · " + clockText(min(600, Double(studio.project.max_tokens) / 25)) }
            return "Targets the score length up to " + clockText(min(600, Double(studio.project.max_tokens) / 25)) + ". Flash takes cannot be extended."
        }
        let limit = "Stops by " + clockText(Double(studio.project.max_tokens) / 25) + "; a shorter song ends sooner."
        // A slower cover of the same song runs longer.
        let duration = studio.songDuration / studio.project.tempo
        guard duration > 0, let fit = CoverLength.fitting(duration) else { return limit }
        let song = studio.project.tempo == 1 ? "Your song is \(clockText(duration))." : "At this tempo your song runs about \(clockText(duration))."
        return fit.seconds > Double(studio.project.max_tokens) / 25 ? "\(song) \(fit.name) has room for all of it." : "\(song) \(limit)"
    }

    private var seedNote: String {
        if studio.project.quality == .flash { return "Changing the score, length or prompt can change the performance." }
        let length = studio.project.cfg_scale == 1
            ? "Choose another length to hear the same performance stop sooner or carry on: a Sketch grows into the Full track."
            : "With guidance on, a different length changes the performance too."
        return length + " Changing quality, guidance, style, lyrics, score or tempo gives a new performance."
    }

    private var missingModels: some View {
        HStack(spacing: 14) {
            Image(systemName: "arrow.down.circle.fill").font(.title).foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(studio.project.isOriginal || studio.health?.transcriptionReady == true ? "\(studio.project.quality.name) needs its model" : "The local models are not installed yet").fontWeight(.medium)
                Text("They are downloaded once and run entirely on your Mac.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Install…") { installing = true }.buttonStyle(.primary)
        }
        .card(padding: 16)
    }

    // MARK: Takes

    @ViewBuilder private var takes: some View {
        if !studio.takes.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Takes · \(studio.takeEntries.count)") {
                    AuditionControls(studio: studio, reviewing: true)
                }
                if studio.newTracks.count > 1 || studio.takeEntries.contains(where: { $0.track.rating != nil }) {
                    HStack(spacing: 10) {
                        if studio.takeEntries.contains(where: { $0.track.rating != nil }) {
                            Picker("Sort", selection: $ranked) {
                                Text("Top rated").tag(true)
                                Text("Recent").tag(false)
                            }.labelsHidden().fixedSize().controlSize(.small)
                        }
                        let fresh = studio.newTracks
                        if fresh.count > 1 {
                            Button { studio.playAll(fresh) } label: { Label("Play \(fresh.count) New Takes", systemImage: "play.square.stack") }
                                .buttonStyle(.quiet).controlSize(.small)
                                .help("Play the takes you have not heard yet, one after another")
                        }
                    }
                }
                let entries = studio.takeEntries
                ForEach(ranked ? entries.sorted { ($0.track.rating?.score ?? -1) > ($1.track.rating?.score ?? -1) } : entries) { entry in
                    TakeCard(studio: studio, job: entry.job, track: entry.track)
                }
            }
        }
        if let transcription = studio.transcription(of: studio.project.cover_source), let preview = transcription.tracks.first {
            MelodyPreview(studio: studio, job: transcription, track: preview)
        }
    }
}

// MARK: Progress

/// The three movements of making a cover, and where this one is.
private struct JobProgressCard: View {
    var studio: Studio
    var job: Job

    private var phases: [(id: String, title: String)] {
        if job.request.edit != nil { return [("load", "Load"), ("edit", "Edit"), ("finish", "Save")] }
        return [("listen", "Listen"), ("compose", "Compose"), ("render", "Render")]
    }
    /// Index of the phase in progress. Saving audio belongs to rendering.
    private var current: Int {
        if job.request.edit != nil { return job.phase == "finish" ? 2 : job.phase == "edit" ? 1 : 0 }
        if job.isTranscription { return 0 }
        return job.phase == "render" || job.phase == "finish" ? 2 : 1
    }
    private var waiting: Bool { job.status == "queued" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                ForEach(Array(phases.enumerated().dropFirst(job.request.project.isOriginal && job.request.edit == nil ? 1 : 0)), id: \.offset) { index, phase in
                    PhasePill(title: phase.title, state: waiting ? .pending : index < current ? .done : index == current ? .active : .pending)
                    if index < phases.count - 1 { Rectangle().fill(Theme.stroke).frame(height: 1).frame(maxWidth: 28) }
                }
                Spacer()
                if let started = job.started { ElapsedText(since: started).font(.callout).foregroundStyle(.secondary) }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(headline).font(.headline)
                if let progress = job.progress, !waiting {
                    ProgressView(value: min(1, max(0, progress))).tint(Theme.accent)
                } else {
                    ProgressView().progressViewStyle(.linear).tint(Theme.accent)
                }
                HStack {
                    Text([detail, remaining].compactMap { $0 }.joined(separator: " ")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { Task { await studio.cancel(job) } }.buttonStyle(.quiet).controlSize(.small)
                }
            }
        }
        .card(padding: 20)
        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.accent.opacity(0.35)))
    }

    private var headline: String {
        if waiting { return job.stage == "Queued" ? "Waiting for its turn" : job.stage }
        return job.stage.isEmpty ? "Working" : job.stage
    }

    /// Time left in this step, from how fast it has gone so far; before that is known, how long the last take took.
    private var remaining: String? {
        guard !waiting else { return nil }
        if let progress = job.progress, progress >= 0.05, progress < 1, let since = job.phaseStarted {
            let left = Date().timeIntervalSince(since) * (1 - progress) / progress
            // Writing is measured against the length limit, and a song usually ends before it.
            let bound = job.phase == "compose" ? "At most" : "About"
            return left < 60 ? "Under a minute left in this step." : "\(bound) \(Int((left / 60).rounded(.up))) min left in this step."
        }
        guard job.request.edit == nil, !job.isTranscription, let last = studio.lastTakeSeconds else { return nil }
        return "The last take took about \(max(1, Int((last / 60).rounded()))) min."
    }

    private var detail: String {
        if waiting || job.request.edit != nil { return job.estimate?.engine_label ?? "Queued" }
        if current == 1 && job.request.project.isOriginal && job.tokens == 0 { return "Composing music for your lyrics." }
        return switch current {
        case 0: "Finding the melody and chords in your song. This happens once per recording."
        case 1: job.tokens > 0 ? "About \(clockText(Double(job.tokens) / 25)) of music written so far." : "Writing a new arrangement around the melody."
        default: "Turning the arrangement into sound. This is the longest part."
        }
    }
}

private struct PhasePill: View {
    enum State { case pending, active, done }
    var title: String
    var state: State

    var body: some View {
        HStack(spacing: 6) {
            switch state {
            case .done: Image(systemName: "checkmark").font(.caption2.weight(.bold))
            case .active: Circle().fill(Theme.accent).frame(width: 7, height: 7)
            case .pending: Circle().strokeBorder(.tertiary).frame(width: 7, height: 7)
            }
            Text(title).font(.callout.weight(state == .active ? .semibold : .regular))
        }
        .foregroundStyle(state == .pending ? AnyShapeStyle(.tertiary) : state == .active ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
        .padding(.horizontal, 11).padding(.vertical, 5)
        .background(state == .active ? Theme.accent.opacity(0.13) : Theme.surface, in: Capsule())
    }
}

/// The last attempt stopped before finishing. Says why, and what can be done.
private struct SetbackCard: View {
    var studio: Studio
    var job: Job

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Callout(text: !job.error.isEmpty ? job.error : job.status == "cancelled" ? "The last attempt was cancelled." : "The last attempt did not finish.")
            if job.resumable {
                HStack {
                    Text("The song it wrote was saved, so only the audio needs rendering.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Menu("Resume Rendering") {
                        Button("Resume") { Task { await studio.resume(job, inSections: false) } }
                        Button("Resume in Sections (steadier on long songs)") { Task { await studio.resume(job, inSections: true) } }
                    }
                    .fixedSize()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 16)
    }
}

// MARK: Takes

private struct TakeCard: View {
    var studio: Studio
    var job: Job
    var track: AudioTrack
    @State private var confirmingDelete = false
    @State private var telephone = false
    @State private var video = false
    @State private var repairing = false
    @State private var viewingScore = false

    private var isCurrent: Bool { studio.player.source == track.audio }
    private var snapshot: Project { job.request.project }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Button { studio.toggle(track, title: snapshot.title) } label: {
                    Image(systemName: isCurrent && studio.player.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 16)).foregroundStyle(Theme.onAccent)
                        .frame(width: 44, height: 44).background(Theme.accent.gradient, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isCurrent && studio.player.playing ? "Pause" : "Play")

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(job.request.edit?.title ?? (snapshot.cover_preset.isEmpty ? "Custom style" : snapshot.cover_preset)).font(.headline).lineLimit(1)
                        if track.preferred == true {
                            Image(systemName: "star.fill").foregroundStyle(Theme.accent).help("Your blind pick")
                        }
                        if studio.unheard.contains(track.id) {
                            Text("New").font(.caption2.weight(.bold)).foregroundStyle(Theme.onAccent)
                                .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.accent, in: Capsule())
                        }
                    }
                    if let warning = job.enhancementWarning {
                        Text(warning).font(.caption).foregroundStyle(Theme.warning)
                    }
                    Text(facts).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(facts)
                }
                Spacer(minLength: 8)
                if track.duration > 0.5 {
                    Button("Edit Take…") { repairing = true }.disabled(studio.locked).controlSize(.small)
                }
                if job.request.fullSong != nil {
                    Button("Make Full Song") { Task { await studio.renderFullSong(job) } }
                        .disabled(studio.locked).controlSize(.small)
                } else if snapshot.isDraftRender {
                    Button("Finish Draft") {
                        Task { await studio.rerender(track, of: job, at: snapshot.quality, finishDraft: true) }
                    }
                    .disabled(studio.locked || studio.health?.ready(snapshot.quality) != true)
                    .controlSize(.small).help("Render this arrangement at 32 steps")
                }
                Menu {
                    Button("Export WAV…", systemImage: "square.and.arrow.up") { studio.export(track, of: job, lossless: false) }
                    if track.flac != nil { Button("Export FLAC…", systemImage: "square.and.arrow.up") { studio.export(track, of: job, lossless: true) } }
                    if !track.abc.isEmpty {
                        Button("View Piano Roll…", systemImage: "pianokeys") { viewingScore = true }
                    }
                    Button("Show in Finder", systemImage: "folder") { studio.reveal(track) }
                    Divider()
                    Button("Use This Style Again", systemImage: "arrow.uturn.backward") { studio.reuseSettings(of: job) }.disabled(studio.locked)
                    if job.request.fullSong == nil {
                        Button("Reuse Seed and Settings", systemImage: "dice") { studio.reuseSeed(of: track, in: job) }.disabled(studio.locked)
                    }
                    if job.request.fullSong != nil {
                        Button("Make Full Song", systemImage: "music.note.list") { Task { await studio.renderFullSong(job) } }
                            .disabled(studio.locked)
                    }
                    if job.request.fullSong == nil && track.truncated && snapshot.quality != .flash {
                        Menu("Extend", systemImage: "arrow.right.to.line") {
                            ForEach(CoverLength.allCases.filter { $0.rawValue > snapshot.max_tokens }) { length in
                                Button("\(length.name), \(length.limit)") { Task { await studio.extend(track, of: job, to: length) } }
                            }
                        }
                        .disabled(studio.locked || snapshot.max_tokens >= CoverLength.extended.rawValue)
                    }
                    if job.request.fullSong == nil && snapshot.isDraftRender {
                        Button("Finish Draft at 32 Steps", systemImage: "waveform.badge.plus") {
                            Task { await studio.rerender(track, of: job, at: snapshot.quality, finishDraft: true) }
                        }
                        .disabled(studio.locked || studio.health?.ready(snapshot.quality) != true)
                    }
                    if job.request.fullSong == nil && snapshot.quality == .standard {
                        Button("Render Again in 8-bit", systemImage: "waveform.badge.plus") { Task { await studio.rerender(track, of: job, at: .high) } }
                            .disabled(studio.locked || studio.health?.ready(.high) != true)
                    }
                    Button("Make Instrumental", systemImage: "music.mic") { Task { await studio.separate(track, of: job) } }
                        .disabled(studio.separation(of: track, in: job) != nil || studio.health?.transcriptionReady != true)
                    Button("Make Lyric Video…", systemImage: "play.rectangle") { video = true }
                        .disabled(!snapshot.hasWords || studio.health?.transcriptionReady != true)
                    Button("Play Telephone…", systemImage: "phone.arrow.right") { telephone = true }
                        .disabled(studio.health?.transcriptionReady != true)
                    Divider()
                    Button("Delete Take…", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Export, reuse or delete this take")
            }
            WaveformView(samples: track.waveform, progress: isCurrent && studio.player.duration > 0 ? studio.player.position / studio.player.duration : nil,
                         onSeek: { fraction in
                             if studio.player.source != track.audio { studio.toggle(track, title: snapshot.title) }
                             if studio.player.source == track.audio { studio.player.seek(fraction * studio.player.duration) }
                         })
                .frame(height: 44)
            if let rating = track.rating, let score = rating.score {
                HStack(spacing: 14) {
                    Text("\(score)/100").bold().foregroundStyle(Theme.accent)
                    Text("Melody " + (rating.melody.map { "\($0)%" } ?? "—"))
                    Text("Words " + (rating.lyrics.map { "\($0)%" } ?? "—"))
                    Text("Vocal presence " + (rating.presence.map { "\($0)%" } ?? "—"))
                }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if track.truncated && job.request.fullSong == nil {
                Callout(text: "This take reached its length limit. Choose a longer length to hear the whole song.", symbol: "scissors")
            }
            if let split = studio.separation(of: track, in: job) { StemsRow(studio: studio, split: split, title: snapshot.title) }
        }
        .card(padding: 16)
        .overlay {
            if isCurrent {
                RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.accent.opacity(0.65))
                    .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $telephone) { TelephoneSheet(studio: studio, job: job, track: track) }
        .sheet(isPresented: $viewingScore) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Score · " + snapshot.title).font(.headline).lineLimit(1)
                    Spacer()
                    Button("Done") { viewingScore = false }.keyboardShortcut(.cancelAction)
                }
                ScoreRoll(studio: studio, abc: track.abc, track: track)
            }.padding(22).frame(width: 740)
        }
        .sheet(isPresented: $repairing) { RepairSheet(studio: studio, job: job, track: track) }
        .sheet(isPresented: $video) { LyricVideoSheet(studio: studio, job: job, track: track) }
        .confirmationDialog("Delete this take?", isPresented: $confirmingDelete) {
            Button("Delete Take", role: .destructive) { Task { await studio.delete(job) } }
        } message: {
            Text("Its audio will be removed. This cannot be undone.")
        }
    }

    private var facts: String {
        var parts = [clockText(track.duration), snapshot.quality.label, snapshot.isOriginal ? "Original" : snapshot.keepsHarmony ? "Melody and harmony" : "Melody"]
        if job.request.fullSong != nil { parts.insert("Chorus", at: 0) }
        if job.request.patch != nil { parts.insert("Repaired", at: 0) }
        if let edit = job.request.edit {
            parts[1] = edit.action == .mix ? "Mix" : (edit.model == "xl" ? "ACE-Step XL Base" : "ACE-Step Base")
        }
        if snapshot.isDraftRender { parts.append("Draft") }
        if snapshot.tempo != 1 { parts.append(snapshot.tempoLabel) }
        if let voice = Voice.named(snapshot.voice) { parts.append(voice.name) }
        if !job.request.resume_from.isEmpty { parts.append(job.request.continuing ? "Extended" : "Rendered again") }
        if let created = job.created { parts.append(created.friendly) }
        parts.append("Seed \(track.seed)")
        return parts.joined(separator: " · ")
    }
}

/// A take's instrumental and a cappella, or the separation making them.
private struct StemsRow: View {
    var studio: Studio
    var split: Job
    var title: String

    var body: some View {
        HStack(spacing: 10) {
            if split.active {
                ProgressView().controlSize(.small)
                Text(split.status == "queued" ? "Waiting to separate" : split.stage.isEmpty ? "Separating" : split.stage)
                    .font(.caption).foregroundStyle(.secondary)
                if let progress = split.progress, split.status == "running" {
                    ProgressView(value: min(1, max(0, progress))).tint(Theme.accent).frame(maxWidth: 160)
                }
                Spacer()
                Button("Cancel") { Task { await studio.cancel(split) } }.buttonStyle(.quiet).controlSize(.small)
            } else {
                ForEach(split.tracks) { stem in
                    let current = studio.player.source == stem.audio && studio.player.playing
                    Button { studio.toggle(stem, title: "\(title) · \(stem.name)") } label: {
                        Label(stem.name, systemImage: current ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(.quiet).controlSize(.small)
                    .contextMenu {
                        Button("Export WAV…") { studio.export(stem, of: split, lossless: false) }
                        if stem.flac != nil { Button("Export FLAC…") { studio.export(stem, of: split, lossless: true) } }
                        Button("Show in Finder") { studio.reveal(stem) }
                    }
                }
                Spacer()
                Menu {
                    ForEach(split.tracks) { stem in
                        Button("Export \(stem.name) WAV…") { studio.export(stem, of: split, lossless: false) }
                        if stem.flac != nil { Button("Export \(stem.name) FLAC…") { studio.export(stem, of: split, lossless: true) } }
                    }
                    Divider()
                    Button("Delete Instrumental and A Cappella", role: .destructive) { Task { await studio.delete(split) } }
                } label: { Image(systemName: "square.and.arrow.up") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Export the instrumental or the a cappella")
            }
        }
        .padding(.top, 2)
    }
}

/// A plain rendering of the melody Moonshift heard, for checking the transcription.
private struct MelodyPreview: View {
    var studio: Studio
    var job: Job
    var track: AudioTrack

    var body: some View {
        let playing = studio.player.source == track.audio && studio.player.playing
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button { studio.toggle(track, title: "Melody heard in the original") } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 30, height: 30).background(Theme.surfaceRaised, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(playing ? "Pause" : "Play the melody")
                VStack(alignment: .leading, spacing: 1) {
                    Text(job.result.reusedScore == true ? "Melody reused from an identical recording" : "Melody heard in the original").fontWeight(.medium)
                    Text("A simple note preview. If it sounds wrong, try a cleaner recording.").font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(job.result.warnings ?? [], id: \.self) { Callout(text: $0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
    }
}

/// How the lyrics sit on the score: the sections they follow, and where the
/// words and the melody disagree, which is where a take tends to skip lines.
private struct LyricFitSection: View {
    @Bindable var studio: Studio
    var fit: LyricFit

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Lyrics and score").font(.headline)
                    Text(summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if !fit.labelled {
                    Button("Label Sections") { studio.labelSections() }.buttonStyle(.quiet).disabled(studio.locked)
                }
            }
            ForEach(fit.messages.prefix(3), id: \.self) { Callout(text: $0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 16)
    }

    private var summary: String {
        let sung = fit.sections.filter { !$0.lines.isEmpty }.map { LyricFit.Section.titled($0.name) }
        let order = sung.prefix(4).joined(separator: ", ") + (sung.count > 4 ? " and \(sung.count - 4) more" : "")
        if fit.labelled {
            guard fit.messages.isEmpty else { return "Some words and melody may not fit." }
            return fit.timed ? "The words fit the score, where the song sings them: \(order)." : "The words fit the score: \(order)."
        }
        let found = fit.timed ? "The lyrics' times place them in \(sung.count) sections" : "The score sings \(sung.count) sections"
        return "\(found): \(order). Labelling the lyrics to match helps the singer keep its place. It happens when a take starts, or now."
    }
}

/// The ABC score the cover is rendered from: tucked away, but there to read and change.
private struct ScoreSection: View {
    @Bindable var studio: Studio
    @AppStorage("ScoreExpanded") private var expanded = false
    @AppStorage("ScorePianoRoll") private var visual = false
    @State private var confirmingOriginal = false

    private var listening: Bool { studio.activeJob?.isTranscription == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button { withAnimation(.snappy(duration: 0.2)) { expanded.toggle() } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                        Text("Score").font(.headline)
                        if studio.project.hasEditedScore {
                            Text("Edited").font(.caption2.weight(.bold)).foregroundStyle(Theme.onAccent)
                                .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.accent, in: Capsule())
                        }
                        Spacer()
                        Text(summary).font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Hide the score" : "Show the score")

                if !studio.score.isEmpty {
                    if expanded {
                        Picker("Score view", selection: $visual) {
                            Text("Piano Roll").tag(true)
                            Text("ABC").tag(false)
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    } else {
                        Button("Piano Roll", systemImage: "pianokeys") {
                            visual = true
                            expanded = true
                        }.buttonStyle(.quiet).controlSize(.small)
                    }
                }
            }
            if expanded {
                if studio.score.isEmpty {
                    HStack(spacing: 12) {
                        Text(studio.project.hasSong ? "The score is written when Moonshift listens to the song. That happens with your first take, or now."
                             : "Add a song first. Its score is written when Moonshift listens to it.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if listening { ProgressView().controlSize(.small) }
                        Button("Listen Now") { Task { await studio.listen() } }
                            .buttonStyle(.quiet)
                            .disabled(!studio.project.hasSong || studio.locked || studio.health?.transcriptionReady != true)
                    }
                } else if visual {
                    let notation = MusicRender.retime(studio.score, studio.project.tempo)
                    ScoreRoll(studio: studio, abc: notation).id(notation)
                } else {
                    LyricsEditor(text: Binding(get: { studio.score }, set: { studio.editScore($0) }), score: true)
                        .frame(height: 260)
                        .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .disabled(studio.locked)
                    HStack(spacing: 12) {
                        Text("ABC notation. Change notes, the chords in quotes, or the Q: tempo. Takes follow what is written here.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if studio.project.hasEditedScore {
                            Button("Use Original Score") { confirmingOriginal = true }.buttonStyle(.quiet).disabled(studio.locked)
                        }
                    }
                }
            }
        }
        .card(padding: 16)
        // A remix lives in its score; going back to the original undoes it.
        .confirmationDialog("Go back to the original score?", isPresented: $confirmingOriginal) {
            Button("Use Original Score", role: .destructive) { studio.editScore("") }
        } message: {
            Text("This cover's own score, such as a waltz, a mood flip or a Frankensong, is replaced by the one heard in the song. A take made from it can bring it back with Reuse Seed and Settings.")
        }
    }

    private var summary: String {
        if studio.score.isEmpty { return listening ? "Listening…" : "Not written yet" }
        return studio.project.keepsHarmony ? "Melody and chords" : "Melody"
    }
}
