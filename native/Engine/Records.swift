import Foundation

/// A message worth showing as-is: the engine writes its errors for people.
struct ServiceError: LocalizedError, Equatable {
    var message: String
    init(message: String) { self.message = message }
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A cover: the reference song, its words, and the new sound, as saved in
/// `data/projects/<id>.json`.
struct Project: Codable, Identifiable, Equatable {
    var id = ""
    var title = Project.untitled
    var style = ""
    var lyrics = ""
    var abc = ""
    /// The score was edited by hand or by an agent, and is used instead of the transcription.
    var score_edited = false
    var voice = "velvet"
    var vocal_prompt = ""
    var language = "English"
    var cot = "melody"
    var seed = 831001
    var cfg_scale = 1.0
    var temperature = 1.0
    var max_tokens = CoverLength.balanced.rawValue
    var ode_steps = 32
    var takes = 1
    /// Speed relative to the reference song: 1 keeps its tempo.
    var tempo = 1.0
    var engine: String? = nil
    var nar_chunk_frames: Int? = 0
    var cover_source = ""
    var cover_name = ""
    var cover_job = ""
    var app_mode = "covers"
    var song_title = ""
    var song_artist = ""
    var lyrics_source = ""
    /// When each line is sung in the recording, as LRC text, from a timed lyric file or
    /// LRCLIB. Lines find their times by their words, so the lyrics stay free to edit.
    var lyrics_timed = ""
    /// The `[Section]` labels Moonshift last wrote into the lyrics, one a line. While the
    /// lyrics still carry exactly these, Moonshift may write them again; labels typed by hand are kept.
    var lyrics_labels = ""
    var cover_preset = ""
    /// The cover's image, as `artwork/<id>.png` in the data folder.
    var artwork = ""
    var updated_at = ""

    static let untitledOriginal = "Untitled original"
    var isOriginal: Bool { app_mode == "original" }
    var defaultTitle: String { isOriginal ? Self.untitledOriginal : Self.untitled }
    static let untitled = "Untitled cover"

    init() {}

    // Covers and job snapshots saved by earlier builds may lack newer keys.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        let base = Project()
        id = value(.id, base.id); title = value(.title, base.title); style = value(.style, base.style)
        lyrics = value(.lyrics, base.lyrics); abc = value(.abc, base.abc); score_edited = value(.score_edited, false); voice = value(.voice, base.voice)
        vocal_prompt = value(.vocal_prompt, base.vocal_prompt); language = value(.language, base.language)
        cot = value(.cot, "full"); seed = value(.seed, base.seed); cfg_scale = value(.cfg_scale, base.cfg_scale)
        temperature = value(.temperature, base.temperature); max_tokens = value(.max_tokens, 9000)
        ode_steps = value(.ode_steps, base.ode_steps); takes = value(.takes, base.takes); tempo = value(.tempo, 1.0)
        engine = try? c.decodeIfPresent(String.self, forKey: .engine)
        // Covers saved by the first builds may name the retired PyTorch engine.
        if engine == "torch" { engine = "auto" }
        nar_chunk_frames = try? c.decodeIfPresent(Int.self, forKey: .nar_chunk_frames)
        cover_source = value(.cover_source, ""); cover_name = value(.cover_name, ""); cover_job = value(.cover_job, "")
        app_mode = value(.app_mode, "studio"); song_title = value(.song_title, ""); song_artist = value(.song_artist, "")
        lyrics_source = value(.lyrics_source, ""); cover_preset = value(.cover_preset, ""); updated_at = value(.updated_at, "")
        artwork = value(.artwork, ""); lyrics_timed = value(.lyrics_timed, ""); lyrics_labels = value(.lyrics_labels, "")
    }

    var hasSong: Bool { !cover_source.isEmpty }
    var hasWords: Bool { isOriginal ? !LyricFit.unlabelled(lyrics).isEmpty : !lyrics.trimmed.isEmpty }
    var hasStyle: Bool { !style.trimmed.isEmpty }
    var hasEditedScore: Bool { score_edited && !abc.trimmed.isEmpty }
    /// The lyrics' labels are the ones Moonshift wrote, so it may write them again.
    var hasOwnLabels: Bool { !lyrics_labels.isEmpty && LyricFit.labels(of: lyrics) == lyrics_labels }

    /// Labels the lyrics with the score's sections, replacing labels Moonshift wrote
    /// before, and remembers them as its own. Lyrics labelled by hand are left alone.
    mutating func labelLyrics(score: String) {
        guard let labelled = LyricFit.labelled(lyrics, score: score, timed: lyrics_timed, replacing: hasOwnLabels) else { return }
        lyrics = labelled
        lyrics_labels = LyricFit.labels(of: labelled)
    }
    /// Worth keeping on disk. An untouched new cover is not.
    var hasContent: Bool { hasSong || !lyrics.trimmed.isEmpty || (!title.trimmed.isEmpty && title != defaultTitle) || !artwork.isEmpty }
    var quality: Quality { Quality(rawValue: engine ?? "") ?? .standard }
    var isDraftRender: Bool { quality != .flash && ode_steps == 8 }
    var keepsHarmony: Bool { cot == "full" }
    /// "Original tempo", "15% slower", "10% faster".
    var tempoLabel: String {
        let percent = Int((abs(tempo - 1) * 100).rounded())
        return percent == 0 ? "Original tempo" : "\(percent)% \(tempo < 1 ? "slower" : "faster")"
    }
    /// The song's name where known, otherwise the imported file's.
    var songLabel: String {
        if !song_title.isEmpty { return song_artist.isEmpty ? song_title : "\(song_title) · \(song_artist)" }
        return cover_name
    }
    /// The same cover ignoring fields the library assigns.
    var content: Project { var copy = self; copy.id = ""; copy.updated_at = ""; return copy }

    /// A three-way merge for a cover changed in two places: fields edited `local`ly since
    /// `base` keep those edits, and every other field takes the `stored` version.
    static func merge(local: Project, base: Project, stored: Project) -> Project {
        var result = stored
        func keep<T: Equatable>(_ field: WritableKeyPath<Project, T>) {
            if local[keyPath: field] != base[keyPath: field] { result[keyPath: field] = local[keyPath: field] }
        }
        keep(\.title); keep(\.style); keep(\.lyrics); keep(\.abc); keep(\.score_edited); keep(\.voice); keep(\.vocal_prompt)
        keep(\.language); keep(\.cot); keep(\.seed); keep(\.cfg_scale); keep(\.temperature); keep(\.max_tokens); keep(\.ode_steps)
        keep(\.takes); keep(\.tempo); keep(\.engine); keep(\.nar_chunk_frames); keep(\.cover_source); keep(\.cover_name)
        keep(\.cover_job); keep(\.app_mode); keep(\.song_title); keep(\.song_artist); keep(\.lyrics_source); keep(\.cover_preset)
        keep(\.artwork); keep(\.lyrics_timed); keep(\.lyrics_labels)
        return result
    }

    /// The limits every save is held to, so a hand-edited file or an agent cannot ask the engine for nonsense.
    func validate() throws {
        func text(_ name: String, _ value: String, _ maximum: Int) throws {
            if value.unicodeScalars.count > maximum { throw ServiceError("\(name) can be up to \(maximum) characters.") }
        }
        func range<T: Comparable>(_ name: String, _ value: T, _ bounds: ClosedRange<T>) throws {
            if !bounds.contains(value) { throw ServiceError("\(name) must be between \(bounds.lowerBound) and \(bounds.upperBound).") }
        }
        try text("title", title, 160); try text("style", style, 6000); try text("lyrics", lyrics, 18000)
        try text("abc", abc, 30000); try text("vocal_prompt", vocal_prompt, 2000); try text("song_title", song_title, 300)
        try text("song_artist", song_artist, 300); try text("lyrics_source", lyrics_source, 1000); try text("cover_preset", cover_preset, 80)
        try text("lyrics_timed", lyrics_timed, 40000); try text("lyrics_labels", lyrics_labels, 4000)
        guard ["full", "melody", "off"].contains(cot) else { throw ServiceError("cot must be full, melody or off.") }
        try range("seed", seed, 0...(1 << 53) - 1)
        guard cfg_scale.isFinite, temperature.isFinite, tempo.isFinite else { throw ServiceError("Settings must be finite numbers.") }
        try range("cfg_scale", cfg_scale, 0...5); try range("temperature", temperature, 0...2)
        try range("max_tokens", max_tokens, 32...16000); try range("ode_steps", ode_steps, 4...64)
        try range("takes", takes, 1...8); try range("tempo", tempo, 0.5...1.5)
        if let engine, engine != "auto", Quality(rawValue: engine) == nil { throw ServiceError("engine must be auto, metal-q8, metal-q4, metal-rs or ace-flash.") }
        if let frames = nar_chunk_frames, ![0, 512, 1024, 2048, 4096].contains(frames) { throw ServiceError("nar_chunk_frames must be 0, 512, 1024, 2048 or 4096.") }
        guard ["studio", "covers", "original"].contains(app_mode) else { throw ServiceError("Unknown project mode.") }
        if isOriginal && (hasSong || !abc.trimmed.isEmpty) { throw ServiceError("Choose Cover to follow a recording or a score.") }
        if !artwork.isEmpty, !artwork.matchesPattern(#"^artwork/[a-z0-9-]+\.png$"#) { throw ServiceError("artwork must be an image in the library.") }
    }
}

enum Quality: String, CaseIterable, Identifiable {
    case standard = "metal-q4", high = "metal-q8", rs = "metal-rs", flash = "ace-flash"
    var id: String { rawValue }
    var name: String {
        switch self {
        case .standard: "Standard"
        case .high: "High precision"
        case .rs: "RS 4.6B"
        case .flash: "ACE Flash"
        }
    }
    var detail: String {
        switch self {
        case .standard: "4-bit · lighter on memory"
        case .high: "8-bit · keeps more of the model"
        case .rs: "Ruach Studio's larger YuE2 · 8-bit · slower"
        case .flash: "Experimental · MLX · 32 GB RAM recommended"
        }
    }
    var bits: String {
        switch self {
        case .standard: "4-bit"
        case .high, .rs: "8-bit"
        case .flash: "MLX 4-bit"
        }
    }
    /// How takes and the queue name the model.
    var label: String {
        switch self {
        case .standard, .high: "YuE2 " + bits
        case .rs: "YuE2 RS 4.6B"
        case .flash: "ACE Flash"
        }
    }
    /// Passed to the setup script.
    var setupArgument: String {
        switch self {
        case .standard: "q4"
        case .high: "q8"
        case .rs: "rs"
        case .flash: "flash"
        }
    }
    /// The music model's weights for this quality, inside `folder`.
    var weights: String {
        switch self {
        case .standard: "yue2-3b-q4_0.gguf"
        case .high: "yue2-3b-q8_0.gguf"
        case .rs: "yue2-rs-4.6b-q8_0.gguf"
        case .flash: "lm-mlx-4bit/model.safetensors"
        }
    }
    /// The folder under .models holding the weights, decoder and sidecars.
    var folder: String {
        switch self {
        case .standard, .high: "YuE2-GGUF"
        case .rs: "YuE2-RS-4.6B"
        case .flash: "ACE-Music-V1-Flash"
        }
    }
    /// Transformer layers, which set the size of the song cache.
    var layers: Int { self == .rs ? 38 : 28 }
    static var preferred: Quality {
        get { Quality(rawValue: UserDefaults.standard.string(forKey: "CoverPreferredEngine") ?? "") ?? .standard }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "CoverPreferredEngine") }
    }
}

/// A ceiling on the generated song, in song tokens (25 per second).
enum CoverLength: Int, CaseIterable, Identifiable {
    case sketch = 1500, balanced = 4500, full = 9000, extended = 16000
    var id: Int { rawValue }
    var seconds: Double { Double(rawValue) / 25 }
    var name: String {
        switch self {
        case .sketch: "Sketch"
        case .balanced: "Balanced"
        case .full: "Full track"
        case .extended: "Extended"
        }
    }
    var limit: String { "up to " + clockText(seconds) }
    /// The shortest length that leaves room for a song of this duration.
    static func fitting(_ duration: Double) -> CoverLength? {
        duration > 0 ? allCases.first { $0.seconds >= duration } ?? .extended : nil
    }
}

/// Classifier-free guidance: how strongly the music model is held to the lyrics
/// and style. Above 1 it runs twice per step, so writing takes about twice as long.
enum Guidance: Double, CaseIterable, Identifiable {
    case off = 1, light = 1.2, strong = 1.5
    var id: Double { rawValue }
    var name: String {
        switch self {
        case .off: "Off"
        case .light: "Light"
        case .strong: "Strong"
        }
    }
}

struct AudioTrack: Codable, Identifiable, Equatable {
    var id: String { audio }
    var name: String
    var audio: String
    var flac: String?
    var duration: Double
    var waveform: [Double]
    var seed: Int
    var abc: String
    var truncated: Bool
    var rating: TakeRating?
    var preferred: Bool?
}

struct JobResult: Codable, Equatable {
    var tracks: [AudioTrack]?
    var abc: String?
    var full_abc: String?
    /// The recording a transcription heard.
    var source: String?
    var duration: Double?
    var warnings: [String]?
    var transcriptionKey: String?
    var reusedScore: Bool?
}

struct JobRequest: Codable, Equatable {
    var kind: String
    var project: Project
    var source = ""
    /// A job whose saved song tokens this one starts from, and which of its takes.
    var resume_from = ""
    var resume_take = 1
    /// The saved tokens are an opening to write on from, not the whole song.
    var continuing = false
    var fullSong: Project?
    var melodyOnly: Bool?
    var flashScore: String?
    var autoEnhance: AutoEnhance?
    var edit: TakeEdit?
    var patch: TakePatch?
    var comparison: String?

    init(kind: String, project: Project, source: String = "", resumeFrom: String = "", take: Int = 1, continuing: Bool = false) {
        self.kind = kind; self.project = project; self.source = source; resume_from = resumeFrom
        resume_take = take; self.continuing = continuing
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        project = try c.decode(Project.self, forKey: .project)
        source = (try? c.decodeIfPresent(String.self, forKey: .source)) ?? ""
        resume_from = (try? c.decodeIfPresent(String.self, forKey: .resume_from)) ?? ""
        resume_take = (try? c.decodeIfPresent(Int.self, forKey: .resume_take)) ?? 1
        fullSong = try c.decodeIfPresent(Project.self, forKey: .fullSong)
        melodyOnly = try c.decodeIfPresent(Bool.self, forKey: .melodyOnly)
        flashScore = try c.decodeIfPresent(String.self, forKey: .flashScore)
        autoEnhance = try c.decodeIfPresent(AutoEnhance.self, forKey: .autoEnhance)
        edit = try c.decodeIfPresent(TakeEdit.self, forKey: .edit)
        patch = try c.decodeIfPresent(TakePatch.self, forKey: .patch)
        comparison = try c.decodeIfPresent(String.self, forKey: .comparison)
        continuing = (try? c.decodeIfPresent(Bool.self, forKey: .continuing)) ?? false
    }

    /// What a job must ask for before it is queued.
    func validate() throws {
        guard ["generate", "transcribe", "separate"].contains(kind) else {
            throw ServiceError("A job transcribes a recording, generates a cover, or separates a take.")
        }
        try project.validate()
        if let edit {
            guard kind == "generate", project.takes == 1, resume_from.isEmpty, !continuing, patch == nil,
                  melodyOnly != true, flashScore == nil else { throw ServiceError("Edit one take at a time.") }
            try edit.validate()
            return
        }
        if melodyOnly == true || flashScore != nil || patch != nil {
            guard kind == "generate", project.quality == .flash,
                  melodyOnly != true || (project.isOriginal && flashScore == nil && patch == nil),
                  flashScore.map({ !$0.trimmed.isEmpty && $0.utf8.count <= 128000 }) ?? true else {
                throw ServiceError("Choose an ACE Flash melody.")
            }
            if let patch {
                guard patch.start.isFinite, patch.end.isFinite, patch.start >= 0,
                      patch.end - patch.start >= 0.5, patch.end <= 601, flashScore != nil else {
                    throw ServiceError("Select at least half a second of the take.")
                }
            }
        }
        if kind == "separate" {
            if source.isEmpty || resume_from.isEmpty { throw ServiceError("Choose the take to separate.") }
            return
        }
        if !resume_from.isEmpty, kind != "generate" || project.takes != 1 || !(1...8).contains(resume_take) {
            throw ServiceError("Resume saved song tokens as a single music take.")
        }
        if continuing, resume_from.isEmpty { throw ServiceError("Choose the take to extend.") }
        if kind == "generate" {
            if project.quality == .flash {
                guard resume_from.isEmpty else { throw ServiceError("ACE Flash cannot resume YuE2 tokens.") }
                if let problem = project.flashTextProblem { throw ServiceError(problem) }
            }
            if !project.hasStyle || !project.hasWords { throw ServiceError("Add a musical style and lyrics first.") }
            if !project.abc.trimmed.isEmpty, project.cot == "off" { throw ServiceError("A score needs Melody or Melody and harmony.") }
            if project.hasSong, project.cover_job.isEmpty || project.abc.trimmed.isEmpty || project.cot == "off" {
                throw ServiceError("Listen to the reference song before creating this cover.")
            }
        }
        if kind == "transcribe", source.isEmpty { throw ServiceError("Import a reference recording first.") }
    }
}

/// A transcription or a render, as saved in `data/jobs/<id>/job.json`.
struct Job: Codable, Identifiable, Equatable {
    var id: String
    var status: String
    var stage = ""
    var created_at: String
    var started_at: String?
    var finished_at: String?
    var request: JobRequest
    var result = JobResult()
    var enhancementWarning: String?
    var error = ""
    var tokens = 0
    var take: Int?
    var phase: String?
    /// When the current phase began, for the time-remaining estimate.
    var phase_started_at: String?
    var progress: Double?
    var memory_gib: Double?
    var peak_memory_gib: Double?
    var memory_limit_gib: Double?
    var estimate: RenderEstimate?
    /// The engine process running now, so one left behind by a crash can be stopped on the next launch.
    var engine_pid: Int32?
    var engine_started: UInt64?
    /// A stopped render that can continue from its saved song tokens. Worked out on load, never stored.
    var resumable = false

    init(id: String, status: String, stage: String, created_at: String, request: JobRequest) {
        self.id = id; self.status = status; self.stage = stage; self.created_at = created_at; self.request = request
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        status = try c.decode(String.self, forKey: .status)
        request = try c.decode(JobRequest.self, forKey: .request)
        created_at = try c.decode(String.self, forKey: .created_at)
        stage = (try? c.decodeIfPresent(String.self, forKey: .stage)) ?? ""
        started_at = try? c.decodeIfPresent(String.self, forKey: .started_at)
        finished_at = try? c.decodeIfPresent(String.self, forKey: .finished_at)
        result = (try? c.decodeIfPresent(JobResult.self, forKey: .result)) ?? JobResult()
        error = (try? c.decodeIfPresent(String.self, forKey: .error)) ?? ""
        tokens = (try? c.decodeIfPresent(Int.self, forKey: .tokens)) ?? 0
        take = try? c.decodeIfPresent(Int.self, forKey: .take)
        phase = try? c.decodeIfPresent(String.self, forKey: .phase)
        phase_started_at = try? c.decodeIfPresent(String.self, forKey: .phase_started_at)
        progress = try? c.decodeIfPresent(Double.self, forKey: .progress)
        memory_gib = try? c.decodeIfPresent(Double.self, forKey: .memory_gib)
        peak_memory_gib = try? c.decodeIfPresent(Double.self, forKey: .peak_memory_gib)
        memory_limit_gib = try? c.decodeIfPresent(Double.self, forKey: .memory_limit_gib)
        estimate = try? c.decodeIfPresent(RenderEstimate.self, forKey: .estimate)
        engine_pid = try? c.decodeIfPresent(Int32.self, forKey: .engine_pid)
        engine_started = try? c.decodeIfPresent(UInt64.self, forKey: .engine_started)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(status, forKey: .status); try c.encode(stage, forKey: .stage)
        try c.encode(created_at, forKey: .created_at); try c.encodeIfPresent(started_at, forKey: .started_at)
        try c.encodeIfPresent(finished_at, forKey: .finished_at); try c.encode(request, forKey: .request)
        try c.encode(result, forKey: .result); try c.encode(error, forKey: .error); try c.encode(tokens, forKey: .tokens)
        try c.encodeIfPresent(take, forKey: .take); try c.encodeIfPresent(phase, forKey: .phase)
        try c.encodeIfPresent(phase_started_at, forKey: .phase_started_at)
        // Unknown progress is stored as null, so the app shows an indeterminate bar.
        try c.encode(progress, forKey: .progress)
        try c.encodeIfPresent(memory_gib, forKey: .memory_gib); try c.encodeIfPresent(peak_memory_gib, forKey: .peak_memory_gib)
        try c.encodeIfPresent(memory_limit_gib, forKey: .memory_limit_gib); try c.encodeIfPresent(estimate, forKey: .estimate)
        try c.encodeIfPresent(engine_pid, forKey: .engine_pid); try c.encodeIfPresent(engine_started, forKey: .engine_started)
    }

    enum CodingKeys: String, CodingKey {
        case id, status, stage, created_at, started_at, finished_at, request, result, error, tokens, take, phase, phase_started_at, progress
        case memory_gib, peak_memory_gib, memory_limit_gib, estimate, engine_pid, engine_started
    }

    static let activeStatuses: Set<String> = ["queued", "running"]
    var active: Bool { Job.activeStatuses.contains(status) }
    var isTranscription: Bool { request.kind == "transcribe" }
    var isGeneration: Bool { request.kind == "generate" && request.edit?.action != .stems }
    /// Splits a take (`resume_from`, `resume_take`) into its instrumental and its vocals.
    var isSeparation: Bool { request.kind == "separate" }
    var tracks: [AudioTrack] { result.tracks ?? [] }
    var created: Date? { serviceDate(created_at) }
    var started: Date? { started_at.flatMap(serviceDate) }
    var finished: Date? { finished_at.flatMap(serviceDate) }
    var phaseStarted: Date? { phase_started_at.flatMap(serviceDate) }

    /// The song a job belongs to: the recording it listens to or covers, or, for a cover
    /// written without one, the cover itself.
    var song: String {
        if isTranscription { return request.source }
        if isSeparation { return request.project.cover_source.isEmpty ? "cover:" + request.project.id : request.project.cover_source }
        return request.project.cover_source.isEmpty ? "cover:" + request.project.id : request.project.cover_source
    }

    /// Unfinished jobs in the order they run, one song at a time: the job running now, then
    /// everything else for its song (or for `current`, the song just worked on), then each
    /// other song in the order it was first queued, its jobs oldest first.
    static func runOrder(_ jobs: [Job], current: String? = nil) -> [Job] {
        let active = jobs.filter(\.active).sorted { $0.created_at < $1.created_at }
        let running = active.filter { $0.status == "running" }
        let song = running.first?.song ?? current
        var queuedAt: [String: String] = [:]
        for job in active where queuedAt[job.song] == nil { queuedAt[job.song] = job.created_at }
        let waiting = active.filter { $0.status == "queued" }.sorted { a, b in
            if (a.song == song) != (b.song == song) { return a.song == song }
            if a.song != b.song { return (queuedAt[a.song]!, a.song) < (queuedAt[b.song]!, b.song) }
            return a.created_at < b.created_at
        }
        return running + waiting
    }
}

/// Everything the app lists, and a counter that moves whenever any of it changes.
struct LibraryState {
    var revision: Int
    var jobs: [Job]
    var projects: [Project]
}

struct Health: Equatable {
    var root: String
    var models: [String: Bool]
    var engines: [String: Bool]
    var memory: MemoryState
    /// Cover and job files in the library that could not be read.
    var unreadable = 0

    var transcriptionReady: Bool { models["covers"] == true }
    var lookupReady: Bool { models["lookup"] == true }
    func ready(_ quality: Quality) -> Bool { engines[quality.rawValue] == true }
    /// Everything a first cover needs, at either quality.
    var canCreate: Bool { transcriptionReady && Quality.allCases.contains(where: ready) }
}

struct MemoryState: Codable, Equatable {
    var total_gib: Double
    var available_gib: Double
    var free_gib: Double
    var limit_gib: Double
    var reserve_gib: Double
    /// The kernel's pressure level when it was read: 1 normal, 2 warning, 4 critical.
    var pressure: Int? = nil
}

struct RenderEstimate: Codable, Equatable {
    var engine: String
    var engine_label: String
    var memory: MemoryState
    var peak_low_gib: Double
    var peak_high_gib: Double
    var cache_gib: Double
    var prompt_tokens_estimate: Int
    var audio_tokens: Int
    var duration_ceiling_seconds: Double
    var suggested_tokens: Int
    var allowed: Bool
    var reason: String
    var selection_note: String?
    var queued_reclaim_gib: Double?
    var pressureAware: Bool?
    var waitingForMemory: Bool?
    /// Captured at submission, even if memory is plentiful until launch.
    var advisoryMemory: Bool?
    var memoryWarning: String?
    var processBudget: Double {
        // An advisory launch must not subtract the reserve again. Use the
        // hardware ceiling while the live guard tracks the actual footprint.
        if memoryWarning != nil { return memory.limit_gib }
        return min(memory.limit_gib, pressureAware == true ? peak_high_gib : memory.available_gib - memory.reserve_gib)
    }
}

struct SongDetails: Codable, Equatable {
    var title: String
    var artist: String
    var duration: Double?
    var method: String?
    var note: String?
}

struct LyricCandidate: Codable, Identifiable, Equatable {
    var id: Int
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var lyrics: String
    var source: String
    /// The lyrics' times in the recording as LRC text, when the service has them synced.
    var timed = ""
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

func clockText(_ value: Double) -> String {
    guard value.isFinite else { return "0:00" }
    let seconds = max(0, Int(value.rounded()))
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}

private let serviceDateFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}()

/// Timestamps keep the shape earlier builds wrote, microseconds and all, so they still sort as text.
func serviceDate(_ text: String) -> Date? {
    serviceDateFormatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
}

func timestamp(_ date: Date = Date()) -> String {
    var seconds = date.timeIntervalSince1970
    let whole = floor(seconds)
    seconds -= whole
    let micros = min(999_999, Int((seconds * 1_000_000).rounded()))
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withFullDate, .withFullTime, .withColonSeparatorInTime, .withDashSeparatorInDate]
    formatter.timeZone = TimeZone(identifier: "UTC")
    // "2026-10-15T01:02:03Z" → "2026-10-15T01:02:03.123456+00:00"
    let base = formatter.string(from: Date(timeIntervalSince1970: whole)).replacingOccurrences(of: "Z", with: "")
    return base + String(format: ".%06d+00:00", micros)
}
