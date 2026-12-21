import AVFoundation
import Foundation

/// Objective checks on a re-transcribed performance. Missing evidence stays missing.
struct TakeRating: Codable, Equatable {
    var melody: Int?
    var lyrics: Int?
    var presence: Int?

    var score: Int? {
        let values = [(melody, 5), (lyrics, 4), (presence, 1)]
        let weight = values.reduce(0) { $0 + ($1.0 == nil ? 0 : $1.1) }
        guard weight > 0 else { return nil }
        return values.reduce(0) { $0 + ($1.0 ?? 0) * $1.1 } / weight
    }

    /// Compare the voice every 100 ms. Allow a small timing offset and octave changes.
    static func melodyMatch(_ expected: String, _ heard: String) -> Int? {
        func samples(_ abc: String) -> [Int]? {
            guard let score = try? Score(abc) else { return nil }
            let step = LyricTiming.secondsPerUnit(abc, unit: score.unit) * 10
            guard step.isFinite, step > 0 else { return nil }
            var pitches = Array(repeating: -1, count: 9000)
            for note in score.voices[score.vocal].notes {
                guard let pitch = note.pitch else { continue }
                let start = Int(min(9000, Double(note.start) * step))
                let end = Int(min(9000, Double(note.end) * step))
                for i in start..<end { pitches[i] = pitch.pitchClass }
            }
            return pitches
        }
        guard let a = samples(expected), let b = samples(heard) else { return nil }
        let count = a.filter { $0 >= 0 }.count
        guard count > 0 else { return nil }
        var best = 0
        // A model can add a pickup before singing. Align first sung notes as
        // well as file starts, but never stretch a rushed or shortened melody.
        let onset = (b.firstIndex { $0 >= 0 } ?? 0) - (a.firstIndex { $0 >= 0 } ?? 0)
        var offsets = Set(-10...10)
        if abs(onset) <= 80 { offsets.formUnion((onset - 10)...(onset + 10)) }
        for offset in offsets {
            var hits = 0
            for i in a.indices where a[i] >= 0 && b.indices.contains(i + offset) && a[i] == b[i + offset] { hits += 1 }
            best = max(best, hits)
        }
        return 100 * best / count
    }

    /// Longest common subsequence, counting repeated words only once per occurrence.
    static func lyricMatch(_ expected: String, _ heard: [String]) -> Int? {
        let text = expected.replacingPattern(#"\[[^\]]*\]|\([^)]*\)"#, with: " ")
        let a = text.split(whereSeparator: \.isWhitespace).map { LyricTiming.normalized(String($0)) }.filter { !$0.isEmpty }
        let b = heard.map(LyricTiming.normalized).filter { !$0.isEmpty }
        guard !a.isEmpty, !b.isEmpty, a.count <= 3000, b.count <= 4000 else { return nil }
        var row = Array(repeating: 0, count: b.count + 1)
        for word in a {
            var last = 0
            for i in b.indices {
                let before = row[i + 1]
                row[i + 1] = word == b[i] ? last + 1 : max(row[i], before)
                last = before
            }
        }
        return 100 * row[b.count] / a.count
    }

    /// Fraction of active vocal windows within 12 dB of the backing or louder.
    /// This is a mix balance proxy, not a judgement of the singer.
    static func vocalPresence(vocals: URL, backing: URL) throws -> Int? {
        let a = try AVAudioFile(forReading: vocals), b = try AVAudioFile(forReading: backing)
        guard a.processingFormat == b.processingFormat, a.length == b.length,
              let x = AVAudioPCMBuffer(pcmFormat: a.processingFormat, frameCapacity: 12000),
              let y = AVAudioPCMBuffer(pcmFormat: b.processingFormat, frameCapacity: 12000) else { return nil }
        func power(_ buffer: AVAudioPCMBuffer) -> Double {
            guard let samples = buffer.floatChannelData else { return 0 }
            var energy = 0.0
            for c in 0..<Int(buffer.format.channelCount) {
                for i in 0..<Int(buffer.frameLength) {
                    let value = Double(samples[c][i])
                    energy += value * value
                }
            }
            return energy / Double(buffer.frameLength) / Double(buffer.format.channelCount)
        }
        var active = 0, clear = 0
        while a.framePosition < a.length {
            try a.read(into: x); try b.read(into: y)
            guard x.frameLength > 0, x.frameLength == y.frameLength else { return nil }
            let voice = power(x)
            if voice > 0.0001 {
                active += 1
                if voice * 15.849 >= power(y) { clear += 1 }
            }
        }
        return active == 0 ? nil : clear * 100 / active
    }
}
