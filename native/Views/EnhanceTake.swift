import SwiftUI
import AVFoundation

@MainActor
final class EnhancePreview: ObservableObject {
    @Published var playing = false
    @Published var position = 0.0
    @Published var ready: URL?
    @Published var message = ""
    @Published var error = ""
    private var players: [AVAudioPlayer] = []
    private var ticker: Task<Void, Never>?
    private var child: ChildProcess?
    private var closed = false
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    func prepare(_ paths: Paths, source: URL, mode: Enhancement, vocals: Bool) async {
        guard message.isEmpty else { return }
        message = "Preparing preview…"
        error = ""
        let session = folder
        defer {
            message = ""
            child = nil
            if closed { try? FileManager.default.removeItem(at: session) }
        }
        do {
            let wet = try await Task.detached(priority: .userInitiated) {
                try paths.prepareEnhancement(source: source, folder: session, mode: mode, vocals: vocals) { process in
                    Task { @MainActor in
                        if self.closed { try? process.stop() } else { self.child = process }
                    }
                } progress: { text in
                    Task { @MainActor in if !self.message.isEmpty { self.message = text } }
                }
            }.value
            guard !closed else { return }
            players = try [source, wet].map { url in
                let player = try AVAudioPlayer(contentsOf: url)
                guard player.prepareToPlay() else { throw ServiceError("Couldn’t prepare playback.") }
                return player
            }
            ready = wet
        } catch { self.error = error.localizedDescription }
    }

    func blend(_ amount: Double, animated: Bool = true) {
        guard players.count == 2 else { return }
        for (i, player) in players.enumerated() {
            player.setVolume(Float(i == 0 ? 1 - amount : amount), fadeDuration: animated ? 0.025 : 0)
        }
    }

    func play(_ amount: Double) {
        guard let first = players.first else { return }
        if position >= first.duration - 0.03 { position = 0 }
        blend(amount, animated: false)
        for player in players { player.currentTime = position; player.prepareToPlay() }
        let start = first.deviceCurrentTime + 0.1
        guard players.allSatisfy({ $0.play(atTime: start) }) else {
            pause()
            error = "Couldn’t start synchronized playback."
            return
        }
        playing = true
        ticker = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            while !Task.isCancelled {
                guard let self else { return }
                if !first.isPlaying { self.pause(); self.position = 0; return }
                self.position = first.currentTime
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    func pause() {
        ticker?.cancel()
        if playing { position = players.first?.currentTime ?? position }
        for player in players { player.pause() }
        playing = false
    }

    func reset() {
        pause()
        players = []
        ready = nil
        error = ""
    }

    func close() {
        closed = true
        reset()
        if let child { Task.detached { try? child.stop() } }
        if message.isEmpty { try? FileManager.default.removeItem(at: folder) }
    }

    func open() { closed = false }
}

struct EnhanceTake: View {
    let studio: Studio
    let job: Job
    let track: AudioTrack
    @Environment(\.dismiss) private var dismiss
    @StateObject private var preview = EnhancePreview()
    @State private var mode = Enhancement.restore
    @State private var vocals = false
    @State private var amount = 0.6
    @State private var after = true
    @State private var installed = false
    private var voice: Bool { vocals && mode != .smooth }
    private var gain: Double { after ? amount : 0 }
    private var busy: Bool { !preview.message.isEmpty }
    private var paths: Paths { studio.service.paths }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Treatment", selection: $mode) {
                ForEach(Enhancement.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).disabled(busy)
            HStack {
                Text(mode == .smooth ? "Tame bright vocals and cymbals with adaptive EQ." :
                        mode == .restore ? "Repair grainy audio with Apollo." : "Follow Apollo with gentle EQ.")
                    .foregroundStyle(.secondary)
                Spacer()
                if mode != .smooth { Toggle("Vocals only", isOn: $vocals).toggleStyle(.switch).disabled(busy) }
            }
            ZStack(alignment: .leading) {
                WaveformView(samples: track.waveform, tint: after ? Theme.accent : Theme.cool)
                GeometryReader { geo in
                    Rectangle().fill(.primary).frame(width: 2)
                        .offset(x: geo.size.width * preview.position / max(0.01, track.duration))
                    Color.clear.contentShape(Rectangle()).onTapGesture { point in
                        let running = preview.playing
                        preview.pause()
                        preview.position = min(track.duration, max(0, point.x / geo.size.width * track.duration))
                        if running { preview.play(gain) }
                    }
                }
            }.frame(height: 52)
            HStack {
                Button {
                    studio.player.pause()
                    if preview.playing { preview.pause() } else { preview.play(gain) }
                } label: {
                    Image(systemName: preview.playing ? "pause.fill" : "play.fill").frame(width: 22)
                }.accessibilityLabel(preview.playing ? "Pause" : "Play").disabled(preview.ready == nil)
                Text(clockText(preview.position) + " / " + clockText(track.duration)).monospacedDigit().font(.callout)
                Spacer()
                Picker("Compare", selection: $after) {
                    Text("Before").tag(false)
                    Text("After").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 200).disabled(preview.ready == nil)
            }
            HStack {
                Slider(value: $amount, in: 0.05...1, step: 0.05) { Text("Strength") }
                Text(amount, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(width: 48)
            }
            if !preview.error.isEmpty { Text(preview.error).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                if busy {
                    ProgressView().controlSize(.small)
                    Text(preview.message)
                } else {
                    Text(voice ? "Only the estimated vocal changes." : "Local · 48 kHz lossless")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if mode != .smooth && !installed {
                        Button("Install Apollo…") { install() }.buttonStyle(.primary).disabled(studio.locked)
                    } else if preview.ready == nil {
                        Button("Prepare Preview") {
                            studio.player.pause()
                            Task { await preview.prepare(paths, source: studio.service.file(track.audio), mode: mode, vocals: voice) }
                        }.buttonStyle(.primary).disabled(studio.locked)
                    } else {
                        Button("Save Enhanced Take") { save() }.buttonStyle(.primary).disabled(studio.locked)
                    }
                }
            }
        }
        .onAppear { preview.open(); installed = paths.editInstalled("apollo") }
        .onChange(of: mode) { preview.reset(); after = true }
        .onChange(of: vocals) { preview.reset(); after = true }
        .onChange(of: amount) { after = true; preview.blend(amount) }
        .onChange(of: after) { preview.blend(gain) }
        .onDisappear { preview.close() }
    }

    private func install() {
        let local = paths
        preview.message = "Installing Apollo and vocal separation…"
        Task {
            defer { preview.message = "" }
            do {
                try await Task.detached { try local.installEditTools("apollo") }.value
                installed = true
                preview.error = ""
            } catch { preview.error = error.localizedDescription }
        }
    }

    private func save() {
        guard let wet = preview.ready else { return }
        let id = UUID(), destination = paths.enhancedPreview(id)
        do {
            preview.pause()
            try FileManager.default.createDirectory(at: paths.temporary, withIntermediateDirectories: true)
            do { try FileManager.default.linkItem(at: wet, to: destination) }
            catch { try FileManager.default.copyItem(at: wet, to: destination) }
            let edit = TakeEdit(action: .enhance, parent: track.audio, strength: amount, enhancement: mode,
                                previewID: id, vocalsOnly: voice, end: track.duration)
            dismiss()
            Task { await studio.makeVersion(edit, job: job) }
        } catch { preview.error = error.localizedDescription }
    }
}

struct AutoEnhanceSettings: View {
    let studio: Studio
    @AppStorage(AutoEnhance.enabledKey) private var enabled = false
    @AppStorage(AutoEnhance.modeKey) private var mode = Enhancement.polish
    @AppStorage(AutoEnhance.voiceKey) private var voice = true
    @AppStorage(AutoEnhance.amountKey) private var amount = 60
    @State private var installing = false
    @State private var installed = false
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Toggle("Auto Enhance", isOn: $enabled).toggleStyle(.switch).controlSize(.small)
                if enabled {
                    Picker("Treatment", selection: $mode) {
                        ForEach(Enhancement.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().fixedSize()
                    if mode != .smooth { Toggle("Vocals only", isOn: $voice).toggleStyle(.checkbox) }
                }
            }
            if enabled {
                HStack {
                    Slider(value: Binding(get: { Double(amount) }, set: { amount = Int($0.rounded()) }),
                           in: 5...100, step: 5) { Text("Strength") }.frame(maxWidth: 240)
                    Text("\(amount)%").monospacedDigit().frame(width: 46)
                }
                if mode != .smooth && !installed {
                    HStack {
                        Button("Install Apollo…") { install() }.disabled(installing)
                        if installing { ProgressView().controlSize(.small) }
                        Text(error.isEmpty ? "Until installed, only originals will be saved." : error)
                            .font(.caption).foregroundStyle(Theme.warning)
                    }
                } else {
                    Text("Keeps the original and adds an enhanced take for each new song or cover.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear { installed = studio.service.paths.editInstalled("apollo") }
        .onChange(of: enabled) { installed = studio.service.paths.editInstalled("apollo") }
    }

    private func install() {
        let paths = studio.service.paths
        installing = true
        error = ""
        Task {
            defer { installing = false }
            do {
                try await Task.detached { try paths.installEditTools("apollo") }.value
                installed = true
            } catch { self.error = error.localizedDescription }
        }
    }
}
