import Foundation
import CryptoKit

/// Sidebar identity only. Never use a song group to share edits or delete files.
enum SourceGroups {
    static func keys(_ projects: [Project], fingerprints: [String: String]) -> [String: String] {
        // Repeated imports can have different filenames and incomplete tags.
        // Connect all aliases, keeping a stable key even when recent order changes.
        var parents: [String: String] = [:]
        func root(_ key: String) -> String {
            var current = key
            while let parent = parents[current] { current = parent }
            return current
        }
        func connect(_ source: String, _ alias: String) {
            let a = root(source), b = root(alias)
            if a != b { parents[max(a,b)] = min(a,b) }
        }
        func normalized(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        }
        var keys: [String: String] = [:]
        for project in projects where project.hasSong {
            let source = project.cover_source
            keys[source] = source
            if let digest = fingerprints[source] { connect(source, "audio:" + digest) }
            let title = normalized(project.song_title), artist = normalized(project.song_artist)
            if !title.isEmpty && !artist.isEmpty {
                connect(source, "artist:" + artist + "\n" + title)
            }
        }
        return keys.mapValues(root)
    }

    /// Imports are immutable copies. Only read bytes for matching file sizes,
    /// and keep the results for the session as the library grows.
    static func fingerprints(_ sources: [String], library: Library, known: [String: String]) -> [String: String] {
        var candidates: [Int: [(String, URL)]] = [:]
        for source in Set(sources) {
            guard let url = try? library.resolve(source),
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else { continue }
            candidates[size, default: []].append((source, url))
        }
        var result = known
        for group in candidates.values where group.count > 1 {
            for (source, url) in group where result[source] == nil {
                do {
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    var hash = SHA256()
                    while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                        if Task.isCancelled { return result }
                        hash.update(data: chunk)
                    }
                    result[source] = Data(hash.finalize()).base64EncodedString()
                } catch { continue }
            }
        }
        return result
    }
}
