import SwiftUI

struct AuditionControls: View {
    let studio: Studio
    let reviewing: Bool
    @State private var chorus = false
    @State private var comparison: BlindPair?
    @State private var rankingPrompt = false
    @State private var installing = false

    private var hasBoth: Bool {
        guard let health = studio.health else { return false }
        return health.ready(.flash) && (health.ready(.standard) || health.ready(.high))
    }

    var body: some View {
        Group {
            if reviewing { listeningControls } else { creationControls }
        }
        .sheet(isPresented: $chorus) { NightShiftSheet(studio: studio, chorus: true) }
        .sheet(isPresented: $installing) { SetupSheet(studio: studio, quality: studio.health?.ready(.flash) == true ? .standard : .flash) }
        .sheet(item: $comparison) { BlindComparison(studio: studio, pair: $0) }
        .confirmationDialog("Rank this project’s takes?", isPresented: $rankingPrompt, titleVisibility: .visible) {
            let remaining = studio.takeEntries.filter { $0.track.rating == nil }
            if !remaining.isEmpty {
                Button("Analyze \(remaining.count) Unrated") { studio.rankTakes(remaining) }
            }
            Button("Analyze All") { studio.rankTakes(studio.takeEntries) }
        } message: {
            Text(studio.project.isOriginal
                 ? "Ranking checks recognized lyrics and vocal presence. There’s no reference melody. The stems stay in your library. This can download the separation and speech models."
                 : "Each take is transcribed and split into stems, which stay in your library. First use may download separation and speech models. Ranking weighs melody 50%, recognized lyrics 40% and vocal presence 10%, using available measurements only. Speech recognition can miss sung words.")
        }
    }

    private var creationControls: some View {
        HStack(spacing: 10) {
            Menu("Audition Chorus") {
                Button("Current Style", systemImage: "play.circle") {
                    Task { await studio.auditionCurrentStyle() }
                }
                Button("Multiple Styles…", systemImage: "music.note.list") { chorus = true }
            }
            .disabled(!studio.canAudition)
            .fixedSize()
            .help("Hear the current sound or audition several styles in Night Shift")
            Menu("Compare Engines") {
                if hasBoth {
                    Button("Render Both · Chorus") { Task { await studio.compareEngines(chorus: true) } }.disabled(!studio.canAudition)
                    Button("Render Both · Whole Song") { Task { await studio.compareEngines(chorus: false) } }.disabled(!studio.canCreate)
                } else {
                    Button("Install \(studio.health?.ready(.flash) == true ? "YuE2" : "ACE Flash")…") { installing = true }
                }
            }
            .fixedSize()
            .help("Render the same music with YuE2 and ACE Flash for a blind comparison")
        }
    }

    private var listeningControls: some View {
        let entries = studio.takeEntries
        let pairs = BlindPair.comparisons(in: entries)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let pending = pairs.first(where: \.unvoted) {
                    Button { comparison = pending.shuffled() } label: {
                        Label("Listen Blind", systemImage: "headphones")
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Play the newest engine pair awaiting your vote")
                }
                if entries.count >= 2 {
                    Menu("Blind A/B") {
                        if !pairs.isEmpty {
                            Section("Engine comparisons") {
                                ForEach(Array(pairs.enumerated()), id: \.element.id) { index, pair in
                                    Button("Pair \(pairs.count - index) · \(pair.scope)" + (pair.unvoted ? " · New" : "")) {
                                        comparison = pair.shuffled()
                                    }
                                }
                            }
                        }
                        Button("Two Latest Takes") { comparison = BlindPair(entries: entries.prefix(2).shuffled()) }
                        Button("Random Pair") { comparison = BlindPair(entries: Array(entries.shuffled().prefix(2))) }
                    }.fixedSize()
                }
                if studio.ranking == nil && !entries.isEmpty {
                    Button("Rank Takes…") { rankingPrompt = true }.disabled(studio.locked)
                }
            }
            .controlSize(.small)
            if studio.ranking != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(studio.rankingStatus).font(.callout)
                    Button("Stop Ranking") { studio.ranking?.cancel() }.controlSize(.small)
                }
            }
        }
    }
}

private struct BlindPair: Identifiable {
    let entries: [TakeEntry]
    var id: String { entries[0].id + entries[1].id }
    var unvoted: Bool { entries.allSatisfy { $0.track.preferred == nil } }
    var scope: String { entries[0].job.request.fullSong == nil ? "Whole song" : "Chorus" }
    func shuffled() -> BlindPair { BlindPair(entries: entries.shuffled()) }

    static func comparisons(in entries: [TakeEntry]) -> [BlindPair] {
        let groups = Dictionary(grouping: entries, by: { $0.job.request.comparison })
        var seen = Set<String>()
        return entries.compactMap { first in
            guard let id = first.job.request.comparison, seen.insert(id).inserted,
                  let second = groups[id]?.first(where: { $0.job.id != first.job.id }) else { return nil }
            return BlindPair(entries: [first, second])
        }
    }
}

private struct BlindComparison: View {
    let studio: Studio
    let pair: BlindPair
    @Environment(\.dismiss) private var dismiss
    @State private var heardSeconds = [0.0, 0.0]
    @State private var winner: Int?
    @State private var player = Player()
    @State private var failure = ""
    @State private var gains = [1.0, 1.0]
    @State private var levelStatus = "Matching loudness…"

    private var currentIndex: Int? { pair.entries.firstIndex { $0.id == player.source } }
    private var canVote: Bool { heardSeconds.allSatisfy { $0 >= 0.5 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Blind A/B").font(.title2.bold())
                Spacer()
                Text(levelStatus).font(.caption).foregroundStyle(.secondary)
            }
            Text(winner == nil ? "Switch with A or B. Space pauses playback. Hear both before voting." : "Your pick is starred in Takes.")
                .foregroundStyle(.secondary)
            ForEach(0..<2, id: \.self) { index in takeRow(index) }
            if !failure.isEmpty { Text(failure).foregroundStyle(Theme.warning) }
            transport
        }
        .padding(24).frame(width: 550)
        .onAppear { studio.player.pause() }
        .onChange(of: player.position) { old, new in
            // Count ordinary playback ticks only. Switching or jumping ahead shouldn't unlock a vote.
            guard player.playing, let index = currentIndex, heardSeconds[index] < 0.5,
                  new > old, new - old < 0.2 else { return }
            heardSeconds[index] += new - old
            if heardSeconds[index] >= 0.5 { studio.markHeard(pair.entries[index].id) }
        }
        .task {
            let urls = pair.entries.map { studio.service.file($0.id) }
            guard let ffmpeg = studio.service.paths.ffmpeg else { levelStatus = "Original playback levels"; return }
            let levels = await Task.detached(priority: .utility) {
                urls.compactMap { AudioMaster.loudness($0, ffmpeg: ffmpeg) }
            }.value
            guard !Task.isCancelled else { return }
            guard levels.count == 2 else { levelStatus = "Original playback levels"; return }
            gains = AudioMaster.playbackGains(levels)
            if let i = currentIndex { player.volume = studio.player.volume * gains[i] }
            levelStatus = "Loudness matched"
        }
        .onDisappear { player.stop() }
    }

    private func takeRow(_ index: Int) -> some View {
        let entry = pair.entries[index]
        let current = currentIndex == index
        let letter = index == 0 ? "A" : "B"
        let playing = current && player.playing
        let duration = entry.track.duration
        let progress = min(1, player.position / max(0.01, duration))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { play(index) } label: {
                    Label(letter, systemImage: playing ? "pause.fill" : "play.fill")
                        .font(.headline).padding(.horizontal, 14).padding(.vertical, 7)
                }
                .buttonStyle(TileButtonStyle(selected: current))
                .keyboardShortcut(index == 0 ? "a" : "b", modifiers: [])
                .accessibilityLabel((playing ? "Pause " : "Play ") + letter)
                Text(clockText(duration)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                if heardSeconds[index] >= 0.5 && winner == nil {
                    Label("Heard", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if winner == nil {
                    Button("Pick " + letter) {
                        winner = index
                        Task { await studio.vote(entry, over: pair.entries[1-index]) }
                    }.disabled(!canVote)
                } else if winner == index {
                    Label("Your pick", systemImage: "star.fill").foregroundStyle(Theme.accent)
                }
            }
            WaveformView(samples: entry.track.waveform, progress: progress, tint: current ? Theme.accent : .secondary,
                         onSeek: { fraction in
                             if currentIndex != index { play(index, from: fraction * duration) }
                             else { player.seek(fraction * duration) }
                         })
                .frame(height: 46)
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in
                        Rectangle().fill(.primary).frame(width: 1)
                            .offset(x: max(0, proxy.size.width - 1) * progress)
                    }.allowsHitTesting(false)
                }
            if winner != nil {
                Text(entry.label).font(.callout).lineLimit(1).help(entry.label)
                if let start = entry.job.started, let end = entry.job.finished {
                    Text("Job time " + clockText(end.timeIntervalSince(start)) + (entry.job.peak_memory_gib.map { String(format: " · %.1f GB peak", $0) } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .card(padding: 14)
    }

    private var transport: some View {
        HStack(spacing: 12) {
            Button { player.seek(0) } label: { Image(systemName: "backward.end.fill") }
                .disabled(!player.isLoaded).accessibilityLabel("Restart").help("Restart")
            Button { play(currentIndex ?? 0) } label: {
                Image(systemName: player.playing ? "pause.fill" : "play.fill").frame(width: 16)
            }
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(player.playing ? "Pause" : "Play")
            .help("Play or pause with Space")
            Text(clockText(player.position)).monospacedDigit()
            Spacer()
            if let winner, pair.entries[winner].job.request.fullSong != nil {
                Button("Make Full Song") {
                    let job = pair.entries[winner].job
                    dismiss()
                    Task { await studio.renderFullSong(job) }
                }.disabled(studio.locked).buttonStyle(.primary)
            }
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
    }

    private func play(_ index: Int, from time: Double? = nil) {
        let entry = pair.entries[index]
        if player.source == entry.id { player.toggle(); return }
        let position = time ?? (player.position >= player.duration ? 0 : player.position)
        do {
            failure = ""
            player.volume = studio.player.volume * gains[index]
            try player.load(studio.service.file(entry.id), source: entry.id, title: index == 0 ? "A" : "B")
            if position < player.duration { player.seek(position) }
            player.play()
        } catch { failure = error.localizedDescription }
    }
}
