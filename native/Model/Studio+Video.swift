import AppKit
import Foundation

/// A take as a lyric video, its words timed to the singing.
extension Studio {
    struct VideoProgress: Equatable {
        var stage: String
        var fraction: Double?
    }

    /// Separates the vocals if that has not been done, listens to them, lines the lyrics
    /// up with what was heard, and writes the video.
    func lyricVideo(of track: AudioTrack, in job: Job, format: LyricVideo.Format, to output: URL,
                    isCancelled: @escaping @Sendable () -> Bool, progress: @escaping @MainActor (VideoProgress) -> Void) async throws {
        let sung = job.request.project
        guard sung.hasWords else { throw ServiceError("This take has no words to show.") }

        // The vocals on their own, for listening to.
        progress(VideoProgress(stage: "Separating the vocals", fraction: nil))
        if separation(of: track, in: job) == nil { await separate(track, of: job) }
        var split = separation(of: track, in: job)
        while let current = split, current.active {
            if isCancelled() { throw CancellationError() }
            progress(VideoProgress(stage: current.status == "queued" ? "Waiting to separate the vocals" : "Separating the vocals", fraction: current.progress))
            try await Task.sleep(for: .milliseconds(400))
            await refresh()
            split = jobs.first { $0.id == current.id }
        }
        guard let vocals = split?.tracks.first(where: { $0.name == "A cappella" }) else {
            throw ServiceError(split?.error.isEmpty == false ? split!.error : "The vocals could not be separated.")
        }

        // What the singer sang, and when.
        var cues = LyricTiming.cues(lyrics: sung.lyrics, score: track.abc, duration: track.duration)
        if VocalListener.isAvailable {
            progress(VideoProgress(stage: "Listening to the vocals", fraction: nil))
            let heard = (try? await VocalListener.words(in: service.file(vocals.audio), language: sung.language)) ?? []
            cues = LyricTiming.aligned(cues, to: heard)
        }
        if isCancelled() { throw CancellationError() }

        let cover = projects.first { $0.id == sung.id } ?? sung
        let artwork = artworkURL(of: cover).flatMap { NSImage(contentsOf: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        let subtitle = [cover.songLabel, sung.cover_preset].filter { !$0.isEmpty }.joined(separator: " · ")
        let video = LyricVideo(audio: service.file(track.audio), duration: track.duration, cues: cues, title: name(of: cover),
                               subtitle: subtitle, artwork: artwork, format: format)
        progress(VideoProgress(stage: "Drawing the video", fraction: 0))
        try await Task.detached(priority: .userInitiated) {
            try await video.write(to: output, isCancelled: isCancelled) { fraction in
                Task { @MainActor in progress(VideoProgress(stage: "Drawing the video", fraction: fraction)) }
            }
        }.value
    }
}
