import AppKit
import Observation

/// The app's state: the open cover, the library, running jobs, and the local engine.
@MainActor @Observable final class Studio {
    enum Phase: Equatable {
        case starting
        /// macOS has not let the app into its own folder yet.
        case needsAccess
        /// Nothing is installed; only setup can run.
        case needsSetup
        case offline(String)
        case ready
    }

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        var title: String
        var message: String
    }

    let service = Service()
    let player = Player()
    let presets: PresetStore
    let installer: Installer
    let updater: Updater

    private(set) var phase = Phase.starting
    var showsOnboarding = false
    /// Onboarding has moved on from the welcome to installing.
    var onboardingSetup = false
    /// The cover being edited. Changes save themselves.
    var project = Project() { didSet { projectDidChange(from: oldValue) } }
    private(set) var projects: [Project] = []
    private var sourceFingerprints: [String: String] = [:]
    var sourceGroupKeys: [String: String] { SourceGroups.keys(projects, fingerprints: sourceFingerprints) }

    func indexSources(_ sources: [String]) async {
        guard let library = service.library else { return }
        let previous = sourceFingerprints
        let worker = Task.detached(priority: .utility) {
            SourceGroups.fingerprints(sources, library: library, known: previous)
        }
        let indexed = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        if !Task.isCancelled, indexed != previous { sourceFingerprints = indexed }
    }
    private(set) var jobs: [Job] = []
    private(set) var health: Health?
    private(set) var estimate: RenderEstimate?
    var step = CoverStep.song
    /// The detail shows the queue instead of the open cover.
    var showingQueue = false
    var showProjectSwitcher = false
    var notice: Notice?
    var importing = false
    var submitting = false
    var ranking: Task<Void, Never>?
    var rankingStatus = ""
    /// Takes that finished since the app opened and have not been played.
    private(set) var unheard: Set<String> = []
    /// A take's seed that the next takes of this cover reuse, instead of a new one each.
    var pinnedSeed: PinnedSeed?

    struct PinnedSeed: Equatable {
        var seed: Int
        var take: String
    }

    // Song details and optional online lookup, for the open cover.
    var onlineLookup = false {
        didSet { UserDefaults.standard.set(onlineLookup, forKey: "CoverOnlineLookup") }
    }
    var songDuration = 0.0
    var lookupBusy = false
    var lookupMessage = ""
    var candidates: [LyricCandidate] = []
    var reviewing: LyricCandidate?
    @ObservationIgnored var lookupToken = UUID()

    /// Covers waiting for a transcription before their take is queued. Covers of the same song share one.
    /// A cover waiting for a transcription before its take is queued. One cover can wait with several takes.
    struct Chain {
        let id = UUID()
        var job: String
        var cover: Project
        var batch: [Project]?
        var chorus = false
        var comparison: String?
    }

    var chains: [Chain] = [] {
        // The runner keeps a song's turn while one of its covers waits to be queued.
        didSet {
            let (was, now) = (Set(oldValue.map(\.job)), Set(chains.map(\.job)))
            for id in now.subtracting(was) { service.expectFollowUp(id, true) }
            for id in was.subtracting(now) { service.expectFollowUp(id, false) }
        }
    }
    private var saved = Project()
    /// Chains whose take is being queued.
    @ObservationIgnored var advancing: Set<UUID> = []
    /// Games of telephone in progress: covers whose newest take is listened to and covered again.
    var relays: [Relay] = []
    /// Relays between rounds, bringing in the last take as the next recording.
    @ObservationIgnored var passing: Set<String> = []
    @ObservationIgnored private var autosave: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Bool, Never>?
    @ObservationIgnored private var estimating: Task<Void, Never>?
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var settled: Set<String>?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var folderAccess: URL?
    /// The tempo marked in each transcription's score, read once.
    @ObservationIgnored private var tempos: [String: Double?] = [:]
    #if SNAPSHOT
    @ObservationIgnored private var rehearsed = false
    #endif

    init() {
        Self.adoptEarlierSettings()
        presets = PresetStore()
        installer = Installer(root: service.root, scripts: service.code.appendingPathComponent("scripts"), helpers: service.isPackaged ? service.helpers : nil)
        updater = Updater(enabled: service.isPackaged)
        onlineLookup = UserDefaults.standard.bool(forKey: "CoverOnlineLookup")
        let fresh = newProject()
        saved = fresh
        project = fresh
        updater.start()
    }

    /// An update cannot replace the app while it is making a cover or installing models.
    var updateBlocker: String? {
        if runningJob != nil { return "Available once the cover being made is finished." }
        if installer.running { return "Available once setup has finished." }
        return nil
    }

    /// Builds before 1.0 kept presets and preferences under other identifiers.
    private static func adoptEarlierSettings() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "AdoptedEarlierSettings") else { return }
        for domain in ["local.yue.moonshift", "local.yue.covers"] {
            let earlier = defaults.persistentDomain(forName: domain) ?? [:]
            for key in ["CoverStylePresets", "CoverPreferredEngine", "CoverOnlineLookup", "StudioFolderBookmark"] where defaults.object(forKey: key) == nil {
                if let value = earlier[key] { defaults.set(value, forKey: key) }
            }
        }
        defaults.set(true, forKey: "AdoptedEarlierSettings")
    }

    // MARK: Derived state

    var isReady: Bool { phase == .ready }
    var hasContent: Bool { project.hasContent || project.content != saved.content }
    var hasUnsavedChanges: Bool { isDirty && (hasContent || !project.id.isEmpty) }
    var currentJobs: [Job] { project.id.isEmpty ? [] : jobs.filter { $0.request.project.id == project.id } }
    /// The transcription or render under way for this cover. A take being separated leaves it free to edit.
    var activeJob: Job? { currentJobs.first { $0.active && !$0.isSeparation } }
    /// Jobs still to finish, in the order the runner takes them: one song at a time.
    var queue: [Job] { Job.runOrder(jobs) }
    /// Any cover being created, open or not.
    var runningJob: Job? { queue.first }
    /// A transcription that queues a cover of its song once it finishes.
    func leadsToCover(_ job: Job) -> Bool { chains.contains { $0.job == job.id } }
    /// The cover's name now, which a rename since the job was queued may have changed.
    func title(of job: Job) -> String {
        let id = job.request.project.id
        let title = id == project.id ? project.title : projects.first { $0.id == id }?.title ?? job.request.project.title
        return title.trimmed.isEmpty ? Project.untitled : title
    }
    /// Editing pauses while this cover is being created, so the take matches what you see.
    var locked: Bool {
        submitting || importing || activeJob != nil || chains.contains { $0.cover.id == project.id } || relays.contains { $0.cover == project.id }
    }
    var takes: [Job] { currentJobs.filter { $0.isGeneration && $0.request.melodyOnly != true && !$0.tracks.isEmpty } }
    /// A stopped or failed attempt worth showing: the most recent job, if it did not finish.
    var setback: Job? {
        guard let latest = currentJobs.first(where: { !$0.isSeparation }), ["failed", "cancelled"].contains(latest.status) else { return nil }
        return latest
    }
    var selectedPreset: CoverPreset? { presets.preset(matching: project) }
    var modelsReady: Bool { (project.isOriginal || health?.transcriptionReady == true) && health?.ready(project.quality) == true }
    /// The excerpt receives its own memory and prompt checks after slicing.
    var canAudition: Bool {
        isReady && modelsReady && (project.isOriginal || project.hasSong) && project.hasWords && project.hasStyle && !locked
    }
    var canCreate: Bool {
        canAudition && estimate?.allowed != false
    }

    func isBusy(_ id: String) -> Bool {
        !id.isEmpty && (jobs.contains { $0.active && $0.request.project.id == id } || chains.contains { $0.cover.id == id }
                        || relays.contains { $0.cover == id })
    }

    func takeCount(_ id: String) -> Int {
        jobs.reduce(0) { $0 + ($1.isGeneration && $1.request.melodyOnly != true && $1.request.project.id == id ? $1.tracks.count : 0) }
    }

    /// A finished transcription of this recording. Covers of the same song share it.
    func transcription(of source: String) -> Job? {
        jobs.first { $0.isTranscription && $0.status == "complete" && $0.request.source == source && !source.isEmpty }
    }

    /// The tempo heard in the original, once it has been transcribed.
    func originalTempo(of source: String) -> Double? {
        guard let job = transcription(of: source) else { return nil }
        if let known = tempos[job.id] { return known }
        let mark = job.result.abc?.firstMatch(of: #/(?m)^Q:\s*(?:\d+/\d+\s*=\s*)?(\d+)/#).flatMap { Double($0.1) }
        tempos[job.id] = mark
        return mark
    }

    /// How long the most recent finished take took to make, start to end.
    var lastTakeSeconds: Double? {
        jobs.lazy.filter { $0.isGeneration && $0.status == "complete" }
            .compactMap { job in job.started.flatMap { start in job.finished.map { $0.timeIntervalSince(start) } } }
            .first { $0 > 0 }
    }

    func newProject() -> Project {
        var project = Project()
        let preset = presets.presets[0]
        project.style = preset.style; project.voice = preset.voice; project.vocal_prompt = preset.vocal
        project.cover_preset = preset.name
        project.engine = Quality.preferred.rawValue
        return project
    }

    // MARK: Startup

    func start() async {
        // Coming from setup, the onboarding screen stays up while the library opens.
        if phase != .needsSetup { phase = .starting }
        #if SNAPSHOT
        // Screenshots can be taken before macOS has been asked to let this build into the folder.
        let attached = ProcessInfo.processInfo.environment["MOONSHIFT_SNAPSHOT_ATTACH"] != nil
        #else
        let attached = false
        #endif
        if !attached, !(await authorizeFolder()) { phase = .needsAccess; return }
        #if SNAPSHOT
        // Pretends nothing is installed on the first start, to rehearse a first run.
        let rehearsal = ProcessInfo.processInfo.environment["MOONSHIFT_SNAPSHOT_FRESH"] != nil && !rehearsed
        rehearsed = true
        #else
        let rehearsal = false
        #endif
        guard !rehearsal, attached || service.isInstalled else {
            showsOnboarding = true
            phase = .needsSetup
            return
        }
        do {
            health = try await service.start()
        } catch {
            phase = .offline(error.localizedDescription)
            return
        }
        service.onChange = { [weak self] in Task { await self?.refresh() } }
        phase = .ready
        await refresh()
        if !hasContent, let recent = projects.first { load(recent) }
        if health?.canCreate == true {
            UserDefaults.standard.set(true, forKey: "OnboardingComplete")
        } else if !UserDefaults.standard.bool(forKey: "OnboardingComplete") {
            showsOnboarding = true
        }
        polling?.cancel()
        polling = Task { [weak self] in await self?.poll() }
        await refreshEstimate()
    }

    func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: "OnboardingComplete")
        showsOnboarding = false
        onboardingSetup = false
        installer.reset()
    }

    /// Lets the user keep models and covers on another disk, before anything is installed.
    func chooseLibraryFolder() {
        guard service.isPackaged, phase == .needsSetup, !installer.running else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose where Moonshift keeps its models and your covers. It makes a Moonshift folder there."
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        let folder = parent.lastPathComponent == "Moonshift" ? parent : parent.appendingPathComponent("Moonshift")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            report(error, title: "Moonshift cannot use that folder")
            return
        }
        // The panel's grant covers this launch; the bookmark covers later ones.
        rememberFolder(folder)
        service.relocate(to: folder)
        installer.root = folder
    }

    /// Setup finished: open the library if this was the first install, and see what is now available.
    func installFinished() async {
        if isReady {
            await refreshHealth()
            await refreshEstimate()
        } else {
            await start()
        }
    }

    /// The models and covers live in the project folder. macOS may ask the user
    /// before letting the app into it; that question must not freeze the window.
    private func authorizeFolder() async -> Bool {
        let root = service.root
        if let bookmark = UserDefaults.standard.data(forKey: "StudioFolderBookmark") {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale),
               url.path == root.path, !stale, url.startAccessingSecurityScopedResource() {
                folderAccess = url
                return true
            }
        }
        let readable = await Task.detached { (try? FileManager.default.contentsOfDirectory(atPath: root.path)) != nil }.value
        if readable { rememberFolder(root) }
        return readable
    }

    /// Lets later launches, and rebuilt copies of the app, back in without asking again.
    private func rememberFolder(_ url: URL) {
        if let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(bookmark, forKey: "StudioFolderBookmark")
        }
    }

    /// Asks for the project folder, for disks macOS guards.
    func grantFolderAccess() async {
        let root = service.root
        let panel = NSOpenPanel()
        panel.message = "Moonshift keeps its models and your covers in this folder. Choose it to allow access."
        panel.prompt = "Allow Access"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = root
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.path == root.path else {
            notice = Notice(title: "That is a different folder", message: "Choose \(root.path), where this copy of Moonshift lives.")
            return
        }
        _ = url.startAccessingSecurityScopedResource()
        folderAccess = url
        rememberFolder(url)
        await start()
    }

    func shutdown() async {
        polling?.cancel()
        autosave?.cancel()
        player.pause()
        ranking?.cancel()
        installer.cancel()
        if isReady { await save() }
        await service.stop()
        folderAccess?.stopAccessingSecurityScopedResource()
    }

    // MARK: Staying in sync

    /// The library tells the app when covers and jobs change; this only keeps what is
    /// installed and how much memory is free up to date.
    private func poll() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: NSApp.isActive ? .seconds(5) : .seconds(15))
            if Task.isCancelled { return }
            await refreshHealth()
            // Free memory moves with whatever else is open.
            if step == .create, NSApp.isActive { await refreshEstimate() }
        }
    }

    func refresh() async {
        guard isReady, let state = service.state() else { return }
        apply(state)
    }

    func refreshHealth() async {
        guard isReady else { return }
        let value = await service.health()
        if value != health { health = value }
    }

    private func apply(_ state: LibraryState) {
        let covers = state.projects.filter { $0.app_mode == "covers" || $0.isOriginal }
        if covers != projects { projects = covers }
        // An agent may have edited the open cover. Its changes are taken, and any unsaved
        // edits made here at the same time are kept on top of them and saved.
        if saving == nil, let stored = covers.first(where: { $0.id == project.id && !$0.id.isEmpty }),
           stored.updated_at > saved.updated_at, stored.content != project.content {
            let merged = isDirty ? Project.merge(local: project, base: saved, stored: stored) : stored
            saved = stored
            project = merged
        }
        guard state.jobs != jobs else { return }
        jobs = state.jobs

        let finished = Set(jobs.filter { !$0.active }.map(\.id))
        if let settled {
            for job in jobs where finished.contains(job.id) && !settled.contains(job.id) && job.isGeneration {
                if job.status == "complete" { unheard.formUnion(job.tracks.map(\.id)) }
                if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
            }
        }
        settled = finished
        advanceChains()
        advanceRelays()

        // Keep the Mac awake, and the app out of App Nap, while a cover is made.
        let working = jobs.contains(where: \.active)
        if working, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Creating a cover")
        } else if !working, let token = activity {
            ProcessInfo.processInfo.endActivity(token)
            activity = nil
        }
    }

    // MARK: Editing and saving

    /// Changed since it was saved, or never saved at all though there is something to keep, like a duplicate or a remix.
    private var isDirty: Bool { project.content != saved.content || (project.id.isEmpty && project.hasContent) }

    private func projectDidChange(from old: Project) {
        guard project != old else { return }
        if isDirty { scheduleSave() }
        if project.content != old.content { scheduleEstimate() }
    }

    func scheduleSave() {
        autosave?.cancel()
        autosave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.autosave = nil
            await self.save()
        }
    }

    private func scheduleEstimate() {
        estimating?.cancel()
        estimating = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await self?.refreshEstimate()
        }
    }

    func refreshEstimate() async {
        guard isReady else { return }
        let asked = project
        guard let value = try? service.estimate(asked), project.content == asked.content else { return }
        if value != estimate { estimate = value }
    }

    /// Writes the open cover if it changed. An untouched new cover is never stored.
    @discardableResult func save() async -> Bool {
        if let saving { _ = await saving.value }
        guard isReady, hasUnsavedChanges else { return true }
        let sent = project
        let task = Task { [weak self] () -> Bool in
            guard let self else { return false }
            do {
                let stored = try self.service.save(sent)
                self.saved = sent
                self.saved.id = stored.id; self.saved.updated_at = stored.updated_at
                if self.project.id == sent.id {
                    self.project.id = stored.id; self.project.updated_at = stored.updated_at
                }
                self.remember(stored)
                return true
            } catch {
                self.report(error, title: "This cover could not be saved")
                return false
            }
        }
        saving = task
        let result = await task.value
        saving = nil
        return result
    }

    /// Reflects a saved cover in the library without waiting for the next poll.
    func remember(_ stored: Project) {
        projects.removeAll { $0.id == stored.id }
        projects.insert(stored, at: 0)
    }

    /// Step commands work even when the queue has replaced the editor.
    func navigate(to destination: CoverStep) {
        showingQueue = false
        step = destination
    }

    func load(_ target: Project) {
        resetLookup()
        pinnedSeed = nil
        saved = target
        project = target
        estimate = nil
        navigate(to: takeCount(target.id) > 0 || isBusy(target.id) ? .create : .song)
        Task {
            await loadSongDetails()
            await refreshEstimate()
        }
    }

    func open(_ target: Project) async {
        guard target.id != project.id, await save() else { return }
        load(target)
    }

    /// Opens the cover a job belongs to.
    func show(_ job: Job) async {
        guard let target = projects.first(where: { $0.id == job.request.project.id }) else { return }
        await open(target)
        if project.id == target.id { navigate(to: .create) }
    }

    func newOriginal() async {
        guard await save() else { return }
        var original = newProject()
        original.app_mode = "original"
        original.title = Project.untitledOriginal
        original.cot = "off"
        load(original)
    }

    func newCover() async {
        guard await save() else { return }
        load(newProject())
    }

    func rename(_ target: Project, to title: String) async {
        let title = String(title.trimmed.prefix(160))
        guard !title.isEmpty, title != target.title else { return }
        if target.id == project.id {
            project.title = title
            await save()
            return
        }
        var renamed = target
        renamed.title = title
        do {
            let stored = try service.save(renamed)
            if let index = projects.firstIndex(where: { $0.id == stored.id }) { projects[index] = stored }
        } catch {
            report(error, title: "This cover could not be renamed")
        }
    }

    /// The same song and words, ready for a different sound.
    func duplicate(_ source: Project) async {
        guard await save() else { return }
        var copy = source.id == project.id ? project : source
        copy.id = ""; copy.updated_at = ""
        copy.title = String((copy.title + " copy").prefix(160))
        load(copy)
        step = .style
        scheduleSave()
    }

    func delete(_ target: Project) async {
        guard !target.id.isEmpty else { return }
        if jobs.contains(where: { $0.request.project.id == target.id && $0.tracks.contains { $0.audio == player.source } }) || player.source == target.cover_source {
            player.stop()
        }
        do {
            if target.id == project.id { autosave?.cancel(); saved = project }
            try service.deleteProject(target.id)
            projects.removeAll { $0.id == target.id }
            if target.id == project.id { load(projects.first ?? newProject()) }
            await refresh()
        } catch {
            report(error, title: "This cover could not be deleted")
        }
    }

    func report(_ error: Error, title: String) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        notice = Notice(title: title, message: error.localizedDescription)
    }

    // MARK: Creating

    func createCover() async {
        guard canCreate else { return }
        submitting = true
        defer { submitting = false }
        // A new seed for each take, unless one is pinned: identical settings and seed repeat the same performance.
        project.seed = pinnedSeed?.seed ?? Int.random(in: 1..<2_000_000_000)
        guard await save() else { return }
        let snapshot = project
        let transcription = transcription(of: snapshot.cover_source)
        if snapshot.isOriginal || transcription != nil || snapshot.hasEditedScore {
            // A pinned seed repeats a take, so its words stay exactly as they were.
            await generate(snapshot, from: transcription, labelling: pinnedSeed == nil)
        } else if let job = await submit(JobRequest(kind: "transcribe", project: snapshot, source: snapshot.cover_source)) {
            // An agent or another cover of this song may already be listening to it: this waits for that.
            chains.append(Chain(job: job.id, cover: snapshot))
        }
    }

    /// Transcribes the recording without rendering, so its score can be read and edited first.
    func listen() async {
        guard isReady, !locked, project.hasSong, transcription(of: project.cover_source) == nil else { return }
        submitting = true
        defer { submitting = false }
        guard await save() else { return }
        await submit(JobRequest(kind: "transcribe", project: project, source: project.cover_source))
    }

    /// The score a take would be rendered from: an edited one, or what was heard in the recording.
    var score: String {
        if project.hasEditedScore { return project.abc }
        let heard = transcription(of: project.cover_source)?.result
        return (project.keepsHarmony ? heard?.full_abc : heard?.abc) ?? ""
    }

    /// How the lyrics sit on the score a take would use, at the cover's tempo.
    var lyricFit: LyricFit? { LyricFit(lyrics: project.lyrics, score: score, tempo: project.tempo, timed: project.lyrics_timed) }

    /// Labels the lyrics with the score's sections now, rather than when the next take starts.
    func labelSections() {
        guard !locked else { return }
        project.labelLyrics(score: score)
    }

    /// Typing in the score makes it this cover's own; clearing it, or typing it back, returns to the original.
    func editScore(_ text: String) {
        let heard = transcription(of: project.cover_source)?.result
        let original = (project.keepsHarmony ? heard?.full_abc : heard?.abc) ?? ""
        let edited = !text.trimmed.isEmpty && text != original
        project.abc = edited ? text : ""
        project.score_edited = edited
    }

    private func advanceChains() {
        for chain in chains {
            guard let job = jobs.first(where: { $0.id == chain.job }) else { chains.removeAll { $0.job == chain.job }; continue }
            guard !job.active else { continue }
            if job.status == "complete" {
                // The cover stays locked until its music job is queued.
                guard advancing.insert(chain.id).inserted else { continue }
                Task {
                    if let batch = chain.batch {
                        await submitBatch(batch, from: job, chorus: chain.chorus, comparison: chain.comparison)
                        chains.removeAll { $0.id == chain.id }
                        advancing.remove(chain.id)
                        return
                    }
                    let made = await generate(chain.cover, from: job)
                    // A game of telephone follows the take it has just queued, or ends if there is none.
                    if let relay = relays.firstIndex(where: { $0.cover == chain.cover.id }) {
                        if let made { relays[relay].render = made.id } else { relays.remove(at: relay) }
                    }
                    chains.removeAll { $0.id == chain.id }
                    advancing.remove(chain.id)
                }
            } else {
                chains.removeAll { $0.job == chain.job }
            }
        }
    }

    /// Queues the music job with the score heard in the reference song.
    @discardableResult func generate(_ snapshot: Project, from transcription: Job?, resuming: Job? = nil, labelling: Bool = true) async -> Job? {
        let cover: Project
        do { cover = try snapshot.prepared(with: transcription, label: resuming == nil && labelling) }
        catch { report(error, title: "No melody was found"); return nil }
        if cover.id == project.id {
            // The saved cover records which score and words it was made from.
            project.abc = cover.abc
            project.lyrics = cover.lyrics
            project.lyrics_labels = cover.lyrics_labels
            project.cover_job = cover.cover_job
            guard await save() else { return nil }
        }
        return await submit(JobRequest(kind: "generate", project: cover, resumeFrom: resuming?.id ?? ""))
    }

    @discardableResult func submit(_ request: JobRequest) async -> Job? {
        do {
            let job = try service.createJob(request)
            await refresh()
            return job
        } catch {
            let titles = ["transcribe": "Moonshift could not start listening", "separate": "This take could not be separated"]
            report(error, title: titles[request.kind] ?? "This render could not be started")
            return nil
        }
    }

    /// Renders audio from the song a stopped job already wrote, optionally in
    /// sections, which is steadier on long songs.
    func resume(_ job: Job, inSections: Bool) async {
        guard job.resumable else { return }
        var cover = job.request.project
        cover.takes = 1
        if inSections { cover.nar_chunk_frames = 1024 }
        await followUp(JobRequest(kind: "generate", project: cover, resumeFrom: job.id), failure: "Rendering could not resume")
    }

    /// Writes on from where a take stopped, up to a longer length. Everything it
    /// sang is kept, so the song carries on rather than starting again.
    func extend(_ track: AudioTrack, of job: Job, to length: CoverLength) async {
        var cover = job.request.project
        cover.takes = 1; cover.seed = track.seed; cover.max_tokens = length.rawValue
        await followUp(JobRequest(kind: "generate", project: cover, resumeFrom: job.id, take: takeNumber(of: track), continuing: true),
                       failure: "This take could not be extended")
    }

    /// Renders a take's song again at another quality: the same performance, note for note.
    func rerender(_ track: AudioTrack, of job: Job, at quality: Quality, finishDraft: Bool = false) async {
        var cover = job.request.project
        cover.takes = 1; cover.seed = track.seed; cover.engine = quality.rawValue
        if finishDraft { cover.ode_steps = 32 }
        await followUp(JobRequest(kind: "generate", project: cover, resumeFrom: job.id, take: takeNumber(of: track)),
                       failure: "This take could not be rendered again")
    }

    /// Which of its job's takes a track is, from the folder its audio was saved in.
    /// A take split into its instrumental and its vocals, finished or under way.
    func separation(of track: AudioTrack, in job: Job) -> Job? {
        jobs.first { $0.isSeparation && $0.request.source == track.audio && ($0.active || $0.status == "complete") }
    }

    /// Splits a take into its instrumental and its a cappella vocals.
    func separate(_ track: AudioTrack, of job: Job) async {
        await submit(JobRequest(kind: "separate", project: job.request.project, source: track.audio, resumeFrom: job.id, take: takeNumber(of: track)))
    }

    private func takeNumber(of track: AudioTrack) -> Int {
        track.audio.firstMatch(of: #/take-(\d+)\//#).flatMap { Int($0.1) } ?? 1
    }

    private func followUp(_ request: JobRequest, failure: String) async {
        guard !isBusy(request.project.id) else { return }
        do {
            _ = try service.createJob(request)
            await refresh()
        } catch {
            report(error, title: failure)
        }
    }

    func cancel(_ job: Job) async {
        chains.removeAll { $0.job == job.id }
        do {
            try service.cancelJob(job.id)
            await refresh()
        } catch {
            report(error, title: "This job could not be cancelled")
        }
    }

    func delete(_ job: Job) async {
        // A take's instrumental and a cappella go with it.
        let parts = jobs.filter { child in
            (child.request.edit?.action == .stems && job.tracks.contains { $0.audio == child.request.parentAudio }) ||
            (child.isSeparation && child.request.resume_from == job.id) ||
            (child.isTranscription && job.tracks.contains { $0.audio == child.request.source })
        }
        guard !parts.contains(where: \.active) else {
            notice = Notice(title: "Take in use", message: "Stop analysis or separation before deleting this take.")
            return
        }
        if (([job] + parts).flatMap(\.tracks)).contains(where: { $0.audio == player.source }) { player.stop() }
        do {
            for part in parts { try service.deleteJob(part.id) }
            try service.deleteJob(job.id)
            await refresh()
        } catch {
            report(error, title: "This take could not be deleted")
        }
    }

    /// Brings back everything a take's performance came from, and pins its seed,
    /// so the next take repeats it: at another length, the same song grows or stops sooner.
    func reuseSeed(of track: AudioTrack, in job: Job) {
        guard job.request.fullSong == nil else { return }
        let source = job.request.project
        project.lyrics = source.lyrics; project.lyrics_timed = source.lyrics_timed; project.lyrics_labels = source.lyrics_labels
        project.style = source.style; project.voice = source.voice
        project.vocal_prompt = source.vocal_prompt; project.cover_preset = source.cover_preset; project.language = source.language
        project.cot = source.cot; project.tempo = source.tempo; project.cfg_scale = source.cfg_scale
        project.temperature = source.temperature; project.engine = source.engine; project.ode_steps = source.ode_steps
        editScore(source.abc)
        let made = job.created.map { " · " + $0.friendly } ?? ""
        pinnedSeed = PinnedSeed(seed: track.seed, take: "\(job.request.project.cover_preset.isEmpty ? track.name : job.request.project.cover_preset)\(made)")
        step = .create
    }

    /// Brings a take's style and singer back into the editor.
    func reuseSettings(of job: Job) {
        let source = job.request.project
        project.style = source.style; project.voice = source.voice; project.vocal_prompt = source.vocal_prompt
        project.cover_preset = source.cover_preset; project.cot = source.cot; project.language = source.language; project.tempo = source.tempo
        project.cfg_scale = source.cfg_scale
        step = .style
    }

    // MARK: Listening

    func markHeard(_ source: String) { unheard.remove(source) }

    func preview(_ track: AudioTrack, title: String, range: Range<Double>, looping: Bool) {
        do {
            if player.source != track.audio {
                try player.load(service.file(track.audio), source: track.audio, title: title, waveform: track.waveform)
            }
            unheard.remove(track.id)
            player.preview(range, repeatSelection: looping)
        } catch { report(error, title: "This selection could not be played") }
    }

    func toggle(_ track: AudioTrack, title: String) {
        unheard.remove(track.id)
        if player.source == track.audio { player.toggle(); return }
        do {
            try player.load(service.file(track.audio), source: track.audio, title: title, waveform: track.waveform)
            player.play()
        } catch {
            report(error, title: "This recording could not be played")
        }
    }

    func toggleReference() {
        guard project.hasSong else { return }
        let reference = AudioTrack(name: "Original", audio: project.cover_source, flac: nil, duration: songDuration, waveform: [], seed: 0, abc: "", truncated: false)
        toggle(reference, title: project.songLabel)
    }
}
