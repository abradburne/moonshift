import Foundation

extension Project {
    /// Edited scores take precedence. Repeating a pinned performance keeps its exact words.
    func prepared(with transcription: Job?, label: Bool) throws -> Project {
        if isOriginal { return self }
        var cover = self
        if !hasEditedScore {
            guard let transcription, let score = keepsHarmony ? transcription.result.full_abc : transcription.result.abc, !score.isEmpty else {
                throw ServiceError("Moonshift could not hear a usable melody in this recording. Try a clearer recording of the song.")
            }
            cover.abc = score
            cover.cover_job = transcription.id
        } else if cover_job.isEmpty {
            cover.cover_job = transcription?.id ?? "edited"
        }
        if label { cover.labelLyrics(score: cover.abc) }
        return cover
    }

    /// Work only on a job snapshot. The source remains a full song, including edited scores.
    func chorusPreview() throws -> Project {
        if isOriginal { return try originalChorus() }
        let score = try Score(abc)
        let sections = try score.sectionBars()
        let bars = try score.bars()
        let unit = LyricTiming.secondsPerUnit(abc, unit: score.unit)
        guard let fit = LyricFit(lyrics: lyrics, score: abc, timed: lyrics_timed) else {
            throw ServiceError("Add a % chorus section to the score and give it lyrics before auditioning.")
        }
        for part in sections where ["chorus", "refrain", "hook"].contains(where: part.name.lowercased().hasPrefix) {
            let start = bars[part.bars.lowerBound].start
            guard let section = fit.sections.first(where: { $0.name == part.name.lowercased() && abs($0.start - Double(start) * unit) < 0.1 }),
                  section.notes > 0, !section.lines.isEmpty else { continue }
            let cut = try score.arranged([.init(name: part.name, bars: part.bars, lead: .sung, source: nil)])
            var preview = self
            preview.abc = cut.abc
            preview.lyrics = ([section.label] + fit.lines[section.lines]).joined(separator: "\n")
            preview.lyrics_labels = ""; preview.lyrics_timed = ""
            preview.score_edited = true
            preview.takes = 1
            let seconds = Double(cut.length) * unit / tempo
            guard seconds.isFinite, seconds > 0, seconds <= 600 else { throw ServiceError("This chorus is too long to audition.") }
            preview.max_tokens = min(15000, max(200, Int(ceil((seconds + 1) * 25))))
            if quality != .flash { preview.ode_steps = 8 }
            return preview
        }
        throw ServiceError("No sung chorus, hook or refrain matched the lyrics. Check the score’s % chorus marker and [Chorus] lyrics.")
    }

    /// Without a score, lyric labels alone define the excerpt. Stop at the
    /// next label even if it opens a second chorus with the same name.
    private func originalChorus() throws -> Project {
        let lines = LyricFit.lines(of: lyrics).lines
        guard let start = lines.firstIndex(where: {
            $0.opensSection && $0.label.matchesPattern(#"^(chorus|refrain|hook)(?:\b|\d)"#, caseInsensitive: true)
        }) else {
            throw ServiceError("Put [Chorus], [Hook] or [Refrain] on its own line above the words you want to audition.")
        }
        let end = lines[(start + 1)...].firstIndex(where: \.opensSection) ?? lines.endIndex
        let excerpt = lines[start..<end]
        var preview = self
        preview.lyrics = (["[\(lines[start].label)]"] + excerpt.map(\.text)).joined(separator: "\n")
        preview.lyrics_labels = ""; preview.lyrics_timed = ""
        preview.takes = 1
        // Allow four seconds per line and a short lead-in, capped at a 30-second audition.
        preview.max_tokens = min(max_tokens, min(30, max(12, 4 * (excerpt.count + 1))) * 25)
        if quality != .flash { preview.ode_steps = 8 }
        return preview
    }
}

extension Score {
    /// Both engines can interpret duration numbers as sixteenths even with an
    /// explicit L:1/8. Scale the entire timeline, including silent voices and chords.
    /// Leave unsupported notation and scores already in SheetSage's units alone.
    static func performanceNotation(_ text: String) -> String {
        guard text.contains("L:"), !text.contains("L:1/16"),
              var score = try? Score(text), score.unit.beats == 1,
              [1, 2, 4, 8].contains(score.unit.unit),
              let header = score.header.firstIndex(where: { $0.hasPrefix("L:") }) else { return text }
        let factor = 16 / score.unit.unit
        score.header[header] = "L:1/16"
        score.unit = Meter(beats: 1, unit: 16)
        score.length *= factor
        for i in score.keys.indices { score.keys[i].start *= factor }
        for i in score.sections.indices { score.sections[i].start *= factor }
        for i in score.meters.indices { score.meters[i].start *= factor }
        for i in score.voices.indices {
            for n in score.voices[i].notes.indices {
                score.voices[i].notes[n].start *= factor
                score.voices[i].notes[n].length *= factor
            }
            for c in score.voices[i].chords.indices { score.voices[i].chords[c].start *= factor }
        }
        let normalized = score.abc
        guard let checked = try? Score(normalized), checked.length == score.length else { return text }
        return normalized
    }
}
