import Foundation

extension Project {
    var musicPrompt: String {
        [language, style, vocal_prompt].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var flashTextProblem: String? {
        // ACE counts Python Unicode code points, not UTF-8 bytes or graphemes.
        let count = musicPrompt.trimmed.unicodeScalars.count + lyrics.trimmed.unicodeScalars.count
        return count > 4096 ? "ACE Flash accepts 4,096 characters across style, language, voice and lyrics. Shorten by \(count - 4096) or choose YuE2." : nil
    }

    /// ACE takes a target duration. Originals use the chosen length, covers
    /// follow the retimed score including rests.
    func flashDuration(score abc: String) -> Double {
        let ceiling = min(600, Double(max_tokens) / 25)
        guard !isOriginal, let score = try? Score(abc), score.length > 0 else { return ceiling }
        let seconds = Double(score.length) * LyricTiming.secondsPerUnit(abc, unit: score.unit)
        return min(ceiling, max(0.08, seconds))
    }
}

extension MusicRender {
    static let flashAttribution = [
        "model_card": "https://huggingface.co/ACE-Music/ACE-Music-V1-Flash",
        "revision": "24af681c6be59f85cca8213a898de2e0b854ea04",
        "license": "ACE Music V1 Flash Community License",
        "license_url": "https://huggingface.co/ACE-Music/ACE-Music-V1-Flash/blob/main/LICENSE",
        "runtime": "https://github.com/ACE-Music/ACE-Music-V1-Flash/tree/v0.1.2",
        "runtime_license": "Apache-2.0"
    ]

    static func flashArguments(paths: Paths, project: Project, seed: Int, score: URL, duration: Double, out: URL) -> [String] {
        var args = ["-m", "acemusic.generate", "--models", paths.flashModels.path, "--backend", "mlx",
                    "--lm-backend", "mlx", "--bits", "4", "--staged", "--seed", String(seed),
                    "--caption=" + project.musicPrompt, "--lyrics=" + project.lyrics]
        if !project.isOriginal { args += ["--score", score.path] }
        return args + ["--duration", String(duration), "--out", out.path]
    }

    func flashTake(_ take: Int, seed: Int, out: URL, started: Date) throws -> AudioTrack {
        let project = request.project
        let library = runner.library
        let paths = library.paths
        var abc = request.flashScore ?? (project.isOriginal ? "" : Self.retime(Score.performanceNotation(project.abc), project.tempo))
        let score = out.appendingPathComponent("score.abc")
        if !abc.isEmpty { try abc.write(to: score, atomically: true, encoding: .utf8) }
        let duration = project.flashDuration(score: abc)
        // Keep the session checkpoint, discard redundant PCM and worker logs.
        let scratch = out.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        var args = Self.flashArguments(paths: paths, project: project, seed: seed, score: score, duration: duration, out: scratch)
        let preview = request.melodyOnly == true
        if preview {
            args.replaceSubrange(0..<2, with: [paths.code.appendingPathComponent("studio/flash_plan.py").path])
        } else if project.isOriginal {
            args += abc.isEmpty ? ["--abc"] : ["--score", score.path]
        }
        library.update(id) {
            $0.stage = "Writing the arrangement with ACE Flash"; $0.take = take
            $0.phase = "compose"; $0.progress = nil; $0.tokens = 0
        }
        var tail = ""
        let code = try runner.launch(id, paths.flashPython, args, limit: limit, watchProgress: true, log: log) { line, _ in
            tail = String((tail + "\n" + line).suffix(1000))
            if line.contains("language model finished; handing") {
                library.update(id) { $0.stage = "Rendering with ACE Flash"; $0.phase = "render" }
            }
        }
        guard (try? library.job(id))?.active == true else { throw CancellationError() }
        guard code == 0 else { throw ServiceError("ACE Flash failed. " + tail) }
        let sessions = try FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)
        let fm = FileManager.default
        guard sessions.count == 1, let session = sessions.first else { throw ServiceError("ACE Flash did not return one session.") }
        let state = session.appendingPathComponent("state.npz")
        if fm.fileExists(atPath: state.path) {
            try fm.moveItem(at: state, to: out.appendingPathComponent("state.npz"))
        }
        let events = session.appendingPathComponent("events.jsonl")
        if fm.fileExists(atPath: events.path) {
            let eventData = try Data(contentsOf: events)
            if abc.isEmpty { abc = Self.lastScore(eventData) }
            try fm.moveItem(at: events, to: out.appendingPathComponent("events.jsonl"))
        }
        if !abc.isEmpty { try abc.write(to: score, atomically: true, encoding: .utf8) }
        let wav = out.appendingPathComponent("audio.wav")
        if preview {
            try MelodySound.write(abc, to: wav)
        } else {
            let rendered = session.appendingPathComponent("music.wav")
            if let patch = request.patch {
                try patch.apply(original: library.resolve(patch.audio), replacement: rendered, to: wav)
            } else {
                try fm.moveItem(at: rendered, to: wav)
            }
        }
        var track = try finishTake(take, out: out, seed: seed, abc: abc, truncated: false)
        if preview { track.name = "Melody " + String(take) }
        if request.patch != nil { track.name = "Repaired take" }
        struct Metadata: Encodable {
            let engine = Quality.flash.rawValue
            let model = MusicRender.flashAttribution
            let project: Project
            let seed: Int
            let melodyOnly: Bool
            let patch: TakePatch?
            let duration_target: Double
            let e2e_seconds: Double
        }
        try write(Metadata(project: project, seed: seed, melodyOnly: preview, patch: request.patch, duration_target: duration, e2e_seconds: Date().timeIntervalSince(started)),
                  to: out.appendingPathComponent("metadata.json"))
        return track
    }
}
