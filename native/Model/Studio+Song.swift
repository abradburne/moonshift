import AppKit
import UniformTypeIdentifiers

/// The reference song: importing it, naming it, finding its words, and exporting takes.
extension Studio {
    static let audioExtensions = SongLookup.audioExtensions
    static let audioTypes = audioExtensions.compactMap { UTType(filenameExtension: $0) }
    static let lyricExtensions = LyricFile.extensions

    // MARK: Recording

    /// A recording starts a cover. Never replace an original by dropping a reference.
    func acceptsRecording() -> Bool {
        guard project.isOriginal else { return true }
        notice = Notice(title: "Start a new cover to use a recording",
                        message: "Original songs use lyrics and a style. Choose File → New Cover to work from a recording.")
        return false
    }

    func chooseSong() {
        guard isReady, !locked, acceptsRecording() else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.audioTypes
        panel.message = "Choose the song to cover"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await importSong(url) }
    }

    @discardableResult func importSong(_ url: URL, lyrics: URL? = nil, hummed: Bool = false) async -> Bool {
        guard isReady, !locked, acceptsRecording() else { return false }
        guard Self.audioExtensions.contains(url.pathExtension.lowercased()) else {
            notice = Notice(title: "That file is not a supported recording", message: "Choose WAV, FLAC, MP3, AIFF or M4A audio.")
            return false
        }
        importing = true
        defer { importing = false }
        let target = lookupToken
        do {
            let (source, details) = try await service.importAudio(url)
            // A cover switch invalidates the lookup token. Its first autosave
            // can change the project ID without changing the open cover.
            guard lookupToken == target else { service.releaseImport(source); return false }
            // Apply paired words only once the recording is readable. Save
            // both together so there is no intervening automatic lyric lookup.
            if let lyrics, !readLyrics(lyrics) { service.releaseImport(source); return false }
            resetLookup()
            let imported = lookupToken
            if player.source == project.cover_source { player.stop() }
            let replaced = project.cover_source
            project.cover_source = source
            project.cover_name = hummed ? "Hummed melody" : url.deletingPathExtension().lastPathComponent
            // A different recording needs its own score and its own name; typed lyrics stay.
            project.abc = ""; project.cover_job = ""; project.score_edited = false
            project.song_title = ""; project.song_artist = ""
            if hummed {
                project.song_title = "Hummed melody"
                if project.title == Project.untitled { project.title = project.song_title }
            }
            songDuration = details.duration ?? 0
            step = .song
            // The recording it replaces goes, unless a take or another cover still uses it.
            if await save(), !replaced.isEmpty, replaced != source { service.releaseImport(replaced) }
            guard lookupToken == imported, project.cover_source == source else { return false }
            await loadSongDetails()
            return lookupToken == imported && project.cover_source == source
        } catch {
            report(error, title: "This song could not be imported")
            return false
        }
    }

    func resetLookup() {
        lookupToken = UUID()
        lookupBusy = false
        candidates = []
        reviewing = nil
        lookupMessage = ""
        songDuration = 0
    }

    /// Reads the recording's length and, for a new song, its title from tags or the filename.
    func loadSongDetails() async {
        guard isReady, !project.isOriginal, project.hasSong else { return }
        let source = project.cover_source
        do {
            let details = try await service.details(source, name: project.cover_name)
            guard project.cover_source == source else { return }
            songDuration = details.duration ?? 0
            // Never replace what the user typed while this was loading.
            let unnamed = project.song_title.isEmpty
            if unnamed { project.song_title = details.title }
            if project.song_artist.isEmpty { project.song_artist = details.artist }
            if project.title == Project.untitled, !details.title.isEmpty { project.title = String(details.title.prefix(160)) }
            if unnamed, onlineLookup, !project.hasWords { await identifyAndSearch() }
        } catch {
            guard project.cover_source == source else { return }
            lookupMessage = error.localizedDescription
        }
    }

    // MARK: Optional online lookup

    /// Sends an audio fingerprint to Shazam, then looks for lyrics by name.
    func identifyAndSearch() async {
        guard !project.isOriginal, onlineLookup, !lookupBusy, project.hasSong else { return }
        lookupBusy = true
        let token = lookupToken, source = project.cover_source
        let typed = (project.song_title, project.song_artist)
        do {
            let match = try await service.identify(source)
            guard lookupToken == token, project.cover_source == source else { return }
            if !match.title.isEmpty, (project.song_title, project.song_artist) == typed {
                project.song_title = match.title
                project.song_artist = match.artist
            }
            lookupMessage = match.note ?? ""
        } catch {
            if lookupToken == token { lookupMessage = error.localizedDescription }
        }
        guard lookupToken == token else { return }
        lookupBusy = false
        await searchLyrics()
    }

    /// Sends the title and artist to LRCLIB.
    func searchLyrics() async {
        guard !project.isOriginal, onlineLookup, !lookupBusy, !project.song_title.trimmed.isEmpty else { return }
        lookupBusy = true
        candidates = []
        let token = lookupToken
        do {
            let found = try await SongLookup.searchLyrics(title: project.song_title, artist: project.song_artist, duration: songDuration)
            guard lookupToken == token else { return }
            candidates = found
            lookupMessage = candidates.isEmpty ? "No lyrics found for that title. Paste the words, or import a lyric file." : ""
        } catch {
            if lookupToken == token { lookupMessage = error.localizedDescription }
        }
        if lookupToken == token { lookupBusy = false }
    }

    func useLyrics(_ candidate: LyricCandidate) {
        project.lyrics = candidate.lyrics
        project.lyrics_source = candidate.source
        project.lyrics_timed = candidate.timed
        project.lyrics_labels = ""
        project.song_title = candidate.title
        project.song_artist = candidate.artist
        reviewing = nil
        candidates = []
        lookupMessage = ""
    }

    // MARK: Lyric files

    func chooseLyrics() {
        guard isReady, !locked else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.lyricExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.message = project.isOriginal ? "Choose a file with the lyrics for your song."
            : "Choose a lyric or subtitle file. Its timings help place the words in the song's sections."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard isReady, !locked else { return }
        readLyrics(url)
    }

    @discardableResult func readLyrics(_ url: URL) -> Bool {
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 1_000_000 else { throw ServiceError(message: "Choose a lyric file up to 1 MB.") }
            let data = try Data(contentsOf: url)
            guard let text = LyricFile.decode(data) else {
                throw ServiceError("This file's text encoding could not be recognised. Save it as UTF-8, or paste the words.")
            }
            let lyrics = try LyricFile.parse(text, extension: url.pathExtension)
            project.lyrics = lyrics
            project.lyrics_source = url.lastPathComponent
            project.lyrics_timed = LyricTimes.lrc(LyricTimes.lines(in: text, extension: url.pathExtension))
            project.lyrics_labels = ""
            return true
        } catch {
            report(error, title: "These lyrics could not be imported")
            return false
        }
    }

    // MARK: Takes on disk

    func export(_ track: AudioTrack, of job: Job, lossless: Bool) {
        let relative = lossless ? track.flac ?? track.audio : track.audio
        let source = service.file(relative)
        let panel = NSSavePanel()
        let title = job.isSeparation ? "\(job.request.project.title) - \(track.name)" : job.request.project.title
        let name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let format = lossless ? "flac" : "wav"
        let sung = job.request.project
        let withLyrics = sung.hasWords && (!job.isSeparation || track.name == "A cappella")
        if withLyrics { panel.message = "Also saves synced lyrics as a matching .lrc file. Timing is estimated." }
        panel.nameFieldStringValue = "\(name).\(format)"
        panel.allowedContentTypes = [UTType(filenameExtension: format) ?? .audio]
        panel.directoryURL = (UserDefaults.standard.url(forKey: "ExportFolder")) ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let target = panel.url else { return }
        let sidecar = target.deletingPathExtension().appendingPathExtension("lrc")
        if withLyrics && FileManager.default.fileExists(atPath: sidecar.path) {
            let alert = NSAlert()
            alert.messageText = "Replace “\(sidecar.lastPathComponent)” too?"
            alert.informativeText = "There is already a lyric file for this song."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let vocal = separation(of: track, in: job)?.tracks.first { $0.name == "A cappella" }
        let listen = vocal.map { service.file($0.audio) } ?? source
        UserDefaults.standard.set(target.deletingLastPathComponent(), forKey: "ExportFolder")
        Task {
            do { try await Task.detached(priority: .userInitiated) { try AudioMaster.export(source, to: target) }.value }
            catch { report(error, title: "This take could not be exported"); return }
            guard withLyrics else { return }
            do {
                let heard = (try? await VocalListener.words(in: listen, language: sung.language)) ?? []
                let lrc = await Task.detached {
                    LyricTiming.sidecar(lyrics: sung.lyrics, score: track.abc, duration: track.duration, heard: heard)
                }.value
                guard !lrc.isEmpty else { throw ServiceError("No sung lines were found.") }
                try lrc.write(to: sidecar, atomically: true, encoding: .utf8)
            } catch { report(error, title: "Audio exported, but lyrics could not be saved") }
        }
    }

    func reveal(_ track: AudioTrack) {
        NSWorkspace.shared.activateFileViewerSelecting([service.file(track.audio)])
    }
}
