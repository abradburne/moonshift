#if SNAPSHOT
import AppKit
import SwiftUI

/// Development only: drives the app through its screens and saves each as a PNG,
/// so changes to the interface can be reviewed without screen recording access.
/// Built by `scripts/build-moonshift.sh --snapshot`; never part of a normal build.
@MainActor enum Snapshot {
    static func run(_ studio: Studio) async {
        let settings: [String: String] = ProcessInfo.processInfo.environment
        guard let folder = settings["MOONSHIFT_SNAPSHOT_DIR"] else { return }
        let scenes = (settings["MOONSHIFT_SNAPSHOT"] ?? "song,style,create").split(separator: ",").map(String.init)
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        func settle(_ seconds: Double = 0.8) async { try? await Task.sleep(for: .seconds(seconds)) }
        func capture(_ name: String, window: NSWindow? = nil) {
            guard let window = window ?? NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true }) ?? NSApp.mainWindow,
                  let view = window.contentView?.superview ?? window.contentView,
                  let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: image)
            try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
        await settle(1.5)
        for scene in scenes {
            switch scene {
            case "song", "style", "create":
                studio.step = CoverStep.allCases.first { $0.title.lowercased() == scene } ?? .song
            case "builder", "writer", "arrangements", "switcher":
                let sheet: AnyView
                switch scene {
                case "builder": sheet = AnyView(StyleBuilder(studio: studio))
                case "arrangements": sheet = AnyView(ArrangementLab(studio: studio))
                case "switcher": sheet = AnyView(ProjectSwitcher(studio: studio))
                default: sheet = AnyView(SongwriterSheet(studio: studio))
                }
                let host = NSHostingController(rootView: sheet.background(Theme.background).tint(Theme.accent).preferredColorScheme(.dark))
                let window = NSWindow(contentViewController: host)
                window.title = "Moonshift"
                window.isReleasedWhenClosed = false
                window.center()
                window.makeKeyAndOrderFront(nil)
                await settle()
                capture(scene, window: window)
                window.close()
                continue
            case "original":
                await studio.newOriginal()
            case "new":
                await studio.newCover()
            case "onboarding":
                studio.showsOnboarding = true; studio.onboardingSetup = false
            case "setup":
                studio.showsOnboarding = true; studio.onboardingSetup = true
            case "installing":
                studio.showsOnboarding = true; studio.onboardingSetup = true
                Task { await studio.installer.install(.engines(.standard), installingTools: true) }
                await settle(Double(settings["MOONSHIFT_SNAPSHOT_WAIT"] ?? "") ?? 4)
            case "duplicate":
                await studio.duplicate(studio.project)
                studio.project.max_tokens = CoverLength.sketch.rawValue
                await studio.save()
            case "firstrun":
                // The whole first-run path: setup from "needs setup" through to the finished screen.
                studio.onboardingSetup = true
                if await studio.installer.install(.engines(.standard), installingTools: true) { await studio.installFinished() }
            case "queue":
                studio.showingQueue = true
            case "artwork":
                // Gives the open cover the app's logo for a moment, then puts back what it had.
                let had = studio.project.artwork
                await studio.setArtwork(URL(fileURLWithPath: "docs/images/logo.png"))
                studio.step = .create
                await settle(1.5)
                capture(scene)
                let set = studio.project.artwork
                studio.project.artwork = had
                await studio.save()
                if set != had { studio.service.releaseArtwork(set) }
                continue
            case "parody":
                // Writes a parody on this Mac and opens it as a cover, then deletes it again.
                UserDefaults.standard.set(true, forKey: "ScoreExpanded")
                let before = studio.project.id
                do {
                    let written = try await LyricWriter.rewrite(studio.project.lyrics, title: studio.name(of: studio.project),
                                                                goal: .parody("a cat at war with the vacuum cleaner")) { _ in }
                    print("parody: \(written.loose) loose lines, \(written.kept) sections kept")
                    await studio.rewritten(written.lyrics, goal: .parody("a cat at war with the vacuum cleaner"))
                    studio.step = .song
                } catch { print("parody failed: \(error.localizedDescription)") }
                await settle(2)
                capture(scene)
                if studio.project.id != before {
                    await studio.save()
                    if !studio.project.id.isEmpty { await studio.delete(studio.project) }
                }
                continue
            case "video":
                // Exports a lyric video of the newest take that has words, separating its vocals if needed.
                guard let cover = studio.projects.first(where: { project in studio.jobs.contains { $0.isGeneration && $0.request.project.id == project.id && !$0.tracks.isEmpty && $0.request.project.hasWords } }) else { continue }
                await studio.open(cover)
                guard let job = studio.takes.first, let track = job.tracks.first else { continue }
                let existed = studio.separation(of: track, in: job) != nil
                let output = URL(fileURLWithPath: folder).appendingPathComponent("video.mp4")
                let started = Date()
                do {
                    try await studio.lyricVideo(of: track, in: job, format: .landscape, to: output, isCancelled: { false }) { print("video: \($0.stage) \($0.fraction.map { String(format: "%.0f%%", $0 * 100) } ?? "")") }
                    print("video: written in \(Int(Date().timeIntervalSince(started))) s")
                } catch { print("video failed: \(error.localizedDescription)") }
                studio.step = .create
                await settle(1)
                capture(scene)
                if !existed, let split = studio.separation(of: track, in: job) { await studio.delete(split) }
                continue
            case "nightshift":
                // Queues a night shift of two styles on a cover that has been listened to, then cancels and removes it.
                guard let cover = studio.projects.first(where: { studio.transcription(of: $0.cover_source) != nil && $0.hasWords && $0.hasStyle }) else { continue }
                await studio.open(cover)
                let before = Set(studio.jobs.map(\.id))
                let styles = Array(studio.presets.presets.shuffled().prefix(2))
                await studio.nightShift(styles)
                await settle(1)
                await studio.refresh()
                let queued = studio.jobs.filter { !before.contains($0.id) }
                print("nightshift: asked \(styles.map(\.name)), queued \(queued.map { "\($0.request.project.cover_preset) (\($0.status))" })")
                studio.showingQueue = true
                await settle(1)
                capture(scene)
                for job in queued { await studio.cancel(job) }
                await settle(1.5)
                await studio.refresh()
                for job in queued { if let done = studio.jobs.first(where: { $0.id == job.id }) { await studio.delete(done) } }
                continue
            case "minor", "waltz", "frankensong", "extended":
                // Makes the remix, shows it with its score open, then deletes it again.
                UserDefaults.standard.set(true, forKey: "ScoreExpanded")
                let before = studio.project.id
                if scene == "extended", let pop = Studio.RemixFlavour.all.first { await studio.extendedRemix(pop) }
                else if scene == "minor" { await studio.remix(.mood) }
                else if scene == "waltz" { await studio.remix(.waltz) }
                else if let tune = studio.heardCovers.first, let harmony = studio.chordCovers.first(where: { $0.id != tune.id && $0.cover_source != tune.cover_source }) {
                    await studio.frankensong(melody: tune, chords: harmony, lyrics: tune)
                }
                await settle(2)
                capture(scene)
                if studio.project.id != before {
                    await studio.save()
                    if !studio.project.id.isEmpty { await studio.delete(studio.project) }
                }
                continue
            case "workspace":
                studio.finishOnboarding()
            case "play":
                if let job = studio.takes.first, let track = job.tracks.first { studio.toggle(track, title: job.request.project.title); await settle(2); studio.player.pause() }
            case "settings":
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                await settle(1.2)
                if let window = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }) ?? NSApp.keyWindow {
                    capture("settings", window: window)
                    window.close()
                }
                continue
            case "make":
                // A real cover, start to finish, with a frame every few seconds.
                studio.step = .create
                await studio.createCover()
                var frame = 0
                repeat {
                    await settle(Double(settings["MOONSHIFT_SNAPSHOT_WAIT"] ?? "") ?? 5)
                    frame += 1
                    capture(String(format: "make-%03d", frame))
                } while studio.locked && frame < 400
                await settle(1.5)
            default:
                continue
            }
            await settle()
            capture(scene)
        }
        await studio.shutdown()
        exit(0)
    }
}
#endif
