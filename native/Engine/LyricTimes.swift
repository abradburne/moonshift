import Foundation

/// When each lyric line is sung in the original recording, as a timed lyric file
/// (LRC, SRT, WebVTT, TTML) or LRCLIB's synced lyrics gives it. The times are kept
/// beside the lyrics as LRC text, so the words stay free to edit: each line finds
/// its time again by its text.
enum LyricTimes {
    struct Line: Equatable {
        var start: Double
        var text: String
    }

    /// A lyric file's sung lines with their times, in time order. Empty when the file has no times.
    static func lines(in text: String, extension fileExtension: String) -> [Line] {
        let kind = fileExtension.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        var found: [Line]
        switch kind {
        case "lrc": found = lrcLines(text)
        case "srt", "vtt": found = cueLines(text)
        case "ttml": found = (try? TimedText.timedLines(text)) ?? []
        default: found = []
        }
        found = found.filter { $0.start.isFinite && $0.start >= 0 && !$0.text.isEmpty }
        // Stable, so lines sharing a time keep the file's order.
        return found.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }

    /// The lines as LRC text, the form a cover keeps them in.
    static func lrc(_ lines: [Line]) -> String {
        lines.map { line in
            let hundredths = Int((line.start * 100).rounded())
            return String(format: "[%02d:%02d.%02d]", hundredths / 6000, hundredths / 100 % 60, hundredths % 100) + line.text
        }.joined(separator: "\n")
    }

    /// A time for each of the lyrics' lines, nil where no timed line has its words. Lines are
    /// matched in order, so a repeated chorus line takes the time of its own repeat.
    static func times(for lyrics: [String], in stored: String) -> [Double?] {
        let timed = lrcLines(stored)
        var result: [Double?] = Array(repeating: nil, count: lyrics.count)
        guard !timed.isEmpty, !lyrics.isEmpty else { return result }
        let ours = lyrics.map(words), theirs = timed.map { words($0.text) }
        // Longest run of matching lines in order, weighting a line matched word for word above a close one.
        let (n, m) = (ours.count, theirs.count)
        var best = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                let pair = likeness(ours[i], theirs[j])
                best[i][j] = max(best[i + 1][j], best[i][j + 1], pair > 0 ? best[i + 1][j + 1] + pair : 0)
            }
        }
        var (i, j) = (0, 0)
        while i < n, j < m {
            let pair = likeness(ours[i], theirs[j])
            if pair > 0, best[i][j] == best[i + 1][j + 1] + pair {
                result[i] = timed[j].start
                i += 1; j += 1
            } else if best[i + 1][j] >= best[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return result
    }

    // MARK: Reading files

    private static func lrcLines(_ text: String) -> [Line] {
        var result: [Line] = []
        for raw in text.components(separatedBy: .newlines) {
            var rest = Substring(raw.trimmingCharacters(in: .whitespaces))
            var starts: [Double] = []
            // A line sung more than once can carry a stamp for each time: [00:12.00][01:30.00]Words.
            while let match = rest.prefixMatch(of: #/\[(\d+):(\d+)(?:[.:](\d+))?\]/#) {
                let fraction = match.3.map { Double("0." + $0) ?? 0 } ?? 0
                starts.append((Double(match.1) ?? 0) * 60 + (Double(match.2) ?? 0) + fraction)
                rest = rest[match.range.upperBound...]
            }
            let words = LyricFile.unescapeHTML(String(rest)
                .replacingPattern(#"<\d+:\d+(?:[.:]\d+)?>"#, with: "")
                .replacingPattern(#"<[^>]*>|\{\\[^}]*\}"#, with: "")).trimmed
            guard !words.isEmpty else { continue }
            result += starts.map { Line(start: $0, text: words) }
        }
        return result
    }

    /// SRT and WebVTT cues: a cue's lines share out its time between them.
    private static func cueLines(_ text: String) -> [Line] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var result: [Line] = [], index = 0
        while index < lines.count {
            let timing = lines[index].components(separatedBy: "-->")
            index += 1
            guard timing.count == 2, let begin = clock(timing[0]),
                  let end = timing[1].trimmed.split(separator: " ").first.flatMap({ clock(String($0)) }) else { continue }
            var sung: [String] = []
            while index < lines.count, !lines[index].trimmed.isEmpty {
                let words = LyricFile.unescapeHTML(lines[index].replacingPattern(#"<[^>]*>|\{\\[^}]*\}"#, with: "")).trimmed
                if !words.isEmpty { sung.append(words) }
                index += 1
            }
            let step = max(0, end - begin) / Double(max(1, sung.count))
            result += sung.enumerated().map { Line(start: begin + Double($0.offset) * step, text: $0.element) }
        }
        return result
    }

    /// `00:01:02,500`, `01:02.500` or `1:02.5`.
    private static func clock(_ text: String) -> Double? {
        let parts = text.trimmed.replacingOccurrences(of: ",", with: ".").split(separator: ":").map { Double($0) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.reduce(0) { $0 * 60 + $1! }
    }

    // MARK: Matching words

    /// A line's sung words, without backing vocals in brackets, case or punctuation.
    private static func words(_ line: String) -> [String] {
        line.replacingPattern(#"\([^)]*\)"#, with: " ").split(whereSeparator: \.isWhitespace)
            .map { LyricTiming.normalized(String($0)) }.filter { !$0.isEmpty }
    }

    /// 2 for the same words, 1 for lines sharing most of them, 0 for different lines.
    private static func likeness(_ a: [String], _ b: [String]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 2 }
        let (x, y) = (Set(a), Set(b))
        return Double(x.intersection(y).count) / Double(x.union(y).count) >= 0.6 ? 1 : 0
    }
}
