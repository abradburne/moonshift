import Foundation

/// Many takes of one cover, each in another style, made while you are away, and
/// played back one after another when you return.
extension Studio {
    /// Queues a take of the open cover in each style. They run one after another, the
    /// song listened to first if it has not been.
    func nightShift(_ styles: [CoverPreset]) async {
        guard canCreate, !styles.isEmpty else { return }
        submitting = true
        defer { submitting = false }
        guard await save() else { return }
        let takes = styles.map { style -> Project in
            var take = project
            take.style = style.style; take.voice = style.voice; take.vocal_prompt = style.vocal
            take.cover_preset = style.name
            take.seed = Int.random(in: 1..<2_000_000_000)
            return take
        }
        let heard = transcription(of: project.cover_source)
        if heard != nil || project.hasEditedScore {
            for take in takes { guard await generate(take, from: heard) != nil else { return } }
        } else if let listening = await submit(JobRequest(kind: "transcribe", project: project, source: project.cover_source)) {
            chains.append(contentsOf: takes.map { Chain(job: listening.id, cover: $0) })
        }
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
