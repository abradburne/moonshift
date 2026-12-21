import AVFoundation

// Unit-peak bandpass. Subtracting a fraction gives a broad, shallow EQ cut.
private struct PresenceBand {
    let b, a1, a2: Double
    var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
    init(_ frequency: Double) {
        let w = 2 * Double.pi * frequency / 48000
        let alpha = sin(w) / (2 * 0.85)
        b = alpha / (1 + alpha)
        a1 = -2 * cos(w) / (1 + alpha)
        a2 = (1 - alpha) / (1 + alpha)
    }
    mutating func process(_ x: Double) -> Double {
        let y = b * (x - x2) - a1 * y1 - a2 * y2
        x2 = x1; x1 = x; y2 = y1; y1 = y
        return y
    }
}

struct StereoSmoother {
    private var left = PresenceBand(5900), right = PresenceBand(5900)
    private var airL = PresenceBand(12500), airR = PresenceBand(12500)
    private var envelope = 0.0

    mutating func process(_ l: Double, _ r: Double, strength: Double) -> (Double, Double) {
        let a = left.process(l), b = right.process(r)
        // Link both channels with a 5 ms attack and 95 ms release.
        let energy = (a*a + b*b) * 0.5
        envelope += (energy - envelope) * (energy > envelope ? 0.00416 : 0.000219)
        let cut = strength * (0.12 + 0.32 * envelope / (envelope + 0.0004))
        let x = l - cut * a, y = r - cut * b
        return (x - strength * 0.24 * airL.process(x), y - strength * 0.24 * airR.process(y))
    }
}

extension AudioMaster {
    static func smooth(_ source: URL, to url: URL, strength: Double) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        guard format.sampleRate == 48000, format.channelCount == 2, input.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32768),
              let data = buffer.floatChannelData else { throw ServiceError("Smooth needs a stereo 48 kHz take.") }
        // Measure the filtered peak first to avoid clipping or pumping.
        func pass(_ output: AVAudioFile?, gain: Double) throws -> Double {
            input.framePosition = 0
            var filter = StereoSmoother(), peak = 0.0
            while input.framePosition < input.length {
                try input.read(into: buffer, frameCount: buffer.frameCapacity)
                guard buffer.frameLength > 0 else { throw ServiceError("The take ended early.") }
                for i in 0..<Int(buffer.frameLength) {
                    let (l, r) = filter.process(Double(data[0][i]), Double(data[1][i]), strength: strength)
                    guard l.isFinite, r.isFinite else { throw ServiceError("Invalid audio in this take.") }
                    peak = max(peak, abs(l), abs(r))
                    data[0][i] = Float(l * gain)
                    data[1][i] = Float(r * gain)
                }
                try output?.write(from: buffer)
            }
            return peak
        }
        let peak = try pass(nil, gain: 1)
        let output = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24])
        _ = try pass(output, gain: 0.98 / max(0.98, peak))
    }
}
