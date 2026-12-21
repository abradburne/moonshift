import Foundation

struct TakeEntry: Identifiable {
    let job: Job
    let track: AudioTrack
    var id: String { track.id }
    var label: String {
        let cover = job.request.project
        let style = cover.cover_preset.isEmpty ? String(cover.style.prefix(36)) : cover.cover_preset
        let model = cover.quality == .flash ? "ACE Flash" : "YuE2 " + cover.quality.bits
        return "\(style) · \(model) · \(track.seed)"
    }
}

extension Studio {
    var takeEntries: [TakeEntry] {
        takes.flatMap { job in job.tracks.map { TakeEntry(job: job, track: $0) } }
    }

    func vote(_ winner: TakeEntry, over other: TakeEntry) async {
        for entry in [winner, other] {
            service.library?.update(entry.job.id) { job in
                if let index = job.tracks.firstIndex(where: { $0.id == entry.id }) {
                    job.result.tracks?[index].preferred = entry.id == winner.id
                }
            }
        }
        await refresh()
    }

    func rankTakes(_ entries: [TakeEntry]) {
        guard ranking == nil else { return }
        ranking = Task {
            defer { ranking = nil; rankingStatus = "" }
            var failures: [String] = []
            for (index, entry) in entries.enumerated() {
                if Task.isCancelled { break }
                let prefix = "Take \(index + 1) of \(entries.count)"
                do {
                    try await rate(entry, prefix: prefix)
                } catch is CancellationError { break }
                catch { failures.append(error.localizedDescription) }
            }
            if let first = failures.first, !Task.isCancelled {
                notice = Notice(title: "Couldn’t finish \(failures.count) take checks", message: first)
            }
        }
    }

    private func analysisJob(_ request: JobRequest) async throws -> Job {
        try Task.checkCancellation()
        guard let library = service.library else { throw ServiceError("Library closed.") }
        if let done = jobs.first(where: { $0.request.kind == request.kind && $0.request.source == request.source && $0.status == "complete" }) { return done }
        let existing = Set(library.jobs.map(\.id))
        let queued = try service.createJob(request)
        do {
            while true {
                try Task.checkCancellation()
                let job = try library.job(queued.id)
                if !job.active {
                    if job.status == "cancelled" { throw CancellationError() }
                    guard job.status == "complete" else { throw ServiceError(job.error) }
                    return job
                }
                try await Task.sleep(for: .milliseconds(400))
            }
        } catch is CancellationError {
            if !existing.contains(queued.id), (try? library.job(queued.id))?.active == true { try? service.cancelJob(queued.id) }
            throw CancellationError()
        }
    }

    private func rate(_ entry: TakeEntry, prefix: String) async throws {
        let cover = entry.job.request.project
        let track = entry.track
        var melody: Int?
        if !cover.isOriginal && !track.abc.isEmpty {
            rankingStatus = prefix + " · Checking melody"
            let heard = try await analysisJob(JobRequest(kind: "transcribe", project: cover, source: track.audio))
            melody = await Task.detached(priority: .utility) {
                TakeRating.melodyMatch(track.abc, heard.result.abc ?? "")
            }.value
        }
        rankingStatus = prefix + " · Separating vocals"
        let separated = try await analysisJob(JobRequest(kind: "separate", project: cover, source: track.audio,
            resumeFrom: entry.job.id, take: (entry.job.tracks.firstIndex(of: track) ?? 0) + 1))
        guard let voice = separated.tracks.first(where: { $0.name == "A cappella" }),
              let music = separated.tracks.first(where: { $0.name == "Instrumental" }) else { throw ServiceError("No vocal stem available.") }
        let vocals = service.file(voice.audio), backing = service.file(music.audio)
        rankingStatus = prefix + " · Checking the words and mix"
        let presence = try await Task.detached(priority: .utility) { try TakeRating.vocalPresence(vocals: vocals, backing: backing) }.value
        try Task.checkCancellation()
        let words = (try? await VocalListener.words(in: vocals, language: cover.language)) ?? []
        let lyrics = await Task.detached(priority: .utility) { TakeRating.lyricMatch(cover.lyrics, words.map(\.word)) }.value
        try Task.checkCancellation()
        let rating = TakeRating(melody: melody, lyrics: lyrics, presence: presence)
        guard rating.score != nil else { throw ServiceError("This take didn’t have enough measurable vocals.") }
        service.library?.update(entry.job.id) { job in
            if let index = job.tracks.firstIndex(where: { $0.id == entry.id }) {
                job.result.tracks?[index].rating = rating
            }
        }
        await refresh()
    }
}
