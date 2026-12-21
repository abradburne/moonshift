import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

extension Studio {
    func makeVersion(_ edit: TakeEdit, job: Job, lyrics: String? = nil) async {
        guard !locked, project.id == job.request.project.id else { return }
        submitting = true
        defer { submitting = false }
        var song = job.request.project
        song.seed = Int.random(in: 1..<2_000_000_000)
        song.takes = 1
        if let lyrics { song.lyrics = lyrics }
        var request = JobRequest(kind: "generate", project: song)
        request.edit = edit
        await submit(request)
    }

    func stemJob(for track: AudioTrack, model: StemModel? = nil, backend: StemBackend? = nil) -> Job? {
        currentJobs.first {
            $0.request.edit?.action == .stems && $0.request.parentAudio == track.audio && $0.status == "complete"
                && (model == nil || $0.request.edit?.splitter == model)
                && (backend == nil || $0.request.edit?.splitBackend == backend)
        }
    }

    func relatedVersions(of track: AudioTrack) -> [TakeEntry] {
        let entries = takeEntries
        var ids = Set([track.audio])
        var changed = true
        while changed {
            changed = false
            for entry in entries {
                guard let parent = entry.job.request.parentAudio,
                      ids.contains(entry.track.audio) || ids.contains(parent) else { continue }
                if ids.insert(parent).inserted { changed = true }
                if ids.insert(entry.track.audio).inserted { changed = true }
            }
        }
        return entries.filter { ids.contains($0.track.audio) }.reversed()
    }

    func describeEdit(song: Project, idea: String, layer: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), LyricWriter.isAvailable {
            let session = LanguageModelSession(instructions: """
            Write a precise English music production caption under 45 words. Return just the desired sound.
            Preserve the song's overall feel. Describe only the requested new part for a layer.
            No artist names, no lyrics, no explanation.
            """)
            return try await session.respond(to: """
            Song: \(song.musicPrompt.prefix(500))
            Task: \(layer.isEmpty ? "Repair section" : "Add " + layer)
            Direction: \(idea.prefix(500))
            """).content.trimmed
        }
        #endif
        throw ServiceError(LyricWriter.unavailableReason)
    }
}

extension Paths {
    func installEditTools(_ engine: String) throws {
        var env = environment
        env["HF_HUB_OFFLINE"] = "0"
        env["PATH"] = NSHomeDirectory() + "/.local/bin:" + (env["PATH"] ?? "")
        if let helpers { env["MOONSHIFT_UV"] = helpers.appendingPathComponent("uv").path }
        let tool: String
        let parts: [String]
        if let model = StemModel(rawValue: engine) {
            tool = model == .demucs ? "stems" : "deformer"
            parts = [engine]
        } else if engine == "apollo" {
            tool = "apollo"
            parts = ["stems"]
        } else {
            tool = "step"
            parts = ["runtime", "shared", engine == "step-xl" ? "xl" : "base"]
        }
        let script = code.appendingPathComponent("scripts/setup-\(tool).sh")
        for part in parts {
            let child = try ChildProcess.spawn("/bin/zsh", [script.path, part], environment: env, directory: code)
            var tail = ""
            child.readLines { if !$0.trimmed.isEmpty { tail = String($0.suffix(350)) } }
            guard child.wait() == 0 else { throw ServiceError("Setup failed. " + tail) }
        }
        guard editInstalled(engine) else { throw ServiceError("The editing tools are incomplete. Retry installation.") }
    }
}
