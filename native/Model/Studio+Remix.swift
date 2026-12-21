import Foundation

/// New covers made by changing a song's music: its mood, its metre, its chords, or by
/// passing it round a game of telephone.
extension Studio {
    enum Remix {
        /// Major to minor, or minor to major.
        case mood
        case waltz
    }

    /// A game of telephone: each round listens to the last take and covers what it heard.
    struct Relay: Equatable {
        var cover: String
        var round: Int
        var rounds: Int
        /// Each round takes a different built-in style.
        var newStyles: Bool
        /// The take this round is rendering, once it is queued.
        var render: String?
    }

    // MARK: Scores to remix

    /// A cover as it is now: the open one with its unsaved edits.
    func live(_ cover: Project) -> Project { cover.id == project.id ? project : cover }

    func name(of cover: Project) -> String { cover.title.trimmed.isEmpty ? cover.defaultTitle : cover.title }

    /// The score a remix starts from: the one a take of this cover would follow.
    func remixScore(of cover: Project) -> String {
        if cover.hasEditedScore { return cover.abc }
        let heard = transcription(of: cover.cover_source)?.result
        return (cover.keepsHarmony ? heard?.full_abc : heard?.abc) ?? ""
    }

    /// A cover's score with its chords: an edited one that has them, or the harmony heard in its song.
    func chordScore(of cover: Project) -> String {
        if cover.hasEditedScore, Score.hasChords(cover.abc) { return cover.abc }
        return transcription(of: cover.cover_source)?.result.full_abc ?? ""
    }

    /// Covers whose song has been listened to, so their melody can be used.
    var heardCovers: [Project] { projects.map(live).filter { !remixScore(of: $0).isEmpty } }
    /// Covers with chords to lend.
    var chordCovers: [Project] { projects.map(live).filter { Score.hasChords(chordScore(of: $0)) } }
    var lyricCovers: [Project] { projects.map(live).filter(\.hasWords) }

    // MARK: Mood and metre

    func remix(_ kind: Remix) async {
        let source = remixScore(of: project)
        guard isReady, !source.isEmpty else { return }
        do {
            let score: String, label: String
            switch kind {
            case .mood:
                score = try Score.flippingMood(source)
                label = Score.isMinor(source) == true ? "Major" : "Minor"
            case .waltz:
                score = try Score.waltz(source)
                label = "Waltz"
            }
            await makeCover(from: project, title: "\(name(of: project)) · \(label)", score: score)
        } catch {
            report(error, title: "This song could not be remixed")
        }
    }

    /// A new cover of the same song, with a changed score or other changes, opened ready to create. The original is untouched.
    func makeCover(from source: Project, title: String, score: String? = nil, change: (inout Project) -> Void = { _ in }) async {
        let open = source.id.isEmpty || source.id == project.id
        guard await save() else { return }
        var cover = open ? project : source
        cover.id = ""; cover.updated_at = ""
        cover.title = String(title.prefix(160))
        if let score {
            cover.abc = score
            cover.score_edited = true
            if cover.cot == "off" { cover.cot = "melody" }
        }
        change(&cover)
        load(cover)
        step = .create
        scheduleSave()
    }

    // MARK: New words

    /// The open cover with rewritten lyrics: a parody, or a translation in `language`.
    func rewritten(_ lyrics: String, goal: LyricWriter.Goal) async {
        let label: String
        switch goal {
        case .parody: label = "Parody"
        case .translation(let language): label = Self.nativeName(of: language)
        }
        await makeCover(from: project, title: "\(name(of: project)) · \(label)") { cover in
            cover.lyrics = lyrics
            cover.lyrics_source = ""
            // New words have no times in the recording.
            cover.lyrics_timed = ""
            if case .translation(let language) = goal { cover.language = language }
        }
    }

    /// "Spanish" as Spanish speakers write it: "Español".
    static func nativeName(of language: String) -> String {
        let english = Locale(identifier: "en")
        guard let code = Locale.LanguageCode.isoLanguageCodes.first(where: { english.localizedString(forLanguageCode: $0.identifier) == language }) else {
            return language
        }
        let native = Locale(identifier: code.identifier).localizedString(forLanguageCode: code.identifier) ?? language
        return native.prefix(1).uppercased() + native.dropFirst()
    }

    // MARK: Frankensong

    /// One song's melody under another's chords, sung with a third's words.
    func frankensong(melody: Project, chords: Project, lyrics: Project) async {
        let tune = live(melody), harmony = live(chords), words = live(lyrics)
        do {
            let score = try Score.frankensong(melody: remixScore(of: tune), chords: chordScore(of: harmony))
            await makeCover(from: tune, title: "\(name(of: tune)) × \(name(of: harmony))", score: score) { cover in
                cover.cot = "full"
                if words.id != tune.id {
                    // Its labels name the other song's sections; this score's are given when a take starts.
                    cover.lyrics = LyricFit.unlabelled(words.lyrics)
                    cover.language = words.language
                    cover.lyrics_source = words.lyrics_source
                    // Their times are another recording's.
                    cover.lyrics_timed = ""; cover.lyrics_labels = ""
                }
            }
        } catch {
            report(error, title: "This Frankensong could not be stitched together")
        }
    }

    // MARK: Telephone

    func relay(for cover: String) -> Relay? { relays.first { $0.cover == cover } }

    /// Starts a game of telephone from a take, in a cover of its own: Moonshift listens
    /// to the take and covers what it heard, then listens to that cover, round after round.
    func playTelephone(from track: AudioTrack, of job: Job, rounds: Int, newStyles: Bool) async {
        guard isReady, await save() else { return }
        var cover = job.request.project
        cover.id = ""; cover.updated_at = ""
        cover.title = String((title(of: job) + " · Telephone").prefix(160))
        load(cover)
        guard await save(), !project.id.isEmpty else { return }
        relays.append(Relay(cover: project.id, round: 1, rounds: rounds, newStyles: newStyles))
        step = .create
        await passOn(project.id, audio: track.audio)
    }

    /// The next round: the last take comes in as the recording, then is listened to and covered.
    private func passOn(_ id: String, audio: String) async {
        passing.insert(id)
        defer { passing.remove(id) }
        guard let relay = relay(for: id) else { return }
        do {
            let (source, details) = try await service.importAudio(service.file(audio))
            guard var cover = id == project.id ? project : projects.first(where: { $0.id == id }) else { throw CancellationError() }
            if cover.isOriginal { cover.app_mode = "covers"; cover.cot = "melody" }
            cover.cover_source = source
            cover.cover_name = "Round \(relay.round)"
            cover.abc = ""; cover.cover_job = ""; cover.score_edited = false
            cover.seed = Int.random(in: 1..<2_000_000_000)
            var label = "Round \(relay.round) of \(relay.rounds)"
            if relay.newStyles, let preset = presets.presets.filter({ $0.style != cover.style }).randomElement() {
                cover.style = preset.style; cover.voice = preset.voice; cover.vocal_prompt = preset.vocal
                label += " · " + preset.name
            }
            cover.cover_preset = label
            if id == project.id {
                project = cover
                guard await save() else { throw CancellationError() }
                cover = project
                songDuration = details.duration ?? 0
            } else {
                cover = try service.save(cover)
                remember(cover)
            }
            guard let job = await submit(JobRequest(kind: "transcribe", project: cover, source: source)) else { throw CancellationError() }
            chains.append(Chain(job: job.id, cover: cover))
        } catch {
            report(error, title: "The game of telephone stopped")
            relays.removeAll { $0.cover == id }
        }
    }

    /// Moves each game on once its round's take is finished, and ends games that stopped.
    func advanceRelays() {
        for relay in relays where !passing.contains(relay.cover) {
            func end() { relays.removeAll { $0.cover == relay.cover } }
            guard let render = relay.render else {
                // Still listening; or the recording was not heard and no take was queued.
                if !chains.contains(where: { $0.cover.id == relay.cover }) { end() }
                continue
            }
            guard let job = jobs.first(where: { $0.id == render }) else { end(); continue }
            if job.active { continue }
            guard job.status == "complete", let track = job.tracks.first, relay.round < relay.rounds else { end(); continue }
            if let index = relays.firstIndex(where: { $0.cover == relay.cover }) {
                relays[index].round += 1
                relays[index].render = nil
            }
            passing.insert(relay.cover)
            Task { await passOn(relay.cover, audio: track.audio) }
        }
    }
}
