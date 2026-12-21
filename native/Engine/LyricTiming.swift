import Foundation

/// When each line of the lyrics is sung in a take, worked out from the score it was
/// rendered from: sections are matched to the lyrics the way `LyricFit` matches them,
/// and within a section each line starts on the note its syllables have reached.
enum LyricTiming {
    struct Cue: Equatable {
        var text: String
        /// The section it is sung in, such as "chorus".
        var section: String
        var start: Double
        var end: Double
    }

    /// Seconds per L: unit of a score, from its Q: mark (120 crotchets a minute without one).
    static func secondsPerUnit(_ abc: String, unit: Score.Meter) -> Double {
        let mark = abc.firstMatch(of: #/(?m)^Q:\s*(?:(\d+)\/(\d+)\s*=\s*)?(\d+(?:\.\d+)?)/#)
        let beat = mark.flatMap { match -> Double? in
            guard let top = match.1.flatMap({ Double($0) }), let bottom = match.2.flatMap({ Double($0) }), bottom > 0 else { return nil }
            return top / bottom
        } ?? 0.25
        let perMinute = mark.flatMap { Double($0.3) } ?? 120
        return Double(unit.beats) / Double(unit.unit) / beat * 60 / max(1, perMinute)
    }

    /// The lyrics' lines with their times. Without a usable score, the lines are spread
    /// evenly over the take.
    static func cues(lyrics: String, score abc: String, duration: Double) -> [Cue] {
        let verses = LyricFit.lines(of: lyrics).lines
        guard !verses.isEmpty else { return [] }
        guard let score = try? Score(abc), let fit = LyricFit(lyrics: lyrics, score: abc) else {
            return evenly(verses.map(\.text), section: "", from: 0, to: duration)
        }
        let unit = secondsPerUnit(abc, unit: score.unit)
        // Where a note is sung: not the held end of a tied one.
        let notes = score.voices[score.vocal].notes
        let onsets = notes.indices.filter { notes[$0].pitch != nil && ($0 == 0 || !(notes[$0 - 1].tie && notes[$0 - 1].pitch != nil)) }
            .map { Double(notes[$0].start) * unit }
        let lastNote = notes.last { $0.pitch != nil }.map { Double($0.end) * unit } ?? duration
        // Section starts from the score's own timeline, which follows every change of time signature.
        var marks = score.sections.map { Double($0.start) * unit }
        if fit.sections.first?.name == "" { marks.insert(0, at: 0) }
        let starts = marks.count == fit.sections.count ? marks : fit.sections.map(\.start)

        var cues: [Cue] = []
        for (index, section) in fit.sections.enumerated() where !section.lines.isEmpty {
            let from = starts[index], to = index + 1 < starts.count ? starts[index + 1] : max(lastNote, from + 1)
            let sung = onsets.filter { $0 >= from - 0.01 && $0 < to - 0.01 }
            let lines = Array(fit.lines[section.lines])
            guard !sung.isEmpty else {
                cues += evenly(lines, section: section.name, from: from, to: to)
                continue
            }
            guard sung.count >= lines.count else {
                cues += evenly(lines, section: section.name, from: sung[0], to: to)
                continue
            }
            let weights = lines.map { max(1, LyricFit.syllables($0)) }
            let total = weights.reduce(0, +)
            var reached = 0, last = -1
            for (index, (line, weight)) in zip(lines, weights).enumerated() {
                // The note its syllables have reached, after the line before's, leaving one for each line still to come.
                let share = Int((Double(reached * sung.count) / Double(total)).rounded())
                let note = min(sung.count - (lines.count - index), max(last + 1, share))
                cues.append(Cue(text: line, section: section.name, start: sung[note], end: to))
                reached += weight
                last = note
            }
        }
        // Each line lasts until the next, and the last until its section's music ends.
        for index in cues.indices.dropLast() where cues[index + 1].start < cues[index].end {
            cues[index].end = cues[index + 1].start
        }
        return cues.filter { $0.end > $0.start }
    }

    private static func evenly(_ lines: [String], section: String, from: Double, to: Double) -> [Cue] {
        let step = (to - from) / Double(max(1, lines.count))
        return lines.enumerated().map { Cue(text: $0.element, section: section, start: from + Double($0.offset) * step, end: from + Double($0.offset + 1) * step) }
    }
}

// MARK: Following the singer

extension LyricTiming {
    /// A word heard in the take's vocals, with when it was sung.
    struct Heard: Equatable {
        var word: String
        var start: Double
    }

    /// The cues moved onto the singing: lyric words are matched in order to the words
    /// heard, each line starts where its first matched word was sung, and a line with
    /// nothing heard moves as far as the lines around it did.
    static func aligned(_ cues: [Cue], to heard: [Heard]) -> [Cue] {
        let spoken = heard.map { (word: normalized($0.word), start: $0.start) }.filter { !$0.word.isEmpty }
        guard !cues.isEmpty, spoken.count >= 4 else { return cues }
        // Every lyric word, with the line it belongs to and its place in that line.
        var words: [(word: String, line: Int, place: Int)] = []
        for (line, cue) in cues.enumerated() {
            let sung = cue.text.replacingPattern(#"\([^)]*\)"#, with: " ")
            for (place, word) in sung.split(whereSeparator: \.isWhitespace).map({ normalized(String($0)) }).filter({ !$0.isEmpty }).enumerated() {
                words.append((word, line, place))
            }
        }
        guard !words.isEmpty else { return cues }

        // Global alignment that rewards matching words in order and lets either side skip.
        let (n, m) = (words.count, spoken.count)
        var best = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        var step = Array(repeating: Array(repeating: UInt8(0), count: m + 1), count: n + 1)
        for i in 0...n { best[i][0] = -i; step[i][0] = 1 }
        for j in 0...m { best[0][j] = -j; step[0][j] = 2 }
        for i in 1...n {
            for j in 1...m {
                let same = similar(words[i - 1].word, spoken[j - 1].word)
                let options = [best[i - 1][j - 1] + (same ? 3 : -2), best[i - 1][j] - 1, best[i][j - 1] - 1]
                let choice = options.indices.max { options[$0] < options[$1] }!
                best[i][j] = options[choice]
                step[i][j] = UInt8(choice)
            }
        }
        var (i, j) = (n, m), matched: [Int: Double] = [:]
        while i > 0, j > 0 {
            switch step[i][j] {
            case 0:
                if similar(words[i - 1].word, spoken[j - 1].word) { matched[i - 1] = spoken[j - 1].start }
                i -= 1; j -= 1
            case 1: i -= 1
            default: j -= 1
            }
        }

        // Where each line starts: its first matched word, less the words sung before it.
        var starts: [Double?] = Array(repeating: nil, count: cues.count)
        for (index, word) in words.enumerated() {
            guard let time = matched[index], starts[word.line] == nil else { continue }
            // Two matched words in a line make it trustworthy; one could be a stray.
            let others = words.indices.filter { words[$0].line == word.line && $0 != index && matched[$0] != nil }
            if others.isEmpty, words.filter({ $0.line == word.line }).count > 2 { continue }
            starts[word.line] = max(0, time - Double(word.place) * 0.35)
        }
        // Lines heard set the shift for the lines around them.
        let shifts = cues.indices.compactMap { index in starts[index].map { (index, $0 - cues[index].start) } }
        guard !shifts.isEmpty else { return cues }
        var result = cues
        for index in result.indices {
            let shift: Double
            if let start = starts[index] {
                shift = start - cues[index].start
            } else {
                let before = shifts.last { $0.0 < index }, after = shifts.first { $0.0 > index }
                switch (before, after) {
                case let (before?, after?):
                    let share = Double(index - before.0) / Double(after.0 - before.0)
                    shift = before.1 + (after.1 - before.1) * share
                case let (before?, nil): shift = before.1
                case let (nil, after?): shift = after.1
                default: shift = 0
                }
            }
            let length = cues[index].end - cues[index].start
            result[index].start = max(0, cues[index].start + shift)
            result[index].end = result[index].start + length
        }
        // In order, and each line gone when the next is sung.
        for index in result.indices.dropFirst() where result[index].start < result[index - 1].start + 0.2 {
            result[index].start = result[index - 1].start + 0.2
            result[index].end = max(result[index].end, result[index].start + 0.2)
        }
        for index in result.indices.dropLast() where result[index].end > result[index + 1].start {
            result[index].end = result[index + 1].start
        }
        return result
    }

    static func normalized(_ word: String) -> String {
        String(word.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// The same word, allowing for a mishearing of a letter or two.
    static func similar(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let (x, y) = (Array(a), Array(b))
        guard min(x.count, y.count) >= 3, abs(x.count - y.count) <= 2 else { return false }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var previous = row[0]
            row[0] = i
            for j in 1...y.count {
                let current = row[j]
                row[j] = x[i - 1] == y[j - 1] ? previous : min(previous, row[j], row[j - 1]) + 1
                previous = current
            }
        }
        return Double(row[y.count]) / Double(max(x.count, y.count)) <= 0.34
    }
}

extension LyricTiming {
    static func sidecar(lyrics: String, score: String, duration: Double, heard: [Heard]) -> String {
        var lines = cues(lyrics: lyrics, score: score, duration: duration)
        if lines.isEmpty || lines.first?.start ?? 0 >= duration {
            lines = cues(lyrics: lyrics, score: "", duration: duration)
        }
        let timed = aligned(lines, to: heard)
        return LyricTimes.lrc(timed.filter { $0.start >= 0 && $0.start < duration }
            .map { LyricTimes.Line(start: $0.start, text: $0.text) })
    }
}
