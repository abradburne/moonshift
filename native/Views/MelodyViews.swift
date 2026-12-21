import SwiftUI

struct MelodyShelf: View {
    let studio: Studio
    @State private var deleting: Job?
    private var batches: [Job] { studio.currentJobs.filter { $0.request.melodyOnly == true && !$0.tracks.isEmpty } }

    var body: some View {
        if (studio.project.isOriginal && studio.project.quality == .flash) || !batches.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Melodies").font(.headline)
                        Text("Hear the notes before rendering vocals.").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if studio.project.isOriginal && studio.project.quality == .flash {
                        Button { Task { await studio.exploreMelodies() } } label: {
                            Label("Explore 3 Melodies", systemImage: "music.note.list")
                        }.buttonStyle(.quiet).disabled(!studio.canCreate)
                    }
                }
                ForEach(batches) { job in
                    Divider()
                    HStack {
                        Text(job.request.project.style).lineLimit(1)
                        Spacer()
                        if let created = job.created { Text(created.friendly) }
                        Button("Delete batch", systemImage: "trash") { deleting = job }
                            .labelStyle(.iconOnly).buttonStyle(.plain).disabled(studio.locked)
                    }.font(.caption).foregroundStyle(.secondary)
                    ForEach(job.tracks) { track in
                        let playing = studio.player.source == track.audio && studio.player.playing
                        HStack(spacing: 12) {
                            Button { studio.toggle(track, title: track.name) } label: {
                                Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                                    .font(.title).foregroundStyle(Theme.accent)
                            }.buttonStyle(.plain).accessibilityLabel(playing ? "Pause" : "Play melody")
                            Text(track.name).fontWeight(.medium)
                            Text(clockText(track.duration)).monospacedDigit().foregroundStyle(.secondary)
                            Text(track.abc.components(separatedBy: .newlines).filter { $0.hasPrefix("K:") || $0.hasPrefix("Q:") }
                                .map { $0.hasPrefix("K:") ? String($0.dropFirst(2)) : String($0.split(separator: "=").last ?? "") + " BPM" }
                                .joined(separator: " · ")).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Button("Render Song") { Task { await studio.perform(track, from: job) } }
                                .disabled(studio.locked).help("Sing this melody with the original audition’s lyrics and style")
                        }
                    }
                }
            }.card(padding: 16)
            .alert("Delete these melodies?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { job in
                Button("Delete Melodies", role: .destructive) { Task { await studio.delete(job) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Rendered songs stay in your library.") }
        }
    }
}

struct RepairSheet: View {
    let studio: Studio
    let job: Job
    let track: AudioTrack
    @Environment(\.dismiss) private var dismiss
    @State private var cues: [LyricTiming.Cue] = []
    @State private var index = 0
    @State private var words = ""
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var window: RepairViewport?
    @State private var looping = false
    private var previewing: Bool { studio.player.selection != nil && studio.player.source == track.audio }
    @State private var tab = "fix"
    @State private var model = "base"
    @State private var idea = ""
    @State private var instrument = "guitar"
    @State private var busy = false
    @State private var error = ""
    @State private var installed: Set<String> = []
    @State private var branch: TakeEntry?
    @State private var splitter = StemModel.demucs
    @State private var backend = StemBackend.cpu
    @State private var hasMetal = false
    @State private var hasMLX = false
    private var chosenBackend: StemBackend { splitter == .demucs ? .cpu : backend }
    private var engine: String { tab == "mix" ? splitter.rawValue : "step-" + model }
    private var canFlash: Bool { job.request.project.quality == .flash && !track.abc.isEmpty }
    private var lyrics: String { job.request.project.lyrics }
    private var rewritten: String {
        var lines = lyrics.components(separatedBy: .newlines)
        let indices = lines.indices.filter { !LyricFit.lines(of: lines[$0]).lines.isEmpty }
        if indices.indices.contains(index), cues.indices.contains(index), lines[indices[index]].trimmed == cues[index].text {
            lines[indices[index]] = words.trimmed
        }
        return lines.joined(separator: "\n")
    }

    private func select(_ i: Int) {
        guard cues.indices.contains(i) else { return }
        let cue = cues[i]
        words = cue.text
        start = max(0, min(track.duration - 0.5, cue.start))
        end = min(track.duration, max(start + 0.5, cue.end))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Edit Take").font(.title2.bold())
                Spacer()
                Text(job.request.project.title).foregroundStyle(.secondary).lineLimit(1)
            }
            Picker("Edit", selection: $tab) {
                Text("Fix Section").tag("fix")
                Text("Enhance").tag("enhance")
                Text("Mix").tag("mix")
                Text("Add Layer").tag("add")
                Text("Versions").tag("versions")
            }.labelsHidden().pickerStyle(.segmented).disabled(busy)
            if tab == "versions" {
                versions
            } else if tab == "enhance" {
                EnhanceTake(studio: studio, job: job, track: track)
            } else if tab == "mix" {
                if job.request.edit?.action == .lego || job.request.edit?.action == .mix {
                    TakeMixer(studio: studio, job: job, track: track, stems: [])
                } else {
                    stemOptions
                }
            } else {
                if tab == "fix" { selection } else {
                    Picker("Instrument", selection: $instrument) {
                        ForEach(TakeEdit.layers, id: \.self) { name in
                            Text(name.replacingOccurrences(of: "_", with: " ").capitalized).tag(name)
                        }
                    }
                }
                direction
                Picker("Engine", selection: $model) {
                    Text("Base").tag("base")
                    Text("XL Base").tag("xl")
                    if tab == "fix" && canFlash { Text("Flash · Full render").tag("flash") }
                }.pickerStyle(.segmented).disabled(busy)
                if model == "flash" || installed.contains(engine) {
                    Text(model == "flash" ? "Flash renders a new performance and blends the selection into a copy." :
                            tab == "fix" ? "Repaint uses the surrounding audio. Words and voice may vary. Only this range changes." :
                            "ACE-Step adds a separate part. Adjust the balance in Mix on the new take.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button(tab == "fix" ? "Create Repaired Take" : "Add Layer") { create() }
                            .buttonStyle(.primary).disabled(busy || studio.locked || (tab == "fix" && (end - start < 0.5 || (!cues.isEmpty && words.trimmed.isEmpty))))
                    }
                } else { install }
            }
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            Divider()
            HStack {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Spacer()
                Text("Edits are saved as new takes.").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(24).frame(width: 550)
        .interactiveDismissDisabled(busy)
        .onChange(of: tab) {
            if previewing { studio.player.pause() }
            if tab == "add" && model == "flash" { model = "base" }
            error = ""
        }
        .sheet(item: $branch) { entry in RepairSheet(studio: studio, job: entry.job, track: entry.track) }
        .onAppear {
            splitter = studio.stemJob(for: track)?.request.edit?.splitter ?? .demucs
            hasMetal = studio.service.paths.metalAvailable
            hasMLX = studio.service.paths.deformerMLXInstalled
            backend = hasMetal && hasMLX ? .mlx : .cpu
            let engines = ["step-base", "step-xl"] + StemModel.allCases.map(\.rawValue)
            installed = Set(engines.filter { studio.service.paths.editInstalled($0) })
            if !installed.contains("step-base") && canFlash { model = "flash" }
            end = min(6, track.duration)
            cues = LyricTiming.cues(lyrics: lyrics, score: track.abc, duration: track.duration)
            if cues.map(\.text) != LyricFit.lines(of: lyrics).lines.map(\.text) {
                cues = LyricTiming.cues(lyrics: lyrics, score: "", duration: track.duration)
            }
            select(0)
        }
        .onChange(of: [start, end]) {
            if previewing { studio.player.adjustPreview(start..<end, repeatSelection: looping) }
        }
        .onChange(of: looping) {
            if previewing { studio.player.adjustPreview(start..<end, repeatSelection: looping) }
        }
        .onDisappear { if previewing { studio.player.pause() } }
    }

    @ViewBuilder private var selection: some View {
        if !cues.isEmpty {
            Picker("Lyric", selection: $index) {
                ForEach(cues.indices, id: \.self) { i in
                    Text(clockText(cues[i].start) + "   " + cues[i].text).tag(i)
                }
            }.onChange(of: index) {
                select(index)
                if let current = window { window = current.zoom((end - start) * 1.5, start: start, end: end) }
            }
            TextField("Replacement lyric", text: $words).textFieldStyle(.roundedBorder)
        }
        VStack(spacing: 10) {
            RepairWaveform(track: track, url: studio.service.file(track.audio), player: studio.player,
                           start: $start, end: $end, window: $window)
            HStack(spacing: 8) {
                Button(previewing ? "Stop" : "Play Selection", systemImage: previewing ? "stop.fill" : "play.fill") {
                    if previewing { studio.player.pause(); return }
                    studio.preview(track, title: job.request.project.title, range: start..<end, looping: looping)
                }.disabled(end - start < 0.5)
                Toggle(isOn: $looping) { Label("Loop", systemImage: "repeat") }
                    .toggleStyle(.button).tint(Theme.accent).help("Repeat the selection while you adjust it")
                Spacer()
                boundary("Start", value: $start, limits: 0...max(0, end - 0.5))
                Text("–").foregroundStyle(.secondary)
                boundary("End", value: $end, limits: min(start + 0.5, track.duration)...track.duration)
                Text(String(format: "%.2f s", end - start))
                    .font(.caption.monospacedDigit()).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Theme.accent.opacity(0.12), in: Capsule())
                    .accessibilityLabel("Duration")
                    .accessibilityValue(String(format: "%.2f seconds", end - start))
            }
        }
    }

    private func boundary(_ name: String, value: Binding<Double>, limits: ClosedRange<Double>) -> some View {
        let ticks = Int((value.wrappedValue * 100).rounded())
        return HStack(spacing: 4) {
            Text(String(format: "%d:%02d.%02d", ticks / 6000, ticks / 100 % 60, ticks % 100))
                .font(.callout.monospacedDigit())
            Stepper(name, value: value, in: limits, step: 0.05)
                .labelsHidden().controlSize(.small)
                .accessibilityValue(String(format: "%.2f seconds", value.wrappedValue))
        }.help(name + " · Adjust by 0.05 seconds")
    }

    @ViewBuilder private var direction: some View {
        if model != "flash" {
            HStack {
                TextField(tab == "fix" ? "Describe the change, e.g. a gentler delivery" : "Describe the part, e.g. a warm fingerpicked riff", text: $idea, axis: .vertical)
                    .lineLimit(1...3).textFieldStyle(.roundedBorder)
                if LyricWriter.isAvailable {
                    Button("Refine", systemImage: "wand.and.stars") {
                        busy = true
                        Task {
                            defer { busy = false }
                            do { idea = try await studio.describeEdit(song: job.request.project, idea: idea, layer: tab == "fix" ? "" : instrument) }
                            catch { self.error = error.localizedDescription }
                        }
                    }.disabled(busy || idea.trimmed.isEmpty).help("Refine this direction with Apple Intelligence")
                }
            }
        }
    }

    @ViewBuilder private var stemOptions: some View {
        Picker("Split with", selection: $splitter) {
            ForEach(StemModel.allCases, id: \.self) { choice in
                Text("\(choice.name) · \(choice.parts.count)").tag(choice)
            }
        }.pickerStyle(.segmented).disabled(busy)
            .onChange(of: splitter) { error = "" }
        if splitter != .demucs {
            Text("DeFormer · CC BY-NC 4.0 · Non-commercial use only")
                .font(.caption).foregroundStyle(.secondary)
            if installed.contains(engine) {
                if hasMLX && hasMetal {
                    Picker("Processor", selection: $backend) {
                        Text(StemBackend.mlx.label).tag(StemBackend.mlx)
                        Text(StemBackend.cpu.label).tag(StemBackend.cpu)
                    }.pickerStyle(.segmented).disabled(busy)
                } else if hasMetal {
                    HStack {
                        Text("CPU").foregroundStyle(.secondary)
                        Spacer()
                        Button(busy ? "Installing…" : "Install MLX") { installEngine() }.disabled(busy)
                    }
                } else {
                    Text("CPU · Metal unavailable").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        if let split = studio.stemJob(for: track, model: splitter, backend: chosenBackend) {
            TakeMixer(studio: studio, job: job, track: track, stems: split.tracks).id(split.id)
        } else {
            Text(splitter.parts.map(StemModel.label).joined(separator: ", "))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if installed.contains(engine) {
                Button("Separate \(splitter.parts.count) Stems") {
                    let edit = TakeEdit(action: .stems, parent: track.audio, end: track.duration,
                                        stemModel: splitter, stemBackend: chosenBackend)
                    dismiss()
                    Task { await studio.makeVersion(edit, job: job) }
                }.buttonStyle(.primary).disabled(studio.locked || busy)
            } else { install }
        }
    }

    private var install: some View {
        HStack {
            if busy { ProgressView().controlSize(.small); Text("Installing locally…") }
            else {
                if tab == "mix" {
                    Text(splitter == .demucs ? "Demucs · six stems" :
                            "\(splitter.name) · \(splitter == .small ? 184 : 610) MB plus runtime")
                } else {
                    Text(model == "xl" ? "XL Base · 20 GB plus shared files" : "Base · 4.8 GB plus shared files")
                }
                Spacer()
                Button("Install") { installEngine() }.buttonStyle(.primary)
            }
        }
    }

    private func installEngine() {
        let paths = studio.service.paths, choice = engine
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do {
                try await Task.detached { try paths.installEditTools(choice) }.value
            } catch { self.error = error.localizedDescription }
            if paths.editInstalled(choice) { installed.insert(choice) }
            if StemModel(rawValue: choice) != nil {
                hasMLX = paths.deformerMLXInstalled
                backend = hasMetal && hasMLX ? .mlx : .cpu
            }
        }
    }

    private func create() {
        let text = rewritten
        if model == "flash" {
            let patch = TakePatch(audio: track.audio, start: start, end: end)
            Task { await studio.perform(track, from: job, patch: patch, lyrics: text) }
        } else {
            let fix = tab == "fix"
            let song = job.request.project
            let lang = Locale.LanguageCode.isoLanguageCodes.first { Locale(identifier: "en").localizedString(forLanguageCode: $0.identifier) == song.language }?.identifier ?? "unknown"
            let edit = TakeEdit(action: fix ? .repaint : .lego, parent: track.audio, model: model,
                                start: fix ? start : 0, end: fix ? end : track.duration,
                                prompt: [idea.trimmed, fix ? song.musicPrompt : instrument + ", " + song.style].filter { !$0.isEmpty }.joined(separator: ", "),
                                language: lang, layer: fix ? "" : instrument)
            Task { await studio.makeVersion(edit, job: job, lyrics: fix ? text : nil) }
        }
        dismiss()
    }

    private var versions: some View {
        let entries = studio.relatedVersions(of: track)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { number, entry in
                    let parent = entries.firstIndex { $0.track.audio == entry.job.request.parentAudio }
                    HStack {
                        Button {
                            let seconds = studio.player.position
                            let switching = studio.player.source != entry.id && entries.contains { $0.id == studio.player.source }
                            studio.toggle(entry.track, title: entry.track.name)
                            if switching { studio.player.seek(seconds) }
                        } label: {
                            Image(systemName: studio.player.source == entry.id && studio.player.playing ? "pause.circle.fill" : "play.circle.fill")
                                .font(.title2).foregroundStyle(Theme.accent)
                        }.buttonStyle(.plain)
                        VStack(alignment: .leading) {
                            Text("V\(number + 1) · " + (entry.job.request.edit?.title ?? entry.track.name)).fontWeight(.medium)
                            Text([parent.map { "From V\($0 + 1)" }, entry.job.created?.friendly].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if entry.id == track.audio { Text("Current").foregroundStyle(Theme.accent) }
                        else { Button("Edit from Here") { branch = entry } }
                    }
                }
            }
        }.frame(maxHeight: 310)
    }
}
