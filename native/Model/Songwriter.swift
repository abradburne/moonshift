import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

extension LyricWriter {
    /// The app owns section labels and repeats, keeping them compatible with
    /// chorus auditions regardless of the language used for the sung lines.
    static func compose(title: String, idea: String, language: String, style: String, structure: String,
                        progress: @escaping @MainActor (String) -> Void = { _ in }) async throws -> String {
        guard !title.trimmed.isEmpty && title != Project.untitledOriginal else { throw ServiceError("Give your song a title first.") }
        guard isAvailable else { throw ServiceError(unavailableReason) }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let brief = """
            Write fresh, singable lyrics in \(language.trimmed.isEmpty ? "English" : language).
            Title: \(title.prefix(160))
            Musical direction: \(style.prefix(450))
            Story or feeling: \(idea.prefix(600))
            Use short rhythmic phrases, concrete images and natural speech. Keep a consistent point of view.
            Give each section one vivid detail. Keep labels, commentary and arrangement notes out of the lines.
            """
            let session = LanguageModelSession(instructions: brief)
            func stanza(_ prompt: String) async throws -> String {
                try Task.checkCancellation()
                let answer = try await session.respond(to: prompt, generating: SongStanza.self,
                                                       options: GenerationOptions(temperature: 0.86))
                try Task.checkCancellation()
                let lines = answer.content.lines.map { $0.components(separatedBy: .newlines).joined(separator: " ").trimmed }
                guard lines.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("[") }) else {
                    throw ServiceError("The draft came back incomplete. Try another version.")
                }
                return lines.joined(separator: "\n")
            }
            await progress("Writing the hook…")
            let hook = try await stanza("Write the chorus. Make the title the memorable hook and build to it.")
            let chorus = "[Chorus]\n" + hook
            if structure == "Chorus" { return chorus }
            await progress("Setting the scene…")
            let first = try await stanza("Write the first verse. Open in the middle of an action, and set up that chorus without giving away its hook.")
            var sections = ["[Verse 1]\n" + first, chorus]
            if structure == "Full song" {
                await progress("Writing verse two…")
                let second = try await stanza("Write a second verse in the same meter. Show what has changed since the first scene. Use new imagery.")
                await progress("Building the bridge…")
                let bridge = try await stanza("Write a contrasting bridge. Reveal something that changes the meaning of the final chorus.")
                sections += ["[Verse 2]\n" + second, chorus, "[Bridge]\n" + bridge, chorus]
            }
            return sections.joined(separator: "\n\n")
        }
        #endif
        throw ServiceError(unavailableReason)
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
private struct SongStanza {
    @Guide(description: "Four original lines of song lyrics in singing order, one line per item.", .count(4))
    var lines: [String]
}
#endif
