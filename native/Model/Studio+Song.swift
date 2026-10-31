import AppKit
import UniformTypeIdentifiers

/// The reference song: importing it, naming it, finding its words, and exporting takes.
extension Studio {
    static let audioExtensions = SongLookup.audioExtensions
    static let audioTypes = audioExtensions.compactMap { UTType(filenameExtension: $0) }
    static let lyricExtensions = LyricFile.extensions

    /// A file dropped on the window: a recording becomes the song, a lyric file its words.
    func importDropped(_ url: URL) async {
        let fileExtension = url.pathExtension.lowercased()
        if let type = UTType(filenameExtension: fileExtension), type.conforms(to: .image) {
            await setArtwork(url)
        } else if Self.lyricExtensions.contains(fileExtension) {
            step = .song
            await importLyrics(url)
        } else if Self.audioExtensions.contains(fileExtension) {
            await importSong(url)
        } else {
            notice = Notice(title: "That file is not a song, lyrics or an image", message: "Drop WAV, FLAC, MP3, AIFF or M4A audio, a TXT, SRT, LRC, WebVTT or TTML lyric file, or an image for the cover.")
        }
    }

    // MARK: Recording

    func chooseSong() {
        guard isReady, !locked else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.audioTypes
        panel.message = "Choose the song to cover"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await importSong(url) }
    }

    func importSong(_ url: URL) async {
        guard isReady, !locked else { return }
        guard Self.audioExtensions.contains(url.pathExtension.lowercased()) else {
            notice = Notice(title: "That file is not a supported recording", message: "Choose WAV, FLAC, MP3, AIFF or M4A audio.")
            return
        }
        importing = true
        defer { importing = false }
        let target = project.id
        do {
            let (source, details) = try await service.importAudio(url)
            guard project.id == target else { service.releaseImport(source); return }
            if player.source == project.cover_source { player.stop() }
            let replaced = project.cover_source
            project.cover_source = source
            project.cover_name = url.deletingPathExtension().lastPathComponent
            // A different recording needs its own score and its own name; typed lyrics stay.
            project.abc = ""; project.cover_job = ""; project.score_edited = false
            project.song_title = ""; project.song_artist = ""
            songDuration = details.duration ?? 0
            step = .song
            // The recording it replaces goes, unless a take or another cover still uses it.
            if await save(), !replaced.isEmpty, replaced != source { service.releaseImport(replaced) }
            await loadSongDetails()
        } catch {
            report(error, title: "This song could not be imported")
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
        guard isReady, project.hasSong else { return }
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
        guard onlineLookup, !lookupBusy, project.hasSong else { return }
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
        guard onlineLookup, !lookupBusy, !project.song_title.trimmed.isEmpty else { return }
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
        panel.message = "Choose a lyric or subtitle file. Timings are removed."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await importLyrics(url) }
    }

    func importLyrics(_ url: URL) async {
        guard isReady, !locked else { return }
        let target = project.id, before = project.lyrics
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 1_000_000 else { throw ServiceError(message: "Choose a lyric file up to 1 MB.") }
            let data = try Data(contentsOf: url)
            guard let text = LyricFile.decode(data) else {
                throw ServiceError("This file's text encoding could not be recognised. Save it as UTF-8, or paste the words.")
            }
            let lyrics = try LyricFile.parse(text, extension: url.pathExtension)
            // Keep anything typed while the file was being read.
            guard project.id == target, project.lyrics == before else { return }
            project.lyrics = lyrics
            project.lyrics_source = url.lastPathComponent
        } catch {
            report(error, title: "These lyrics could not be imported")
        }
    }

    // MARK: Takes on disk

    func export(_ track: AudioTrack, of job: Job, lossless: Bool) {
        let relative = lossless ? track.flac ?? track.audio : track.audio
        let source = service.file(relative)
        let panel = NSSavePanel()
        let title = job.isSeparation ? "\(job.request.project.title) - \(track.name)" : job.request.project.title
        let name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = "\(name).\(source.pathExtension)"
        panel.allowedContentTypes = [UTType(filenameExtension: source.pathExtension) ?? .audio]
        panel.directoryURL = (UserDefaults.standard.url(forKey: "ExportFolder")) ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let target = panel.url else { return }
        UserDefaults.standard.set(target.deletingLastPathComponent(), forKey: "ExportFolder")
        do {
            // The save panel has already confirmed replacing an existing file.
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.copyItem(at: source, to: target)
        } catch {
            report(error, title: "This take could not be exported")
        }
    }

    func reveal(_ track: AudioTrack) {
        NSWorkspace.shared.activateFileViewerSelecting([service.file(track.audio)])
    }
}
