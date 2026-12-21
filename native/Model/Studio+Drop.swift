import AppKit
import UniformTypeIdentifiers

extension Studio {
    /// Start reading every provider during the drop. Finder can deliver the
    /// URLs in any order, so wait for all of them before changing the cover.
    func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard isReady, !showingQueue, !locked, !providers.isEmpty else { return false }
        guard providers.count <= (project.isOriginal ? 2 : 3) else {
            notice = dropLimit
            return false
        }
        let target = lookupToken
        var urls: [URL] = []
        let count = providers.count
        var remaining = count
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                Task { @MainActor in
                    guard self.lookupToken == target, !self.showingQueue, !self.locked else { return }
                    if let url, url.isFileURL { urls.append(url) }
                    remaining -= 1
                    guard remaining == 0 else { return }
                    guard urls.count == count else {
                        self.notice = Notice(title: "A dropped file could not be read", message: "Try dropping the files from Finder.")
                        return
                    }
                    await self.importDropped(urls)
                }
            }
        }
        return true
    }

    private var dropLimit: Notice {
        if project.isOriginal {
            return Notice(title: "Drop files for one song", message: "Choose one lyrics file and one optional cover image.")
        }
        return Notice(title: "Drop files for one cover", message: "Choose at most one recording, one lyrics file and one cover image at a time.")
    }

    private func importDropped(_ urls: [URL]) async {
        var song: URL?, lyrics: URL?, artwork: URL?
        for url in urls {
            let ext = url.pathExtension.lowercased()
            if Self.audioExtensions.contains(ext) {
                guard acceptsRecording() else { return }
                guard song == nil else { notice = dropLimit; return }
                song = url
            } else if Self.lyricExtensions.contains(ext) {
                guard lyrics == nil else { notice = dropLimit; return }
                lyrics = url
            } else if UTType(filenameExtension: ext)?.conforms(to: .image) == true {
                guard artwork == nil else { notice = dropLimit; return }
                artwork = url
            } else {
                let types = project.isOriginal ? "Choose a TXT, SRT, LRC, WebVTT or TTML lyric file, or an image."
                    : "Choose WAV, FLAC, MP3, AIFF or M4A audio, a TXT, SRT, LRC, WebVTT or TTML lyric file, or an image for the cover."
                notice = Notice(title: "Unsupported file", message: types)
                return
            }
        }
        if let song {
            guard await importSong(song, lyrics: lyrics) else { return }
        } else if let lyrics {
            step = .song
            guard readLyrics(lyrics) else { return }
        }
        if let artwork { await setArtwork(artwork) }
    }
}
