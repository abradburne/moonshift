import Foundation

/// How the lyrics sit on the score. The transcribed score is divided into
/// sections (`% verse`, `% chorus`) and knows how many notes each one sings;
/// the lyrics are only lines and blank lines. Matching one to the other gives
/// the lyrics the section labels the music model expects, and shows where the
/// words and the melody do not fit, which is where a take tends to skip lines.
struct LyricFit: Equatable {
    struct Section: Equatable {
        var name: String
        /// When the section starts at the cover's tempo, in seconds.
        var start: Double
        /// Notes the vocal line begins in this section; tied notes count once.
        var notes: Int
        /// The lyric lines sung here, as indices into `lines`.
        var lines: Range<Int>
        var syllables: Int

        var label: String { "[" + Self.titled(name) + "]" }

        static func titled(_ name: String) -> String {
            var result = "", upper = true
            for character in name {
                result.append(upper ? Character(character.uppercased()) : character)
                upper = character == " " || character == "-"
            }
            return result
        }
    }

    enum Problem: Equatable {
        /// More syllables than the melody has notes: lines get crammed or skipped.
        case crowded(section: Int)
        /// A sung part of the score with no words: the singer borrows or jumps ahead.
        case wordless(section: Int)
        /// Words where the score has no melody.
        case instrumental(section: Int)
        /// A label the lyrics give that is not the section the line after it is sung in.
        case mislabelled(line: Int, label: String, section: Int)
    }

    var sections: [Section]
    var lines: [String]
    var problems: [Problem]
    /// Whether the lyrics already had section labels of their own.
    var labelled: Bool
    /// Whether the lines were placed by when they are sung in the original recording.
    var timed = false

    /// Syllables sung per note, on average: the rest are held over several notes.
    private static let syllablesPerNote = 0.85
    /// Parts of a song that are often sung without words, or not sung at all.
    private static let sparse: Set<String> = ["intro", "interlude", "outro", "instrumental", "solo", "break", "inst"]

    /// Nil when the score has no sections or the lyrics have no lines. `timed` is the
    /// lyrics' times in the original recording as LRC text, which places each line in
    /// the section it is sung in when the times line up with the score. Without them,
    /// labels that name the score's sections are followed, and otherwise the lines
    /// are shared out by how many syllables each section's notes can carry.
    init?(lyrics: String, score: String, tempo: Double = 1, timed: String = "") {
        let parsed = Self.sections(of: score, tempo: tempo)
        let verses = Self.lines(of: lyrics)
        guard !parsed.isEmpty, !verses.lines.isEmpty else { return nil }
        lines = verses.lines.map(\.text)
        labelled = verses.labelled
        var split: [Range<Int>]
        if !timed.isEmpty, let placed = Self.placed(LyricTimes.times(for: lines, in: timed), syllables: verses.lines.map(\.syllables),
                                                     on: parsed, score: score) {
            split = placed
            self.timed = true
        } else if labelled, let named = Self.named(verses.lines, to: parsed) {
            split = named
        } else {
            split = Self.assign(verses.lines, to: parsed, labelled: labelled)
        }
        let matched = zip(parsed, split).map { section, range in
            Section(name: section.name, start: section.start, notes: section.notes, lines: range,
                    syllables: verses.lines[range].reduce(0) { $0 + $1.syllables })
        }
        sections = matched
        problems = matched.indices.compactMap { index in
            let section = matched[index]
            if section.lines.isEmpty {
                return section.notes >= 16 && !Self.sparse.contains(section.name) ? .wordless(section: index) : nil
            }
            if section.notes < 4 { return .instrumental(section: index) }
            return section.syllables > section.notes + max(3, section.notes / 8) ? .crowded(section: index) : nil
        }
        // Where the recording says a labelled line is sung somewhere else.
        if self.timed, labelled {
            for (index, line) in verses.lines.enumerated() where line.opensSection && !line.label.isEmpty {
                guard let section = matched.firstIndex(where: { $0.lines.contains(index) }),
                      Self.key(line.label) != Self.key(matched[section].name) else { continue }
                problems.append(.mislabelled(line: index, label: line.label, section: section))
            }
        }
    }

    /// Each problem as a sentence a person can act on.
    var messages: [String] {
        problems.map { problem in
            switch problem {
            case .crowded(let index):
                let section = sections[index]
                return "\(Section.titled(section.name)) at \(clockText(section.start)) has \(section.syllables) syllables for \(section.notes) notes. Lines there may be rushed or skipped."
            case .wordless(let index):
                return "\(Section.titled(sections[index].name)) at \(clockText(sections[index].start)) has a melody but no words. The singer may jump ahead or repeat lines."
            case .instrumental(let index):
                return "\(Section.titled(sections[index].name)) at \(clockText(sections[index].start)) has words but almost no melody to sing them on."
            case .mislabelled(let line, let label, let index):
                return "“\(lines[line])” is labelled \(Section.titled(label)), but the song sings it in the \(Section.titled(sections[index].name)) at \(clockText(sections[index].start))."
            }
        }
    }

    /// The lyrics with a label before each section's lines, or nil when they
    /// already have labels or the score gives nothing to label them with.
    /// `replacing` takes off labels the lyrics already have first: those Moonshift wrote
    /// for an earlier take, which the times or a changed score may now place better.
    static func labelled(_ lyrics: String, score: String, timed: String = "", replacing: Bool = false) -> String? {
        guard let fit = LyricFit(lyrics: replacing ? unlabelled(lyrics) : lyrics, score: score, timed: timed), !fit.labelled,
              fit.sections.contains(where: { !$0.name.isEmpty }) else { return nil }
        return fit.sections.filter { !$0.lines.isEmpty }.map { section in
            (section.name.isEmpty ? [] : [section.label]) + fit.lines[section.lines]
        }.map { $0.joined(separator: "\n") }.joined(separator: "\n\n")
    }

    /// The lyrics' labels in order, one a line: what a cover records of the labels
    /// Moonshift wrote, so it can tell them from labels typed by hand.
    static func labels(of lyrics: String) -> String {
        lyrics.components(separatedBy: .newlines).map(\.trimmed).filter(isLabel).joined(separator: "\n")
    }

    /// The lyrics without their `[Section]` labels.
    static func unlabelled(_ lyrics: String) -> String {
        lyrics.components(separatedBy: .newlines)
            .filter { !isLabel($0.trimmed) }
            .joined(separator: "\n")
            .replacingPattern(#"\n{3,}"#, with: "\n\n")
            .trimmed
    }

    private static func isLabel(_ line: String) -> Bool { line.matchesPattern(#"^\[[^\]]+\]$"#) }

    /// A section's name for comparing: "Pre-Chorus", "pre chorus" and "prechorus" are one.
    private static func key(_ name: String) -> String { LyricTiming.normalized(name) }

    // MARK: Matching lines to sections

    /// Splits the lines into one run per section, in order, so each section's
    /// syllables are close to what its notes can carry. Too many words costs more
    /// than too few, since a singer can hold a note but not drop one, and an
    /// intro or outro may have no words at all. A split
    /// costs nothing at a blank line or a label, and something inside a verse.
    private static func assign(_ lines: [Line], to sections: [ScoreSection], labelled: Bool) -> [Range<Int>] {
        let notes = sections.map(\.notes)
        let count = lines.count
        var prefix = [0]
        for line in lines { prefix.append(prefix.last! + line.syllables) }
        func cost(_ section: Int, _ start: Int, _ end: Int) -> Double {
            let expected = Double(notes[section]) * syllablesPerNote
            let difference = Double(prefix[end] - prefix[start]) - expected
            let weight = difference >= 0 ? 1 : sparse.contains(sections[section].name) ? 0 : 0.4
            return weight * difference * difference / (expected + 12)
        }
        func splitting(at index: Int) -> Double {
            guard index > 0, index < count else { return 0 }
            if lines[index].opensSection { return 0 }
            return labelled ? 25 : lines[index].opensVerse ? 0 : 4
        }
        // best[k][j]: the cheapest way for the first k sections to sing the first j lines.
        var best = Array(repeating: Array(repeating: Double.infinity, count: count + 1), count: notes.count + 1)
        var from = Array(repeating: Array(repeating: 0, count: count + 1), count: notes.count + 1)
        best[0][0] = 0
        for section in notes.indices {
            for end in 0...count {
                for start in 0...end where best[section][start].isFinite {
                    let total = best[section][start] + cost(section, start, end) + (start < end ? splitting(at: start) : 0)
                    if total < best[section + 1][end] { best[section + 1][end] = total; from[section + 1][end] = start }
                }
            }
        }
        var ranges: [Range<Int>] = [], end = count
        for section in stride(from: notes.count, to: 0, by: -1) {
            let start = from[section][end]
            ranges.append(start..<end)
            end = start
        }
        return ranges.reversed()
    }

    /// Lyrics labelled with names the score uses keep their labels: each labelled run of
    /// lines goes to the next section of that name. Nil when a label names no section ahead.
    private static func named(_ lines: [Line], to sections: [ScoreSection]) -> [Range<Int>]? {
        var runs: [(name: String, lines: Range<Int>)] = []
        for (index, line) in lines.enumerated() {
            if line.opensSection || runs.isEmpty { runs.append((key(line.label), index..<index + 1)) }
            else { runs[runs.count - 1].lines = runs[runs.count - 1].lines.lowerBound..<index + 1 }
        }
        var owner = Array(repeating: -1, count: sections.count), next = 0
        for (run, part) in runs.enumerated() {
            guard !part.name.isEmpty, let found = sections.indices.dropFirst(next).first(where: { key(sections[$0].name) == part.name }) else { return nil }
            owner[found] = run
            next = found + 1
        }
        return ranges(owner.indices.map { owner[$0] < 0 ? nil : runs[owner[$0]].lines }, count: lines.count)
    }

    /// One range a section from the lines each section was given, empty ones in their place.
    private static func ranges(_ given: [Range<Int>?], count: Int) -> [Range<Int>] {
        var result: [Range<Int>] = [], end = 0
        for range in given {
            if let range { result.append(range); end = range.upperBound } else { result.append(end..<end) }
        }
        // Lines after the last given section belong to it.
        if let last = result.indices.last(where: { !result[$0].isEmpty }) { result[last] = result[last].lowerBound..<count }
        return result
    }

    // MARK: Lines placed by their times

    /// How lyric times map onto the score's timeline: a shift and a small stretch about the
    /// first timed line, and how well the lines then follow the singing: 1 exactly, 0 not at all.
    struct Alignment: Equatable {
        var shift: Double
        var scale: Double
        var pivot: Double
        var agreement: Double

        func place(_ time: Double) -> Double { pivot + (time - pivot) * scale + shift }
    }

    /// Each section's lines, from when they are sung in the recording the score was heard in.
    /// Nil when too few lines have times, or the times do not line up with the score, as
    /// when the score has been rewritten or comes from another recording.
    static func placed(_ times: [Double?], syllables: [Int], on sections: [ScoreSection], score abc: String) -> [Range<Int>]? {
        // The right song's times follow its score at 0.6 or more; another song's reach about 0.3.
        guard let timeline = Timeline(abc, sections: sections), let alignment = timeline.align(times, syllables: syllables),
              alignment.agreement >= 0.45 else { return nil }
        let known = times.indices.compactMap { index in times[index].map { (index, alignment.place($0)) } }
        var placed: [Int?] = Array(repeating: nil, count: times.count)
        for (position, (index, start)) in known.enumerated() {
            // Most of the notes sung before the next line say where a line is; a pickup does not.
            let next = position + 1 < known.count ? known[position + 1].1 : .infinity
            let sung = timeline.onsets.filter { $0 >= start - 0.25 && $0 < min(next, start + 10) - 0.25 }
            if sung.isEmpty {
                // A line timed into a gap belongs with the nearest note sung.
                guard let nearest = timeline.onsets.min(by: { abs($0 - start) < abs($1 - start) }) else { continue }
                placed[index] = timeline.section(at: nearest)
            } else {
                var counts: [Int: Int] = [:]
                for onset in sung { counts[timeline.section(at: onset), default: 0] += 1 }
                placed[index] = counts.max { ($0.value, -$0.key) < ($1.value, -$1.key) }?.key
            }
        }
        // Lines without times go with the line before, and the sections run in order.
        var owner: [Int] = [], last = placed.compactMap { $0 }.first ?? 0
        for value in placed {
            last = max(last, value ?? last)
            owner.append(last)
        }
        return ranges(sections.indices.map { section in
            guard let first = owner.firstIndex(of: section), let end = owner.lastIndex(of: section) else { return nil }
            return first..<end + 1
        }, count: times.count)
    }

    /// The score's vocal line in seconds at its own tempo, with its sections.
    struct Timeline {
        /// Every sung note's start; a tied note starts once.
        var onsets: [Double] = []
        /// Stretches of singing: sung notes, with breaths under half a second closed up.
        var spans: [(Double, Double)] = []
        /// Each section's start, matching `sections(of:)`.
        var starts: [Double]

        init?(_ abc: String, sections: [ScoreSection]) {
            guard let score = try? Score(abc), score.voices.indices.contains(score.vocal) else { return nil }
            let unit = LyricTiming.secondsPerUnit(abc, unit: score.unit)
            var marks = score.sections.map { Double($0.start) * unit }
            if sections.first?.name == "" { marks.insert(0, at: 0) }
            guard marks.count == sections.count else { return nil }
            starts = marks
            let notes = score.voices[score.vocal].notes
            for (index, note) in notes.enumerated() where note.pitch != nil {
                let (start, end) = (Double(note.start) * unit, Double(note.end) * unit)
                if !(index > 0 && notes[index - 1].tie && notes[index - 1].pitch != nil) { onsets.append(start) }
                if let last = spans.last, start - last.1 < 0.5 { spans[spans.count - 1].1 = max(last.1, end) } else { spans.append((start, end)) }
            }
            guard onsets.count >= 8 else { return nil }
        }

        func section(at time: Double) -> Int { starts.lastIndex { $0 <= time + 0.001 } ?? 0 }

        /// The shift and stretch that line the lyrics up with the score's singing. Each line
        /// is taken to last about as long as its syllables take to sing, and the fit is the
        /// correlation of when lines are sung with when the score sings: being sung almost
        /// everywhere earns nothing, so the gaps between phrases and sections decide it.
        /// A lyric file is often a second or two off the recording, and a transcribed
        /// tempo can be a beat a minute off the recording's, which adds up over a song.
        func align(_ times: [Double?], syllables: [Int]) -> Alignment? {
            let timed = times.indices.compactMap { index in times[index].map { ($0, index < syllables.count ? syllables[index] : 8) } }
            guard timed.count >= 3, timed.count * 2 >= times.count, let pivot = timed.first?.0, let length = spans.last?.1 else { return nil }
            // Singing, a tenth of a second at a time, to a little past the last note.
            let step = 0.1, count = Int((length + 10) / step)
            var singing = [Bool](repeating: false, count: count)
            for span in spans { for index in Int(span.0 / step)...min(count - 1, Int(span.1 / step)) { singing[index] = true } }
            let sung = Double(singing.filter { $0 }.count), samples = Double(count)
            let lines = timed.indices.map { index in
                let (start, count) = timed[index]
                let next = index + 1 < timed.count ? timed[index + 1].0 : .infinity
                return (start, min(next, start + min(8, max(1, 0.45 * Double(count) + 0.3))))
            }
            func agreement(_ shift: Double, _ scale: Double) -> Double {
                var both = 0, voiced = 0
                for (start, end) in lines {
                    let first = max(0, Int(((pivot + (start - pivot) * scale + shift) / step).rounded()))
                    let last = min(count, Int(((pivot + (end - pivot) * scale + shift) / step).rounded()))
                    guard first < last else { continue }
                    for index in first..<last where singing[index] { both += 1 }
                    voiced += last - first
                }
                let (x, xy) = (Double(voiced), Double(both))
                let spread = (samples * x - x * x) * (samples * sung - sung * sung)
                return spread > 0 ? (samples * xy - x * sung) / spread.squareRoot() : 0
            }
            var best = Alignment(shift: 0, scale: 1, pivot: pivot, agreement: -1)
            func consider(_ shift: Double, _ scale: Double) {
                let value = agreement(shift, scale)
                // Ties go to the smaller change.
                if value > best.agreement + 1e-9 || (abs(value - best.agreement) <= 1e-9 && abs(shift) + abs(scale - 1) * 100 < abs(best.shift) + abs(best.scale - 1) * 100) {
                    best = Alignment(shift: shift, scale: scale, pivot: pivot, agreement: value)
                }
            }
            for scale in stride(from: 0.98, through: 1.0201, by: 0.005) {
                for shift in stride(from: -15.0, through: 15.0, by: 0.2) { consider(shift, scale) }
            }
            let (shift, scale) = (best.shift, best.scale)
            for fine in stride(from: max(0.98, scale - 0.004), through: min(1.0201, scale + 0.0041), by: 0.001) {
                for nudge in stride(from: shift - 0.3, through: shift + 0.3, by: 0.05) { consider(nudge, fine) }
            }
            return best
        }
    }

    // MARK: Lyrics

    struct Line: Equatable {
        var text: String
        var syllables: Int
        /// The line follows a blank line.
        var opensVerse: Bool
        /// The line follows a section label.
        var opensSection: Bool
        /// The name in the label it follows, or the one before it: "Chorus" for `[Chorus]`.
        var label = ""
    }

    static func lines(of lyrics: String) -> (lines: [Line], labelled: Bool) {
        var lines: [Line] = [], labelled = false, verse = true, section = false, label = ""
        for raw in lyrics.components(separatedBy: .newlines) {
            let text = raw.trimmed
            if text.isEmpty { verse = true; continue }
            if isLabel(text) {
                labelled = true; section = true; verse = true
                label = String(text.dropFirst().dropLast()).trimmed
                continue
            }
            lines.append(Line(text: text, syllables: syllables(text), opensVerse: verse, opensSection: section, label: label))
            verse = false; section = false
        }
        return (lines, labelled)
    }

    /// A close count of sung syllables. Words in parentheses are backing vocals
    /// and are left out; kana, kanji and hangul count one each.
    /// `language` names the lyrics' language in English. Only English drops a silent final e;
    /// a Japanese kanji is counted as the two morae most of them are sung on.
    static func syllables(_ text: String, language: String = "English") -> Int {
        let english = language.lowercased().hasPrefix("english")
        let kanji = language.lowercased().hasPrefix("japanese") ? 2 : 1
        let sung = text.replacingPattern(#"\([^)]*\)"#, with: " ")
        let smallKana = Set("ぁぃぅぇぉゃゅょゎゕゖァィゥェォャュョヮヵヶ".unicodeScalars)
        var count = 0
        for word in sung.split(whereSeparator: { $0.isWhitespace || "-–—/".contains($0) }) {
            var latin = "", digits = false
            for scalar in word.unicodeScalars {
                switch scalar.value {
                case 0x3040...0x30FF: if !smallKana.contains(scalar), scalar != "・" { count += 1 }
                case 0x3400...0x4DBF, 0x4E00...0x9FFF: count += kanji
                case 0xAC00...0xD7AF: count += 1
                default:
                    if CharacterSet.letters.contains(scalar) { latin.unicodeScalars.append(scalar) }
                    else if CharacterSet.decimalDigits.contains(scalar) { digits = true }
                }
            }
            count += latin.isEmpty ? (digits ? 1 : 0) : latinSyllables(latin.lowercased(), english: english)
        }
        return count
    }

    private static func latinSyllables(_ word: String, english: Bool) -> Int {
        let vowels = Set("aeiouyàáâãäåæèéêëìíîïòóôõöøùúûüÿœ")
        var groups = 0, previous = false
        for character in word {
            let vowel = vowels.contains(character)
            if vowel && !previous { groups += 1 }
            previous = vowel
        }
        // A silent final e, as in "make" or "close", but not "little".
        if english, groups > 1, word.hasSuffix("e"), !word.hasSuffix("le"), !word.hasSuffix("ee") { groups -= 1 }
        return max(1, groups)
    }

    // MARK: The score

    struct ScoreSection: Equatable {
        var name: String
        var start: Double
        var notes: Int
    }

    /// The score's sections with the notes its vocal line begins in each. Empty
    /// when the score has no `%` section comments.
    static func sections(of score: String, tempo: Double = 1) -> [ScoreSection] {
        let header = score.components(separatedBy: .newlines)
        func field(_ key: String) -> String? {
            header.first { $0.hasPrefix(key + ":") }.map { String($0.dropFirst(key.count + 1)).trimmed }
        }
        func fraction(_ text: String) -> Double? {
            let parts = text.split(separator: "/").compactMap { Double(String($0).trimmed) }
            return parts.count == 2 && parts[1] > 0 ? parts[0] / parts[1] : parts.count == 1 ? parts[0] : nil
        }
        let meter = field("M").flatMap { $0 == "C" ? 1 : $0 == "C|" ? 1 : fraction($0) } ?? 1
        let unit = field("L").flatMap(fraction) ?? 0.125
        // Q:1/4=94, or Q:94 in units of L.
        let marks = field("Q")?.split(separator: "=").map(String.init) ?? []
        let beat = marks.count == 2 ? fraction(marks[0]) ?? 0.25 : unit
        let perMinute = marks.last.flatMap { Double($0.trimmed) } ?? 120
        let barSeconds = meter / beat * 60 / max(1, perMinute) / max(0.1, tempo)

        let voices = header.filter { $0.hasPrefix("V:") }.compactMap { $0.dropFirst(2).split(separator: " ").first.map(String.init) }
        let vocal = voices.first { $0.localizedCaseInsensitiveContains("vocal") } ?? voices.first

        var sections: [ScoreSection] = [], voice = voices.first, bars = 0, tied = false, named = false
        for raw in header {
            let line = raw.trimmed
            if line.hasPrefix("%%") || line.isEmpty { continue }
            if line.hasPrefix("%") {
                let name = String(line.dropFirst()).trimmed
                if name.matchesPattern(#"^[\p{L}][\p{L}\d \-]*$"#) {
                    sections.append(ScoreSection(name: name.lowercased(), start: Double(bars) * barSeconds, notes: 0))
                    named = true
                }
                continue
            }
            if line.hasPrefix("V:") { voice = line.dropFirst(2).split(separator: " ").first.map(String.init); continue }
            if line.matchesPattern(#"^[A-Za-z]:"#) || voice != vocal { continue }
            if sections.isEmpty { sections.append(ScoreSection(name: "", start: 0, notes: 0)) }
            let music = line.replacingPattern(#""[^"]*"|![^!]*!|\+[^+]*\+|\{[^}]*\}|\[[A-Za-z]:[^\]]*\]|%.*$"#, with: " ")
            for measure in music.split(separator: "|").map({ $0.trimmingCharacters(in: CharacterSet(charactersIn: ":] ")) }) where !measure.isEmpty {
                if let rest = measure.firstMatch(of: #/^Z(\d*)$/#) { bars += Int(rest.1) ?? 1 } else { bars += 1 }
            }
            for token in music.matches(of: #/(\[[^\]]*\]|[_^=]*[A-Ga-g][,']*|[zx])[\d\/]*(-?)/#) {
                let rest = token.1 == "z" || token.1 == "x"
                if !rest, !tied { sections[sections.count - 1].notes += 1 }
                tied = !rest && !token.2.isEmpty
            }
        }
        return named ? sections : []
    }
}
