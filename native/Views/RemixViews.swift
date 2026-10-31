import SwiftUI

/// New covers made by changing this song's music. Each one opens as a cover of its own.
struct RemixMenu: View {
    var studio: Studio
    @State private var stitching = false

    var body: some View {
        let score = studio.remixScore(of: studio.project)
        let minor = Score.isMinor(score)
        Menu {
            if score.isEmpty {
                Text("Remixing changes the song's score. Listen to the song first.")
            }
            Button(minor == true ? "Make It Major" : "Make It Minor", systemImage: "theatermasks") { Task { await studio.remix(.mood) } }
                .disabled(score.isEmpty || minor == nil)
            Button("Make It a Waltz", systemImage: "metronome") { Task { await studio.remix(.waltz) } }
                .disabled(score.isEmpty || Score.isInThree(score))
            Divider()
            Button("Frankensong…", systemImage: "bolt.heart") { stitching = true }
                .disabled(studio.heardCovers.isEmpty || studio.chordCovers.isEmpty || studio.projects.count < 2)
        } label: {
            Label("Remix", systemImage: "wand.and.stars")
        }
        .help("Make a new cover that changes this song's music: its mood, its rhythm, or its chords")
        .sheet(isPresented: $stitching) { FrankensongSheet(studio: studio) }
    }
}

/// One song's melody, another's chords, and any cover's words.
struct FrankensongSheet: View {
    var studio: Studio
    @Environment(\.dismiss) private var dismiss
    @State private var melody = ""
    @State private var chords = ""
    @State private var lyrics = ""

    private func cover(_ id: String) -> Project? { studio.projects.first { $0.id == id }.map(studio.live) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Frankensong").font(.title2.weight(.bold))
                Text("Stitch one song's melody to another's chords. Each section takes the chords of the same section in the other song (verse from verse, chorus from chorus), moved into the melody's key.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                row("Melody from", $melody, studio.heardCovers)
                row("Chords from", $chords, studio.chordCovers)
                row("Words from", $lyrics, studio.lyricCovers)
            }
            if !melody.isEmpty, melody == chords {
                Callout(text: "Choose a different song for the chords, or the melody keeps its own.", symbol: "info.circle", tint: .secondary)
            }
            Text("The new cover keeps the melody song's style and singer, and sings the words over its sections.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.quiet).keyboardShortcut(.cancelAction)
                Button("Stitch It Together") {
                    guard let tune = cover(melody), let harmony = cover(chords), let words = cover(lyrics) else { return }
                    dismiss()
                    Task { await studio.frankensong(melody: tune, chords: harmony, lyrics: words) }
                }
                .buttonStyle(.primary).keyboardShortcut(.defaultAction)
                .disabled(cover(melody) == nil || cover(chords) == nil || cover(lyrics) == nil || melody == chords)
            }
        }
        .padding(24)
        .frame(width: 480)
        .onAppear {
            let open = studio.project.id
            melody = studio.heardCovers.first { $0.id == open }?.id ?? studio.heardCovers.first?.id ?? ""
            chords = studio.chordCovers.first { $0.id != melody }?.id ?? ""
            lyrics = studio.lyricCovers.first { $0.id == melody }?.id ?? studio.lyricCovers.first?.id ?? ""
        }
    }

    private func row(_ title: String, _ selection: Binding<String>, _ covers: [Project]) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Picker(title, selection: selection) {
                ForEach(covers) { cover in
                    let song = cover.songLabel
                    Text(song.isEmpty || song == studio.name(of: cover) ? studio.name(of: cover) : "\(studio.name(of: cover)) · \(song)").tag(cover.id)
                }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity)
        }
    }
}

/// Passes a take round a game of telephone.
struct TelephoneSheet: View {
    var studio: Studio
    var job: Job
    var track: AudioTrack
    @Environment(\.dismiss) private var dismiss
    @AppStorage("TelephoneRounds") private var rounds = 5
    @AppStorage("TelephoneNewStyles") private var newStyles = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Play Telephone").font(.title2.weight(.bold))
                Text("Moonshift listens to this take and covers what it hears, then listens to that cover, round after round. Every mishearing is passed on, so the song drifts a little further each time.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                Stepper("\(rounds) rounds", value: $rounds, in: 2...10)
                Toggle("A different style every round", isOn: $newStyles)
            }
            .card(padding: 14)
            Text(timing).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.quiet).keyboardShortcut(.cancelAction)
                Button("Start") {
                    dismiss()
                    Task { await studio.playTelephone(from: track, of: job, rounds: rounds, newStyles: newStyles) }
                }
                .buttonStyle(.primary).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
    }

    private var timing: String {
        let each = "Each round is a new take of a cover called “\(studio.title(of: job)) · Telephone”."
        guard let last = studio.lastTakeSeconds else { return each }
        let minutes = max(1, Int((last * Double(rounds) / 60).rounded()))
        return each + " At the pace of your last take, the game takes about \(minutes) min."
    }
}
