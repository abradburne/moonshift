import AVFoundation
import Observation

/// Plays one recording at a time: the reference song, a note preview, or a take,
/// or a run of takes one after another.
@MainActor @Observable final class Player {
    private(set) var playing = false
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var title = ""
    /// The data-relative path of what is loaded; identifies the take being played.
    private(set) var source: String?
    private(set) var waveform: [Double] = []
    var volume = 0.9 { didSet { player?.volume = Float(volume) } }

    struct Item {
        var url: URL
        var source: String
        var title: String
        var waveform: [Double]
    }
    /// What plays after this, in order.
    private(set) var upNext: [Item] = []
    /// Told the source of each recording a playlist moves on to.
    @ObservationIgnored var onAdvance: ((String) -> Void)?

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Timer?

    var isLoaded: Bool { player != nil }

    func load(_ url: URL, source: String, title: String, waveform: [Double] = []) throws {
        stop()
        let player = try AVAudioPlayer(contentsOf: url)
        player.volume = Float(volume)
        player.prepareToPlay()
        self.player = player
        self.source = source
        self.title = title
        self.waveform = waveform
        duration = player.duration
        position = 0
    }

    func play() {
        guard let player else { return }
        if position >= duration - 0.1 { player.currentTime = 0; position = 0 }
        player.play()
        playing = true
        // The clock only runs while there is something to show.
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func pause() {
        player?.pause()
        playing = false
        ticker?.invalidate()
        ticker = nil
    }

    func toggle() { playing ? pause() : play() }

    /// Plays recordings one after another, starting now.
    func play(_ items: [Item]) throws {
        guard let first = items.first else { return }
        try load(first.url, source: first.source, title: first.title, waveform: first.waveform)
        upNext = Array(items.dropFirst())
        onAdvance?(first.source)
        play()
    }

    /// Moves on to the next recording in the playlist, if there is one.
    func next() {
        guard !upNext.isEmpty else { return }
        let rest = upNext
        try? play(rest)
    }

    func seek(_ time: Double) {
        guard let player else { return }
        position = min(max(0, time), duration)
        player.currentTime = position
    }

    /// Unloads the recording, for example before its file is deleted.
    func stop() {
        pause()
        upNext = []
        player = nil
        source = nil
        title = ""
        waveform = []
        position = 0
        duration = 0
    }

    private func tick() {
        guard let player else { return }
        if player.isPlaying {
            position = player.currentTime
        } else if !upNext.isEmpty {
            next()
        } else {
            // Reached the end.
            position = duration
            pause()
        }
    }
}
