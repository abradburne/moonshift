import Foundation

/// Many takes of one cover, each in another style, made while you are away, and
/// played back one after another when you return.
extension Studio {
    /// Queues a take of the open cover in each style. They run one after another, the
    /// song listened to first if it has not been.
    func nightShift(_ styles: [CoverPreset], chorus: Bool = false) async {
        guard (chorus ? canAudition : canCreate), !styles.isEmpty else { return }
        submitting = true
        defer { submitting = false }
        guard await save() else { return }
        let takes = styles.map { style -> Project in
            var take = project
            take.takes = 1
            take.style = style.style; take.voice = style.voice; take.vocal_prompt = style.vocal
            take.cover_preset = style.name
            take.seed = Int.random(in: 1..<2_000_000_000)
            return take
        }
        await queueBatch(takes, chorus: chorus)
    }

    func auditionCurrentStyle() async {
        guard canAudition else { return }
        submitting = true
        defer { submitting = false }
        guard await save() else { return }
        var take = project
        take.takes = 1
        take.seed = pinnedSeed?.seed ?? Int.random(in: 1..<2_000_000_000)
        await queueBatch([take], chorus: true)
    }

    func compareEngines(chorus: Bool) async {
        guard (chorus ? canAudition : canCreate) else { return }
        submitting = true
        defer { submitting = false }
        guard await save(), let health else { return }
        var yue = project
        if yue.quality == .flash { yue.engine = health.ready(.standard) ? Quality.standard.rawValue : Quality.high.rawValue }
        yue.seed = pinnedSeed?.seed ?? Int.random(in: 1..<2_000_000_000)
        yue.max_tokens = min(yue.max_tokens, 15000)
        yue.takes = 1
        var flash = yue
        flash.engine = Quality.flash.rawValue
        await queueBatch([yue, flash].shuffled(), chorus: chorus, comparison: UUID().uuidString)
    }

    private func queueBatch(_ takes: [Project], chorus: Bool, comparison: String? = nil) async {
        let heard = project.isOriginal ? nil : transcription(of: project.cover_source)
        if project.isOriginal || heard != nil || project.hasEditedScore {
            await submitBatch(takes, from: heard, chorus: chorus, comparison: comparison)
        } else if let listening = await submit(JobRequest(kind: "transcribe", project: project, source: project.cover_source)) {
            chains.append(Chain(job: listening.id, cover: project, batch: takes, chorus: chorus, comparison: comparison))
        }
    }

    /// Check every combination before either half of an A/B test starts. Parse the
    /// common score and place the lyrics just once, even for 24 different singers.
    func submitBatch(_ takes: [Project], from heard: Job?, chorus: Bool, comparison: String?) async {
        guard let first = takes.first else { return }
        do {
            let prepared = try first.prepared(with: heard, label: true)
            let excerpt = chorus ? try prepared.chorusPreview() : nil
            let requests = try takes.map { take -> JobRequest in
                var full = take
                full.abc = prepared.abc; full.cover_job = prepared.cover_job
                full.lyrics = prepared.lyrics; full.lyrics_labels = prepared.lyrics_labels
                var selected = full
                if let excerpt {
                    selected.abc = excerpt.abc; selected.score_edited = excerpt.score_edited
                    selected.lyrics = excerpt.lyrics; selected.lyrics_timed = ""; selected.lyrics_labels = ""
                    selected.max_tokens = excerpt.max_tokens
                    if selected.quality != .flash { selected.ode_steps = 8 }
                }
                var request = JobRequest(kind: "generate", project: selected)
                if chorus { request.fullSong = full }
                request.comparison = comparison
                try request.validate()
                let estimate = try service.estimate(selected)
                guard estimate.allowed else { throw ServiceError(estimate.reason) }
                return request
            }
            for request in requests { guard await submit(request) != nil else { break } }
        } catch {
            report(error, title: "Could not prepare these takes")
        }
    }

    func renderFullSong(_ job: Job) async {
        guard !locked, var full = job.request.fullSong else { return }
        full.takes = 1
        if full.quality != .flash { full.ode_steps = 32 }
        await submit(JobRequest(kind: "generate", project: full))
    }

    /// The open cover's takes not heard yet, oldest first.
    var newTracks: [(job: Job, track: AudioTrack)] {
        takes.reversed().flatMap { job in job.tracks.filter { unheard.contains($0.id) }.map { (job, $0) } }
    }

    /// Plays takes one after another.
    func playAll(_ tracks: [(job: Job, track: AudioTrack)]) {
        let items = tracks.map { entry in
            Player.Item(url: service.file(entry.track.audio), source: entry.track.audio,
                        title: entry.job.request.project.cover_preset.isEmpty ? title(of: entry.job) : entry.job.request.project.cover_preset,
                        waveform: entry.track.waveform)
        }
        player.onAdvance = { [weak self] source in self?.markHeard(source) }
        do { try player.play(items) } catch { report(error, title: "These takes could not be played") }
    }
}
