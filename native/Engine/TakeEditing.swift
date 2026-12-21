import AVFoundation

extension MusicRender {
    // ACE emits incremental full ABC snapshots. Only the final one is authoritative.
    static func lastScore(_ events: Data) -> String {
        for line in events.split(separator: 10).reversed() {
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  entry["event"] as? String == "abc", let text = entry["text"] as? String,
                  !text.trimmed.isEmpty else { continue }
            return text
        }
        return ""
    }
}

private func outputFile(_ url: URL, channels: Int) throws -> AVAudioFile {
    try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 48000, AVNumberOfChannelsKey: channels,
        AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false])
}

enum MelodySound {
    // A quiet bell-like lead and softer accompaniment, synthesized locally.
    static func write(_ abc: String, to url: URL) throws {
        let score = try Score(abc)
        let unit = LyricTiming.secondsPerUnit(abc, unit: score.unit)
        let length = min(600, Double(score.length) * unit)
        let file = try outputFile(url, channels: 1)
        guard length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                frameCapacity: AVAudioFrameCount(length * 48000)), let samples = buffer.floatChannelData?[0] else {
            throw ServiceError("No playable melody in this score.")
        }
        buffer.frameLength = buffer.frameCapacity
        samples.initialize(repeating: 0, count: Int(buffer.frameLength))
        var sounded = false
        for (index, voice) in score.voices.enumerated() {
            let level = index == score.vocal ? 0.38 : 0.16
            for note in voice.notes {
                guard let pitch = note.pitch, (0...127).contains(pitch.midi) else { continue }
                let start = Int(min(length, Double(note.start) * unit) * 48000)
                let end = Int(min(length, Double(note.end) * unit) * 48000)
                guard start >= 0, end > start else { continue }
                sounded = true
                let step = 2 * Double.pi * 440 * pow(2, Double(pitch.midi - 69) / 12) / 48000
                for i in start..<end {
                    let t = Double(i - start)
                    let envelope = min(1, t / 320, Double(end - i) / 1200) * exp(-t / 48000)
                    let tone = sin(step * t) + 0.22 * sin(2 * step * t)
                    samples[i] += Float(level * tone * envelope)
                }
            }
        }
        guard sounded else { throw ServiceError("ACE wrote only rests. Try another melody.") }
        try file.write(from: buffer)
    }
}

struct TakePatch: Codable, Equatable {
    let audio: String
    let start: Double
    let end: Double

    // Copy original frames outside the selection. Crossfades are entirely inside it.
    func apply(original: URL, replacement: URL, to url: URL) throws {
        let a = try AVAudioFile(forReading: original), b = try AVAudioFile(forReading: replacement)
        let format = a.processingFormat
        let first = Int((start * 48000).rounded()), last = Int((end * 48000).rounded())
        guard format.sampleRate == 48000, format.channelCount == b.processingFormat.channelCount,
              b.processingFormat.sampleRate == 48000, first >= 0, last > first, last <= min(a.length, b.length),
              let x = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65536),
              let y = AVAudioPCMBuffer(pcmFormat: b.processingFormat, frameCapacity: 65536) else {
            throw ServiceError("The new performance did not cover this range. Try a shorter selection.")
        }
        let output = try outputFile(url, channels: Int(format.channelCount))
        let fade = Float(max(1, min(1920, (last - first) / 2)))
        b.framePosition = AVAudioFramePosition(first)
        while a.framePosition < a.length {
            let offset = Int(a.framePosition)
            try a.read(into: x)
            guard x.frameLength > 0 else { throw ServiceError("Incomplete original take.") }
            let lo = max(offset, first), hi = min(offset + Int(x.frameLength), last)
            if hi > lo {
                try b.read(into: y, frameCount: AVAudioFrameCount(hi - lo))
                guard Int(y.frameLength) == hi - lo, let src = y.floatChannelData,
                      let dst = x.floatChannelData else { throw ServiceError("Incomplete replacement audio.") }
                for ch in 0..<Int(format.channelCount) {
                    for i in lo..<hi {
                        let amount = min(1, Float(min(i - first, last - 1 - i)) / fade)
                        dst[ch][i - offset] += amount * (src[ch][i - lo] - dst[ch][i - offset])
                    }
                }
            }
            try output.write(from: x)
        }
    }
}

/// Capture the original bounds at mouse-down so a moving edge never changes the drag target.
struct RepairDrag {
    enum Target { case left, right, move, draw }
    let target: Target
    let start, end, duration, anchor, scale: Double

    init(start: Double, end: Double, duration: Double, scale: Double, x: Double) {
        self.start = start
        self.end = end
        self.duration = duration
        self.scale = scale
        anchor = min(duration, max(0, x / scale))
        let left = start * scale, right = end * scale
        let inside = min(4, (right - left) / 4)
        if x >= left - 14 && x <= left + inside { target = .left }
        else if x <= right + 14 && x >= right - inside { target = .right }
        else if x > left && x < right { target = .move }
        else { target = .draw }
    }

    func bounds(translation: Double) -> (Double, Double) {
        let delta = translation / scale
        switch target {
        case .left: return (max(0, min(end - 0.5, start + delta)), end)
        case .right: return (start, min(duration, max(start + 0.5, end + delta)))
        case .move:
            let shift = min(duration - end, max(-start, delta))
            return (start + shift, end + shift)
        case .draw:
            let point = min(duration, max(0, anchor + delta))
            let low = min(duration - 0.5, min(anchor, point))
            return (low, max(low + 0.5, max(anchor, point)))
        }
    }
}

struct RepairViewport: Equatable {
    let duration: Double
    let offset: Double
    let span: Double
    init(duration: Double, center: Double, span: Double) {
        self.duration = duration
        self.span = min(duration, max(1, span))
        offset = min(duration - self.span, max(0, center - self.span / 2))
    }

    func zoom(_ seconds: Double, start: Double, end: Double) -> Self {
        let middle = offset + span / 2
        let focus = seconds < (end - start) * 1.15
            ? (abs(middle - end) < abs(middle - start) ? end : start)
            : (start + end) / 2
        return Self(duration: duration, center: focus, span: seconds)
    }

    // Read only the visible PCM. The library's 300 peaks lose syllable-level detail.
    func peaks(_ url: URL) throws -> [Double] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let rate = format.sampleRate
        let first = Int64(offset * rate)
        let count = min(file.length - first, Int64(span * rate))
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32768),
              let data = buffer.floatChannelData else { return [] }
        file.framePosition = first
        var peaks = [Double](repeating: 0, count: 512)
        var index: Int64 = 0
        while index < count {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(32768, count - index)))
            guard buffer.frameLength > 0 else { break }
            for channel in 0..<Int(format.channelCount) {
                let samples = data[channel]
                for i in 0..<Int(buffer.frameLength) {
                    let bin = Int((index + Int64(i)) * 512 / count)
                    peaks[bin] = max(peaks[bin], Double(abs(samples[i])))
                }
            }
            index += Int64(buffer.frameLength)
        }
        return peaks
    }
}
