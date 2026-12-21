import Foundation

extension Studio {
    func exploreMelodies(count: Int = 3) async {
        guard canCreate, project.isOriginal, project.quality == .flash else { return }
        submitting = true
        defer { submitting = false }
        guard await save() else { return }
        var request = JobRequest(kind: "generate", project: project)
        request.project.takes = count
        request.project.seed = Int.random(in: 1..<2_000_000_000)
        request.melodyOnly = true
        await submit(request)
    }

    func perform(_ track: AudioTrack, from job: Job, patch: TakePatch? = nil, lyrics: String? = nil) async {
        guard !locked, job.request.project.id == project.id, !track.abc.isEmpty else { return }
        submitting = true
        defer { submitting = false }
        var song = job.request.project
        song.takes = 1
        song.seed = patch == nil || lyrics != song.lyrics ? track.seed : Int.random(in: 1..<2_000_000_000)
        if let lyrics { song.lyrics = lyrics }
        var request = JobRequest(kind: "generate", project: song)
        request.flashScore = track.abc
        request.patch = patch
        await submit(request)
    }
}
