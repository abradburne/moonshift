import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct TakeMixer: View {
    let studio: Studio
    let job: Job
    let track: AudioTrack
    let stems: [AudioTrack]
    @Environment(\.dismiss) private var dismiss
    @State private var levels: [String: Double] = [:]
    @State private var locks: Set<String> = []
    @State private var muted: Set<String> = []
    @State private var solo: String?
    @State private var players: [String: AVAudioPlayer] = [:]
    @State private var problem = ""
    @State private var stopTask: Task<Void, Never>?

    private var parts: [String: String] {
        if !stems.isEmpty { return Dictionary(uniqueKeysWithValues: stems.map { ($0.name, $0.audio) }) }
        guard let edit = job.request.edit else { return [:] }
        return edit.retainedParts(for: track.audio)
    }

    private var gains: [String: Double] {
        levels.merging(Dictionary(uniqueKeysWithValues: muted.map { ($0, 0.0) })) { _, b in b }
    }

    private var channels: some View {
        VStack(spacing: 9) {
            ForEach(parts.keys.sorted(), id: \.self) { name in
                let locked = locks.contains(name)
                HStack {
                    Button { toggle(name, in: &locks) } label: {
                        Image(systemName: locked ? "lock.fill" : "lock.open").foregroundStyle(locked ? Theme.accent : .secondary)
                    }.buttonStyle(.plain).help(locked ? "Unlock level and mute" : "Lock level and mute")
                    Text(StemModel.label(name)).lineLimit(1).minimumScaleFactor(0.85)
                        .frame(width: 127, alignment: .leading)
                    Slider(value: Binding(get: { levels[name] ?? 1 }, set: { levels[name] = $0 }), in: 0...1)
                        .disabled(locked || muted.contains(name)).accessibilityLabel(name + " volume")
                    Text("\(Int((gains[name] ?? 0) * 100))%").monospacedDigit().frame(width: 45)
                    Button("M") { toggle(name, in: &muted) }.disabled(locked)
                        .foregroundStyle(muted.contains(name) ? Theme.warning : .primary).help("Mute")
                    Button("S") { solo = solo == name ? nil : name }
                        .foregroundStyle(solo == name ? Theme.accent : .primary).help("Solo for preview")
                    Button { export(name) } label: { Image(systemName: "square.and.arrow.up") }.help("Export this part")
                }
            }
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            if parts.count > 6 {
                ScrollView { channels.padding(.trailing, 12) }.frame(height: 290)
            } else { channels }
            HStack {
                Button(players.isEmpty ? "Preview Mix" : "Stop", systemImage: players.isEmpty ? "play.fill" : "stop.fill") {
                    if players.isEmpty { play() } else { stop() }
                }
                Spacer()
                Button("Save New Mix") {
                    stop()
                    let edit = TakeEdit(action: .mix, parent: track.audio, end: track.duration,
                                        levels: gains, locks: locks, parts: parts)
                    dismiss()
                    Task { await studio.makeVersion(edit, job: job) }
                }.buttonStyle(.primary).disabled(studio.locked || !gains.values.contains(where: { $0 > 0 }))
            }
            Text("Solo affects preview only. Locks protect the level and mute setting.").font(.caption).foregroundStyle(.secondary)
            if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
        }
        .onAppear {
            if !stems.isEmpty { levels = parts.mapValues { _ in 1 } }
            else if let edit = job.request.edit {
                levels = edit.action == .mix ? edit.levels : ["backing": 0.82, edit.layer: 0.55]
                locks = edit.locks
            }
        }
        .onChange(of: gains) { update() }
        .onChange(of: solo) { update() }
        .onDisappear { stop() }
    }

    private func toggle(_ name: String, in group: inout Set<String>) {
        if !group.insert(name).inserted { group.remove(name) }
    }

    private func update() {
        for (name, player) in players {
            player.volume = solo == nil || solo == name ? Float(gains[name] ?? 0) : 0
        }
    }

    private func play() {
        do {
            studio.player.pause()
            let loaded = try parts.mapValues { try AVAudioPlayer(contentsOf: studio.service.file($0)) }
            for player in loaded.values { player.prepareToPlay() }
            players = loaded
            update()
            let time = (loaded.values.first?.deviceCurrentTime ?? 0) + 0.15
            for player in loaded.values { player.play(atTime: time) }
            stopTask = Task {
                try? await Task.sleep(for: .seconds(track.duration + 0.2))
                if !Task.isCancelled { stop() }
            }
        } catch { problem = error.localizedDescription }
    }

    private func stop() {
        stopTask?.cancel()
        for player in players.values { player.stop() }
        players = [:]
    }

    private func export(_ name: String) {
        guard let path = parts[name] else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = job.request.project.title + " - " + name + ".wav"
        panel.allowedContentTypes = [.wav]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let source = studio.service.file(path)
        Task {
            do { try await Task.detached { try AudioMaster.export(source, to: url) }.value }
            catch { problem = error.localizedDescription }
        }
    }
}
