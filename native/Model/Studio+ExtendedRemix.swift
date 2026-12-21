import Foundation

/// A longer, reworked version of the song in a dance style, as a new cover.
extension Studio {
    struct RemixFlavour: Identifiable, Equatable {
        var id: String
        var name: String
        var style: String
        /// The tempo the style is usually played at; the remix moves towards it.
        var bpm: Double

        static let all: [RemixFlavour] = [
            RemixFlavour(id: "pop", name: "Pop", style: "Extended Top 40 dance-pop remix, punchy four-on-the-floor drums, deep sub bass, bright plucky synths, chopped vocal hooks, long intro, stripped-back breakdown, rising build into a huge final chorus, glossy radio-ready production", bpm: 120),
            RemixFlavour(id: "club", name: "Club", style: "Extended club house remix, four-on-the-floor kick, rolling offbeat bassline, shuffling hi-hats, filtered DJ intro, open breakdown with piano stabs, white-noise riser into the drop, warm analog production", bpm: 124),
            RemixFlavour(id: "dnb", name: "Drum & Bass", style: "Extended drum and bass remix, rolling breakbeats, deep reese bass, atmospheric pads, half-time breakdown, rising build into an explosive drop, crisp energetic production", bpm: 174),
            RemixFlavour(id: "synthwave", name: "Synthwave", style: "Extended synthwave remix, 1980s analog synths, gated reverb drums, arpeggiated bass, long neon-lit intro, dreamy breakdown, soaring final chorus, retro cinematic production", bpm: 110),
            RemixFlavour(id: "hiphop", name: "Hip-Hop", style: "Extended hip hop remix, hard boom bap drums, deep 808 bass, chopped soul samples, DJ scratches in the intro, stripped breakdown, big final hook, gritty modern production", bpm: 92),
        ]
    }

    /// The tempo a remix is played at, relative to the song: nearest to the style's own,
    /// in half or double time if that is closer, and never far from the song's.
    static func remixTempo(song bpm: Double, style: Double) -> Double {
        guard bpm > 0 else { return 1 }
        let scale = [style, style / 2, style * 2].map { $0 / bpm }.min { abs(log($0)) < abs(log($1)) } ?? 1
        return (min(1.25, max(0.8, scale)) * 100).rounded() / 100
    }

    func extendedRemix(_ flavour: RemixFlavour) async {
        // Its chords give the breakdown something to play.
        let heard = transcription(of: project.cover_source)?.result
        let source = project.hasEditedScore ? project.abc : heard?.full_abc ?? heard?.abc ?? ""
        guard isReady, !source.isEmpty else { return }
        do {
            let remix = try Score.extendedRemix(source, lyrics: project.lyrics)
            let bpm = source.firstMatch(of: #/(?m)^Q:\s*(?:\d+/\d+\s*=\s*)?(\d+)/#).flatMap { Double($0.1) } ?? 120
            let tempo = Self.remixTempo(song: bpm, style: flavour.bpm)
            let score = try Score(remix.abc)
            let seconds = Double(score.length) * LyricTiming.secondsPerUnit(remix.abc, unit: score.unit) / tempo
            await makeCover(from: project, title: "\(name(of: project)) · \(flavour.name) Remix", score: remix.abc) { cover in
                cover.lyrics = remix.lyrics
                // The remix repeats and reorders sections, so the recording's times no longer
                // apply; its labels already follow the remixed score, and are kept.
                cover.lyrics_timed = ""; cover.lyrics_labels = ""
                cover.style = flavour.style
                cover.cover_preset = "\(flavour.name) remix"
                cover.tempo = tempo
                cover.max_tokens = (CoverLength.fitting(seconds + 15) ?? .extended).rawValue
                if Score.hasChords(remix.abc) { cover.cot = "full" }
            }
        } catch {
            report(error, title: "This song could not be remixed")
        }
    }
}
