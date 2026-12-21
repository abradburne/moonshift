import Foundation

struct AutoEnhance: Codable, Equatable {
    var mode: Enhancement = .polish
    var vocals = true
    var percent = 60

    static let enabledKey = "AutoEnhanceEnabled"
    static let modeKey = "AutoEnhanceMode"
    static let voiceKey = "AutoEnhanceVocals"
    static let amountKey = "AutoEnhancePercent"

    static func preference(_ defaults: UserDefaults = .standard) -> Self? {
        guard defaults.bool(forKey: enabledKey) else { return nil }
        let mode = Enhancement(rawValue: defaults.string(forKey: modeKey) ?? "") ?? .polish
        let amount = defaults.object(forKey: amountKey) as? Int ?? 60
        return Self(mode: mode, vocals: mode != .smooth && (defaults.object(forKey: voiceKey) as? Bool ?? true),
                    percent: min(100, max(5, amount)))
    }
}

extension JobRequest {
    var canAutoEnhance: Bool {
        kind == "generate" && edit == nil && patch == nil && melodyOnly != true && fullSong == nil
    }

    func enhancementRequest(for track: AudioTrack) -> JobRequest? {
        guard canAutoEnhance, let preset = autoEnhance else { return nil }
        var song = project
        song.takes = 1
        song.seed = track.seed
        var next = JobRequest(kind: "generate", project: song)
        next.edit = TakeEdit(action: .enhance, parent: track.audio, strength: Double(preset.percent) / 100,
                             enhancement: preset.mode, vocalsOnly: preset.mode != .smooth && preset.vocals,
                             automatic: true, end: track.duration)
        return next
    }
}

extension Library {
    // Called only after committing the original. A failed follow-up never changes its status.
    func enqueueEnhancements(for id: String) {
        guard let original = try? job(id), original.status == "complete",
              original.request.autoEnhance != nil else { return }
        for track in original.tracks {
            guard let request = original.request.enhancementRequest(for: track) else { continue }
            do { try createJob(request, advisory: original.estimate?.advisoryMemory == true) }
            catch {
                update(id) { $0.enhancementWarning = "Auto Enhance couldn’t queue a take. " + error.localizedDescription }
            }
        }
    }
}

extension MusicRender {
    func autoEnhance(_ edit: TakeEdit, source: URL, output: URL) throws {
        guard let mode = edit.enhancement, let strength = edit.strength else { throw ServiceError("Missing enhancement settings.") }
        let library = runner.library, paths = library.paths
        let folder = library.folder(of: id).appendingPathComponent("enhancement-work")
        defer { try? FileManager.default.removeItem(at: folder) }
        let voice = edit.vocalsOnly == true
        let wet = try paths.renderEnhancement(source: source, folder: folder, mode: mode, vocals: voice) { work in
            let args = paths.restoreArguments(source, work, voice)
            var last = ""
            let exit = try runner.launch(id, paths.stemsPython, args, limit: limit, watchProgress: false, log: log) { line, _ in
                if !line.trimmed.isEmpty { last = String(line.suffix(180)) }
                if line.hasPrefix("Separating") { library.update(id) { $0.stage = "Separating vocals" } }
                if line.hasPrefix("Restoring "), let percent = Double(String(line.dropFirst(10)).trimmed) {
                    library.update(id, live: true) { $0.stage = edit.title; $0.progress = percent / 100 }
                }
            }
            guard exit == 0 else { throw ServiceError("Apollo couldn’t finish. " + last) }
        }
        guard try library.job(id).active else { throw CancellationError() }
        try AudioMaster.mix([(source, 1 - strength), (wet, strength)], to: output)
    }
}
