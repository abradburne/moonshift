import AVFoundation
import Foundation

enum AudioMaster {
    /// Retain the original if the codec changed even one decoded sample.
    static func compact(_ wav: URL, flac: URL) -> URL {
        do {
            guard try identical(wav, flac) else { return wav }
            try FileManager.default.removeItem(at: wav)
            return flac
        } catch { return wav }
    }

    static func identical(_ lhs: URL, _ rhs: URL) throws -> Bool {
        let a = try AVAudioFile(forReading: lhs), b = try AVAudioFile(forReading: rhs)
        guard a.length > 0, a.length == b.length, a.processingFormat == b.processingFormat,
              let x = AVAudioPCMBuffer(pcmFormat: a.processingFormat, frameCapacity: 65536),
              let y = AVAudioPCMBuffer(pcmFormat: b.processingFormat, frameCapacity: 65536) else { return false }
        while a.framePosition < a.length {
            try a.read(into: x)
            try b.read(into: y, frameCount: x.frameLength)
            guard x.frameLength > 0, x.frameLength == y.frameLength,
                  let xp = x.floatChannelData, let yp = y.floatChannelData else { return false }
            for ch in 0..<Int(a.processingFormat.channelCount) {
                if memcmp(xp[ch], yp[ch], Int(x.frameLength) * MemoryLayout<Float>.size) != 0 { return false }
            }
        }
        return true
    }

    static func export(_ source: URL, to target: URL) throws {
        guard source.resolvingSymlinksInPath() != target.resolvingSymlinksInPath() else { return }
        let manager = FileManager.default
        let temp = target.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).\(target.pathExtension)")
        defer { try? manager.removeItem(at: temp) }
        if source.pathExtension.lowercased() == "flac" && target.pathExtension.lowercased() == "wav" {
            try decode(source, to: temp)
            guard try identical(source, temp) else { throw ServiceError("The exported WAV did not match the master.") }
        } else {
            try manager.copyItem(at: source, to: temp)
        }
        if manager.fileExists(atPath: target.path) { _ = try manager.replaceItemAt(target, withItemAt: temp) }
        else { try manager.moveItem(at: temp, to: target) }
    }

    private static func decode(_ source: URL, to wav: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let output = try AVAudioFile(forWriting: wav, settings: [AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: Int(format.channelCount),
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false])
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65536) else { throw ServiceError("Cannot decode this take.") }
        while input.framePosition < input.length {
            try input.read(into: buffer)
            guard buffer.frameLength > 0 else { throw ServiceError("Incomplete audio file.") }
            try output.write(from: buffer)
        }
    }
}

extension AudioMaster {
    /// EBU R128 integrated loudness for comparison playback. Only attenuate
    /// the louder signal, leaving both files untouched.
    static func loudness(_ url: URL, ffmpeg: URL) -> Double? {
        let process = Process(), pipe = Pipe()
        process.executableURL = ffmpeg
        process.arguments = ["-hide_banner", "-nostdin", "-nostats", "-i", url.path, "-vn", "-af",
                             "ebur128=framelog=verbose", "-f", "null", "-"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = pipe
        do { try process.run() } catch { return nil }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let text = String(data: output, encoding: .utf8),
              let summary = text.components(separatedBy: "Integrated loudness:").last,
              let number = summary.firstCapture(#"I:\s*(-?\d+(?:\.\d+)?)\s*LUFS"#),
              let value = Double(number), value > -70 else { return nil }
        return value
    }

    static func playbackGains(_ levels: [Double]) -> [Double] {
        guard let quiet = levels.min() else { return [] }
        return levels.map { pow(10, (quiet - $0) / 20) }
    }
}
