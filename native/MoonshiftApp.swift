import AppKit
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    var studio: Studio?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let studio else { return .terminateNow }
        // The engine runs inside the app, so a cover in progress would be lost.
        if studio.jobs.contains(where: \.active) {
            let alert = NSAlert()
            alert.messageText = "There’s work in the queue"
            alert.informativeText = "Quitting stops active and queued jobs. Takes that already finished are kept."
            alert.addButton(withTitle: "Keep Working")
            alert.addButton(withTitle: "Quit Anyway")
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        Task {
            await studio.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main struct MoonshiftApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var studio = Studio()

    var body: some Scene {
        Window("Moonshift", id: "main") {
            RootView(studio: studio)
                .task {
                    delegate.studio = studio
                    await studio.start()
                    #if SNAPSHOT
                    await Snapshot.run(studio)
                    #endif
                }
        }
        .defaultSize(width: 1120, height: 800)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Moonshift") {
                    let credits = NSAttributedString(string: "ACE Music", attributes: [
                        .link: URL(string: "https://acemusic.ai")!, .font: NSFont.systemFont(ofSize: 13)
                    ])
                    NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
                }
            }
            if studio.updater.enabled {
                CommandGroup(after: .appInfo) {
                    Button("Check for Updates…") { Task { await studio.updater.check() } }
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Cover") { Task { await studio.newCover() } }
                    .keyboardShortcut("n").disabled(!studio.isReady)
                Button("New Song") { Task { await studio.newOriginal() } }
                    .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(!studio.isReady)
                Button("Choose Song…") {
                    studio.navigate(to: .song)
                    studio.chooseSong()
                }
                    .keyboardShortcut("o").disabled(!studio.isReady || studio.locked || studio.project.isOriginal)
                Divider()
                Button("Save Project") { Task { await studio.save() } }
                    .keyboardShortcut("s").disabled(!studio.isReady || !studio.hasUnsavedChanges)
                Button("Duplicate Project") { Task { await studio.duplicate(studio.project) } }
                    .keyboardShortcut("d").disabled(!studio.isReady || !studio.hasContent)
            }
            CommandMenu("Project") {
                Button("Switch Project…") { studio.showProjectSwitcher = true }
                    .keyboardShortcut("k")
                    .disabled(!studio.isReady || studio.showsOnboarding || studio.showProjectSwitcher)
                Divider()
                ForEach(CoverStep.allCases) { step in
                    Button(step.title) { studio.navigate(to: step) }
                        .keyboardShortcut(KeyEquivalent(Character("\(step.rawValue + 1)")))
                        .disabled(!studio.isReady || studio.showsOnboarding)
                }
                Button("Queue") { studio.showingQueue = true }
                    .keyboardShortcut("4").disabled(!studio.isReady || studio.showsOnboarding)
                Divider()
                Button(studio.project.isOriginal ? "Create Original" : "Create Cover") {
                    studio.navigate(to: .create)
                    Task { await studio.createCover() }
                }
                    .keyboardShortcut(.return, modifiers: .command).disabled(!studio.canCreate)
                Button(studio.player.playing ? "Pause" : "Play") { studio.player.toggle() }
                    .keyboardShortcut("p").disabled(!studio.player.isLoaded)
            }
            CommandGroup(replacing: .help) {
                Button("Set Up Local Models…") { studio.showsOnboarding = true }.disabled(studio.installer.running)
                Button("Show Moonshift Folder") { NSWorkspace.shared.open(studio.service.root) }
            }
        }

        Settings {
            SettingsView(studio: studio)
        }
    }
}
