import Foundation

/// A score as timed notes, so it can be changed as music (its mode, its metre, its
/// chords) and written back as ABC laid out the way the transcriber writes it: a
/// `% section` comment, then up to four bars of each voice in turn. Times and
/// lengths count the score's L: unit.
struct Score: Equatable {
    struct Pitch: Hashable {
        /// Diatonic steps above C0: ABC's `C` is 28 and `c` is 35.
        var step: Int
        /// Semitones above (sharp) or below (flat) the natural note.
        var alter: Int

        private static let naturals = [0, 2, 4, 5, 7, 9, 11]
        static let letters = Array("CDEFGAB")

        var letter: Int { (step % 7 + 7) % 7 }
        var octave: Int { (step - letter) / 7 }
        var midi: Int { 12 * (octave + 1) + Self.naturals[letter] + alter }
        var pitchClass: Int { (midi % 12 + 12) % 12 }
        /// As in a chord symbol or key: "C", "F#", "Bb".
        var name: String { String(Self.letters[letter]) + String(repeating: alter > 0 ? "#" : "b", count: abs(alter)) }

        init(step: Int, alter: Int) { self.step = step; self.alter = alter }

        /// A note name as in a chord symbol or key, such as "F#" or "Bb".
        init?<S: StringProtocol>(name: S) {
            guard let first = name.first, let letter = Self.letters.firstIndex(of: first) else { return nil }
            let marks = name.dropFirst()
            guard marks.allSatisfy({ $0 == "#" || $0 == "b" }) else { return nil }
            self.init(step: letter, alter: marks.reduce(0) { $0 + ($1 == "#" ? 1 : -1) })
        }

        /// The pitch moved by a number of letters and semitones, spelled from its new letter.
        func moved(steps: Int, semitones: Int) -> Pitch {
            var moved = Pitch(step: step + steps, alter: 0)
            moved.alter = midi + semitones - moved.midi
            return moved
        }
    }

    struct Note: Equatable {
        var start: Int
        var length: Int
        /// Nil for a rest.
        var pitch: Pitch?
        /// Held on into the next note.
        var tie = false
        var end: Int { start + length }
    }

    struct Meter: Equatable {
        var beats: Int
        var unit: Int
        var text: String { "\(beats)/\(unit)" }

        init(beats: Int, unit: Int) { self.beats = beats; self.unit = unit }

        init?(_ text: String) {
            let text = text.trimmed
            if text == "C" { self.init(beats: 4, unit: 4); return }
            if text == "C|" { self.init(beats: 2, unit: 2); return }
            let parts = text.split(separator: "/").compactMap { Int(String($0).trimmed) }
            guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return nil }
            self.init(beats: parts[0], unit: parts[1])
        }
    }

    struct Key: Equatable {
        var tonic: Pitch
        /// "" for major, "m" for minor, or a mode such as "dor".
        var mode: String

        private static let modes = ["": 0, "m": -3, "dor": -2, "phr": -4, "lyd": 1, "mix": -1, "loc": -5]
        /// Each letter's major key on the circle of fifths, C to B: sharps positive, flats negative.
        private static let letterFifths = [0, 2, 4, -1, 1, 3, 5]
        /// The order sharps are added in: F C G D A E B.
        private static let sharpOrder = [3, 0, 4, 1, 5, 2, 6]

        init(tonic: Pitch, mode: String) { self.tonic = tonic; self.mode = mode }

        /// "Dm", "F#", "Bbmaj", "Amin", "E dorian".
        init?(_ text: String) {
            guard let match = text.firstMatch(of: #/^\s*([A-G][#b]?)\s*([A-Za-z]*)/#), let tonic = Pitch(name: match.1) else { return nil }
            let word = match.2.lowercased()
            switch word.prefix(3) {
            case "", "maj", "ion": mode = ""
            case "m", "min", "aeo": mode = "m"
            case "dor", "phr", "lyd", "mix", "loc": mode = String(word.prefix(3))
            default: return nil
            }
            self.tonic = tonic
        }

        var text: String { tonic.name + mode }
        var isMajor: Bool { mode == "" }
        var isMinor: Bool { mode == "m" }
        /// The major key with the same notes: itself, or a minor key's third.
        var relativeMajor: Pitch { isMinor ? tonic.moved(steps: 2, semitones: 3) : tonic }

        /// What the key signature does to a letter (0 is C): +1 sharp, -1 flat.
        func alteration(of letter: Int) -> Int {
            let fifths = Self.letterFifths[tonic.letter] + 7 * tonic.alter + (Self.modes[mode] ?? 0)
            if fifths > 0 { return Self.sharpOrder.prefix(min(fifths, 7)).contains(letter) ? 1 : 0 }
            if fifths < 0 { return Self.sharpOrder.reversed().prefix(min(-fifths, 7)).contains(letter) ? -1 : 0 }
            return 0
        }
    }

    struct Timed<Value: Equatable>: Equatable {
        var start: Int
        var value: Value
    }

    struct Voice: Equatable {
        var id: String
        var notes: [Note] = []
        /// Chord symbols written above the notes, such as "Am" or "G/B".
        var chords: [Timed<String>] = []
    }

    struct Bar: Equatable {
        var start: Int
        var length: Int
        var end: Int { start + length }
    }

    /// The header as written, up to its K: line. M: and K: are rewritten from `meters` and `keys`.
    var header: [String]
    /// The L: unit, as a fraction of a whole note.
    var unit: Meter
    var meters: [Timed<Meter>]
    var keys: [Timed<Key>]
    /// `% verse`, `% chorus`: where each section starts.
    var sections: [Timed<String>]
    var voices: [Voice]
    var length: Int

    /// A score Moonshift cannot rewrite says why, in words for the person who asked.
    static func unsupported(_ reason: String) -> ServiceError {
        ServiceError("Moonshift can't rewrite this score: \(reason).")
    }

    // MARK: Reading

    init(_ abc: String) throws {
        var reader = Reader()
        try reader.read(abc)
        guard let key = reader.key else { throw Self.unsupported("it has no key (K:) line") }
        header = reader.header
        unit = reader.unit
        meters = reader.meters
        keys = reader.keys.isEmpty ? [Timed(start: 0, value: key)] : reader.keys
        sections = reader.sections
        voices = reader.voices
        length = reader.cursors.max() ?? 0
        guard length > 0 else { throw Self.unsupported("it has no notes") }
        // A change written after the last note has nothing to change.
        keys = keys.enumerated().filter { $0.offset == 0 || $0.element.start < length }.map(\.element)
        meters = meters.enumerated().filter { $0.offset == 0 || $0.element.start < length }.map(\.element)
        _ = try bars()
    }

    private struct Reader {
        var header: [String] = []
        var unit = Meter(beats: 1, unit: 8)
        var key: Key?
        var meters: [Timed<Meter>] = []
        var keys: [Timed<Key>] = []
        var sections: [Timed<String>] = []
        var voices: [Voice] = []
        var cursors: [Int] = []
        var voiceMeters: [Meter] = []
        var voiceKeys: [Key] = []
        var current = 0
        /// Accidentals written earlier in the bar, by step: they hold until the bar line.
        var accidentals: [Int: Int] = [:]

        mutating func read(_ abc: String) throws {
            var lines = abc.components(separatedBy: .newlines)[...]
            var meter = Meter(beats: 4, unit: 4), givenUnit: Meter?
            var declared: [String] = []
            while let raw = lines.popFirst() {
                let line = raw.trimmed
                if line.isEmpty { continue }
                header.append(line)
                if line.hasPrefix("M:") {
                    guard let value = Meter(String(line.dropFirst(2))) else { throw Score.unsupported("its time signature is \(line.dropFirst(2))") }
                    meter = value
                } else if line.hasPrefix("L:") {
                    guard let value = Meter(String(line.dropFirst(2))) else { throw Score.unsupported("its note length is \(line.dropFirst(2))") }
                    givenUnit = value
                } else if line.hasPrefix("V:"), let id = Self.voiceID(line) {
                    declared.append(id)
                } else if line.hasPrefix("K:") {
                    guard let value = Key(String(line.dropFirst(2))) else { throw Score.unsupported("its key is \(line.dropFirst(2))") }
                    key = value
                    break
                }
            }
            guard let key else { return }
            // ABC's default unit: a sixteenth below 3/4, an eighth otherwise.
            unit = givenUnit ?? (Double(meter.beats) / Double(meter.unit) < 0.75 ? Meter(beats: 1, unit: 16) : Meter(beats: 1, unit: 8))
            meters = [Timed(start: 0, value: meter)]
            keys = [Timed(start: 0, value: key)]
            for id in declared { _ = voice(id, meter: meter, key: key) }

            for raw in lines {
                let line = raw.trimmed
                if line.isEmpty || line.hasPrefix("%%") { continue }
                if line.hasPrefix("%") {
                    let name = String(line.dropFirst()).trimmed
                    if name.matchesPattern(#"^[\p{L}][\p{L}\d \-]*$"#) { sections.append(Timed(start: cursors.max() ?? 0, value: name)) }
                    continue
                }
                if line.hasPrefix("V:") {
                    guard let id = Self.voiceID(line) else { continue }
                    current = voice(id, meter: meters[0].value, key: keys[0].value)
                    accidentals = [:]
                    continue
                }
                if let field = line.firstMatch(of: #/^([A-Za-z]):(.*)$/#) {
                    try apply(String(field.1), String(field.2))
                    continue
                }
                // Music before any voice is named belongs to one of its own.
                if voices.isEmpty { current = voice("1", meter: meters[0].value, key: keys[0].value) }
                try music(Array(line))
            }
        }

        static func voiceID(_ line: String) -> String? {
            line.dropFirst(2).split(separator: " ").first.map(String.init)
        }

        mutating func voice(_ id: String, meter: Meter, key: Key) -> Int {
            if let index = voices.firstIndex(where: { $0.id == id }) { return index }
            voices.append(Voice(id: id))
            cursors.append(0)
            voiceMeters.append(meter)
            voiceKeys.append(key)
            return voices.count - 1
        }

        /// A field in the body changes what follows in this voice.
        mutating func apply(_ field: String, _ value: String) throws {
            switch field {
            case "M":
                guard let meter = Meter(value) else { throw Score.unsupported("its time signature is \(value)") }
                voiceMeters[current] = meter
                Self.record(&meters, Timed(start: cursors[current], value: meter))
            case "K":
                guard let key = Key(value) else { throw Score.unsupported("its key is \(value)") }
                voiceKeys[current] = key
                Self.record(&keys, Timed(start: cursors[current], value: key))
            case "L":
                guard Meter(value) == unit else { throw Score.unsupported("its note length changes partway through") }
            default:
                // Tempo, words and other fields do not change the notes.
                break
            }
        }

        /// Each voice states a change; it is kept once.
        static func record<T: Equatable>(_ list: inout [Timed<T>], _ change: Timed<T>) {
            if let last = list.last, last.start == change.start { list[list.count - 1] = change }
            else if list.last?.value != change.value { list.append(change) }
        }

        func barLength(_ meter: Meter) throws -> Int {
            let units = meter.beats * unit.unit, per = meter.unit * unit.beats
            guard units % per == 0 else { throw Score.unsupported("a bar of \(meter.text) is not a whole number of its L: unit") }
            return units / per
        }

        mutating func add(_ length: Int, _ pitch: Pitch?, tie: Bool = false) {
            voices[current].notes.append(Note(start: cursors[current], length: length, pitch: pitch, tie: tie))
            cursors[current] += length
        }

        mutating func music(_ chars: [Character]) throws {
            var index = 0
            func number() -> Int? {
                var end = index
                while end < chars.count, chars[end].isASCII, chars[end].isNumber { end += 1 }
                defer { index = end }
                return end > index ? Int(String(chars[index..<end])) : nil
            }
            func duration() throws -> Int {
                let length = number() ?? 1
                if index < chars.count, "/<>".contains(chars[index]) { throw Score.unsupported("it has rhythms shorter than its L: unit") }
                return length
            }
            func skip(to closing: Character) {
                index += 1
                while index < chars.count, chars[index] != closing { index += 1 }
                index += 1
            }
            while index < chars.count {
                let char = chars[index]
                switch char {
                case " ", "\t", "\\", "`", ")":
                    index += 1
                case "%":
                    return
                case "\"":
                    let open = index
                    skip(to: "\"")
                    let text = String(chars[(open + 1)..<min(index - 1, chars.count)])
                    voices[current].chords.append(Timed(start: cursors[current], value: text))
                case "|", ":", "]":
                    accidentals = [:]
                    index += 1
                case "[":
                    guard index + 2 < chars.count, chars[index + 1].isLetter, chars[index + 2] == ":" else {
                        throw Score.unsupported("it has chords of several notes in one voice")
                    }
                    let open = index
                    skip(to: "]")
                    let field = String(chars[(open + 1)..<min(index - 1, chars.count)])
                    try apply(String(field.prefix(1)), String(field.dropFirst(2)))
                case "!", "+":
                    skip(to: char)
                case "{":
                    skip(to: "}")
                case "(":
                    if index + 1 < chars.count, chars[index + 1].isNumber { throw Score.unsupported("it has triplets") }
                    index += 1
                case "-":
                    if let last = voices[current].notes.indices.last, voices[current].notes[last].pitch != nil { voices[current].notes[last].tie = true }
                    index += 1
                case "Z":
                    index += 1
                    let bars = number() ?? 1, bar = try barLength(voiceMeters[current])
                    add(bars * bar, nil)
                case "z", "x":
                    index += 1
                    let length = try duration()
                    add(length, nil)
                case "^", "_", "=", "A"..."G", "a"..."g":
                    var written: Int?
                    while index < chars.count, "^_=".contains(chars[index]) {
                        written = chars[index] == "=" ? 0 : (written ?? 0) + (chars[index] == "^" ? 1 : -1)
                        index += 1
                    }
                    guard index < chars.count, let upper = chars[index].uppercased().first, let letter = Pitch.letters.firstIndex(of: upper) else {
                        throw Score.unsupported("it has an accidental without a note")
                    }
                    var octave = chars[index].isLowercase ? 5 : 4
                    index += 1
                    while index < chars.count, chars[index] == "," || chars[index] == "'" {
                        octave += chars[index] == "'" ? 1 : -1
                        index += 1
                    }
                    let step = octave * 7 + letter
                    if let written { accidentals[step] = written }
                    let alter = written ?? accidentals[step] ?? voiceKeys[current].alteration(of: letter)
                    let length = try duration()
                    var tie = false
                    if index < chars.count, chars[index] == "-" { tie = true; index += 1 }
                    add(length, Pitch(step: step, alter: alter), tie: tie)
                default:
                    throw Score.unsupported("it uses “\(char)”")
                }
            }
        }
    }

    // MARK: Bars and positions

    func barLength(_ meter: Meter) throws -> Int {
        let units = meter.beats * unit.unit, per = meter.unit * unit.beats
        guard units % per == 0 else { throw Self.unsupported("a bar of \(meter.text) is not a whole number of its L: unit") }
        return units / per
    }

    func meter(at time: Int) -> Meter { meters.last { $0.start <= time }?.value ?? meters[0].value }
    func key(at time: Int) -> Key { keys.last { $0.start <= time }?.value ?? keys[0].value }

    /// The bars from the start to the last note, each as long as the time signature in force where it starts.
    func bars() throws -> [Bar] {
        var bars: [Bar] = [], time = 0
        while time < length {
            let bar = Bar(start: time, length: try barLength(meter(at: time)))
            bars.append(bar)
            time = bar.end
        }
        return bars
    }

    /// The bars each section covers, in order. Bars before the first section belong to an unnamed one.
    func sectionBars() throws -> [(name: String, bars: Range<Int>)] {
        let bars = try bars()
        func index(of time: Int) -> Int { bars.lastIndex { $0.start <= time } ?? 0 }
        var starts = sections.map { (name: $0.value, bar: index(of: $0.start)) }
        if starts.first?.bar != 0 { starts.insert(("", 0), at: 0) }
        return starts.indices.compactMap { position in
            let end = position + 1 < starts.count ? starts[position + 1].bar : bars.count
            return starts[position].bar < end ? (starts[position].name, starts[position].bar..<end) : nil
        }
    }

    /// The voice that sings: the one named for vocals, or the first.
    var vocal: Int { voices.firstIndex { $0.id.localizedCaseInsensitiveContains("vocal") } ?? 0 }

    // MARK: Writing

    var abc: String {
        let bars = (try? bars()) ?? []
        var lines: [String] = []
        for line in header {
            if line.hasPrefix("M:") { lines.append("M:" + meters[0].value.text) }
            else if line.hasPrefix("K:") {
                if !header.contains(where: { $0.hasPrefix("M:") }) { lines.append("M:" + meters[0].value.text) }
                lines.append("K:" + keys[0].value.text)
            } else {
                lines.append(line)
            }
        }
        let pieces = voices.map { self.pieces(of: $0, in: bars) }
        let chords = voices.map { voice in
            bars.map { bar in voice.chords.filter { $0.start >= bar.start && $0.start < bar.end } }
        }
        func barOf(_ time: Int) -> Int { bars.lastIndex { $0.start <= time } ?? 0 }
        var sectionStarts: [Int: String] = [:]
        for section in sections where sectionStarts[barOf(section.start)] == nil { sectionStarts[barOf(section.start)] = section.value }

        var lastMeter = Array(repeating: meters[0].value, count: voices.count)
        var lastKey = Array(repeating: keys[0].value, count: voices.count)
        var start = 0
        while start < bars.count {
            // A block of up to four bars, ending where a section, time signature or key changes.
            var end = start + 1
            while end < bars.count, end - start < 4, sectionStarts[end] == nil,
                  meter(at: bars[end].start) == meter(at: bars[start].start), key(at: bars[end].start) == key(at: bars[start].start) {
                end += 1
            }
            if let name = sectionStarts[start] { lines.append("% " + name) }
            let blockMeter = self.meter(at: bars[start].start), blockKey = self.key(at: bars[start].start)
            for index in voices.indices {
                lines.append("V: " + voices[index].id)
                if blockMeter != lastMeter[index] { lines.append("M:" + blockMeter.text); lastMeter[index] = blockMeter }
                if blockKey != lastKey[index] { lines.append("K:" + blockKey.text); lastKey[index] = blockKey }
                var items: [String] = [], resting = 0
                func flush() {
                    if resting > 0 { items.append(resting == 1 ? "Z" : "Z\(resting)"); resting = 0 }
                }
                for bar in start..<end {
                    if let text = Self.text(pieces[index][bar], chords: chords[index][bar], bar: bars[bar], key: blockKey) {
                        flush()
                        items.append(text)
                    } else {
                        resting += 1
                    }
                }
                flush()
                lines.append(items.joined(separator: "|") + "|")
            }
            start = end
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A voice's notes cut at the bar lines, tied across them.
    private func pieces(of voice: Voice, in bars: [Bar]) -> [[Note]] {
        var result = Array(repeating: [Note](), count: bars.count)
        var bar = 0
        for note in voice.notes where note.length > 0 {
            var time = note.start
            while time < note.end {
                while bar < bars.count - 1, bars[bar].end <= time { bar += 1 }
                guard bars.indices.contains(bar), time < bars[bar].end else { break }
                let end = min(note.end, bars[bar].end)
                result[bar].append(Note(start: time, length: end - time, pitch: note.pitch, tie: note.pitch != nil && (end < note.end || note.tie)))
                time = end
            }
        }
        return result
    }

    /// One bar of a voice as ABC, or nil when it rests throughout with no chord above it.
    private static func text(_ notes: [Note], chords: [Timed<String>], bar: Bar, key: Key) -> String? {
        let cuts = Set(chords.map(\.start))
        // Rests fill the gaps, and a note under a new chord is split and tied.
        var filled: [Note] = [], time = bar.start
        for note in notes {
            if note.start > time { filled.append(Note(start: time, length: note.start - time, pitch: nil)) }
            filled.append(note)
            time = note.end
        }
        if time < bar.end { filled.append(Note(start: time, length: bar.end - time, pitch: nil)) }
        var split: [Note] = []
        for note in filled {
            var rest = note
            for cut in cuts.sorted() where cut > rest.start && cut < rest.end {
                split.append(Note(start: rest.start, length: cut - rest.start, pitch: rest.pitch, tie: rest.pitch != nil))
                rest = Note(start: cut, length: rest.end - cut, pitch: rest.pitch, tie: rest.tie)
            }
            split.append(rest)
        }
        var merged: [Note] = []
        for note in split {
            if note.pitch == nil, let last = merged.last, last.pitch == nil, !cuts.contains(note.start) {
                merged[merged.count - 1].length += note.length
            } else {
                merged.append(note)
            }
        }
        if chords.isEmpty, merged.allSatisfy({ $0.pitch == nil }) { return nil }

        var out = "", written: [Int: Int] = [:]
        for note in merged {
            for chord in chords where chord.start == note.start { out += "\"\(chord.value)\"" }
            if let pitch = note.pitch {
                // Accidentals are written out whenever the key does not give them, so any reader hears the same note.
                let clashes = written.contains { ($0.key - pitch.letter) % 7 == 0 && $0.value != pitch.alter }
                if pitch.alter != key.alteration(of: pitch.letter) || clashes {
                    out += pitch.alter == 0 ? "=" : String(repeating: pitch.alter > 0 ? "^" : "_", count: abs(pitch.alter))
                    written[pitch.step] = pitch.alter
                }
                let letter = Pitch.letters[pitch.letter]
                out += pitch.octave >= 5
                    ? String(letter).lowercased() + String(repeating: "'", count: pitch.octave - 5)
                    : String(letter) + String(repeating: ",", count: max(0, 4 - pitch.octave))
            } else {
                out += "z"
            }
            if note.length != 1 { out += "\(note.length)" }
            if note.tie { out += "-" }
        }
        return out
    }
}

// MARK: Chord symbols

/// A chord written above the score: a root, a quality, and perhaps a bass note, as in "Dmaj7/F#".
struct ChordSymbol: Equatable {
    var root: Score.Pitch
    var suffix: String
    var bass: Score.Pitch?

    /// Qualities and the intervals above the root they hold, the usual spelling of each first.
    private static let qualities: [(suffix: String, intervals: [Int])] = [
        ("", [4, 7]), ("m", [3, 7]), ("7", [4, 7, 10]), ("m7", [3, 7, 10]), ("maj7", [4, 7, 11]), ("6", [4, 7, 9]),
        ("m6", [3, 7, 9]), ("dim", [3, 6]), ("dim7", [3, 6, 9]), ("m7b5", [3, 6, 10]), ("aug", [4, 8]), ("sus4", [5, 7]),
        ("sus2", [2, 7]), ("7sus4", [5, 7, 10]), ("5", [7]), ("mmaj7", [3, 7, 11]), ("9", [4, 7, 10, 14]),
        ("maj9", [4, 7, 11, 14]), ("m9", [3, 7, 10, 14]), ("add9", [4, 7, 14]), ("madd9", [3, 7, 14]),
        ("min", [3, 7]), ("M7", [4, 7, 11]), ("min7", [3, 7, 10]), ("°", [3, 6]), ("+", [4, 8]), ("sus", [5, 7]), ("ø", [3, 6, 10]),
    ]

    init?(_ text: String) {
        guard let match = text.trimmed.wholeMatch(of: #/([A-G][#b]*)([^\/]*)(?:\/([A-G][#b]*))?/#),
              let root = Score.Pitch(name: match.1) else { return nil }
        self.root = root
        suffix = String(match.2)
        bass = match.3.flatMap { Score.Pitch(name: $0) }
    }

    var text: String { root.name + suffix + (bass.map { "/" + $0.name } ?? "") }

    /// The chord moved by a number of letters and semitones.
    func moved(steps: Int, semitones: Int) -> ChordSymbol {
        var chord = self
        chord.root = root.moved(steps: steps, semitones: semitones)
        chord.bass = bass?.moved(steps: steps, semitones: semitones)
        return chord
    }

    /// The chord with each of its notes moved by `shift` (semitones for a pitch class),
    /// renamed for the notes it then holds.
    func reshaped(_ shift: (Int) -> Int) -> ChordSymbol {
        var chord = self
        chord.root.alter += shift(root.pitchClass)
        if let bass { chord.bass?.alter += shift(bass.pitchClass) }
        guard let intervals = Self.qualities.first(where: { $0.suffix == suffix })?.intervals else { return chord }
        let moved = intervals.map { interval -> Int in
            let tone = (root.pitchClass + interval) % 12
            let distance = ((tone + shift(tone) - chord.root.pitchClass) % 12 + 12) % 12
            return interval >= 12 ? distance + 12 : distance
        }.sorted()
        chord.suffix = Self.qualities.first { $0.intervals == moved }?.suffix ?? (moved.contains(3) ? "m" : "")
        return chord
    }
}

// MARK: Remixes

extension Score {
    /// Semitones a pitch class moves when a key turns from major to minor, or minor to
    /// major, on the same tonic: the third, sixth and seventh.
    private static func moodShift(_ pitchClass: Int, in key: Key) -> Int {
        let degree = ((pitchClass - key.tonic.pitchClass) % 12 + 12) % 12
        return key.isMajor ? ([4, 9, 11].contains(degree) ? -1 : 0) : ([3, 8, 10].contains(degree) ? 1 : 0)
    }

    /// The same song in the other mode: major keys become minor and minor keys major,
    /// melody and chords together.
    func flippingMood() throws -> Score {
        guard keys.allSatisfy({ $0.value.isMajor || $0.value.isMinor }) else {
            throw Self.unsupported("its key is a mode, not major or minor")
        }
        var result = self
        for index in result.voices.indices {
            for note in result.voices[index].notes.indices {
                let written = result.voices[index].notes[note]
                guard let pitch = written.pitch else { continue }
                result.voices[index].notes[note].pitch?.alter += Self.moodShift(pitch.pitchClass, in: key(at: written.start))
            }
            for chord in result.voices[index].chords.indices {
                let timed = result.voices[index].chords[chord], tonality = key(at: timed.start)
                if let symbol = ChordSymbol(timed.value) {
                    result.voices[index].chords[chord].value = symbol.reshaped { Self.moodShift($0, in: tonality) }.text
                }
            }
        }
        result.keys = keys.map { Timed(start: $0.start, value: Key(tonic: $0.value.tonic, mode: $0.value.isMajor ? "m" : "")) }
        return result
    }

    /// Whether every bar is already in three.
    var isInThree: Bool { meters.allSatisfy { [Meter(beats: 3, unit: 4), Meter(beats: 3, unit: 8), Meter(beats: 6, unit: 8)].contains($0.value) } }

    /// The song as a waltz: each two beats become a bar of three, the first held twice
    /// as long. Bars already in three stay as they are; a beat left over fills a bar alone.
    func waltz() throws -> Score {
        guard !isInThree else { throw Self.unsupported("it is already in three") }
        let beat = try barLength(Meter(beats: 1, unit: 4))
        // Where each stretch of the old timeline goes, and how much longer it becomes there.
        var spans: [(from: Int, length: Int, to: Int, factor: Int)] = [], time = 0
        for bar in try bars() {
            guard bar.length % beat == 0 else { throw Self.unsupported("its bars are not whole beats") }
            let beats = bar.length / beat
            if beats == 3 {
                spans.append((bar.start, bar.length, time, 1))
                time += bar.length
                continue
            }
            var counted = 0
            while counted < beats {
                let start = bar.start + counted * beat
                if counted + 1 < beats {
                    spans.append((start, beat, time, 2))
                    spans.append((start + beat, beat, time + 2 * beat, 1))
                    counted += 2
                } else {
                    spans.append((start, beat, time, 3))
                    counted += 1
                }
                time += 3 * beat
            }
        }
        func place(_ old: Int) -> Int {
            var low = 0, high = spans.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if spans[middle].from <= old { low = middle } else { high = middle - 1 }
            }
            let span = spans[low]
            return span.to + (old - span.from) * span.factor
        }
        var result = self
        for index in result.voices.indices {
            result.voices[index].notes = voices[index].notes.map { note in
                Note(start: place(note.start), length: place(note.end) - place(note.start), pitch: note.pitch, tie: note.tie)
            }
            result.voices[index].chords = voices[index].chords.map { Timed(start: place($0.start), value: $0.value) }
        }
        result.sections = sections.map { Timed(start: place($0.start), value: $0.value) }
        result.keys = keys.map { Timed(start: place($0.start), value: $0.value) }
        result.meters = [Timed(start: 0, value: Meter(beats: 3, unit: 4))]
        result.length = time
        return result
    }

    /// This melody under another song's chords: each section takes the chords of the
    /// other's section of the same name (verse from verse, chorus from chorus), or of the
    /// one in the same place, moved into this key. The chords follow the bars, not the clock.
    func borrowingChords(from other: Score) throws -> Score {
        guard let source = other.voices.max(by: { $0.chords.count < $1.chords.count }), !source.chords.isEmpty else {
            throw ServiceError("That song's score has no chords to borrow. Keep its melody and harmony, then listen to it again.")
        }
        // Their relative major onto ours, so chords from a minor song stay in the scale of a major melody.
        let here = keys[0].value.relativeMajor, there = other.keys[0].value.relativeMajor
        let steps = ((here.letter - there.letter) % 7 + 7) % 7
        let semitones = ((here.pitchClass - there.pitchClass) % 12 + 12) % 12
        func moved(_ text: String) -> String { ChordSymbol(text)?.moved(steps: steps, semitones: semitones).text ?? text }

        // Each of their bars' chords, as fractions of the bar, with the chord already sounding at its start.
        let theirBars = try other.bars()
        let chords = source.chords.sorted { $0.start < $1.start }
        var barChords: [[(offset: Double, text: String)]] = [], next = 0, sounding: String?
        for bar in theirBars {
            var list: [(offset: Double, text: String)] = []
            let held = sounding
            while next < chords.count, chords[next].start < bar.end {
                if chords[next].start >= bar.start {
                    list.append((Double(chords[next].start - bar.start) / Double(bar.length), chords[next].value))
                }
                sounding = chords[next].value
                next += 1
            }
            if list.first?.offset != 0, let held { list.insert((0, held), at: 0) }
            barChords.append(list)
        }
        let theirSections = try other.sectionBars()

        let ourBars = try bars()
        var laid: [Timed<String>] = [], seen: [String: Int] = [:]
        for (position, section) in try sectionBars().enumerated() {
            let name = section.name.lowercased()
            let named = theirSections.filter { $0.name.lowercased() == name }
            let occurrence = seen[name, default: 0]
            seen[name] = occurrence + 1
            let from = named.isEmpty ? theirSections[position % theirSections.count] : named[occurrence % named.count]
            for (offset, bar) in section.bars.enumerated() {
                let target = ourBars[bar]
                for chord in barChords[from.bars.lowerBound + offset % from.bars.count] {
                    let time = target.start + min(target.length - 1, Int((chord.offset * Double(target.length)).rounded()))
                    if laid.last?.start != time { laid.append(Timed(start: time, value: moved(chord.text))) }
                }
            }
        }
        var result = self
        for index in result.voices.indices { result.voices[index].chords = [] }
        result.voices[vocal].chords = laid
        return result
    }

    // MARK: From text to text

    static func flippingMood(_ abc: String) throws -> String { try Score(abc).flippingMood().abc }

    /// The tempo rises with the song, so the waltz lasts as long as the original.
    static func waltz(_ abc: String) throws -> String {
        let score = try Score(abc), waltz = try score.waltz()
        return MusicRender.retime(waltz.abc, Double(waltz.length) / Double(score.length))
    }

    static func frankensong(melody: String, chords: String) throws -> String {
        try Score(melody).borrowingChords(from: Score(chords)).abc
    }

    /// The opening key's mode, read without parsing the notes: true for minor, false for major, nil otherwise.
    static func isMinor(_ abc: String) -> Bool? {
        guard let line = abc.components(separatedBy: .newlines).first(where: { $0.hasPrefix("K:") }),
              let key = Key(String(line.dropFirst(2))), key.isMajor || key.isMinor else { return nil }
        return key.isMinor
    }

    /// Whether every time signature in a score is in three, read without parsing the notes.
    static func isInThree(_ abc: String) -> Bool {
        let meters = abc.matches(of: #/(?m)(?:^|\[)M:\s*([^\]\n]+)/#).compactMap { Meter(String($0.1)) }
        return !meters.isEmpty && meters.allSatisfy { [Meter(beats: 3, unit: 4), Meter(beats: 3, unit: 8), Meter(beats: 6, unit: 8)].contains($0) }
    }

    /// Whether a score has chord symbols, read without parsing the notes.
    static func hasChords(_ abc: String) -> Bool {
        abc.components(separatedBy: .newlines).contains { !$0.hasPrefix("%") && !$0.matchesPattern(#"^[A-Za-z]:"#) && $0.contains("\"") }
    }
}
