import SwiftUI

struct Voice: Identifiable, Equatable {
    let id: String
    let name: String
    let character: String
    let symbol: String
    let color: Color
    let prompt: String

    static let all: [Voice] = [
        .init(id: "ember", name: "Adele Adore", character: "Soulful alto", symbol: "flame.fill", color: .orange,
              prompt: "Warm female alto, intimate breathy verses, powerful clear chorus, soulful phrasing"),
        .init(id: "satin", name: "Carly Rae Whisper", character: "Soft raspy female pop", symbol: "wind", color: .pink,
              prompt: "Soft female pop vocal, lightly raspy airy tone, close-mic conversational verses, bright lilting phrasing, delicate grain on held notes, buoyant melodic hooks, soft stacked harmonies"),
        .init(id: "atlas", name: "Johnny Cache", character: "Deep baritone", symbol: "mountain.2.fill", color: .blue,
              prompt: "Deep male baritone, warm resonant chest voice, textured edge, understated emotional delivery"),
        .init(id: "halo", name: "Enya Dreams", character: "Airy soprano", symbol: "sparkles", color: .mint,
              prompt: "Airy female soprano, luminous head voice, delicate breathy phrasing, floating harmonies"),
        .init(id: "riot", name: "Axl Rows", character: "Raspy rock tenor", symbol: "bolt.fill", color: .red,
              prompt: "Male rock tenor, gritty raspy timbre, explosive belted chorus, raw energetic delivery"),
        .init(id: "velvet", name: "Ella Fitsgerald", character: "Jazz contralto", symbol: "moon.fill", color: .purple,
              prompt: "Smooth female jazz contralto, intimate close-mic singing, gentle vibrato, subtle swing phrasing"),
        .init(id: "nova", name: "Bruno Bars", character: "Bright pop tenor", symbol: "star.fill", color: .pink,
              prompt: "Bright male pop tenor, clean agile voice, crisp diction, melodic runs and layered chorus harmonies"),
        .init(id: "cipher", name: "Snoop Loop", character: "Rhythmic rap", symbol: "waveform", color: .yellow,
              prompt: "Low male rap voice, articulate rhythmic flow, confident delivery, tightly locked to the beat"),
        .init(id: "jinx", name: "Nicki Montage", character: "Sharp female rap", symbol: "music.mic", color: .green,
              prompt: "Female rap voice, sharp punchy flow, playful bite, confident delivery, melodic sung hooks"),
        .init(id: "blaze", name: "Pink Noise", character: "Rock belter", symbol: "speaker.wave.3.fill", color: .indigo,
              prompt: "Female rock mezzo, raspy powerful belt, gritty edge, fearless full-throated chorus"),
        .init(id: "echo", name: "Bon Ivoire", character: "Soft indie falsetto", symbol: "leaf.fill", color: .teal,
              prompt: "Gentle male indie voice, soft falsetto, hushed close-mic verses, fragile airy delivery"),
        .init(id: "sterling", name: "Frank Sinatone", character: "Classic crooner", symbol: "music.note", color: .brown,
              prompt: "Rich male crooner baritone, smooth legato phrasing, warm vibrato, easy big-band swagger"),
        .init(id: "aria", name: "Ariana Glissando", character: "Female pop singer", symbol: "music.mic.circle.fill", color: .pink,
              prompt: "Female pop singer, bright clear modern tone, breathy intimate verses, powerful polished chorus, effortless runs and stacked harmonies"),
        .init(id: "rose", name: "Kate Blush", character: "English RP female", symbol: "crown.fill", color: .purple,
              prompt: "Female singer with a crisp received-pronunciation English accent, refined clear diction, warm mezzo tone, elegant restrained phrasing"),
        .init(id: "shard", name: "Stormzy Skies", character: "London rapper", symbol: "building.2.fill", color: .gray,
              prompt: "Male London rapper with a multicultural London English accent, grime and UK rap flow, sharp punchy delivery, quick-fire bars and ad-libs"),
        .init(id: "belle", name: "Dolly Pardon", character: "Southern twang", symbol: "sun.max.fill", color: .yellow,
              prompt: "Female country singer with a warm Southern American twang, bright open vowels, heartfelt storytelling delivery, gentle yodel breaks"),
        .init(id: "duet", name: "Sonny & Share", character: "Harmonising duet", symbol: "person.2.fill", color: .cyan,
              prompt: "Male and female vocal duet, alternating verses, blended harmonies in the chorus, call and response")
    ]
    static func named(_ id: String) -> Voice? { all.first { $0.id == id } }
}

enum CoverStep: Int, CaseIterable, Identifiable {
    case song, style, create
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .song: "Song"
        case .style: "Style"
        case .create: "Create"
        }
    }
}
