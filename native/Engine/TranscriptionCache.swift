import Foundation
import CryptoKit

extension Library {
    /// Run on the serial model queue. Hash the imported bytes, the actual installed
    /// transcription code and the HF revision/etag of each large checkpoint.
    func transcriptionKey(_ source: String) throws -> String {
        var hash = SHA256()
        func add(_ url: URL) throws {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
        }
        hash.update(data: Data("score-v1-cpu-fp32".utf8))
        let helper = paths.code.appendingPathComponent("studio/covers.py")
        if FileManager.default.fileExists(atPath: helper.path) { try add(helper) }
        for model in ["SheetSage2", "MERT-v2-FullSong"] {
            let dir = paths.models.appendingPathComponent(model)
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for file in files.sorted(by: { $0.path < $1.path }) where ["py", "json"].contains(file.pathExtension) {
                try add(file)
            }
            let metadata = dir.appendingPathComponent(".cache/huggingface/download/model.safetensors.metadata")
            if let text = try? String(contentsOf: metadata, encoding: .utf8) {
                hash.update(data: Data(text.split(separator: "\n").prefix(2).joined(separator: "\n").utf8))
            }
            let weights = dir.appendingPathComponent("model.safetensors")
            if let attrs = try? FileManager.default.attributesOfItem(atPath: weights.path) {
                let date = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                hash.update(data: Data("\(date)-\(attrs[.size] ?? 0)".utf8))
            }
        }
        try add(resolve(source))
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func cachedTranscription(key: String, source: String, id: String) -> JobResult? {
        for old in jobs where old.isTranscription && old.status == "complete" && old.result.transcriptionKey == key {
            guard var preview = old.tracks.first, let url = try? resolve(preview.audio),
                  old.result.abc != nil, old.result.full_abc != nil else { continue }
            let copy = folder(of: id).appendingPathComponent("melody-preview.wav")
            do { try FileManager.default.copyItem(at: url, to: copy) } catch { continue }
            var result = old.result
            preview.audio = relative(copy)
            result.tracks = [preview]
            result.source = source
            result.reusedScore = true
            let attribution = "model-attribution.json"
            try? FileManager.default.copyItem(at: folder(of: old.id).appendingPathComponent(attribution),
                                              to: folder(of: id).appendingPathComponent(attribution))
            return result
        }
        return nil
    }
}
