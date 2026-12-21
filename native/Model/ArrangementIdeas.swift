import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

struct ArrangementIdea: Identifiable, Equatable {
    var id: Int
    var name: String
    var style: String
    var voice: String

    var preset: CoverPreset {
        CoverPreset(id: "idea-\(id)", name: String(name.trimmed.prefix(80)), style: style.trimmed,
                    voice: voice, vocal: Voice.named(voice)?.prompt ?? "")
    }

    static func suggest(for project: Project, direction: String) async throws -> [ArrangementIdea] {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), LyricWriter.isAvailable {
            let session = LanguageModelSession(instructions: """
            You are a record producer pitching three different arrangements of a song.
            Ground your choices in the lyric imagery. Give each version a distinctive short English title.
            Describe only audible features in English, including genre, groove, instruments, textures, dynamics and mix.
            Use concrete, concise phrases without artist names. Keep each description under 45 words.
            """)
            let reply = try await session.respond(to: """
            Song: \(project.title.prefix(160))
            Words: \(project.lyrics.prefix(1100))
            Starting point: \(project.style.prefix(350))
            Artist direction: \(direction.prefix(300))
            Pitch an intimate version, a rhythmic version and a cinematic version, in that order.
            """, generating: ArrangementPitch.self, options: GenerationOptions(temperature: 0.85))
            try Task.checkCancellation()
            let values = reply.content.ideas
            guard values.count == 3, values.allSatisfy({ !$0.name.trimmed.isEmpty && !$0.sound.trimmed.isEmpty }) else {
                throw ServiceError("These ideas came back incomplete. Try another direction.")
            }
            return values.enumerated().map { index, value in
                ArrangementIdea(id: index, name: String(value.name.trimmed.prefix(60)),
                                style: String(value.sound.trimmed.prefix(480)), voice: ["echo", "ember", "halo"][index])
            }
        }
        #endif
        throw ServiceError(LyricWriter.unavailableReason)
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
private struct ArrangementPitch {
    @Guide(description: "Three contrasting productions for these lyrics", .count(3))
    var ideas: [ProductionIdea]
}

@available(macOS 26.0, *)
@Generable
private struct ProductionIdea {
    @Guide(description: "Two or three words naming the arrangement")
    var name: String
    @Guide(description: "A detailed, comma-separated music production prompt")
    var sound: String
}
#endif
