import AVFoundation

/// One immutable bounce, with a link to the exact parent take, even for a batch.
struct TakeEdit: Codable, Equatable {
    enum Action: String, Codable { case repaint, lego, stems, mix, smooth, enhance }
    var action: Action
    var parent: String
    var strength: Double?
    var enhancement: Enhancement?
    var previewID: UUID?
    var vocalsOnly: Bool?
    var automatic: Bool?
    var model = "base"
    var start: Double = 0
    var end: Double
    var prompt = ""
    var language = "en"
    var layer = ""
    var levels: [String: Double] = [:]
    var locks: Set<String> = []
    var parts: [String: String] = [:]

    // Jobs saved before the model picker used Demucs.
    var stemModel: StemModel?
    var stemBackend: StemBackend?
    var splitter: StemModel { stemModel ?? .demucs }
    // Previously saved splits were always CPU jobs.
    var splitBackend: StemBackend { splitter == .demucs ? .cpu : stemBackend ?? .cpu }
    static let layers = ["guitar", "drums", "bass", "keyboard", "strings", "synth", "percussion", "backing_vocals", "vocals", "woodwinds", "brass", "fx"]
    var engine: String {
        if action == .stems { return splitter.rawValue }
        if automatic == true && enhancement != .smooth { return "apollo" }
        return action == .mix || action == .smooth || action == .enhance ? action.rawValue : "step-" + model }
    var title: String {
        switch action {
        case .repaint: return "Repaint · " + clockText(start) + "–" + clockText(end)
        case .lego: return "Added " + layer.replacingOccurrences(of: "_", with: " ")
        case .stems: return "\(splitter.name) · \(splitBackend.label) · Separate \(splitter.parts.count) stems"
        case .mix: return "New mix"
        case .enhance:
            return (enhancement?.rawValue ?? "Enhance") + (vocalsOnly == true ? " · Vocals" : "") + String(format: " · %.0f%%", (strength ?? 0) * 100)
        case .smooth: return "Smooth · " + String(format: "%.0f%%", (strength ?? 0.6) * 100)
        }
    }

    // Each saved mix owns hard links to the files it needs, so removing an
    // older version doesn't break the mixer or duplicate the original audio.
    func retainedParts(for audio: String) -> [String: String] {
        let folder = (audio as NSString).deletingLastPathComponent
        if action == .lego {
            return ["backing": folder + "/backing." + (parent as NSString).pathExtension, layer: folder + "/layer.wav"]
        }
        guard action == .mix else { return [:] }
        var retained: [String: String] = [:]
        for (index, name) in parts.keys.sorted().enumerated() {
            let file = parts[name]!
            retained[name] = folder + "/part-\(index)." + (file as NSString).pathExtension
        }
        return retained
    }

    func validate() throws {
        guard !parent.isEmpty, start.isFinite, end.isFinite, start >= 0, end > start, end <= 660,
              ["base", "xl"].contains(model), prompt.count <= 2000, language.count <= 16 else {
            throw ServiceError("Check the selected take, time range and edit description.")
        }
        switch action {
        case .repaint, .lego:
            guard !prompt.trimmed.isEmpty, end - start >= 0.5,
                  action == .lego ? Self.layers.contains(layer) : layer.isEmpty else {
                throw ServiceError("Choose an instrument or a repair range and describe the sound.")
            }
        case .mix:
            guard (2...12).contains(parts.count), Set(parts.keys) == Set(levels.keys),
                  locks.isSubset(of: Set(parts.keys)), levels.values.allSatisfy({ (0...1).contains($0) }),
                  levels.values.contains(where: { $0 > 0 }) else { throw ServiceError("Check the mix levels.") }
        case .enhance:
            guard let strength, (0.05...1).contains(strength), let enhancement, (previewID != nil) != (automatic == true),
                  enhancement != .smooth || vocalsOnly != true, parts.isEmpty else {
                throw ServiceError("Prepare the enhancement again.")
            }
        case .smooth:
            guard let strength, (0.1...1).contains(strength) else { throw ServiceError("Choose a smoothing amount.") }
        case .stems: break
        }
    }
}

extension JobRequest {
    var estimateKind: String { edit?.engine ?? kind }
    var parentAudio: String? { edit?.parent ?? patch?.audio }
}

extension Paths {
    var stepPython: URL { root.appendingPathComponent(".runtime/step-venv/bin/python") }
    var stemsPython: URL { root.appendingPathComponent(".runtime/stems-venv/bin/python") }
    func editInstalled(_ engine: String) -> Bool {
        let fm = FileManager.default
        if engine == "stems" { return fm.isExecutableFile(atPath: stemsPython.path) }
        if let choice = StemModel(rawValue: engine) { return deformerInstalled(choice) }
        if engine == "apollo" {
            return fm.isExecutableFile(atPath: stemsPython.path) && ["apollo.py", "apollo.bin"].allSatisfy {
                fm.fileExists(atPath: models.appendingPathComponent("apollo/" + $0).path)
            }
        }
        if engine == "mix" || engine == "smooth" || engine == "enhance" { return true }
        let folder = models.appendingPathComponent("step")
        let name = engine == "step-xl" ? "acestep-v15-xl-base" : "acestep-v15-base"
        let files = engine == "step-xl" ? (1...4).map { String(format: "model-%05d-of-00004.safetensors", $0) } : ["model.safetensors"]
        return fm.isExecutableFile(atPath: stepPython.path) &&
            (["vae/diffusion_pytorch_model.safetensors", "Qwen3-Embedding-0.6B/model.safetensors"] +
             (files + ["silence_latent.pt", "config.json"]).map { name + "/" + $0 })
            .allSatisfy { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }
}

extension Library {
    func parentTrack(_ edit: TakeEdit, project: Project) throws -> AudioTrack {
        let candidates = jobs.filter { $0.request.project.id == project.id && $0.request.melodyOnly != true }
        guard let parent = candidates.filter(\.isGeneration).flatMap(\.tracks).first(where: { $0.audio == edit.parent }),
              edit.end <= parent.duration + 0.001 else { throw ServiceError("The original take is missing or too short.") }
        _ = try resolve(parent.audio)
        if edit.action == .mix {
            var available = Set(candidates.flatMap(\.tracks).map(\.audio))
            if let previous = candidates.first(where: { $0.tracks.contains(parent) })?.request.edit {
                available.formUnion(previous.retainedParts(for: parent.audio).values)
            }
            for path in edit.parts.values {
                guard available.contains(path) else {
                    throw ServiceError("The mix needs a layer from this song.")
                }
                _ = try resolve(path)
            }
        }
        return parent
    }
}

extension MusicRender {
    func editTake(_ edit: TakeEdit) throws -> JobResult {
        let library = runner.library, folder = library.folder(of: id)
        let parent = try library.parentTrack(edit, project: request.project)
        let source = try library.resolve(parent.audio)
        let out = folder.appendingPathComponent("take-1")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let wav = out.appendingPathComponent("audio.wav")
        library.update(id) { $0.stage = edit.title; $0.phase = "edit" }
        if edit.action == .enhance, edit.automatic == true {
            try autoEnhance(edit, source: source, output: wav)
        } else if edit.action == .enhance, let token = edit.previewID, let amount = edit.strength {
            let wet = library.paths.enhancedPreview(token)
            guard FileManager.default.fileExists(atPath: wet.path) else { throw ServiceError("Preview expired. Open Enhance and prepare it again.") }
            try AudioMaster.mix([(source, 1 - amount), (wet, amount)], to: wav)
            try? FileManager.default.removeItem(at: wet)
        } else if edit.action == .smooth {
            try AudioMaster.smooth(source, to: wav, strength: edit.strength ?? 0.6)
        } else if edit.action == .mix {
            let inputs = try edit.parts.keys.sorted().map { (try library.resolve(edit.parts[$0]!), edit.levels[$0]!) }
            try AudioMaster.mix(inputs, to: wav)
        } else {
            let split = edit.action == .stems
            let paths = library.paths
            let script = paths.code.appendingPathComponent(split ? "studio/stems.py" : "studio/step_edit.py")
            let result = out.appendingPathComponent("layer.wav")
            let deformer = split && edit.splitter != .demucs
            let executable = deformer ? paths.deformerPython : (split ? paths.stemsPython : paths.stepPython)
            let args: [String]
            if deformer {
                if edit.splitBackend == .mlx && (!paths.deformerMLXInstalled || !paths.metalAvailable) {
                    throw ServiceError("MLX requires the installed accelerator and a Metal GPU. Choose CPU in Mix to run without it.")
                }
                args = paths.deformerArguments(edit.splitter, backend: edit.splitBackend, input: source, output: out)
            } else if split {
                args = [script.path, source.path, out.path]
            } else {
                args = [script.path, folder.appendingPathComponent("job.json").path, source.path, result.path]
            }
            var tail = ""
            let budget = deformer ? min(limit, edit.splitter.memoryCeiling) : limit
            var window = 0.0, windows = 1.0
            let exit = try runner.launch(id, executable, args, limit: budget,
                                         watchProgress: true, log: log) { line, beat in
                if deformer && line.hasPrefix("DEFORMER_") {
                    let fields = line.split(separator: " ")
                    if fields.count == 3, let done = Double(fields[1]), let count = Double(fields[2]), count > 0 {
                        if fields[0] == "DEFORMER_WINDOW" {
                            window = done
                            windows = count
                        } else if fields[0] == "DEFORMER_BLOCK" || fields[0] == "DEFORMER_SLOT" {
                            let fraction = fields[0] == "DEFORMER_BLOCK" ? 0.5 * done / count : 0.5 + 0.5 * done / count
                            let progress = (window + fraction) / windows
                            library.update(id, live: true) { $0.progress = 0.95 * progress }
                        }
                    }
                }
                if !line.trimmed.isEmpty { tail = String(line.suffix(350)); beat() }
                if line.contains("MLX DiT diffusion:"), let match = line.firstMatch(of: #/(\d+)%/#), let percent = Double(match.1) {
                    library.update(id, live: true) { $0.progress = percent / 100 }
                }
                if line.hasPrefix("STEP_RENDER") {
                    library.update(id) { $0.stage = edit.action == .lego ? "Playing the new layer" : "Repainting the selection" }
                }
            }
            guard try library.job(id).active else { throw CancellationError() }
            guard exit == 0 else { throw ServiceError("Couldn’t finish the edit. " + tail) }
            if split {
                let directory = deformer ? out.appendingPathComponent(source.deletingPathExtension().lastPathComponent) : out
                let frames = try AVAudioFile(forReading: source).length
                let tracks = try edit.splitter.parts.map { part -> AudioTrack in
                    let file = directory.appendingPathComponent(part + ".flac")
                    let audio = try AVAudioFile(forReading: file)
                    guard audio.processingFormat.channelCount == 2, audio.processingFormat.sampleRate == 48000,
                          audio.length == frames, frames > 0 else { throw ServiceError("Incomplete stem.") }
                    return AudioTrack(name: part, audio: library.relative(file), flac: library.relative(file),
                                      duration: parent.duration, waveform: [], seed: 0, abc: "", truncated: false)
                }
                return JobResult(tracks: tracks)
            }
            if edit.action == .lego {
                try AudioMaster.mix([(source, 0.82), (result, 0.55)], to: wav)
            } else {
                try TakePatch(audio: parent.audio, start: edit.start, end: edit.end)
                    .apply(original: source, replacement: result, to: wav)
                try? FileManager.default.removeItem(at: result)
            }
        }
        let retained = edit.retainedParts(for: library.relative(wav))
        let inputs = edit.action == .lego ? ["backing": edit.parent] : edit.parts
        for (key, path) in inputs {
            guard let relative = retained[key] else { continue }
            let original = try library.resolve(path), link = library.data.appendingPathComponent(relative)
            do { try FileManager.default.linkItem(at: original, to: link) }
            catch { try FileManager.default.copyItem(at: original, to: link) }
        }
        var track = try finishTake(1, out: out, seed: request.project.seed, abc: parent.abc, truncated: false)
        track.name = edit.title
        try write(request, to: out.appendingPathComponent("metadata.json"))
        return JobResult(tracks: [track])
    }
}

extension AudioMaster {
    static func mix(_ sources: [(URL, Double)], to output: URL, protectPeaks: Bool = false) throws {
        let inputs = try sources.map { try AVAudioFile(forReading: $0.0) }
        guard let first = inputs.first, first.length > 0, first.processingFormat.sampleRate == 48000,
              first.processingFormat.channelCount == 2,
              inputs.allSatisfy({ $0.processingFormat == first.processingFormat && $0.length >= first.length }),
              let sum = AVAudioPCMBuffer(pcmFormat: first.processingFormat, frameCapacity: 65536),
              let buffer = AVAudioPCMBuffer(pcmFormat: first.processingFormat, frameCapacity: 65536) else {
            throw ServiceError("These layers need matching stereo audio.")
        }
        let file = try AVAudioFile(forWriting: output, settings: [AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24])
        while first.framePosition < first.length {
            let count = AVAudioFrameCount(min(65536, first.length - first.framePosition))
            sum.frameLength = count
            for c in 0..<2 { sum.floatChannelData![c].update(repeating: 0, count: Int(count)) }
            for (i, input) in inputs.enumerated() {
                try input.read(into: buffer, frameCount: count)
                guard buffer.frameLength == count else { throw ServiceError("A layer ended early.") }
                let gain = Float(sources[i].1)
                for c in 0..<2 {
                    let dst = sum.floatChannelData![c], src = buffer.floatChannelData![c]
                    for j in 0..<Int(count) { dst[j] += src[j] * gain }
                }
            }
            if protectPeaks {
                // A continuous soft knee leaves all samples below -0.45 dB untouched.
                for c in 0..<2 {
                    let dst = sum.floatChannelData![c]
                    for j in 0..<Int(count) where abs(dst[j]) > 0.95 {
                        let level = 0.95 + 0.049 * tanhf((abs(dst[j]) - 0.95) / 0.049)
                        dst[j] = dst[j] < 0 ? -level : level
                    }
                }
            }
            try file.write(from: sum)
        }
    }
}
