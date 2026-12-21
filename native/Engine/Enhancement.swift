import AVFoundation
import Darwin

enum Enhancement: String, Codable, CaseIterable {
    case smooth = "Smooth", restore = "Restore", polish = "Polish"
}

extension Paths {
    func enhancedPreview(_ id: UUID) -> URL {
        temporary.appendingPathComponent("enhanced-" + id.uuidString + ".wav")
    }

    // A session keeps the unblended Apollo pass, so switching to Polish is cheap.
    func prepareEnhancement(source: URL, folder: URL, mode: Enhancement, vocals: Bool,
                            onChild: (ChildProcess) -> Void, progress: (String) -> Void) throws -> URL {
        try renderEnhancement(source: source, folder: folder, mode: mode, vocals: vocals) { work in
            let fd = open(engineLock.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
            guard fd >= 0 else { throw ServiceError("The engine lock could not be opened.") }
            defer { close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw ServiceError("Wait for the current job to finish, then try again.") }
            let child = try ChildProcess.spawn(stemsPython.path, restoreArguments(source, work, vocals), environment: environment, directory: code)
            onChild(child)
            var last = ""
            child.readLines { line in
                if line.hasPrefix("Separating") { progress("Separating vocals…") }
                if line.hasPrefix("Restoring ") { progress(line + "%") }
                if !line.trimmed.isEmpty { last = String(line.suffix(200)) }
            }
            guard child.wait() == 0 else {
                throw ServiceError("Apollo couldn’t finish. " + last)
            }
        }
    }

    func restoreArguments(_ source: URL, _ work: URL, _ vocals: Bool) -> [String] {
        [code.appendingPathComponent("studio/restore.py").path, source.path, work.path, vocals ? "voice" : "song"]
    }

    func renderEnhancement(source: URL, folder: URL, mode: Enhancement, vocals: Bool,
                           restore: (URL) throws -> Void) throws -> URL {
        let fm = FileManager.default
        let work = folder.appendingPathComponent(vocals ? "voice" : "song")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let result = work.appendingPathComponent(mode.rawValue + ".wav")
        if fm.fileExists(atPath: result.path) { return result }
        let temp = work.appendingPathComponent("working.wav")
        defer { try? fm.removeItem(at: temp) }
        if mode == .smooth {
            try AudioMaster.smooth(source, to: temp, strength: 1)
        } else {
            let restored = work.appendingPathComponent("restored.wav")
            if !fm.fileExists(atPath: restored.path) {
                do { try restore(work) }
                catch { try? fm.removeItem(at: restored); throw error }
            }
            let tone = work.appendingPathComponent("tone.wav")
            defer { try? fm.removeItem(at: tone) }
            if mode == .polish { try AudioMaster.smooth(restored, to: tone, strength: 0.45) }
            let input = mode == .polish ? tone : restored
            // Change just the estimated voice. Preserve the residual, including room sound.
            let inputs: [(URL, Double)] = vocals ?
                [(source, 1), (work.appendingPathComponent("voice.wav"), -1), (input, 1)] : [(input, 1)]
            try AudioMaster.mix(inputs, to: temp, protectPeaks: true)
        }
        try fm.moveItem(at: temp, to: result)
        return result
    }
}
