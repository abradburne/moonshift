import SwiftUI
import AVFoundation

/// A read-only view of the same timed ABC notes used by the renderer.
struct ScoreRoll: View {
    let studio: Studio
    let abc: String
    var track: AudioTrack?
    @State private var score: Score?
    @State private var bars: [Score.Bar] = []
    @State private var seconds = 0.0
    @State private var problem = ""
    @State private var first = 0
    @State private var span = 4
    @State private var ghosts = false
    @State private var midi: AVMIDIPlayer?
    @State private var preparing = false
    @State private var preview = UUID().uuidString
    @State private var task: Task<Void, Never>?

    private var source: String { track?.audio ?? preview }
    private var current: Bool { studio.player.source == source }
    private var playing: Bool { current && studio.player.playing }
    private var position: Double { current ? studio.player.position : 0 }
    private var limit: Int { min(first + span, bars.count) }

    var body: some View {
        Group {
            if let score, bars.indices.contains(first) {
                let start = bars[first].start
                let end = bars[limit - 1].end
                VStack(spacing: 10) {
                    controls(score)
                    let cursor = position / seconds
                    RollGrid(score: score, bars: bars[first..<limit], ghosts: ghosts)
                        .overlay {
                            GeometryReader { proxy in
                                let width = max(1, proxy.size.width - RollGrid.gutter)
                                if current && cursor >= Double(start) && cursor < Double(end) {
                                    let fraction = (cursor - Double(start)) / Double(end - start)
                                    Rectangle().fill(.white).frame(width: 1.5)
                                        .offset(x: RollGrid.gutter + width * fraction)
                                }
                                Color.clear.contentShape(Rectangle()).onTapGesture { point in
                                    guard point.x >= RollGrid.gutter else { return }
                                    let fraction = (point.x - RollGrid.gutter) / width
                                    let time = (Double(start) + fraction * Double(end - start)) * seconds
                                    guard time < min(Double(score.length) * seconds, track?.duration ?? 600) else { return }
                                    play(at: time)
                                }
                            }
                        }
                        .frame(height: 235).clipShape(RoundedRectangle(cornerRadius: 9))
                        .help("Click a beat to play from there")
                    HStack(spacing: 12) {
                        Label("Melody", systemImage: "circle.fill").foregroundStyle(Theme.accent)
                        if score.voices.count > 1 {
                            Label("Accompaniment", systemImage: "circle.fill").foregroundStyle(Theme.cool)
                        }
                        Spacer()
                        Text("Bars \(first + 1)–\(limit) of \(bars.count)").monospacedDigit()
                    }.font(.caption).foregroundStyle(.secondary)
                    MIDIControls(studio: studio, score: score, abc: abc, start: Double(start) * seconds,
                                 ghosts: $ghosts, player: $midi)
                }
                .onChange(of: position) {
                    guard playing, seconds > 0 else { return }
                    let unit = position / seconds
                    if unit >= Double(end) || unit < Double(start),
                       let index = bars.lastIndex(where: { Double($0.start) <= unit }) {
                        first = index / span * span
                    }
                }
            } else if !problem.isEmpty {
                Text(problem).font(.callout).foregroundStyle(.secondary)
            } else { ProgressView().controlSize(.small) }
        }
        .onAppear {
            do {
                let parsed = try Score(abc)
                bars = try parsed.bars()
                seconds = LyricTiming.secondsPerUnit(abc, unit: parsed.unit)
                guard seconds.isFinite, seconds > 0 else { throw ServiceError("Check the tempo in the ABC score.") }
                score = parsed
                if current, let i = bars.lastIndex(where: { Double($0.start) * seconds <= position }) {
                    first = i / span * span
                }
            } catch {
                problem = "Piano roll unavailable. " + error.localizedDescription
            }
        }
        .onDisappear {
            task?.cancel()
            if studio.player.source == preview { studio.player.stop() }
        }
    }

    private func controls(_ score: Score) -> some View {
        HStack(spacing: 10) {
            Button {
                if playing { studio.player.pause() }
                else if current && position >= Double(bars[first].start) * seconds && position < Double(bars[limit - 1].end) * seconds {
                    studio.player.play()
                } else { play(at: Double(bars[first].start) * seconds) }
            } label: {
                Label(playing ? "Pause" : track == nil ? "Play Notes" : "Play Take", systemImage: playing ? "pause.fill" : "play.fill")
            }.disabled(preparing)
            if preparing { ProgressView().controlSize(.small) }
            let start = bars[first].start
            let key = score.key(at: start)
            Text(key.tonic.name + key.mode + " · " + score.meter(at: start).text)
                .font(.callout).foregroundStyle(.secondary)
            if !score.sections.isEmpty {
                Menu {
                    ForEach(score.sections.indices, id: \.self) { i in
                        let section = score.sections[i]
                        let bar = bars.lastIndex { $0.start <= section.start } ?? 0
                        Button("\(section.value.capitalized) · Bar \(bar + 1)") { move(bar) }
                    }
                } label: {
                    Text(score.sections.last { $0.start <= start }?.value.capitalized ?? "Sections").lineLimit(1)
                }.frame(maxWidth: 138)
            }
            Spacer(minLength: 0)
            Picker("Bars per page", selection: $span) {
                Text("4").tag(4)
                Text("8").tag(8)
            }.labelsHidden().pickerStyle(.segmented).fixedSize().help("Bars per page")
            Button { move(max(first - span, 0)) } label: { Image(systemName: "chevron.left") }
                .disabled(first == 0).accessibilityLabel("Previous bars")
            Button { move(limit) } label: { Image(systemName: "chevron.right") }
                .disabled(limit == bars.count).accessibilityLabel("Next bars")
        }.controlSize(.small)
    }

    private func move(_ bar: Int) {
        first = bar
        midi?.currentPosition = Double(bars[bar].start) * seconds
        if current { studio.player.seek(Double(bars[bar].start) * seconds) }
    }

    private func play(at time: Double) {
        if let track, !current { studio.toggle(track, title: track.name) }
        if current {
            studio.player.seek(time)
            studio.player.play()
            return
        }
        guard track == nil, !preparing else { return }
        preparing = true
        let notation = abc
        task = Task {
            defer { preparing = false }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(preview + ".wav")
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                try await Task.detached(priority: .userInitiated) { try MelodySound.write(notation, to: url) }.value
                guard !Task.isCancelled else { return }
                try studio.player.load(url, source: preview, title: "Score · " + studio.name(of: studio.project))
                studio.player.seek(time)
                studio.player.play()
            } catch { if !Task.isCancelled { studio.report(error, title: "Couldn’t play this score") } }
        }
    }
}

private struct RollGrid: View {
    static let gutter: CGFloat = 36
    let score: Score
    let bars: ArraySlice<Score.Bar>
    let ghosts: Bool

    var body: some View {
        Canvas { context, size in
            guard let start = bars.first?.start, let end = bars.last?.end else { return }
            let pitches = score.voices.flatMap { $0.notes.compactMap { $0.pitch?.midi } }
            let low = max(0, (pitches.min() ?? 60) - 2)
            let high = max(low + 15, (pitches.max() ?? 72) + 2)
            let row = (size.height - 44) / CGFloat(high - low + 1)
            let scale = (size.width - Self.gutter) / CGFloat(end - start)
            func x(_ time: Int) -> CGFloat { Self.gutter + CGFloat(time - start) * scale }
            func y(_ pitch: Int) -> CGFloat { 44 + CGFloat(high - pitch) * row }
            func fill(_ rect: CGRect, _ color: Color) { context.fill(Path(rect), with: .color(color)) }
            func label(_ text: String, _ left: CGFloat, _ center: CGFloat, _ color: Color) {
                context.draw(Text(text).font(.system(size: 10, weight: .medium, design: .rounded)).foregroundColor(color),
                             at: CGPoint(x: left, y: center), anchor: .leading)
            }
            fill(CGRect(origin: .zero, size: size), .black.opacity(0.3))
            for p in low...high {
                if [1, 3, 6, 8, 10].contains(p % 12) {
                    fill(CGRect(x: 0, y: y(p), width: size.width, height: row), .black.opacity(0.25))
                }
                if p % 12 == 0 {
                    fill(CGRect(x: 0, y: y(p) + row, width: size.width, height: 1), .white.opacity(0.13))
                    label("C\(p / 12 - 1)", 8, y(p) + row / 2, .secondary)
                }
            }
            for i in bars.indices {
                let bar = bars[i]
                let beats = score.meter(at: bar.start).beats
                let width = CGFloat(bar.length) * scale
                fill(CGRect(x: x(bar.start), y: 0, width: 1, height: size.height), .white.opacity(0.18))
                for beat in 1..<min(beats, 32) {
                    let left = x(bar.start) + width * CGFloat(beat) / CGFloat(beats)
                    fill(CGRect(x: left, y: 44, width: 1, height: size.height - 44), .white.opacity(0.055))
                }
                label(String(i + 1), x(bar.start) + 5, 12, .secondary)
            }
            for section in score.sections where section.start >= start && section.start < end {
                label(String(section.value.capitalized.prefix(bars.count > 4 ? 6 : 15)), x(section.start) + 26, 12, Theme.accent)
            }
            var previous: CGFloat = 0
            for chord in score.voices.flatMap(\.chords).sorted(by: { $0.start < $1.start })
                where chord.start >= start && chord.start < end && x(chord.start) >= previous {
                label(chord.value, x(chord.start) + 5, 32, .white.opacity(0.83))
                previous = x(chord.start) + CGFloat(chord.value.count * 7 + 8)
            }
            for index in score.voices.indices.sorted(by: { $0 != score.vocal && $1 == score.vocal }) {
                let color = index == score.vocal ? Theme.accent : Theme.cool.opacity(ghosts ? 0.23 : 0.8)
                for note in score.voices[index].notes where note.end > start && note.start < end {
                    guard let p = note.pitch else { continue }
                    let left = x(max(start, note.start))
                    let width = max(1, x(min(end, note.end)) - left - 1)
                    let rect = CGRect(x: left, y: y(p.midi) + 0.5, width: width, height: max(2, row - 1))
                    context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color))
                }
            }
        }
        .accessibilityLabel("Piano roll, bars \(bars.startIndex + 1) through \(bars.endIndex)")
    }
}
