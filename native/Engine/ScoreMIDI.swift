import Foundation

/// Standard MIDI format 1, one tempo map and a separate track per written voice.
extension Score {
    func midiFile(abc: String, program: UInt8 = 0) throws -> Data {
        let resolution = 480
        let quarter = LyricTiming.secondsPerUnit(abc, unit: Meter(beats: 1, unit: 4))
        guard quarter.isFinite, quarter > 0 else { throw ServiceError("Check the score tempo.") }
        let tempo = min(0xffffff, max(1, Int((quarter * 1_000_000).rounded())))
        func bytes(_ value: Int, _ count: Int) -> [UInt8] {
            (0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        }
        func tick(_ units: Int) -> Int {
            Int((Double(units) * Double(unit.beats) * 4 * Double(resolution) / Double(unit.unit)).rounded())
        }
        func variable(_ value: Int) -> [UInt8] {
            var n = value, result = [UInt8(value & 127)]
            while n >= 128 { n >>= 7; result.insert(UInt8(n & 127) | 128, at: 0) }
            return result
        }
        typealias Event = (time: Int, data: [UInt8])
        func meta(_ code: UInt8, _ value: String) -> [UInt8] {
            [255, code] + variable(value.utf8.count) + Array(value.utf8)
        }
        func chunk(_ events: [Event]) -> [UInt8] {
            var body = [UInt8](), prev = 0
            for event in events.sorted(by: { $0.time < $1.time }) {
                body += variable(event.time - prev)
                body += event.data
                prev = event.time
            }
            body += variable(max(0, tick(length) - prev)) + [255, 47, 0]
            return Array("MTrk".utf8) + bytes(body.count, 4) + body
        }
        var file = Array("MThd".utf8) + [0,0,0,6,0,1]
        file += bytes(voices.count + 1, 2) + bytes(resolution, 2)
        var events: [Event] = [(0, [255, 81, 3] + bytes(tempo, 3))]
        for mark in meters where mark.value.unit.nonzeroBitCount == 1 && mark.value.beats < 256 {
            events.append((tick(mark.start), [255, 88, 4, UInt8(mark.value.beats), UInt8(mark.value.unit.trailingZeroBitCount), 24, 8]))
        }
        for section in sections { events.append((tick(section.start), meta(6, section.value))) }
        file += chunk(events)
        for (i, voice) in voices.enumerated() {
            let channel = UInt8(i % 15 >= 9 ? i % 15 + 1 : i % 15)
            events = [(0, meta(3, voice.id)), (0, [192 + channel, i == vocal ? program : 0])]
            for chord in voice.chords { events.append((tick(chord.start), meta(1, chord.value))) }
            var n = 0
            while n < voice.notes.count {
                let note = voice.notes[n]
                n += 1
                guard let pitch = note.pitch, (0...127).contains(pitch.midi) else { continue }
                while n < voice.notes.count && voice.notes[n-1].tie && voice.notes[n].pitch == pitch { n += 1 }
                let start = tick(note.start), finish = max(start + 1, tick(voice.notes[n-1].end))
                events.append((start, [144 + channel, UInt8(pitch.midi), i == vocal ? 94 : 62]))
                events.append((finish, [128 + channel, UInt8(pitch.midi), 0]))
            }
            file += chunk(events)
        }
        return Data(file)
    }
}
