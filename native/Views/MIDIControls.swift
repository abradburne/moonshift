import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct MIDIControls: View {
    let studio: Studio
    let score: Score
    let abc: String
    let start: Double
    @Binding var ghosts: Bool
    @Binding var player: AVMIDIPlayer?
    @State private var program = 0
    @State private var playbackID = UUID()

    private static let sounds: [(Int, String)] = [
        (0,"Grand Piano"), (1,"Bright Piano"), (4,"Electric Piano"), (6,"Harpsichord"), (7,"Clavinet"),
        (8,"Celesta"), (9,"Glockenspiel"), (11,"Vibraphone"), (12,"Marimba"), (13,"Xylophone"),
        (16,"Drawbar Organ"), (18,"Rock Organ"), (19,"Church Organ"), (21,"Accordion"), (22,"Harmonica"),
        (24,"Nylon Guitar"), (25,"Steel Guitar"), (26,"Jazz Guitar"), (27,"Clean Guitar"), (29,"Overdrive"),
        (32,"Upright Bass"), (33,"Finger Bass"), (38,"Synth Bass"), (40,"Violin"), (41,"Viola"),
        (42,"Cello"), (45,"Pizzicato"), (46,"Harp"), (48,"Strings"), (52,"Choir"),
        (56,"Trumpet"), (57,"Trombone"), (60,"French Horn"), (65,"Alto Sax"), (71,"Clarinet"),
        (73,"Flute"), (80,"Square Lead")
    ]

    var body: some View {
        HStack {
            Picker("Melody voice", selection: $program) {
                ForEach(Self.sounds, id: \.0) { sound in Text(sound.1).tag(sound.0) }
            }.labelsHidden().frame(width: 136).onChange(of: program) { if player != nil { preview() } }
            Button(player == nil ? "Audition" : "Stop", systemImage: player == nil ? "pianokeys" : "stop.fill") {
                if player == nil { preview() } else { stop() }
            }
            Spacer()
            if score.voices.count > 1 {
                Toggle("Ghost notes", isOn: $ghosts).toggleStyle(.checkbox)
                    .help("Dim other parts to focus on the melody")
            }
            Button("Export MIDI…") {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [UTType(filenameExtension: "mid") ?? .audio]
                panel.nameFieldStringValue = studio.name(of: studio.project) + ".mid"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                do { try score.midiFile(abc: abc, program: UInt8(program)).write(to: url, options: .atomic) }
                catch { studio.report(error, title: "Couldn’t save MIDI") }
            }
        }.controlSize(.small)
        .onDisappear { stop() }
        .onChange(of: studio.player.playing) { if studio.player.playing { stop() } }
    }

    private func stop() {
        playbackID = UUID()
        player?.stop()
        player = nil
    }

    private func preview() {
        let offset = player?.currentPosition ?? start
        stop()
        studio.player.pause()
        do {
            let midi = try AVMIDIPlayer(data: score.midiFile(abc: abc, program: UInt8(program)), soundBankURL: nil)
            midi.prepareToPlay()
            midi.currentPosition = offset
            player = midi
            let token = playbackID
            midi.play {
                Task { @MainActor in if playbackID == token { player = nil } }
            }
        } catch { studio.report(error, title: "Couldn’t play this instrument") }
    }
}
