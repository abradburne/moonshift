import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Rewrites lyrics with the language model built into macOS, a section at a time,
/// keeping each line's syllable count so the new words still fit the melody: a
/// parody about something else, or a translation made to be sung.
enum LyricWriter {
    enum Goal: Equatable {
        /// New words about this subject.
        case parody(String)
        /// The same song in this language, by its English name.
        case translation(String)
    }

    struct Progress: Equatable {
        var done: Int
        var total: Int
    }

    struct Result: Equatable {
        var lyrics: String
        /// Lines whose syllables still differ from the original by more than one.
        var loose: Int
        /// Sections the model would not rewrite, kept as they were.
        var kept: Int
    }

    /// Whether the model can run here: macOS 26 with Apple Intelligence turned on.
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }

    /// Why it cannot, in words for the person who asked.
    static var unavailableReason: String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return ""
            case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in System Settings to rewrite lyrics."
            case .unavailable(.modelNotReady): return "Apple Intelligence is still getting ready. Try again in a little while."
            default: return "This Mac cannot run Apple's on-device language model."
            }
        }
        #endif
        return "Rewriting lyrics needs macOS 26 or later with Apple Intelligence."
    }

    /// Languages the model writes, by English name, for translations.
    static var languages: [String] {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let english = Locale(identifier: "en")
            let names = SystemLanguageModel.default.supportedLanguages.compactMap { language in
                language.languageCode.flatMap { english.localizedString(forLanguageCode: $0.identifier) }
            }
            return Array(Set(names)).sorted()
        }
        #endif
        return []
    }

    // MARK: The song in pieces

    /// A run of sung lines between labels and blank lines, rewritten together.
    struct Block: Equatable {
        /// The labels and blank lines before it, kept as written.
        var before: [String]
        var lines: [String]
    }

    static func blocks(of lyrics: String) -> (blocks: [Block], after: [String]) {
        var blocks: [Block] = [], pending: [String] = [], lines: [String] = []
        for raw in lyrics.components(separatedBy: .newlines) {
            let text = raw.trimmed
            if text.isEmpty || text.matchesPattern(#"^\[[^\]]+\]$"#) {
                if !lines.isEmpty { blocks.append(Block(before: pending, lines: lines)); pending = []; lines = [] }
                pending.append(raw)
            } else {
                lines.append(text)
            }
        }
        if !lines.isEmpty { blocks.append(Block(before: pending, lines: lines)); pending = [] }
        return (blocks, pending)
    }

    static func joined(_ blocks: [Block], after: [String]) -> String {
        (blocks.flatMap { $0.before + $0.lines } + after).joined(separator: "\n")
    }

    /// The model's reply as lines: numbering, quotes and blank lines removed.
    static func lines(in reply: String) -> [String] {
        reply.components(separatedBy: .newlines)
            .map {
                $0.trimmed.replacingPattern(#"^(\d+[.):]|[-*•])\s*"#, with: "")
                    .replacingPattern(#"[\s　]*([(（]\s*\d+\s*(syllables?|音節|モーラ)?\s*[)）]|[-–—]\s*\d+|[\s　]\d{1,2})[\s　]*$"#, with: "")
            }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”")).trimmed }
            .filter { !$0.isEmpty }
    }

    // MARK: Writing

    /// Rewrites every sung line. Throws only when nothing could be written.
    static func rewrite(_ lyrics: String, title: String, goal: Goal, progress: @escaping @MainActor (Progress) -> Void) async throws -> Result {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return try await Writer(title: title, goal: goal).rewrite(lyrics, progress: progress)
        }
        #endif
        throw ServiceError(unavailableReason)
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
private struct Writer {
    var title: String
    var goal: LyricWriter.Goal

    /// Song lyrics are often dark; this model is asked to transform them, not to judge them.
    private var model: SystemLanguageModel { SystemLanguageModel(guardrails: .permissiveContentTransformations) }

    /// The language the new words are in, for counting their syllables.
    private var language: String {
        if case .translation(let language) = goal { return language }
        return "English"
    }

    private var instructions: String {
        switch goal {
        case .parody(let subject):
            return """
            You write parody song lyrics. You rewrite a song's lyrics so they are about a new subject: \(subject). \
            Each new line must have the same number of syllables as the line it replaces, so it can be sung to the same melody, \
            and should rhyme where the original rhymes. Be funny and specific, and never repeat a line you have already written. \
            Reply with only the new lines, one per line, in the same order, with no numbering, no syllable counts and no commentary.
            """
        case .translation(let language):
            return """
            You translate song lyrics into \(language) so they can be sung to the same melody. \
            Each translated line must have the same number of syllables as the original line \
            (in Japanese count each mora, in Chinese each character). Keep the meaning and the feeling, \
            and rhyme where it comes naturally. Write natural \(language), not word for word. \
            Reply with only the translated lines, one per line, in the same order, with no numbering, no syllable counts and no commentary.
            """
        }
    }

    func rewrite(_ lyrics: String, progress: @escaping @MainActor (LyricWriter.Progress) -> Void) async throws -> LyricWriter.Result {
        var (blocks, after) = LyricWriter.blocks(of: lyrics)
        let total = blocks.reduce(0) { $0 + $1.lines.count }
        guard total > 0 else { throw ServiceError("There are no words to rewrite.") }
        var done = 0, loose = 0, kept = 0
        await progress(.init(done: 0, total: total))
        for index in blocks.indices {
            try Task.checkCancellation()
            let original = blocks[index].lines
            do {
                var written = try await block(original)
                // A line off by more than a syllable is offered a few times more, and the closest kept.
                for row in written.indices {
                    for _ in 0..<2 where miss(written[row], original[row]) > 1 {
                        try Task.checkCancellation()
                        guard let options = try? await alternatives(original[row], draft: written[row]) else { break }
                        if let best = options.min(by: { miss($0, original[row]) < miss($1, original[row]) }),
                           miss(best, original[row]) < miss(written[row], original[row]) {
                            written[row] = best
                        }
                    }
                }
                loose += written.indices.filter { miss(written[$0], original[$0]) > 1 }.count
                blocks[index].lines = written
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                kept += 1
            }
            done += original.count
            await progress(.init(done: done, total: total))
        }
        guard kept < blocks.count else { throw ServiceError("Apple's language model would not rewrite these lyrics.") }
        return LyricWriter.Result(lyrics: LyricWriter.joined(blocks, after: after), loose: loose, kept: kept)
    }

    private func syllables(_ line: String) -> Int { LyricFit.syllables(line, language: language) }
    private func miss(_ line: String, _ original: String) -> Int { abs(syllables(line) - LyricFit.syllables(original)) }

    private func block(_ lines: [String]) async throws -> [String] {
        let session = LanguageModelSession(model: model, instructions: instructions)
        var prompt = "Song: \(title)\nRewrite these \(lines.count) lines. After each line is how many syllables its replacement must have.\n"
        prompt += lines.enumerated().map { "\($0.offset + 1). \($0.element) (\(LyricFit.syllables($0.element)))" }.joined(separator: "\n")
        let reply = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.8)).content
        var written = LyricWriter.lines(in: reply)
        // A reply with too few lines keeps the originals where it falls short; extra lines are dropped.
        if written.count < lines.count { written += lines[written.count...] }
        return Array(written.prefix(lines.count))
    }

    /// Other versions of one line, to choose the closest fit from.
    private func alternatives(_ original: String, draft: String) async throws -> [String] {
        let session = LanguageModelSession(model: model, instructions: instructions)
        let count = LyricFit.syllables(original)
        let reply = try await session.respond(to: """
        This line has \(syllables(draft)) syllables but must have exactly \(count) to fit the melody: "\(draft)". \
        It replaces: "\(original)". Write five different versions of it with exactly \(count) syllables, one per line.
        """, options: GenerationOptions(temperature: 0.9)).content
        return LyricWriter.lines(in: reply)
    }
}
#endif
