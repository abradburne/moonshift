import AVFoundation
import Darwin
import Foundation

await test("Waveform zoom clamps to audio and reads real detail at the visible offset") {
    let full = RepairViewport(duration: 300, center: 150, span: 300)
    let fit = full.zoom(6, start: 100, end: 104)
    check(fit.offset == 99 && fit.span == 6)
    check(fit.zoom(1, start: 100, end: 104).offset == 99.5)
    check(full.zoom(6, start: 0, end: 4).offset == 0)
    check(full.zoom(6, start: 296, end: 300).offset == 294)
    check(fit.zoom(600, start: 100, end: 104) == full)
    let drag = RepairDrag(start: 100, end: 104, duration: 300, scale: 80, x: fit.offset * 80 + 74)
    check(drag.bounds(translation: 4) == (100.05, 104))
    let file = try temporaryLibrary().data.appendingPathComponent("detail.wav")
    try writeTone(file, seconds: 2, rate: 48000, channels: 2, silentFirstHalf: true)
    let early = try RepairViewport(duration: 2, center: 0, span: 1).peaks(file)
    let late = try RepairViewport(duration: 2, center: 2, span: 1).peaks(file)
    check(early.count == 512 && early.allSatisfy { $0 == 0 })
    check(late.count == 512 && late.allSatisfy { $0 > 0 })
}

await test("Waveform grips trim, move and redraw while keeping a playable range") {
    func range(_ x: Double, _ delta: Double) -> (Double, Double) {
        RepairDrag(start: 10, end: 20, duration: 60, scale: 5, x: x).bounds(translation: delta)
    }
    check(range(44, 10) == (12, 20))
    check(range(106, -10) == (10, 18))
    check(range(44, 90) == (19.5, 20))
    check(range(106, -90) == (10, 10.5))
    check(range(75, 15) == (13, 23))
    check(range(75, -120) == (0, 10))
    check(range(75, 300) == (50, 60))
    check(range(250, -50) == (40, 50))
    check(range(299, 10) == (59.5, 60))
    check(range(0, 1) == (0, 0.5))
    let tiny = RepairDrag(start: 100, end: 100.5, duration: 600, scale: 0.75, x: 82)
    check(tiny.bounds(translation: 3) == (100, 104.5))
}

await test("Auto Enhance snapshots a preset, keeps originals and queues one child per take") {
    let suite = "MoonshiftTests-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    check(AutoEnhance.preference(defaults) == nil)
    defaults.set(true, forKey: AutoEnhance.enabledKey)
    let library = try temporaryLibrary()
    var request = JobRequest(kind: "generate", project: song { $0.takes = 2 })
    request.autoEnhance = AutoEnhance.preference(defaults)
    check(request.autoEnhance == AutoEnhance(mode: .polish, vocals: true, percent: 60))
    let original = try library.createJob(request, advisory: true)
    defaults.set("Smooth", forKey: AutoEnhance.modeKey)
    check(AutoEnhance.preference(defaults)?.vocals == false)
    check(try JSONDecoder().decode(JobRequest.self, from: JSONEncoder().encode(request)) == request)
    var tracks: [AudioTrack] = []
    for n in 1...2 {
        let path = try imported(library, "test-\(n).wav")
        tracks.append(AudioTrack(name: "Take", audio: path, flac: path, duration: 30, waveform: [], seed: n, abc: "", truncated: false))
    }
    library.enqueueEnhancements(for: original.id)
    check(library.jobs.count == 1)
    library.update(original.id, status: "complete") { $0.result.tracks = tracks }
    library.enqueueEnhancements(for: original.id)
    check(try library.job(original.id).tracks == tracks)
    let children = library.jobs.filter { $0.request.edit != nil }
    check(children.count == 2)
    check(Set(children.compactMap { $0.request.parentAudio }) == Set(tracks.map(\.audio)))
    for child in children {
        check(child.estimate?.advisoryMemory == true)
        check(child.request.edit?.title == "Polish · Vocals · 60%")
        check(child.request.estimateKind == "apollo" && child.request.project.takes == 1)
        check(!child.request.canAutoEnhance && child.request.autoEnhance == nil)
        _ = try library.cancelJob(child.id)
    }
    check(try library.job(original.id).status == "complete")
    library.memory = { MemoryState(total_gib: 36, available_gib: 11, free_gib: 2, limit_gib: 21.6, reserve_gib: 6) }
    let pending = try library.createJob(request.enhancementRequest(for: tracks[0])!)
    check(pending.status == "queued" && pending.estimate?.waitingForMemory == true)
    request.fullSong = request.project
    check(!request.canAutoEnhance)
    request.fullSong = nil
    request.melodyOnly = true
    check(!request.canAutoEnhance)
}

await test("Enhance preserves preview settings and uses the original residual for vocals") {
    let library = try temporaryLibrary()
    var edit = TakeEdit(action: .enhance, parent: "original.flac", strength: 0.6, enhancement: .restore,
                        previewID: UUID(), vocalsOnly: true, end: 1)
    try edit.validate()
    check(try JSONDecoder().decode(TakeEdit.self, from: JSONEncoder().encode(edit)) == edit)
    check(edit.title == "Restore · Vocals · 60%")
    edit.enhancement = .smooth
    checkThrows { try edit.validate() }
    edit.vocalsOnly = false
    try edit.validate()
    edit.previewID = nil
    checkThrows { try edit.validate() }
    let song = library.data.appendingPathComponent("song.wav")
    let voice = library.data.appendingPathComponent("voice.wav")
    let result = library.data.appendingPathComponent("residual.wav")
    try writeTone(song, seconds: 1, rate: 48000, channels: 2)
    try writeTone(voice, seconds: 1, rate: 48000, channels: 2, silentFirstHalf: true)
    try AudioMaster.mix([(song, 1), (voice, -1), (voice, 1)], to: result, protectPeaks: true)
    check(try AudioMaster.identical(song, result))
}

await test("Smooth attenuates bright tones, preserves bass and links stereo") {
    func gain(_ hz: Double, _ strength: Double) -> Double {
        var filter = StereoSmoother()
        var input = 0.0, output = 0.0, error = 0.0
        for i in 0..<24000 {
            let x = 0.2 * sin(Double(i) * 2 * .pi * hz / 48000)
            let (l, r) = filter.process(x, -x * 0.5, strength: strength)
            error = max(error, abs(l + r * 2))
            if i >= 12000 { input += x*x; output += l*l }
        }
        check(error < 1e-10)
        return sqrt(output / input)
    }
    check(abs(gain(100, 1) - 1) < 0.001)
    check(gain(5900, 0.6) < 0.85)
    check(gain(12500, 1) < gain(12500, 0.3))
    var edit = TakeEdit(action: .smooth, parent: "take.flac", strength: 0.6, end: 30)
    try edit.validate()
    check(edit.engine == "smooth")
    edit.strength = 1.1
    checkThrows { try edit.validate() }
}

await test("stem model selection survives saving, old jobs resolve to Demucs, mixes support 12 parts") {
    var edit = TakeEdit(action: .stems, parent: "take.flac", end: 12)
    let old = try JSONDecoder().decode(TakeEdit.self, from: JSONEncoder().encode(edit))
    check(old.splitter == .demucs && old.engine == "stems")
    for model in StemModel.allCases {
        edit.stemModel = model
        try edit.validate()
        check(edit.engine == model.rawValue)
        check(try JSONDecoder().decode(TakeEdit.self, from: JSONEncoder().encode(edit)) == edit)
        check(Set(model.parts).count == (model == .demucs ? 6 : 12))
    }
    edit.action = .mix
    edit.parts = Dictionary(uniqueKeysWithValues: edit.splitter.parts.map { ($0, $0 + ".flac") })
    edit.levels = edit.parts.mapValues { _ in 0.5 }
    try edit.validate()
    check(edit.retainedParts(for: "mix/audio.wav").count == 12)
    edit.parts["extra"] = "extra.flac"
    edit.levels["extra"] = 1
    checkThrows { try edit.validate() }
}

await test("DeFormer retains the requested processor and the same checkpoint for both backends") {
    let paths = try temporaryLibrary().paths
    for model in [StemModel.small, .medium] {
        var edit = TakeEdit(action: .stems, parent: "take.flac", end: 4, stemModel: model)
        check(edit.splitBackend == .cpu)
        for backend in [StemBackend.mlx, .cpu] {
            edit.stemBackend = backend
            let saved = try JSONDecoder().decode(TakeEdit.self, from: JSONEncoder().encode(edit))
            check(saved.splitBackend == backend && saved.splitter == model)
            let args = paths.deformerArguments(model, backend: saved.splitBackend, input: paths.root, output: paths.data)
            check(args.firstIndex(of: "--device").map { args[$0 + 1] } == backend.rawValue)
            check(args.firstIndex(of: "--ckpt").map { args[$0 + 1] } == paths.checkpoint(model).path)
        }
        edit.stemModel = .demucs
        edit.stemBackend = .mlx
        check(edit.splitBackend == .cpu)
    }
    check(!paths.deformerMLXInstalled)
}

await test("versioned edits validate model, time, stem levels and per-take parent") {
    var job = JobRequest(kind: "generate", project: song { $0.takes = 1 })
    var edit = TakeEdit(action: .repaint, parent: "original.flac", start: 10, end: 16, prompt: "quiet piano")
    job.edit = edit
    try job.validate()
    check(job.estimateKind == "step-base")
    check(try JSONDecoder().decode(JobRequest.self, from: JSONEncoder().encode(job)) == job)
    let library = try temporaryLibrary()
    checkThrows { _ = try library.createJob(job) }
    edit.model = "xl"
    job.edit = edit
    check(job.estimateKind == "step-xl")
    edit.start = edit.end
    checkThrows { try edit.validate() }
    edit.start = 0
    edit.action = .lego
    checkThrows { try edit.validate() }
    edit.layer = "drums"
    try edit.validate()
    edit.action = .mix
    edit.parts = ["backing": "a", "drums": "b"]
    edit.levels = ["drums": 0, "backing": 0]
    checkThrows { try edit.validate() }
    edit.levels["drums"] = 1
    edit.locks = ["guitar"]
    checkThrows { try edit.validate() }
    edit.locks = ["drums"]
    try edit.validate()
    let a = library.data.appendingPathComponent("a.wav"), b = library.data.appendingPathComponent("b.wav")
    let output = library.data.appendingPathComponent("mixed.wav")
    try writeTone(a, seconds: 1, rate: 48000, channels: 2)
    try writeTone(b, seconds: 1, rate: 48000, channels: 2, silentFirstHalf: true)
    try AudioMaster.mix([(a, 0), (b, 1)], to: output)
    check(try AudioMaster.identical(output, b))
}

await test("MIDI has separate playable voices, a conductor, tempo and section markers") {
    let abc = "X:1\nM:4/4\nL:1/4\nQ:1/4=120\nV: Vocal\nV: Ins\nK:C\n% verse\nV: Vocal\nC-D E F |\nV: Ins\nG2 A2 |"
    let score = try Score(abc)
    let file = try score.midiFile(abc: abc, program: 24)
    check(file.starts(with: Array("MThd".utf8)))
    check(file[11] == 3)
    check(file.range(of: Data([255,81,3,7,161,32])) != nil)
    check(file.range(of: Data("verse".utf8)) != nil)
    check(file.range(of: Data([192,24])) != nil)
    check(try score.midiFile(abc: abc, program: 0) != file)
}

await test("ACE checkpoints, melody audio, repairs and lyric sidecars") {
    let library = try temporaryLibrary()
    let abc = "X:1\nM:4/4\nL:1/4\nQ:1/4=120\nK:C\nC D E F |"
    let events = try [["event": "abc", "text": "partial"], ["event": "abc", "text": abc], ["event": "status"]]
        .map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(separator: "\n")
    check(MusicRender.lastScore(Data(events.utf8)) == abc)
    let original = library.data.appendingPathComponent("melody.wav")
    let new = library.data.appendingPathComponent("other.wav")
    let fixed = library.data.appendingPathComponent("fixed.wav")
    try MelodySound.write(abc, to: original)
    check(try AVAudioFile(forReading: original).length == 96000)
    try writeTone(new, seconds: 2, rate: 48000)
    let patch = TakePatch(audio: "melody.wav", start: 0.5, end: 1.5)
    try patch.apply(original: original, replacement: new, to: fixed)
    func samples(_ url: URL) throws -> [Float] {
        let f = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 96000)!
        try f.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }
    let before = try samples(original), after = try samples(fixed)
    check(before.count == after.count && before.prefix(24000) == after.prefix(24000))
    check(before.suffix(24000) == after.suffix(24000))
    check(before[30000..<70000] != after[30000..<70000])
    let lrc = LyricTiming.sidecar(lyrics: "[Verse]\nBlue sky\nRed sun", score: "", duration: 6, heard: [])
    check(lrc == "[00:00.00]Blue sky\n[00:03.00]Red sun")
    var request = JobRequest(kind: "generate", project: song { $0.engine = "ace-flash" })
    request.patch = patch
    checkThrows { try request.validate() }
    request.flashScore = abc
    try request.validate()
    check(try JSONDecoder().decode(JobRequest.self, from: JSONEncoder().encode(request)) == request)
    checkThrows { _ = try library.createJob(request) }
    request.melodyOnly = true
    checkThrows { try request.validate() }
}

await test("sidebar grouping links imports without merging covers") {
    var a = Project()
    a.cover_source = "imports/one"
    a.song_title = "Paper Satellites"
    a.song_artist = "Moonshift"
    var b = a
    b.cover_source = "imports/two"
    b.song_title = " paper  SATELLITES "
    var c = b
    c.cover_source = "imports/three"
    c.song_artist = ""
    var d = a
    d.cover_source = "imports/four"
    d.song_artist = "Someone else"
    let projects = [a, b, c, d, Project()]
    let hashes = [b.cover_source: "identical", c.cover_source: "identical"]
    let keys = SourceGroups.keys(projects, fingerprints: hashes)
    check(keys.count == 4 && keys[""] == nil)
    check(keys[a.cover_source] == keys[b.cover_source])
    check(keys[c.cover_source] == keys[b.cover_source])
    check(keys[d.cover_source] != keys[a.cover_source])
    check(keys == SourceGroups.keys(projects.reversed(), fingerprints: hashes))
}

await test("original songs need lyrics and style but no reference recording") {
    let library = try temporaryLibrary()
    var original = Project()
    original.title = Project.untitledOriginal
    original.app_mode = "original"
    original.cot = "off"
    check(!original.hasContent && original.isOriginal)
    original.style = "Indie rock"
    original.lyrics = "[Chorus]"
    check(!original.hasWords && original.hasContent)
    checkThrows { try JobRequest(kind: "generate", project: original).validate() }
    original.lyrics = "[Verse]\nBefore\n[Pre-Chorus]\nRise\n[Chorus]\nOne\nTwo\nThree\nFour\n[Bridge]\nAfter"
    let stored = try library.save(original)
    check(stored.hasContent && stored.isOriginal)
    let song = try stored.prepared(with: nil, label: true)
    check(song.abc.isEmpty && song.cover_source.isEmpty)
    let clip = try song.chorusPreview()
    check(clip.lyrics.contains("Two") && !clip.lyrics.contains("Before") && !clip.lyrics.contains("Rise") && !clip.lyrics.contains("After"))
    check(clip.max_tokens == 500 && clip.isDraftRender)
    for quality in Quality.allCases {
        var take = clip
        take.engine = quality.rawValue
        let job = try library.createJob(JobRequest(kind: "generate", project: take))
        check(job.request.project.isOriginal)
    }
    let url = library.data
    let args = MusicRender.flashArguments(paths: library.paths, project: clip, seed: 10, score: url, duration: 20, out: url)
    check(!args.contains("--score"))
    check(MusicRender.flashArguments(paths: library.paths, project: Project(), seed: 10, score: url, duration: 20, out: url).contains("--score"))
    var noHook = original
    noHook.lyrics = "[Pre-Chorus]\nNo hook"
    checkThrows { _ = try noHook.chorusPreview() }
    original.cover_source = "imports/file.wav"
    checkThrows { try original.validate() }
}

await test("identical bytes across separate imports group without renaming either file") {
    let library = try temporaryLibrary()
    let a = try imported(library), b = try imported(library)
    let hashes = SourceGroups.fingerprints([a, b], library: library, known: [:])
    check(a != b && hashes.count == 2 && hashes[a] == hashes[b])
}

await test("adaptive startup requires normal pressure and measured workloads") {
    let estimator = Estimator(installed: { _ in true }, coversInstalled: { true })
    var current = MemoryState(total_gib: 36, available_gib: 10, free_gib: 1, limit_gib: 21.6, reserve_gib: 6)
    let project = song()
    check(!estimator.estimate(project, memory: current).allowed)
    current.pressure = 1
    check(estimator.estimate(project, memory: current).pressureAware == true)
    check(estimator.estimate(project, kind: "transcribe", memory: current).allowed)
    check(!estimator.estimate(song { $0.engine = "metal-q8" }, memory: current).allowed)
    check(!estimator.estimate(song { $0.engine = "ace-flash" }, memory: current).allowed)
    check(estimator.estimate(song { $0.engine = "ace-flash"; $0.max_tokens = 500 }, memory: current).allowed)
    current.pressure = 2
    check(estimator.estimate(project, memory: current).waitingForMemory == true)
    current.available_gib = 28; current.pressure = 4
    check(!estimator.estimate(project, memory: current).allowed)
}

await test("interactive Flash renders can proceed below the recommendation without weakening live limits") {
    let library = try temporaryLibrary(available: 11)
    let runner = JobRunner(library: library)
    library.onQueued = { _ in }
    let flash = song { $0.engine = "ace-flash"; $0.max_tokens = 4500 }
    let request = JobRequest(kind: "generate", project: flash)
    checkThrows { _ = try library.createJob(request) }
    let forecast = library.queuedEstimate(flash, advisory: true)
    check(forecast.allowed && forecast.memoryWarning != nil && forecast.reason.isEmpty)
    check(forecast.waitingForMemory != true && forecast.processBudget == 21.6)
    let job = try library.createJob(request, advisory: true)
    let saved = try JSONDecoder().decode(Job.self, from: JSONEncoder().encode(job))
    check(saved.estimate?.advisoryMemory == true)
    if let (lease, current) = try runner.readyEngine(job.id, grace: 0) {
        check(current.allowed && current.memoryWarning != nil && current.processBudget == 21.6)
        flock(lease, LOCK_UN); close(lease)
    } else { check(false, "advisory job did not launch") }
    library.memory = { MemoryState(total_gib: 36, available_gib: 29, free_gib: 2, limit_gib: 21.6, reserve_gib: 6, pressure: 1) }
    let queued = try library.createJob(request, advisory: true)
    check(queued.estimate?.memoryWarning == nil)
    library.memory = { MemoryState(total_gib: 36, available_gib: 5, free_gib: 1, limit_gib: 21.6, reserve_gib: 6, pressure: 1) }
    if let (lease, current) = try runner.readyEngine(queued.id, grace: 0) {
        check(current.memoryWarning != nil && current.processBudget == 21.6)
        flock(lease, LOCK_UN); close(lease)
    } else { check(false, "memory drop blocked advisory job") }
    check(library.queuedEstimate(flash, kind: "transcribe", advisory: true).allowed)
    var invalid = flash
    invalid.lyrics = String(repeating: "x", count: 4097)
    check(!library.queuedEstimate(invalid, advisory: true).allowed)
    library.estimator.installed = { _ in false }
    check(!library.queuedEstimate(flash, advisory: true).allowed)
    library.estimator.installed = { _ in true }
    library.memory = { MemoryState(total_gib: 36, available_gib: 11, free_gib: 1, limit_gib: 21.6, reserve_gib: 6, pressure: 4) }
    check(!library.queuedEstimate(flash, advisory: true).allowed)
    checkThrows { _ = try runner.readyEngine(queued.id, grace: 0) }
    library.memory = { MemoryState(total_gib: 36, available_gib: 1, free_gib: 0, limit_gib: 21.6, reserve_gib: 6, pressure: 1) }
    check(!library.queuedEstimate(flash, advisory: true).allowed)
}

await test("a queued memory dip is cancellable, bounded and releases the engine lock") {
    let library = try temporaryLibrary()
    let runner = JobRunner(library: library)
    library.onQueued = { _ in }
    let job = try library.createJob(JobRequest(kind: "generate", project: song()))
    library.memory = { MemoryState(total_gib: 36, available_gib: 2, free_gib: 1, limit_gib: 21.6, reserve_gib: 6) }
    checkThrows { _ = try runner.readyEngine(job.id, grace: 0) }
    let lowMemory = library.memory
    var checks = 0
    library.memory = {
        checks += 1
        return checks == 1 ? lowMemory() : MemoryState(total_gib: 36, available_gib: 25, free_gib: 3, limit_gib: 21.6, reserve_gib: 6)
    }
    if let (lease, forecast) = try runner.readyEngine(job.id, grace: 4) {
        check(checks == 2 && forecast.allowed)
        flock(lease, LOCK_UN); close(lease)
    } else { check(false, "did not recover after memory dip") }
    library.update(job.id) { $0.stage = "Queued" }
    library.memory = lowMemory
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        defer { done.signal() }
        _ = try? runner.readyEngine(job.id, grace: 5)
    }
    for _ in 0..<20 where (try? library.job(job.id))?.stage == "Queued" { usleep(50_000) }
    check(try library.job(job.id).stage.hasPrefix("Waiting for memory"))
    let other = open(library.paths.engineLock.path, O_RDWR)
    check(flock(other, LOCK_EX | LOCK_NB) == 0)
    try library.cancelJob(job.id)
    check(done.wait(timeout: .now() + 2) == .success)
    close(other)
}

// MARK: Lyric files

await test("subtitle formats keep sung repetition") {
    let cases: [(String, String, String)] = [
        ("srt", "1\r\n00:00:01,000 --> 00:00:03,000\r\n<i>Come home</i>\r\n\r\n2\r\n00:00:04,000 --> 00:00:06,000\r\nCome home", "Come home\n\nCome home"),
        ("lrc", "[ar:Artist]\n[ti:Title]\n[offset:0]\n[00:01.20]Come <00:02.00>home\n[00:04.20][00:06.00]Come home\n[Chorus]\nStay", "Come home\nCome home\n[Chorus]\nStay"),
        ("vtt", "WEBVTT\n\nNOTE ignore this\nprivate cue note\n\nintro\n00:01.000 --> 00:03.000 align:start\n<v Singer>Come &amp; stay</v>\n\n00:04.000 --> 00:06.000\nCome &amp; stay", "Come & stay\n\nCome & stay"),
        ("ttml", #"<?xml version="1.0" encoding="UTF-8"?><tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" itunes:timing="Word"><head><metadata><iTunesMetadata><translations><translation><text for="L1">Ignore me</text></translation></translations></iTunesMetadata></metadata></head><body><div itunes:song-part="Verse"><p begin="1.0" end="3.0"><span begin="1.0" end="1.5">Come</span> <span begin="1.5" end="2.0">ho</span><span begin="2.0" end="3.0">me</span><span ttm:role="x-bg"><span>stay</span></span></p><p>Rock &amp; roll<br/>Again</p></div><div itunes:song-part="PreChorus"><p>Come home</p></div><div><p>Come home</p></div></body></tt>"#,
         "[Verse]\nCome home (stay)\nRock & roll\nAgain\n\n[Pre-Chorus]\nCome home\n\nCome home"),
        ("txt", "\u{FEFF}[Verse]\n123\nCome home\n\n[Chorus]\nCome home", "[Verse]\n123\nCome home\n\n[Chorus]\nCome home"),
    ]
    for (kind, text, expected) in cases {
        let parsed = try LyricFile.parse(text, extension: kind)
        check(parsed == expected, "\(kind): \(parsed.debugDescription)")
    }
    check(try LyricFile.parse("Hi", extension: ".TXT") == "Hi")
    check(try LyricFile.parse("[la:en]\n[au:Writer]\n[id:abc]\n[#:note]\n[00:01.00]Words", extension: "lrc") == "Words")
    check(LyricFile.decode(Data("こんにちは".data(using: .shiftJIS)!)) == "こんにちは")
    check(LyricFile.decode(Data("Café".data(using: .windowsCP1252)!))?.hasPrefix("Caf") == true)
    check(LyricFile.decode(Data("Plain".utf8)) == "Plain")
}

await test("empty, oversized and unsafe lyric files are refused") {
    checkThrows { _ = try LyricFile.parse("1\n00:01:00,000 --> 00:01:01,000", extension: "srt") }
    checkThrows({ _ = try LyricFile.parse(String(repeating: "x", count: 18001), extension: "txt") }, containing: "18,000")
    checkThrows { _ = try LyricFile.parse(#"<!DOCTYPE tt [<!ENTITY a "aaaa">]><tt><body><p>&a;</p></body></tt>"#, extension: "ttml") }
    checkThrows({ _ = try LyricFile.parse("<tt><body><p>Unclosed</body></tt>", extension: "ttml") }, containing: "could not be read")
}

// MARK: Lyrics and score

let sectionedScore = """
X:1
M:4/4
L:1/8
Q:1/4=120
V: Vocal clef=treble name="Vocal Melody"
V: Ins clef=treble name="Ins Melody"
K:C
% intro
V: Vocal
Z2|
V: Ins
"C"C8|C8|
% verse
V: Vocal
"C"cccc cccc|cccc cccc|
V: Ins
Z2|
% chorus
V: Vocal
c4-c4|cccc cccc|[ce]ccc cccc|]
"""

await test("the score's sections count the notes its vocal line begins") {
    let sections = LyricFit.sections(of: sectionedScore)
    check(sections.map(\.name) == ["intro", "verse", "chorus"])
    // A tied note is one note; a chord is one note; the instrument's notes do not count.
    check(sections.map(\.notes) == [0, 16, 17], "\(sections.map(\.notes))")
    check(sections.map(\.start) == [0, 4, 8], "\(sections.map(\.start))")
    check(LyricFit.sections(of: sectionedScore, tempo: 0.5).last?.start == 16)
    check(LyricFit.sections(of: "X:1\nM:4/4\nK:C\ncdef|]").isEmpty)
}

await test("lyrics are labelled with the score's sections") {
    // The blank line inside the chorus is not a section break.
    let lyrics = "Walking down the road tonight\nLooking for a little light\n\nSing it loud and sing it clear\n\nEveryone is gathered here"
    let labelled = LyricFit.labelled(lyrics, score: sectionedScore)
    check(labelled == "[Verse]\nWalking down the road tonight\nLooking for a little light\n\n[Chorus]\nSing it loud and sing it clear\nEveryone is gathered here",
          labelled ?? "nil")
    check(LyricFit(lyrics: lyrics, score: sectionedScore)?.problems == [])
    // Lyrics with their own labels, or a score without sections, are left alone.
    check(LyricFit.labelled(labelled ?? "", score: sectionedScore) == nil)
    check(LyricFit.labelled(lyrics, score: "X:1\nK:C\ncdef|]") == nil)
    check(LyricFit.Section.titled("pre-chorus") == "Pre-Chorus")
}

await test("a section with more words than notes is pointed out") {
    let lyrics = "Walking down the road tonight\nLooking for a little light\n\n" + Array(repeating: "Sing it loud and sing it clear", count: 5).joined(separator: "\n")
    let fit = LyricFit(lyrics: lyrics, score: sectionedScore, tempo: 0.5)
    check(fit?.problems.contains(.crowded(section: 2)) == true, "\(fit?.problems ?? [])")
    check(fit?.messages.contains { $0.hasPrefix("Chorus at 0:16 has") && $0.hasSuffix("17 notes. Lines there may be rushed or skipped.") } == true,
          "\(fit?.messages ?? [])")
}

// MARK: Lyrics placed by their times

await test("timed lyric files keep when each line is sung") {
    let lrc = LyricTimes.lines(in: "[ar:Artist]\n[offset:0]\n[00:01.20]Come <00:02.00>home\n[00:04.20][01:06.5]Come &amp; stay\n[00:05.00]\n[Chorus]", extension: "lrc")
    check(lrc == [.init(start: 1.2, text: "Come home"), .init(start: 4.2, text: "Come & stay"), .init(start: 66.5, text: "Come & stay")], "\(lrc)")
    check(LyricTimes.lrc(lrc) == "[00:01.20]Come home\n[00:04.20]Come & stay\n[01:06.50]Come & stay")
    // A cue's lines share out its time.
    let srt = LyricTimes.lines(in: "1\r\n00:00:01,000 --> 00:00:03,000\r\n<i>Come home</i>\r\nStay\r\n\r\n2\r\n00:01:04,500 --> 00:01:06,000\r\nGo", extension: "srt")
    check(srt == [.init(start: 1, text: "Come home"), .init(start: 2, text: "Stay"), .init(start: 64.5, text: "Go")], "\(srt)")
    let vtt = LyricTimes.lines(in: "WEBVTT\n\nintro\n00:01.000 --> 00:03.000 align:start\n<v Singer>Come &amp; stay</v>", extension: "vtt")
    check(vtt == [.init(start: 1, text: "Come & stay")], "\(vtt)")
    let ttml = LyricTimes.lines(in: #"<tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="00:00:01.5" end="00:00:03.5">Come home<br/>Again</p><p begin="12s">Stay</p><p>Untimed</p></div></body></tt>"#, extension: "ttml")
    check(ttml == [.init(start: 1.5, text: "Come home"), .init(start: 2.5, text: "Again"), .init(start: 12, text: "Stay")], "\(ttml)")
    check(LyricTimes.lines(in: "Come home", extension: "txt").isEmpty)
}

await test("edited lyrics find their lines' times by their words") {
    let timed = "[00:01.00]Come home\n[00:03.00]Stay with me tonight\n[00:05.00]Come home\n[00:07.00]Gone"
    // A changed word still matches; a new line has no time; a repeat takes its own.
    let times = LyricTimes.times(for: ["Come home", "Stay with me tonight, love", "A brand new line", "Come home (oh)"], in: timed)
    check(times == [1, 3, nil, 5], "\(times)")
    check(LyricTimes.times(for: ["Come home"], in: "") == [nil])
}

let timedScore = """
X:1
M:4/4
L:1/8
Q:1/4=120
V: Vocal clef=treble name="Vocal Melody"
V: Ins clef=treble name="Ins Melody"
K:C
% intro
V: Vocal
Z2|
V: Ins
C8|C8|
% verse
V: Vocal
cccc cccc|c4 z4|cccc cccc|c4 z4|
V: Ins
Z4|
% pre-chorus
V: Vocal
z4 cccc|z4 cccc|
V: Ins
Z2|
% chorus
V: Vocal
c4 d4|e8|z8|c4 d4|e8|z8|
V: Ins
Z6|
% outro
V: Vocal
Z2|
V: Ins
C8|C8|]
"""
// Sung a second and a half before the file says, as lyric files often are.
let timedLyrics = "Walking down the road tonight\nLooking for a little light\nHold on\nHold on\nShine on me\nShine on me"
let lyricTimes = "[00:02.50]Walking down the road tonight\n[00:06.50]Looking for a little light\n[00:11.50]Hold on\n[00:13.50]Hold on\n[00:14.50]Shine on me\n[00:22.50]Shine on me"

await test("lyric times place each line in the section it is sung in") {
    let fit = LyricFit(lyrics: timedLyrics, score: timedScore, timed: lyricTimes)
    check(fit?.timed == true)
    check(fit?.sections.map(\.lines) == [0..<0, 0..<2, 2..<4, 4..<6, 6..<6], "\(fit?.sections.map(\.lines) ?? [])")
    let labelled = LyricFit.labelled(timedLyrics, score: timedScore, timed: lyricTimes)
    check(labelled == "[Verse]\nWalking down the road tonight\nLooking for a little light\n\n[Pre-Chorus]\nHold on\nHold on\n\n[Chorus]\nShine on me\nShine on me",
          labelled ?? "nil")
    // Times from another recording do not line up with this score, and are not used.
    let elsewhere = "[00:00.00]Walking down the road tonight\n[00:00.80]Looking for a little light\n[00:01.60]Hold on\n[00:02.40]Hold on\n[00:30.00]Shine on me\n[00:31.00]Shine on me"
    check(LyricFit(lyrics: timedLyrics, score: timedScore, timed: elsewhere)?.timed == false)
}

await test("labels naming the score's sections are followed, and the times check them") {
    let labelled = "[Verse]\nWalking down the road tonight\nLooking for a little light\nHold on\nHold on\n\n[Chorus]\nShine on me\nShine on me"
    // Without times the labels are trusted, leaving the pre-chorus without words.
    let followed = LyricFit(lyrics: labelled, score: timedScore)
    check(followed?.sections.map(\.lines) == [0..<0, 0..<4, 4..<4, 4..<6, 6..<6], "\(followed?.sections.map(\.lines) ?? [])")
    // With them, the line the label misplaces is pointed out.
    let checked = LyricFit(lyrics: labelled, score: timedScore, timed: lyricTimes)
    check(checked?.problems == [], "\(checked?.problems ?? [])")
    let wrong = "[Verse]\nWalking down the road tonight\nLooking for a little light\n\n[Chorus]\nHold on\nHold on\nShine on me\nShine on me"
    let messages = LyricFit(lyrics: wrong, score: timedScore, timed: lyricTimes)?.messages ?? []
    check(messages == ["“Hold on” is labelled Chorus, but the song sings it in the Pre-Chorus at 0:12."], "\(messages)")
}

await test("Moonshift's own labels are written again, and labels typed by hand are kept") {
    var cover = Project()
    cover.lyrics = "[Verse]\nWalking down the road tonight\nLooking for a little light\nHold on\nHold on\n\n[Chorus]\nShine on me\nShine on me"
    cover.lyrics_timed = lyricTimes
    cover.labelLyrics(score: timedScore)
    check(cover.lyrics.hasPrefix("[Verse]\nWalking") && !cover.lyrics.contains("[Pre-Chorus]"), cover.lyrics)
    check(!cover.hasOwnLabels)
    // The same labels, written by Moonshift for an earlier take.
    cover.lyrics_labels = "[Verse]\n[Chorus]"
    check(cover.hasOwnLabels)
    cover.labelLyrics(score: timedScore)
    check(cover.lyrics.contains("[Pre-Chorus]\nHold on\nHold on"), cover.lyrics)
    check(cover.lyrics_labels == "[Verse]\n[Pre-Chorus]\n[Chorus]" && cover.hasOwnLabels)
    // Renaming one by hand makes them the person's own.
    cover.lyrics = cover.lyrics.replacingOccurrences(of: "[Pre-Chorus]", with: "[Build]")
    check(!cover.hasOwnLabels)
    // Earlier covers have neither field.
    let old = try JSONDecoder().decode(Project.self, from: Data(#"{"lyrics": "[Verse]\nWords"}"#.utf8))
    check(old.lyrics_timed == "" && old.lyrics_labels == "" && !old.hasOwnLabels)
}

await test("syllables are counted in English and Japanese") {
    check(LyricFit.syllables("Close your eyes and count to three") == 7)
    check(LyricFit.syllables("My heart beats like a drum (all night)") == 6)
    check(LyricFit.syllables("こんにちは きょう") == 7)
}

// MARK: Song details

await test("titles come from tags, then from the filename") {
    let tagged = SongLookup.details(duration: 123.5, tags: ["title": "Tagged song", "artist": "Tagged artist"], name: "File title")
    check(tagged == SongDetails(title: "Tagged song", artist: "Tagged artist", duration: 123.5, method: "tags"))
    let named = SongLookup.details(duration: 120, tags: [:], name: "01 Artist - Song.mp3")
    check(named.title == "Song" && named.artist == "Artist" && named.method == "filename")
}

await test("a recording's length is read locally") {
    let wav = FileManager.default.temporaryDirectory.appendingPathComponent("Moonshift Test - Tone.wav")
    try writeTone(wav, seconds: 1.5)
    let details = try await SongLookup.details(of: wav, name: wav.lastPathComponent)
    check(abs((details.duration ?? 0) - 1.5) < 0.01, "\(details)")
    check(details.title == "Tone" && details.artist == "Moonshift Test")
    let text = FileManager.default.temporaryDirectory.appendingPathComponent("notes.wav")
    try Data("not audio".utf8).write(to: text)
    do { _ = try await SongLookup.details(of: text, name: "notes.wav"); check(false, "read a text file") } catch { check(true) }
}

await test("LRCLIB results rank exact titles, the same artist and length") {
    let records = [
        SongLookup.Record(id: 1, trackName: "Home (Live)", artistName: "Singer", duration: 200, plainLyrics: "Live words"),
        SongLookup.Record(id: 2, trackName: "home", artistName: "Other", duration: 200, plainLyrics: "Other words"),
        SongLookup.Record(id: 3, trackName: "Home", artistName: "Singer", duration: 260, plainLyrics: "Far words"),
        SongLookup.Record(id: 4, trackName: "Home", artistName: "Singer", duration: 201, syncedLyrics: "[00:01.00]Close words"),
        SongLookup.Record(id: 5, trackName: "Home", artistName: "Singer", duration: 200, instrumental: true),
    ]
    let found = SongLookup.candidates(records, title: "Home", artist: "SINGER", duration: 200)
    check(found.map(\.id) == [4, 3, 2, 1], "\(found.map(\.id))")
    check(found.first?.lyrics == "Close words" && found.first?.source == "https://lrclib.net/api/get/4")
}

// MARK: Estimates

let memory = MemoryState(total_gib: 36, available_gib: 28, free_gib: 2, limit_gib: 21.6, reserve_gib: 6)

await test("Flash is explicit, respects the score and cannot resume YuE2") {
    var project = song { $0.engine = "ace-flash"; $0.max_tokens = 16000 }
    let estimator = Estimator(installed: { _ in true }, coversInstalled: { true })
    let forecast = estimator.estimate(project, memory: memory)
    check(forecast.allowed && forecast.engine == "ace-flash" && forecast.duration_ceiling_seconds == 600)
    check(forecast.cache_gib == 0 && forecast.peak_high_gib == 18)
    check(estimator.engine(for: Project()) == "metal-q8")
    checkThrows({ try JobRequest(kind: "generate", project: project, resumeFrom: "old").validate() }, containing: "cannot resume")
    project.lyrics = String(repeating: "🎶", count: 4096)
    check(!estimator.estimate(project, memory: memory).allowed)
    checkThrows({ try JobRequest(kind: "generate", project: project).validate() }, containing: "4,096")
}

await test("Flash worker produces two independent takes from the retimed score") {
    let library = try temporaryLibrary()
    let paths = library.paths
    try FileManager.default.createDirectory(at: paths.flashPython.deletingLastPathComponent(), withIntermediateDirectories: true)
    try writeTone(paths.root.appendingPathComponent("fixture.wav"), seconds: 1, rate: 48000, channels: 2)
    let stub = """
    #!/bin/sh
    set -eu
    test "$1" = -m && test "$2" = acemusic.generate || exit 1
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --out) out="$2" ;;
            --score) grep -q 'Q:1/4=60' "$2" || exit 2 ;;
            --duration) test "$2" = 4.0 || exit 3 ;;
            --staged) staged=yes ;;
        esac
        shift
    done
    test "$staged" = yes
    mkdir "$out/session"
    cp "$MOONSHIFT_HOME/fixture.wav" "$out/session/music.wav"
    """
    try stub.write(to: paths.flashPython, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.flashPython.path)
    let project = song {
        $0.engine = "ace-flash"; $0.tempo = 0.5; $0.takes = 2
        $0.abc = "X:1\nM:4/4\nL:1/4\nQ:1/4=120\nK:C\nC D E F |"
    }
    let job = try library.createJob(JobRequest(kind: "generate", project: project))
    let renderer = MusicRender(runner: JobRunner(library: library), id: job.id, request: job.request, limit: 18, log: nil)
    let tracks = try renderer.run().tracks ?? []
    check(tracks.map(\.seed) == [project.seed, project.seed + 1])
    check(tracks.allSatisfy { $0.abc.contains("Q:1/4=60") && $0.duration == 1 })
    let folder = library.folder(of: job.id).appendingPathComponent("take-1")
    check(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["audio.flac", "score.abc", "metadata.json"])
}

await test("short audition memory policy is opt-in and checks live system pressure") {
    var estimator = Estimator(installed: { _ in true }, coversInstalled: { true })
    var project = song { $0.engine = "ace-flash"; $0.max_tokens = 505 }
    var current = memory
    current.available_gib = 8; current.pressure = 1
    check(!estimator.estimate(project, memory: current).allowed)
    estimator.allowShortAuditions = { true }
    let preview = estimator.estimate(project, memory: current)
    check(preview.allowed && preview.pressureAware == true)
    current.pressure = 2
    check(!estimator.estimate(project, memory: current).allowed)
    current.pressure = 1; current.available_gib = 4
    check(!estimator.estimate(project, memory: current).allowed)
    current.available_gib = 8; project.max_tokens = 751
    check(!estimator.estimate(project, memory: current).allowed)
}

await test("model notation preserves note lengths and chords in sixteenth units") {
    let abc = "X:1\nM:4/4\nL:1/8\nQ:1/4=100\nK:C\n% chorus\nV: Vocal\n\"C\"G2G2A2G2|\"G\"E2D2D4|"
    let model = Score.performanceNotation(abc)
    check(model.contains("L:1/16") && model.contains("\"C\"G4G4A4G4") && model.contains("\"G\"E4D4D8"), model)
    check(TakeRating.melodyMatch(abc, model) == 100)
    check(Score.performanceNotation(model) == model)
    check(Score.performanceNotation("unparsed") == "unparsed")
    check(song().flashDuration(score: model) == song().flashDuration(score: abc))
    let gain = AudioMaster.playbackGains([-11.5, -16])
    check(abs(gain[0] - 0.59566) < 0.001 && gain[1] == 1)
}

await test("estimates follow length, guidance and precision") {
    let estimator = Estimator(installed: { _ in true }, coversInstalled: { true })
    var project = Project()
    project.engine = "metal-q8"; project.max_tokens = 9000; project.cot = "full"
    let one = estimator.estimate(project, memory: memory)
    var eight = project; eight.takes = 8
    var guided = project; guided.cfg_scale = 1.2
    var small = project; small.engine = "metal-q4"
    check(one.duration_ceiling_seconds == 360 && one.allowed)
    check(estimator.estimate(eight, memory: memory).peak_high_gib == one.peak_high_gib)
    check(estimator.estimate(guided, memory: memory).cache_gib > one.cache_gib * 1.9)
    check(estimator.estimate(small, memory: memory).peak_high_gib < one.peak_high_gib)
    // A sketch holds a full first chunk of cache, as long a song would.
    var sketch = project; sketch.max_tokens = 1500
    var chunk = project; chunk.max_tokens = 5120
    check(estimator.estimate(sketch, memory: memory).cache_gib == estimator.estimate(chunk, memory: memory).cache_gib)
    var tight = memory; tight.limit_gib = 8
    let constrained = estimator.estimate(project, memory: tight)
    check(!constrained.allowed && constrained.reason.contains("memory limit"))
    var automatic = project; automatic.engine = "auto"
    var less = memory; less.available_gib = 16
    let chosen = estimator.estimate(automatic, memory: less)
    check(chosen.allowed && chosen.engine == "metal-q4" && chosen.selection_note?.contains("Automatic chose 4-bit") == true)
}

await test("RS 4.6B has its own folder, size and label") {
    let estimator = Estimator(installed: { _ in true }, coversInstalled: { true })
    var high = Project(); high.engine = "metal-q8"; high.max_tokens = 9000
    var rs = high; rs.engine = Quality.rs.rawValue
    let a = estimator.estimate(high, memory: memory), b = estimator.estimate(rs, memory: memory)
    // 38 layers of song cache against 28, and larger weights.
    check(abs(b.cache_gib / a.cache_gib - 38.0 / 28.0) < 0.001)
    check(b.peak_high_gib > a.peak_high_gib + 1 && b.engine == "metal-rs")
    // Automatic never picks it, even when it is the only YuE2 installed.
    check(Estimator(installed: { $0 == "metal-rs" }, coversInstalled: { true }).engine(for: Project()) == "metal-q8")
    check(Quality.rs.folder != Quality.high.folder && Quality.rs.setupArgument == "rs" && Quality.rs.label == "YuE2 RS 4.6B")
    check(Quality.high.label == "YuE2 8-bit" && Quality.flash.label == "ACE Flash")
    check(rs.quality == .rs && !rs.isDraftRender)
}

await test("low memory and missing models are refused") {
    var project = Project(); project.engine = "metal-q4"; project.max_tokens = 1500
    var low = memory; low.available_gib = 7
    let refused = Estimator(installed: { _ in true }, coversInstalled: { true }).estimate(project, memory: low)
    check(!refused.allowed && refused.reason.contains("available memory"))
    let missing = Estimator(installed: { _ in false }, coversInstalled: { false })
    project.engine = "metal-q8"
    check(missing.estimate(project, memory: memory).reason.contains("not installed"))
    check(missing.estimate(Project(), kind: "transcribe", memory: memory).reason.contains("not installed"))
    let transcription = Estimator(installed: { _ in true }, coversInstalled: { true }).estimate(Project(), kind: "transcribe", memory: memory)
    check(transcription.allowed && transcription.peak_high_gib == 6)
    // Automatic prefers 8-bit, and falls back to whichever model is installed.
    check(Estimator(installed: { _ in true }, coversInstalled: { true }).engine(for: Project()) == "metal-q8")
    check(Estimator(installed: { $0 == "metal-q4" }, coversInstalled: { true }).engine(for: Project()) == "metal-q4")
}

// MARK: The library

await test("a job keeps the cover as it was when queued") {
    let library = try temporaryLibrary()
    var queued: [String] = []
    library.onQueued = { queued.append($0) }
    let original = try library.save(song { $0.title = "First take"; $0.cover_preset = "Vintage soul" })
    let job = try library.createJob(JobRequest(kind: "generate", project: original))
    var revised = original
    revised.lyrics = "[Chorus]\nChanged words"; revised.style = "Jazz"
    try library.save(revised)
    let stored = try library.job(job.id).request.project
    check(stored.lyrics == original.lyrics && stored.style == "Soul" && stored.cover_preset == "Vintage soul")
    check(library.projects.first?.lyrics == revised.lyrics && queued == [job.id])
    // A fresh library reads the same files.
    let reopened = try Library(paths: library.paths)
    check(try reopened.job(job.id).request.project.lyrics == original.lyrics)
    check(reopened.projects.map(\.id) == [original.id])
}

await test("cancelling is final and keeps finished takes") {
    let library = try temporaryLibrary()
    var cancelled: [String] = []
    library.onCancelled = { cancelled.append($0) }
    let job = try library.createJob(JobRequest(kind: "generate", project: song()))
    let track = AudioTrack(name: "Take 1", audio: "finished.wav", duration: 1, waveform: [], seed: 1, abc: "", truncated: false)
    library.update(job.id) { $0.result = JobResult(tracks: [track]) }
    check(try library.cancelJob(job.id).status == "cancelled" && cancelled == [job.id])
    library.update(job.id, status: "complete") { $0.stage = "Complete" }
    library.update(job.id) { $0.stage = "Rendering acoustic detail" }
    let saved = try library.job(job.id)
    check(saved.status == "cancelled" && saved.stage == "Cancelled" && saved.tracks.first?.audio == "finished.wav")
}

await test("paths outside the library and bad ids are refused") {
    let library = try temporaryLibrary()
    checkThrows { _ = try library.resolve("../../outside.wav") }
    checkThrows({ var bad = song(); bad.id = "../../bad"; try library.save(bad) }, containing: "Invalid cover identifier")
    checkThrows { _ = try library.importAudio(URL(fileURLWithPath: "/tmp/bad.py")) }
    let source = try imported(library, "recording.wav")
    check(source.hasPrefix("imports/") && source.hasSuffix(".wav"))
    check(try library.resolve(source).lastPathComponent == URL(fileURLWithPath: source).lastPathComponent)
    checkThrows { try library.deleteProject("..%2F..%2Fbad") }
}

await test("recordings are checked before a job is queued") {
    let library = try temporaryLibrary()
    let source = try imported(library, "reference.wav")
    check(try library.createJob(JobRequest(kind: "transcribe", project: Project(), source: source)).status == "queued")
    checkThrows({ try library.createJob(JobRequest(kind: "transcribe", project: Project(), source: "../../outside.wav")) }, containing: "not found")
    let missing = song { $0.cot = "melody"; $0.abc = "K:C\nCDEF|"; $0.cover_source = "missing.wav"; $0.cover_job = "imported" }
    checkThrows({ try library.createJob(JobRequest(kind: "generate", project: missing)) }, containing: "not found")
}

await test("incomplete covers and unknown jobs are refused") {
    let library = try temporaryLibrary()
    checkThrows({ try library.createJob(JobRequest(kind: "generate", project: Project())) }, containing: "style and lyrics")
    checkThrows({ try library.createJob(JobRequest(kind: "generate", project: song { $0.abc = "X:1\nK:C\nCDEF"; $0.cot = "off" })) }, containing: "score")
    checkThrows { try library.createJob(JobRequest(kind: "separate", project: song())) }
    checkThrows({ try library.save(song { $0.tempo = 3 }) }, containing: "tempo")
    check(library.jobs.isEmpty)
}

await test("unsafe memory stores nothing") {
    let library = try temporaryLibrary(available: 2)
    check(!library.queuedEstimate(song()).allowed)
    checkThrows { try library.createJob(JobRequest(kind: "generate", project: song())) }
    check(library.jobs.isEmpty)
}

await test("a running job's memory counts as free for the job behind it") {
    let library = try temporaryLibrary(available: 8)
    library.reclaimable = { 10 }
    var project = song(); project.engine = "metal-q8"; project.max_tokens = 1500
    let result = library.queuedEstimate(project)
    check(result.allowed && result.memory.available_gib == 8 && result.queued_reclaim_gib == 10)
}

await test("the revision moves only when something is written") {
    let library = try temporaryLibrary()
    let first = library.revision
    check(library.revision == first)
    let saved = try library.save(song { $0.title = "First" })
    let job = try library.createJob(JobRequest(kind: "generate", project: saved))
    let second = library.revision
    check(second > first && library.state().jobs.map(\.id) == [job.id])
    library.update(job.id) { $0.stage = "Writing the new arrangement"; $0.phase = "compose"; $0.progress = 0.5 }
    check(library.revision > second && library.state().jobs.first?.progress == 0.5)
    let third = library.revision
    library.update(job.id) { $0.progress = 0.5 }
    check(library.revision == third, "an unchanged job must not move the revision")
}

await test("a stopped render with a saved song can resume") {
    let library = try temporaryLibrary()
    let job = try library.createJob(JobRequest(kind: "generate", project: song()))
    let take = library.folder(of: job.id).appendingPathComponent("take-1")
    try FileManager.default.createDirectory(at: take, withIntermediateDirectories: true)
    try Data("[1, 2, 3]".utf8).write(to: take.appendingPathComponent("semantic-prefix.json"))
    check(!(try library.job(job.id).resumable))
    library.update(job.id, status: "failed") { $0.stage = "Progress guard"; $0.error = "stalled" }
    check(try library.job(job.id).resumable)
    let stored = try String(contentsOf: library.folder(of: job.id).appendingPathComponent("job.json"), encoding: .utf8)
    check(!stored.contains("resumable"))
    // Resuming keeps the song: the words cannot change, how it is rendered can.
    var changed = song(); changed.lyrics = "Different song"
    checkThrows({ try library.createJob(JobRequest(kind: "generate", project: changed, resumeFrom: job.id)) }, containing: "Resume preserves")
    var rendering = song(); rendering.nar_chunk_frames = 512; rendering.ode_steps = 8; rendering.engine = "metal-q8"
    check(try library.createJob(JobRequest(kind: "generate", project: rendering, resumeFrom: job.id)).status == "queued")
}

await test("a take can be extended or rendered again from its saved song") {
    let library = try temporaryLibrary()
    var project = song(); project.takes = 2; project.max_tokens = 1500; project.ode_steps = 8
    check(project.isDraftRender)
    let job = try library.createJob(JobRequest(kind: "generate", project: project))
    let second = library.folder(of: job.id).appendingPathComponent("take-2")
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
    try Data("[\(Array(repeating: "7", count: 40).joined(separator: ", "))]".utf8).write(to: second.appendingPathComponent("semantic-prefix.json"))
    library.update(job.id, status: "complete") { _ in }
    // Writing on may use another seed, guidance or quality, but keeps the words and a longer length.
    var longer = project; longer.takes = 1; longer.max_tokens = 9000; longer.seed = 77; longer.cfg_scale = 1.5; longer.engine = "metal-q8"
    check(try library.createJob(JobRequest(kind: "generate", project: longer, resumeFrom: job.id, take: 2, continuing: true)).status == "queued")
    var reworded = longer; reworded.lyrics = "Other words"
    checkThrows({ try library.createJob(JobRequest(kind: "generate", project: reworded, resumeFrom: job.id, take: 2, continuing: true)) }, containing: "Extending keeps")
    var short = longer; short.max_tokens = 32
    checkThrows({ try library.createJob(JobRequest(kind: "generate", project: short, resumeFrom: job.id, take: 2, continuing: true)) }, containing: "longer than the take")
    // Rendering the second take again draws on its own seed, one past the job's.
    var again = project; again.ode_steps = 32; again.takes = 1; again.engine = "metal-q8"; again.seed = project.seed + 1
    check(try library.createJob(JobRequest(kind: "generate", project: again, resumeFrom: job.id, take: 2)).status == "queued")
    var reseeded = again; reseeded.seed = project.seed
    checkThrows({ try library.createJob(JobRequest(kind: "generate", project: reseeded, resumeFrom: job.id, take: 2)) }, containing: "Resume preserves")
    checkThrows({ try library.createJob(JobRequest(kind: "generate", project: again, resumeFrom: job.id, take: 3)) }, containing: "no saved song")
    checkThrows({ try JobRequest(kind: "generate", project: again, continuing: true).validate() }, containing: "Choose the take")
}

await test("deleting a cover removes the recordings its earlier takes were made from") {
    let library = try temporaryLibrary()
    let first = try imported(library, "round-1.wav"), second = try imported(library, "round-2.wav")
    let cover = try library.save(song { $0.cover_source = first })
    let heard = try library.createJob(JobRequest(kind: "transcribe", project: cover, source: first))
    try library.cancelJob(heard.id)
    // The cover has moved on to the next round's recording; the first is only in its job.
    try library.save(song { $0.id = cover.id; $0.cover_source = second })
    try library.deleteProject(cover.id)
    check(!FileManager.default.fileExists(atPath: library.data.appendingPathComponent(first).path))
    check(!FileManager.default.fileExists(atPath: library.data.appendingPathComponent(second).path))
}

await test("deleting a cover removes its takes and its unshared recording") {
    let library = try temporaryLibrary()
    let source = try imported(library)
    let cover = try library.save(song { $0.cover_source = source; $0.cover_job = "t"; $0.abc = "K:C\nCDEF|"; $0.cot = "melody" })
    let twin = try library.save(song { $0.cover_source = source })
    let job = try library.createJob(JobRequest(kind: "generate", project: cover))
    let other = try library.createJob(JobRequest(kind: "generate", project: song()))
    checkThrows({ try library.deleteProject(cover.id) }, containing: "Cancel")
    checkThrows({ try library.deleteJob(job.id) }, containing: "Cancel")
    try library.cancelJob(job.id)
    check(try library.deleteProject(cover.id) == 1)
    check(!FileManager.default.fileExists(atPath: library.folder(of: job.id).path))
    check(FileManager.default.fileExists(atPath: library.folder(of: other.id).path))
    // The recording stays while another cover still uses it.
    check(FileManager.default.fileExists(atPath: library.data.appendingPathComponent(source).path))
    try library.deleteProject(twin.id)
    check(!FileManager.default.fileExists(atPath: library.data.appendingPathComponent(source).path))
    checkThrows { try library.deleteProject(twin.id) }
    try library.cancelJob(other.id)
    try library.deleteJob(other.id)
    check(library.jobs.isEmpty)
}

await test("jobs running when the app closed are marked interrupted") {
    let library = try temporaryLibrary()
    let job = try library.createJob(JobRequest(kind: "generate", project: song()))
    library.update(job.id, status: "running") { $0.engine_pid = 4242; $0.engine_started = 99 }
    let engines = library.markInterrupted()
    check(try library.job(job.id).status == "failed" && (try library.job(job.id).stage) == "Interrupted")
    check(engines.count == 1 && engines[0].pid == 4242 && engines[0].started == 99)
    check(try library.job(job.id).engine_pid == nil)
}

await test("a recording is listened to once, however many ask") {
    let library = try temporaryLibrary()
    let source = try imported(library)
    let first = try library.createJob(JobRequest(kind: "transcribe", project: Project(), source: source))
    let second = try library.createJob(JobRequest(kind: "transcribe", project: Project(), source: source))
    check(first.id == second.id && library.jobs.count == 1)
    try library.cancelJob(first.id)
    check(try library.createJob(JobRequest(kind: "transcribe", project: Project(), source: source)).id != first.id)
}

await test("a replaced recording is removed once nothing uses it") {
    let library = try temporaryLibrary()
    let old = try imported(library), kept = try imported(library)
    let cover = try library.save(song { $0.cover_source = kept })
    library.releaseImport(kept)
    check(FileManager.default.fileExists(atPath: library.data.appendingPathComponent(kept).path))
    library.releaseImport(old)
    check(!FileManager.default.fileExists(atPath: library.data.appendingPathComponent(old).path))
    _ = try library.createJob(JobRequest(kind: "transcribe", project: cover, source: kept))
    var moved = cover; moved.cover_source = ""
    try library.save(moved)
    library.releaseImport(kept)
    check(FileManager.default.fileExists(atPath: library.data.appendingPathComponent(kept).path), "a job still uses it")
}

await test("one song's jobs run together, before the next song's") {
    func job(_ name: String, _ kind: String, song source: String, at second: Int, _ status: String = "queued", cover: String = "") -> Job {
        var project = Project()
        project.id = cover; project.cover_source = kind == "generate" ? source : ""
        return Job(id: name, status: status, stage: "", created_at: String(format: "2026-10-31T00:00:%02d.000000+00:00", second),
                   request: JobRequest(kind: kind, project: project, source: kind == "transcribe" ? source : ""))
    }
    func order(_ jobs: [Job], current: String? = nil) -> [String] { Job.runOrder(jobs, current: current).map(\.id) }
    // A second cover of the song being listened to goes before the next song.
    check(order([job("tA", "transcribe", song: "a", at: 1, "running"), job("tB", "transcribe", song: "b", at: 2),
                 job("gA2", "generate", song: "a", at: 3)]) == ["tA", "gA2", "tB"])
    // A cover queued once its song was heard keeps the song's turn.
    let between = [job("tA", "transcribe", song: "a", at: 1, "complete"), job("tB", "transcribe", song: "b", at: 2),
                   job("gA", "generate", song: "a", at: 4)]
    check(order(between, current: "a") == ["gA", "tB"])
    check(order(between) == ["tB", "gA"])
    // Songs take turns by when they were first queued; finished jobs drop out.
    check(order([job("c1", "generate", song: "c", at: 1), job("b1", "generate", song: "b", at: 2),
                 job("c2", "generate", song: "c", at: 3), job("old", "generate", song: "b", at: 0, "failed")]) == ["c1", "c2", "b1"])
    // Covers written without a recording are each their own song.
    check(order([job("x1", "generate", song: "", at: 1, cover: "x"), job("y1", "generate", song: "", at: 2, cover: "y"),
                 job("x2", "generate", song: "", at: 3, cover: "x")], current: "cover:y") == ["y1", "x1", "x2"])

    let library = try temporaryLibrary()
    let a = try imported(library, "a.wav"), b = try imported(library, "b.wav")
    let listenA = try library.createJob(JobRequest(kind: "transcribe", project: Project(), source: a))
    let listenB = try library.createJob(JobRequest(kind: "transcribe", project: Project(), source: b))
    check(library.nextQueued(after: nil)?.id == listenA.id)
    library.update(listenA.id, status: "complete")
    check(library.nextQueued(after: a)?.id == listenB.id)
    library.expectFollowUp(listenA.id, true)
    check(library.awaitsFollowUp(listenA.id))
    library.expectFollowUp(listenA.id, false)
    check(!library.awaitsFollowUp(listenA.id))
}

await test("live progress is shown at once and saved now and then") {
    let library = try temporaryLibrary()
    let job = try library.createJob(JobRequest(kind: "generate", project: song()))
    let file = library.folder(of: job.id).appendingPathComponent("job.json")
    nonisolated(unsafe) var told = 0
    library.onChanged = { told += 1 }
    library.update(job.id, live: true) { $0.tokens = 25; $0.phase = "compose" }
    library.update(job.id, live: true) { $0.tokens = 50 }
    check(try library.job(job.id).tokens == 50 && told == 2)
    check(try library.job(job.id).phase_started_at != nil)
    check((try String(contentsOf: file, encoding: .utf8)).contains("\"tokens\" : 25"), "the first change is written, the next waits")
    library.update(job.id, status: "complete")
    check((try String(contentsOf: file, encoding: .utf8)).contains("\"tokens\" : 50"))
}

await test("covers written by the Python service still load") {
    let library = try temporaryLibrary()
    let id = UUID().uuidString.lowercased()
    let job = """
    {"id": "\(id)", "status": "complete", "stage": "Complete", "created_at": "2026-10-01T10:00:00.123456+00:00",
     "request": {"kind": "generate", "project": {"title": "Old", "style": "Soul", "lyrics": "Hi", "engine": "torch"}, "source": "", "resume_from": ""},
     "result": {"tracks": [{"name": "Take 1", "audio": "jobs/x/take-1/audio.wav", "flac": "jobs/x/take-1/audio.flac", "duration": 10.0,
                "waveform": [0.1], "seed": 1, "abc": "", "truncated": false}]},
     "error": "", "tokens": 0, "take": 1, "progress": null, "estimate": {"engine": "metal-q8", "unknown": 1}}
    """
    try FileManager.default.createDirectory(at: library.folder(of: id), withIntermediateDirectories: true)
    try Data(job.utf8).write(to: library.folder(of: id).appendingPathComponent("job.json"))
    let reopened = try Library(paths: library.paths)
    let loaded = try reopened.job(id)
    check(loaded.tracks.count == 1 && loaded.request.project.engine == "auto" && loaded.request.project.cot == "full")
    check(timestamp().matchesPattern(#"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{6}\+00:00$"#), timestamp())
}

// MARK: Remixes

let remixScore = """
X:1
T:
M:4/4
L:1/16
Q:1/4=120
V: Vocal clef=treble name="Vocal Melody" snm="Vocal"
V: Ins clef=treble name="Ins Melody" snm="Inst."
K:C
% intro
V: Vocal
"C"z16|"G"z16|
V: Ins
C4E4G4c4|B,4D4G4z4|
% verse
V: Vocal
"C"z4E4E4G4|"Am"A4c4-"F"c4B4|"G7"d8-d4z4|"Fmaj7"^F4F4e4z4|
V: Ins
Z4|
% chorus
V: Vocal
M:3/4
"Dm"d4_e4e4|
V: Ins
M:3/4
Z|
V: Vocal
M:4/4
K:Am
"E"^g8a8|"Am"a16|
V: Ins
M:4/4
K:Am
Z2|
"""

func pitches(_ score: Score, voice: Int = 0) -> [Int] { score.voices[voice].notes.compactMap { $0.pitch?.midi } }
func chordNames(_ score: Score) -> [String] { score.voices.flatMap { $0.chords.map(\.value) } }

await test("a score reads as timed notes and writes back unchanged") {
    let score = try Score(remixScore)
    check(score.voices.map(\.id) == ["Vocal", "Ins"] && score.sections.map(\.value) == ["intro", "verse", "chorus"])
    check(score.meters.map(\.value.text) == ["4/4", "3/4", "4/4"] && score.keys.map(\.value.text) == ["C", "Am"])
    // E E G A c(tied) B d(tied) ^F F(sharp carries in the bar) e d _e e(flat carries) ^g a a
    check(pitches(score) == [64, 64, 67, 69, 72, 72, 71, 74, 74, 66, 66, 76, 74, 75, 75, 80, 81, 81], "\(pitches(score))")
    check(score.length == 16 * 8 + 12)
    let again = try Score(score.abc)
    check(again.voices == score.voices && again.meters == score.meters && again.keys == score.keys && again.sections == score.sections, score.abc)
    check(LyricFit.sections(of: score.abc).map(\.notes) == LyricFit.sections(of: remixScore).map(\.notes))
    checkThrows({ _ = try Score("X:1\nL:1/8\nK:C\n(3CDE|") }, containing: "triplets")
    checkThrows({ _ = try Score("X:1\nL:1/8\nK:C\nC/2D|") }, containing: "shorter than")
    checkThrows({ _ = try Score("X:1\nL:1/8\nC|") }, containing: "no key")
}

await test("the mood flips between major and minor, chords and all") {
    let flipped = try Score(Score.flippingMood(remixScore))
    check(flipped.keys.map(\.value.text) == ["Cm", "A"])
    // In C minor the E, A and B fall a semitone; in A major the C, F and G rise.
    check(pitches(flipped) == [63, 63, 67, 68, 72, 72, 70, 74, 74, 66, 66, 75, 74, 75, 75, 80, 81, 81], "\(pitches(flipped))")
    check(chordNames(flipped) == ["Cm", "Gm", "Cm", "Ab", "Fm", "Gm7", "Fm7", "Ddim", "E", "A"], "\(chordNames(flipped))")
    let minor = try Score("X:1\nM:4/4\nL:1/4\nK:Am\n\"Am\"A\"F\"c\"G\"=G\"Dm\"f|").flippingMood()
    check(chordNames(minor) == ["A", "F#m", "G#dim", "D"] && pitches(minor) == [69, 73, 68, 78], "\(chordNames(minor)) \(pitches(minor))")
    // Flipping twice gives a major song back. Minor becomes natural minor, so a raised seventh
    // (the G sharp of A minor) stays raised in the major and falls on the way back.
    let back = try Score(Score.flippingMood(Score.flippingMood(remixScore)))
    let original = try Score(remixScore)
    // Notes outside the scale (the chorus's E flat in C major) are left alone by either flip, so they do not come back.
    let major = { (score: Score) in score.voices[0].notes.filter { $0.start < 16 * 6 } }
    check(major(back) == major(original) && Array(chordNames(back).prefix(8)) == Array(chordNames(original).prefix(8)))
    check(pitches(back).suffix(3) == [79, 81, 81] && back.keys == original.keys)
    checkThrows({ _ = try Score("X:1\nL:1/4\nK:Ddor\nD|").flippingMood() }, containing: "mode")
}

await test("a waltz holds each first beat twice as long, in bars of three") {
    let abc = try Score.waltz("X:1\nM:4/4\nL:1/16\nQ:1/4=120\nK:C\n% verse\nC4D4E4F4|G16|\n% chorus\nM:3/4\nA4B4c4|")
    let waltz = try Score(abc)
    // The 4/4 bars grow by half and the 3/4 bar stays, so the tempo rises to keep the length: 120 × 60 / 44.
    check(waltz.meters.map(\.value.text) == ["3/4"] && abc.contains("Q:1/4=164"), abc)
    let notes = waltz.voices[0].notes.map { [$0.start, $0.length] }
    check(notes == [[0, 8], [8, 4], [12, 8], [20, 4], [24, 12], [36, 12], [48, 4], [52, 4], [56, 4]], "\(notes)")
    check(waltz.sections.map(\.start) == [0, 48])
    check(abc.contains("G12-|G12|"), abc)
    check(LyricFit.sections(of: abc).map(\.notes) == [5, 3])
    checkThrows({ _ = try Score.waltz("X:1\nM:3/4\nL:1/4\nK:C\nCDE|") }, containing: "already in three")
}

await test("a melody borrows another song's chords, section by section, in its own key") {
    let melody = "X:1\nM:4/4\nL:1/4\nK:C\n% verse\nV: Vocal\nCDEF|GABc|CDEF|\n% chorus\nV: Vocal\nc4|c4|"
    let other = "X:1\nM:4/4\nL:1/4\nK:Em\n% chorus\nV: Vocal\n\"G\"B4|\"D\"A2\"C\"G2|\n% verse\nV: Vocal\n\"Em\"E4|z4|"
    let mixed = try Score(Score.frankensong(melody: melody, chords: other))
    // Verse from verse, looped, with the chord still sounding carried into the next bar;
    // chorus from chorus. E minor's chords move to C major's relative, A minor.
    let laid = mixed.voices[0].chords.map { "\($0.start):\($0.value)" }
    check(laid == ["0:Am", "4:Am", "8:Am", "12:C", "16:G", "18:F"], "\(laid)")
    // A note under a new chord is split and tied, but sings the same.
    let sung = { (score: Score) in score.voices[0].notes.enumerated().filter { $0.offset == 0 || !score.voices[0].notes[$0.offset - 1].tie }.compactMap(\.element.pitch?.midi) }
    check(sung(mixed) == sung(try Score(melody)))
    checkThrows({ _ = try Score.frankensong(melody: melody, chords: melody) }, containing: "no chords")

    // A chord song whose key is labelled wrong: its chords are in D, not C. They are moved by
    // what fits the melody sung over them, not by the labels.
    let tune = "X:1\nM:4/4\nL:1/4\nK:C\n% verse\nV: Vocal\nCEGE|FACA|GBdB|cGEC|"
    let mislabelled = "X:1\nM:4/4\nL:1/4\nK:C\n% verse\nV: Vocal\n\"D\"z4|\"G\"z4|\"A\"z4|\"D\"z4|"
    let fitted = try Score(Score.frankensong(melody: tune, chords: mislabelled))
    check(fitted.voices[0].chords.map(\.value) == ["C", "F", "G", "C"], "\(fitted.voices[0].chords.map(\.value))")
    // Named as the key writes them: B flat in a flat key, not A sharp.
    let flat = try Score(Score.frankensong(melody: "X:1\nM:4/4\nL:1/4\nK:F\nV: Vocal\nFAcA|_BdfB|", chords: "X:1\nM:4/4\nL:1/4\nK:G\nV: Vocal\n\"G\"z4|\"C\"z4|"))
    check(flat.voices[0].chords.map(\.value) == ["F", "Bb"], "\(flat.voices[0].chords.map(\.value))")
}

await test("an extended remix rearranges the song and its words") {
    let abc = """
    X:1
    M:4/4
    L:1/4
    Q:1/4=120
    V: Vocal
    V: Ins
    K:C
    % intro
    V: Vocal
    Z|
    V: Ins
    CEGc|
    % verse
    V: Vocal
    "C"CDEF|"G"GABc|
    V: Ins
    Z2|
    % chorus
    V: Vocal
    "F"cBAG|"C"FEDC|
    V: Ins
    Z2|
    % verse
    V: Vocal
    "C"EEEE|"G"DDDD|
    V: Ins
    Z2|
    % chorus
    V: Vocal
    "F"cBAG|"C"FEDC|
    V: Ins
    Z2|
    """
    let lyrics = "[Verse]\nOne two three four\nFive six seven eight\n\n[Chorus]\nLa la la la\nLa la la la\n\n[Verse]\nSecond verse words here\nAnd here are more of them\n\n[Chorus]\nLa la la la\nLa la la la"
    let parts = try Score(abc).extendedRemixParts()
    check(parts.map(\.name) == ["intro", "theme", "verse", "chorus", "verse", "chorus", "breakdown", "build", "chorus", "chorus", "outro", "fade"], "\(parts.map(\.name))")
    let remix = try Score.extendedRemix(abc, lyrics: lyrics)
    let score = try Score(remix.abc)
    // Twelve parts of two bars each: the chorus is only two bars long.
    check(score.length == 4 * 24, "\(score.length)")
    // The intro and breakdown rest; the theme plays the chorus melody on the instrument.
    let sung = score.voices[score.vocal].notes.filter { $0.pitch != nil }
    check(!sung.contains { $0.start < 16 } && sung.count == 6 * 8)
    let hook = score.voices[1].notes.filter { $0.pitch != nil && $0.start >= 8 && $0.start < 16 }.compactMap { $0.pitch?.midi }
    check(hook == [72, 71, 69, 67, 65, 64, 62, 60], "\(hook)")
    check(score.voices[score.vocal].chords.first.map { ($0.start, $0.value) }.map { $0 == (0, "F") } == true)
    // Each sung section has its words, and the extra choruses repeat the chorus.
    check(LyricFit.lines(of: remix.lyrics).lines.count == 12)
    check(remix.lyrics.components(separatedBy: "[Chorus]").count - 1 == 4)
    check(LyricFit(lyrics: remix.lyrics, score: remix.abc)?.problems.isEmpty == true)
}

// MARK: Instrumentals, artwork and lyric videos

await test("a take is separated once, after its own song's jobs") {
    let library = try temporaryLibrary()
    let take = try imported(library, "take.wav")
    let cover = try library.save(song())
    checkThrows({ try library.createJob(JobRequest(kind: "separate", project: cover, source: take)) }, containing: "take to separate")
    let split = try library.createJob(JobRequest(kind: "separate", project: cover, source: take, resumeFrom: UUID().uuidString.lowercased()))
    check(split.isSeparation && split.status == "queued" && split.estimate?.engine_label == "Separation · CPU")
    check(try library.createJob(JobRequest(kind: "separate", project: cover, source: take, resumeFrom: UUID().uuidString.lowercased())).id == split.id)
    checkThrows({ try library.createJob(JobRequest(kind: "separate", project: cover, source: "../outside.wav", resumeFrom: "x")) }, containing: "not found")
    // It belongs to the cover's song, not to the take's file.
    check(split.song == "cover:" + cover.id)
}

await test("syllables are counted for the lyrics' language") {
    check(LyricFit.syllables("the noche") == 2 && LyricFit.syllables("the noche", language: "Spanish") == 3)
    check(LyricFit.syllables("君の血", language: "Japanese") == 5 && LyricFit.syllables("君の血") == 3)
}

await test("lyric lines are timed by the score, then moved to the singing") {
    let score = "X:1\nM:4/4\nL:1/4\nQ:1/4=60\nK:C\n% verse\nV: Vocal\nCDEF|GABc|\n% chorus\nV: Vocal\nc4|cdef|"
    let lyrics = "[Verse]\nOne two three four\nFive six seven eight\n\n[Chorus]\nNine\nTen eleven twelve"
    let cues = LyricTiming.cues(lyrics: lyrics, score: score, duration: 16)
    check(cues.map(\.start) == [0, 4, 8, 12] && cues.map(\.section) == ["verse", "verse", "chorus", "chorus"], "\(cues.map(\.start))")
    check(cues.map(\.end) == [4, 8, 12, 16])
    // The singer came in two seconds late and the chorus was heard; "nine" was not.
    let heard = ["one", "two", "three", "four", "five", "sicks", "seven", "eight", "ten", "eleven", "twelve"].enumerated().map { index, word in
        LyricTiming.Heard(word: word, start: index < 8 ? 2 + Double(index) : 15.5 + Double(index - 8) * 0.4)
    }
    let aligned = LyricTiming.aligned(cues, to: heard)
    // "Nine" moves halfway between the shifts of the lines either side: two seconds and three and a half.
    check(aligned.map(\.start) == [2, 6, 10.75, 15.5], "\(aligned.map(\.start))")
    check(aligned[2].end == 14.75 && aligned[1].end == 10)
    check(LyricTiming.aligned(cues, to: []) == cues)
    check(LyricTiming.similar("sicks", "six") == false && LyricTiming.similar("seven", "sevin") && LyricTiming.similar("Don't", "dont") == false)
}

await test("a cover's image is kept in the library and goes when nothing uses it") {
    let library = try temporaryLibrary()
    let art = try library.saveArtwork(Data([0x89, 0x50, 0x4E, 0x47]))
    check(art.hasPrefix("artwork/") && FileManager.default.fileExists(atPath: library.data.appendingPathComponent(art).path))
    let cover = try library.save(song { $0.artwork = art })
    let twin = try library.save(song { $0.artwork = art })
    checkThrows({ try library.save(song { $0.artwork = "../../etc/passwd" }) }, containing: "artwork")
    library.releaseArtwork(art)
    check(FileManager.default.fileExists(atPath: library.data.appendingPathComponent(art).path))
    try library.deleteProject(cover.id)
    check(FileManager.default.fileExists(atPath: library.data.appendingPathComponent(art).path))
    try library.deleteProject(twin.id)
    check(!FileManager.default.fileExists(atPath: library.data.appendingPathComponent(art).path))
}

await test("a lyric video is drawn with the take's audio") {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("moonshift-video-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let audio = folder.appendingPathComponent("take.wav"), movie = folder.appendingPathComponent("video.mp4")
    try writeTone(audio, seconds: 2, rate: 48000, channels: 2)
    let cues = [LyricTiming.Cue(text: "Hello moon", section: "verse", start: 0.2, end: 1), LyricTiming.Cue(text: "こんにちは月", section: "verse", start: 1, end: 2)]
    let master = folder.appendingPathComponent("master.flac")
    _ = try MusicRender.finish(audio, lossless: master)
    for format in LyricVideo.Format.allCases {
        try await LyricVideo(audio: format == .square ? master : audio, duration: 2, cues: cues, title: "Test", subtitle: "Song · Style", artwork: nil, format: format)
            .write(to: movie, isCancelled: { false }) { _ in }
        let asset = AVURLAsset(url: movie)
        let length = try await asset.load(.duration).seconds
        let video = try await asset.loadTracks(withMediaType: .video).first
        let size = try await video?.load(.naturalSize)
        let sound = try await asset.loadTracks(withMediaType: .audio).count
        check(abs(length - 2) < 0.1 && size == format.size && sound == 1, "\(format) \(length) \(String(describing: size))")
    }
}

await test("chorus auditions isolate matching lyrics without losing the complete performance") {
    var project = song()
    project.abc = "X:1\nM:4/4\nL:1/4\nQ:1/4=60\nK:C\n% verse\nV: Vocal\nCDEF|GABc|\n% chorus\nV: Vocal\n\"Am\"c4|cdef|"
    project.lyrics = "[Verse]\nDay dawns bright\n\n[Chorus]\nWe sing along"
    project.tempo = 0.5
    let preview = try project.chorusPreview()
    check(preview.lyrics == "[Chorus]\nWe sing along", preview.lyrics)
    check(preview.abc.contains("Am") && !preview.abc.contains("% verse"))
    check(preview.max_tokens == 425 && preview.isDraftRender && project.ode_steps == 32)
    var request = JobRequest(kind: "generate", project: preview)
    request.comparison = "pair"; request.fullSong = project
    let saved = try JSONDecoder().decode(JobRequest.self, from: JSONEncoder().encode(request))
    check(saved == request && saved.fullSong?.abc.contains("% verse") == true)
    project.engine = "ace-flash"
    check(try !project.chorusPreview().isDraftRender)
    project.abc = project.abc.replacingOccurrences(of: "% chorus", with: "% outro")
    checkThrows { _ = try project.chorusPreview() }
}

await test("ratings measure pitch, lyric order, repeats and unavailable evidence") {
    let abc = "X:1\nM:4/4\nL:1/4\nQ:1/4=60\nK:C\nV: Vocal\nCDEF|GABc|"
    check(TakeRating.melodyMatch(abc, abc) == 100)
    check(TakeRating.melodyMatch(abc, abc.replacingOccurrences(of: "CDEF|", with: "Z|CDEF|")) == 100)
    check(TakeRating.melodyMatch(abc, abc.replacingOccurrences(of: "CDEF|GABc|", with: "Z2|")) == 0)
    check(TakeRating.melodyMatch("", abc) == nil)
    check(TakeRating.lyricMatch("[Chorus]\nGo go home!", ["go","home"]) == 66)
    check(TakeRating.lyricMatch("one two", ["two","one"]) == 50)
    check(TakeRating.lyricMatch("Hi", []) == nil)
    check(TakeRating(melody: 90, lyrics: nil, presence: nil).score == 90)
    check(TakeRating(melody: 100, lyrics: 50, presence: 0).score == 70)
}

await test("repeat imports share only compatible transcription results and have independent previews") {
    let library = try temporaryLibrary()
    let a = try imported(library, "original.wav"), b = try imported(library, "renamed.wav")
    let one = try library.save(song { $0.cover_source = a })
    let two = try library.save(song { $0.cover_source = b })
    let job = try library.createJob(JobRequest(kind: "transcribe", project: one, source: a))
    let preview = library.folder(of: job.id).appendingPathComponent("melody-preview.wav")
    try writeTone(preview, seconds: 1)
    let key = try library.transcriptionKey(a)
    check(try key == library.transcriptionKey(b))
    let track = AudioTrack(name: "Preview", audio: library.relative(preview), duration: 1, waveform: [], seed: 0, abc: "", truncated: false)
    library.update(job.id, status: "complete") {
        $0.result = JobResult(tracks: [track], abc: "melody", full_abc: "full", source: a, transcriptionKey: key)
    }
    let next = try library.createJob(JobRequest(kind: "transcribe", project: two, source: b))
    let result = library.cachedTranscription(key: key, source: b, id: next.id)
    check(result?.abc == "melody" && result?.source == b && result?.reusedScore == true)
    try library.deleteProject(one.id)
    check(try library.resolve(result?.tracks?.first?.audio ?? "").lastPathComponent == "melody-preview.wav")
    try Data("changed".utf8).write(to: library.resolve(b))
    check(try key != library.transcriptionKey(b))
}

await test("lossless masters export WAV and retain mismatched originals") {
    let root = try temporaryLibrary().data
    let wav = root.appendingPathComponent("original.wav"), flac = root.appendingPathComponent("master.flac")
    let out = root.appendingPathComponent("export.wav")
    try writeTone(wav, seconds: 2, rate: 48000, channels: 2)
    _ = try MusicRender.finish(wav, lossless: flac)
    check(try AudioMaster.identical(wav, flac))
    check(try TakeRating.vocalPresence(vocals: wav, backing: flac) == 100)
    try AudioMaster.export(flac, to: out)
    check(try AudioMaster.identical(wav, out))
    check(AudioMaster.compact(wav, flac: flac) == flac && !FileManager.default.fileExists(atPath: wav.path))
    try writeTone(wav, seconds: 1, rate: 48000)
    check(AudioMaster.compact(wav, flac: flac) == wav && FileManager.default.fileExists(atPath: wav.path))
    let player = try AVAudioPlayer(contentsOf: flac)
    player.currentTime = 1
    check(abs(player.currentTime - 1) < 0.1)
}

// MARK: Rendering

await test("tempo scales the score's marks and leaves the notes") {
    let score = "X:1\nM:4/4\nL:1/16\nQ:1/4=125\nK:F\nV: Vocal\nz6c2c2d2a2f2|\n"
    check(MusicRender.retime(score, 1.0) == score)
    check(MusicRender.retime(score, 0.8) == score.replacingOccurrences(of: "Q:1/4=125", with: "Q:1/4=100"))
    check(MusicRender.retime("Q:120\nCDEF|", 1.25) == "Q:150\nCDEF|")
    check(MusicRender.retime("Q:1/4=40\nCDEF|", 0.5).contains("Q:1/4=30"))
}

await test("song tokens load from both layouts the engine writes") {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    try Data("[1, 2, 3]".utf8).write(to: file)
    check(try MusicRender.semanticArtifact(file).0 == [1, 2, 3])
    let hex = Data("[1,2,3]".utf8).map { String(format: "%02x", $0) }.joined()
    try Data(#"{"payload_hex": "\#(hex)", "meta": {"truncated": "true"}}"#.utf8).write(to: file)
    let (codes, meta) = try MusicRender.semanticArtifact(file)
    check(codes == [1, 2, 3] && meta["truncated"] as? String == "true")
    try Data(#"[1, 2.5]"#.utf8).write(to: file)
    checkThrows { _ = try MusicRender.semanticArtifact(file) }
}

await test("engine log lines become progress") {
    var project = Project(); project.max_tokens = 1000; project.ode_steps = 32
    func job(after line: String) -> Job? {
        guard let change = MusicRender.progress(in: line, project: project) else { return nil }
        var job = Job(id: "x", status: "running", stage: "", created_at: "", request: JobRequest(kind: "generate", project: project))
        change(&job)
        return job
    }
    check(job(after: "moonwire.progress.semantic 250")?.progress == 0.25)
    check(job(after: "moonwire.progress.semantic 250")?.tokens == 250)
    check(job(after: "yue2.ar.generate.emitted_tokens = 77")?.tokens == 77)
    check(job(after: "moonwire.progress.flow 16")?.progress == 0.5)
    check(job(after: "moonwire.progress.vae 750")?.stage == "Decoding stereo audio")
    check(job(after: "moonwire.progress.vae 750")?.progress == 0.75)
    check(job(after: "loading tensors") == nil)
}

await test("finished audio is checked, kept losslessly and drawn") {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let wav = folder.appendingPathComponent("audio.wav")
    try writeTone(wav, seconds: 2, rate: 48000, channels: 2, silentFirstHalf: true)
    let finished = try MusicRender.finish(wav, lossless: folder.appendingPathComponent("audio.flac"))
    check(abs(finished.duration - 2) < 0.001 && finished.waveform.count == 300)
    check(finished.waveform[0] == 0 && finished.waveform[299] > 0.4, "\(finished.waveform.prefix(3)) … \(finished.waveform.suffix(3))")
    let flac = try AVAudioFile(forReading: folder.appendingPathComponent("audio.flac"))
    check(flac.length == 96000 && flac.fileFormat.channelCount == 2)
    try writeTone(wav, seconds: 1, rate: 44100)
    checkThrows({ _ = try MusicRender.finish(wav, lossless: folder.appendingPathComponent("audio.flac")) }, containing: "invalid audio")
}

// MARK: Processes

await test("the engine lock excludes a second holder until released") {
    let library = try temporaryLibrary()
    let runner = JobRunner(library: library)
    library.onQueued = { _ in }
    let job = try library.createJob(JobRequest(kind: "generate", project: song()))
    guard let lease = runner.acquireEngineLock(job.id) else { check(false, "no lease"); return }
    let other = open(library.paths.engineLock.path, O_RDWR)
    check(flock(other, LOCK_EX | LOCK_NB) != 0)
    flock(lease, LOCK_UN); close(lease)
    check(flock(other, LOCK_EX | LOCK_NB) == 0)
    // A job cancelled while it waits never takes the lock.
    let waiting = try library.createJob(JobRequest(kind: "generate", project: song()))
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result: Int32? = 0
    DispatchQueue.global().async { result = runner.acquireEngineLock(waiting.id); done.signal() }
    for _ in 0..<30 where (try? library.job(waiting.id))?.stage != "Waiting for another local music job" { usleep(100_000) }
    check(try library.job(waiting.id).stage == "Waiting for another local music job")
    try library.cancelJob(waiting.id)
    check(done.wait(timeout: .now() + 3) == .success && result == nil)
    close(other)
}

await test("stopping an engine stops everything it started") {
    let process = try ChildProcess.spawn("/bin/sh", ["-c", "trap '' TERM; (trap '' TERM; sleep 60) & echo started; sleep 60"],
                                         environment: ["PATH": "/bin:/usr/bin"])
    var first = ""
    let reading = Thread { process.readLines { line in if first.isEmpty { first = line } } }
    reading.start()
    for _ in 0..<50 where Machine.group(process.pid).count < 2 { usleep(50_000) }
    check(Machine.group(process.pid).count >= 2, "the group should hold the shell and its child")
    check(Machine.groupFootprint(process.pid) > 0)
    let started = Date()
    try process.stop()
    check(Machine.group(process.pid).isEmpty && Date().timeIntervalSince(started) < 8)
    check(process.wait() != 0)
}

await test("the kernel's pressure decides when memory is short") {
    var calm = memory; calm.available_gib = 2; calm.pressure = 1
    check(!MemoryGuard.strained(calm), "macOS can reclaim more than free plus inactive")
    calm.available_gib = 1
    check(MemoryGuard.strained(calm))
    var warned = memory; warned.available_gib = 2.5; warned.pressure = 2
    check(MemoryGuard.strained(warned))
    var critical = memory; critical.pressure = 4
    check(MemoryGuard.strained(critical))
    var stalled = MemoryGuard(limit: 21.6)
    check(stalled.check(used: 3, memory: memory, silence: 300, allowance: 600) == nil, "loading may stay quiet longer")
}

await test("the guards stop runaway memory and a stalled engine") {
    var guardian = MemoryGuard(limit: 21.6)
    check(guardian.check(used: 3, memory: memory, silence: 10) == nil)
    let over = guardian.check(used: 23, memory: memory, silence: nil)
    check(over?.stage == "Memory guard" && over?.message.contains("23.0 GB") == true && guardian.peak == 23)
    var pressured = MemoryGuard(limit: 21.6)
    var low = memory; low.available_gib = 2
    check(pressured.check(used: 3, memory: low, silence: nil) == nil && pressured.check(used: 3, memory: low, silence: nil) == nil)
    check(pressured.check(used: 3, memory: low, silence: nil)?.stage == "Memory guard")
    var stalled = MemoryGuard(limit: 21.6)
    let stopped = stalled.check(used: 3, memory: memory, silence: 200)
    check(stopped?.stage == "Progress guard" && stopped?.message.contains("no progress") == true)
}

await test("this Mac's memory and cores can be read") {
    let now = Machine.memory()
    check(now.total_gib > 1 && now.available_gib > 0 && now.available_gib <= now.total_gib)
    check(Machine.footprint(getpid()).map { $0 > 0 } == true)
    check((4...12).contains(Machine.performanceCores))
}

// MARK: Agents

let score = "X:1\nM:4/4\nL:1/16\nQ:1/4=120\nK:C\nV: Vocal\nc4d4e4f4|\n"

func agent(_ library: Library) -> (rpc: (String, [String: Any]) async -> [String: Any], tool: (String, [String: Any]) async -> (Any, Bool)) {
    var tools = AgentTools(library: library)
    tools.details = { _, name in SongLookup.details(duration: 200, tags: [:], name: name) }
    let rpc: (String, [String: Any]) async -> [String: Any] = { method, params in
        let body = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        let reply = await tools.respond(to: body)
        return reply.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
    let tool: (String, [String: Any]) async -> (Any, Bool) = { name, arguments in
        let result = await rpc("tools/call", ["name": name, "arguments": arguments])["result"] as? [String: Any] ?? [:]
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        let failed = result["isError"] as? Bool ?? false
        return (failed ? text : (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? text, failed)
    }
    return (rpc, tool)
}

await test("the agent handshake lists tools and ignores notifications") {
    let library = try temporaryLibrary()
    let (rpc, _) = agent(library)
    let hello = await rpc("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]])["result"] as? [String: Any]
    check(hello?["protocolVersion"] as? String == "2025-06-18" && (hello?["serverInfo"] as? [String: Any])?["name"] as? String == "moonshift")
    let notification = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "notifications/initialized"])
    expect(await AgentTools(library: library).respond(to: notification).status == 202)
    let names = ((await rpc("tools/list", [:])["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
    check(Set(["list_covers", "get_cover", "update_cover", "create_take", "transcribe", "get_job"]).isSubset(of: Set(names)))
    expect((await rpc("nonsense", [:])["error"] as? [String: Any])?["code"] as? Int == -32601)
}

await test("an agent edits the score and renders the revision") {
    let library = try temporaryLibrary()
    let (_, tool) = agent(library)
    let recording = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: recording, withIntermediateDirectories: true)
    let file = recording.appendingPathComponent("Singer - Home.mp3")
    try Data("audio".utf8).write(to: file)
    let (created, failed) = await tool("create_cover", ["audio_path": file.path, "lyrics": "[Verse]\nComing home", "style": "Soul"])
    let cover = created as? [String: Any] ?? [:]
    check(!failed && cover["title"] as? String == "Home" && cover["score_source"] as? String == "none", "\(created)")
    check((cover["note"] as? String)?.contains("transcribe") == true)
    let id = cover["cover_id"] as? String ?? ""
    expect(((await tool("list_covers", [:])).0 as? [[String: Any]])?.compactMap { $0["cover_id"] as? String } == [id])

    // No score yet: rendering is refused with an instruction, not a crash.
    let refused = await tool("create_take", ["cover_id": id])
    check(refused.1 && (refused.0 as? String)?.contains("transcribe") == true)
    let listening = (await tool("transcribe", ["cover_id": id])).0 as? [String: Any] ?? [:]
    check(listening["kind"] as? String == "transcription" && listening["status"] as? String == "queued")
    library.update(listening["job_id"] as? String ?? "", status: "complete") {
        $0.result = JobResult(abc: score, full_abc: score.replacingOccurrences(of: "c4", with: "\"C\"c4"))
    }
    expect(((await tool("transcribe", ["cover_id": id])).0 as? [String: Any])?["note"] as? String == "This recording is already transcribed.")

    let heard = (await tool("get_cover", ["cover_id": id])).0 as? [String: Any] ?? [:]
    check(heard["score"] as? String == score && heard["score_source"] as? String == "transcription")
    let harmony = (await tool("update_cover", ["cover_id": id, "keep": "melody_and_harmony"])).0 as? [String: Any] ?? [:]
    check((harmony["score"] as? String)?.components(separatedBy: "\"C\"").count == 2)

    let revised = score.replacingOccurrences(of: "c4d4e4f4", with: "c4e4g4c'4").replacingOccurrences(of: "Q:1/4=120", with: "Q:1/4=96")
    let (editedValue, editFailed) = await tool("update_cover", ["cover_id": id, "score": revised, "lyrics": "[Verse]\nGoing home", "tempo": 0.9,
                                                               "length_seconds": 60, "quality": "high"])
    let edited = editedValue as? [String: Any] ?? [:]
    check(!editFailed && edited["score"] as? String == revised && edited["score_source"] as? String == "edited", "\(editedValue)")
    check(edited["tempo"] as? Double == 0.9 && edited["length_seconds"] as? Double == 60 && edited["quality"] as? String == "high")

    let (takeValue, takeFailed) = await tool("create_take", ["cover_id": id])
    let take = takeValue as? [String: Any] ?? [:]
    check(!takeFailed && take["kind"] as? String == "take" && take["status"] as? String == "queued", "\(takeValue)")
    let queued = try library.job(take["job_id"] as? String ?? "").request.project
    check(queued.abc == revised && queued.score_edited && queued.lyrics == "[Verse]\nGoing home" && queued.max_tokens == 1500)
    // While it renders, the cover cannot be changed underneath it.
    expect(await tool("update_cover", ["cover_id": id, "style": "Jazz"]).1)
    expect(((await tool("cancel_job", ["job_id": take["job_id"] ?? ""])).0 as? [String: Any])?["status"] as? String == "cancelled")
    // Clearing the score returns to what was heard in the recording.
    expect(((await tool("update_cover", ["cover_id": id, "score": ""])).0 as? [String: Any])?["score_source"] as? String == "transcription")
}

await test("bad agent requests come back as readable tool errors") {
    let library = try temporaryLibrary()
    let (_, tool) = agent(library)
    expect(await tool("get_cover", ["cover_id": "../../etc"]).1)
    expect((await tool("get_cover", [:])).0 as? String == "Missing argument: cover_id")
    expect(await tool("create_cover", ["audio_path": "/tmp/notes.txt"]).1)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
    try Data("audio".utf8).write(to: file)
    let cover = (await tool("create_cover", ["audio_path": file.path])).0 as? [String: Any] ?? [:]
    let (message, failed) = await tool("update_cover", ["cover_id": cover["cover_id"] ?? "", "tempo": 9])
    check(failed && (message as? String)?.contains("tempo") == true, "\(message)")
    expect(await tool("no_such_tool", [:]).1)
}

await test("the agent endpoint answers on the loopback address only") {
    let library = try temporaryLibrary()
    let tools = AgentTools(library: library)
    let port = 18766 + Int.random(in: 0..<1000)
    let token = "0123456789abcdef0123456789abcdef"
    let server = try LoopbackServer(port: port) { method, path, headers, body in
        guard path == "/mcp" else { return (404, [:], nil) }
        guard method == "POST" else { return (405, ["Allow": "POST"], nil) }
        guard LoopbackServer.authorized(headers, token: token) else { return (401, [:], nil) }
        let reply = await tools.respond(to: body)
        return (reply.status, [:], reply.body)
    }
    await withCheckedContinuation { ready in server.start { _ in ready.resume() } }
    defer { server.stop() }
    func send(_ method: String, origin: String? = nil, type: String = "application/json", bearer: String? = token,
              body: [String: Any]? = nil) async throws -> (Int, [String: Any]?) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        request.httpMethod = method
        if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue(type, forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as! HTTPURLResponse).statusCode, try? JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    let ping: [String: Any] = ["jsonrpc": "2.0", "id": 7, "method": "ping"]
    let (status, reply) = try await send("POST", body: ping)
    check(status == 200 && reply?["id"] as? Int == 7)
    expect(try await send("GET").0 == 405)
    expect(try await send("POST", origin: "https://example.com", body: ping).0 == 403)
    // A page on any local port is still a page.
    expect(try await send("POST", origin: "http://localhost:3000", body: ping).0 == 403)
    expect(try await send("POST", type: "text/plain", body: ping).0 == 415)
    expect(try await send("POST", bearer: nil, body: ping).0 == 401)
    expect(try await send("POST", bearer: String(token.reversed()), body: ping).0 == 401)
    check(LoopbackServer.Request(method: "POST", path: "/mcp", headers: ["host": "attacker.example:8766"], body: Data()).isLocal == false)
    check(LoopbackServer.Request(method: "POST", path: "/mcp", headers: ["host": "127.0.0.1:8766"], body: Data()).isLocal)
    check(LoopbackServer.Request(method: "POST", path: "/mcp", headers: ["host": "127.0.0.1:8766", "sec-fetch-site": "same-site"], body: Data()).isLocal == false)
}

await test("a client that never finishes its request is disconnected") {
    let port = 18766 + Int.random(in: 1000..<2000)
    let server = try LoopbackServer(port: port) { _, _, _, _ in (200, [:], nil) }
    await withCheckedContinuation { ready in server.start { _ in ready.resume() } }
    defer { server.stop() }
    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    defer { close(socket) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET); address.sin_port = in_port_t(UInt16(port).bigEndian); address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    check(connected == 0)
    _ = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\n".withCString { send(socket, $0, strlen($0), 0) }
    var timeout = timeval(tv_sec: 15, tv_usec: 0)
    setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    let started = Date()
    var byte: UInt8 = 0
    check(recv(socket, &byte, 1, 0) <= 0 && Date().timeIntervalSince(started) < 14, "the server should close the connection")
}

// MARK: Updates

await test("only a later version is offered") {
    check(UpdateFeed.isNewer("1.3.0", than: "1.2.0") && UpdateFeed.isNewer("1.10.0", than: "1.9.2") && UpdateFeed.isNewer("2", than: "1.9"))
    check(!UpdateFeed.isNewer("1.2.0", than: "1.2.0") && !UpdateFeed.isNewer("1.2", than: "1.2.0") && !UpdateFeed.isNewer("1.1.9", than: "1.2.0"))
    let json = #"{"tag_name": "v1.3.0", "html_url": "https://github.com/x", "body": "Notes", "assets": [{"name": "notes.txt", "browser_download_url": "a"}, {"name": "Moonshift-1.3.0.dmg", "browser_download_url": "b", "size": 3}]}"#
    let release = try JSONDecoder().decode(UpdateFeed.Release.self, from: Data(json.utf8))
    check(release.version == "1.3.0" && release.image?.browser_download_url == "b")
}

await test("an update must be Moonshift, signed by its developer and notarized") {
    // Apple's own tools are signed and notarized, but are not Moonshift.
    checkThrows({ try UpdateFeed.verify(URL(fileURLWithPath: "/System/Applications/Calculator.app")) }, containing: "not signed and notarized")
    checkThrows { try UpdateFeed.verify(FileManager.default.temporaryDirectory.appendingPathComponent("missing.app")) }
}

print(failures == 0 ? "All \(checks) checks passed." : "\(failures) of \(checks) checks failed.")
exit(failures == 0 ? 0 : 1)
