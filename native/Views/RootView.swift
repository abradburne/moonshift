import SwiftUI
import UniformTypeIdentifiers

/// The window: startup states first, then the library and the open cover.
struct RootView: View {
    @Bindable var studio: Studio

    var body: some View {
        Group {
            switch studio.phase {
            case .starting:
                StatusScreen { ProgressView().controlSize(.small) }
            case .needsAccess:
                StatusScreen(title: "Allow access to the Moonshift folder",
                             message: "Moonshift keeps its models and your covers together in \(studio.service.root.path).") {
                    Button("Choose Folder…") { Task { await studio.grantFolderAccess() } }.buttonStyle(.primary)
                }
            case .offline(let message):
                StatusScreen(title: "The local engine is not running", message: message) {
                    HStack {
                        Button("Show Log") { NSWorkspace.shared.activateFileViewerSelecting([studio.service.log]) }.buttonStyle(.quiet)
                        Button("Try Again") { Task { await studio.start() } }.buttonStyle(.primary)
                    }
                }
            case .needsSetup, .ready:
                // One branch for both, so onboarding stays on screen, with its
                // progress, as a first install turns "needs setup" into "ready".
                if studio.showsOnboarding || studio.phase == .needsSetup { OnboardingView(studio: studio) } else { WorkspaceView(studio: studio) }
            }
        }
        .frame(minWidth: 900, minHeight: 640)
        .background(Theme.background)
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .sheet(isPresented: Binding(get: { studio.updater.presenting }, set: { if !$0 { studio.updater.dismiss() } })) {
            UpdateSheet(studio: studio)
        }
        .alert(studio.notice?.title ?? "", isPresented: Binding(get: { studio.notice != nil }, set: { if !$0 { studio.notice = nil } })) {
            Button("OK") { studio.notice = nil }
        } message: {
            Text(studio.notice?.message ?? "")
        }
    }
}

/// A centred message for the moments before the app is usable.
private struct StatusScreen<Actions: View>: View {
    var title: String?
    var message: String?
    @ViewBuilder var actions: Actions

    init(title: String? = nil, message: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: 18) {
            MoonMark(size: 72)
            if let title { Text(title).font(.title2.weight(.semibold)) }
            if let message {
                Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440).textSelection(.enabled)
            }
            actions.padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct WorkspaceView: View {
    @Bindable var studio: Studio
    @State private var dropping = false
    @State private var columns: NavigationSplitViewVisibility = .all

    // Flash requires a visible, clickable credit on creation and playback screens.
    private var aceCredit: some View {
        Link(destination: URL(string: "https://acemusic.ai")!) {
            HStack(spacing: 4) {
                Text("ACE Music")
                Image(systemName: "arrow.up.right").imageScale(.small).accessibilityHidden(true)
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)
            .fixedSize()
            .padding(.horizontal, 6)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Visit ACE Music in your browser")
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(studio: studio)
                .navigationSplitViewColumnWidth(min: 210, ideal: 265, max: 320)
        } detail: {
            ScrollViewReader { scroll in
                ScrollView {
                    Group {
                        if studio.showingQueue {
                            QueueView(studio: studio)
                        } else {
                            switch studio.step {
                            case .song: SongStep(studio: studio)
                            case .style: StyleStep(studio: studio)
                            case .create: CreateStep(studio: studio)
                            }
                        }
                    }
                    .frame(maxWidth: Theme.contentWidth, alignment: .leading)
                    .padding(.horizontal, 32)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity)
                    .containerRelativeFrame(studio.showingQueue && studio.queue.isEmpty ? .vertical : [])
                    .id("top")
                }
                .onChange(of: studio.step) { scroll.scrollTo("top", anchor: .top) }
                .onChange(of: studio.project.isOriginal) { scroll.scrollTo("top", anchor: .top) }
                .onChange(of: studio.showingQueue) { scroll.scrollTo("top", anchor: .top) }
                .onChange(of: studio.project.id) { previous, _ in
                    if !previous.isEmpty { scroll.scrollTo("top", anchor: .top) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if !studio.showingQueue { WorkflowBar(studio: studio) }
                    if studio.player.isLoaded { PlayerBar(player: studio.player).transition(.move(edge: .bottom).combined(with: .opacity)) }
                }
                .background(.bar)
            }
            .animation(.snappy(duration: 0.25), value: studio.player.isLoaded)
            .overlay { if dropping { DropHighlight(original: studio.project.isOriginal) } }
            .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
                studio.acceptDrop(providers)
            }
            .navigationTitle(studio.showingQueue ? "Queue" : studio.name(of: studio.project))
            .toolbar {
                if studio.project.quality == .flash || studio.health?.ready(.flash) == true {
                    if #available(macOS 26.0, *) {
                        ToolbarItem(placement: .automatic) { aceCredit }
                            .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .automatic) { aceCredit }
                    }
                }
                if columns == .detailOnly {
                    ToolbarItem(placement: .primaryAction) {
                        Button { Task { await studio.newOriginal() } } label: {
                            Label("New Song", systemImage: "plus").labelStyle(.titleAndIcon)
                        }
                        .help("Write an original song (⇧⌘N)")
                    }
                }
                // The queue belongs to no cover, so it has no steps.
                if !studio.showingQueue {
                    ToolbarItem(placement: .principal) {
                        Picker("Step", selection: $studio.step) {
                            ForEach(CoverStep.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        // The toolbar's glass capsule takes the control's own width.
                        .fixedSize()
                        .help("Move between the song, its new style, and your takes")
                    }
                }
                if !studio.showingQueue {
                    ToolbarItem(placement: .primaryAction) { RemixMenu(studio: studio) }
                }
            }
        }
        .task(id: Set(studio.projects.map(\.cover_source))) {
            await studio.indexSources(studio.projects.map(\.cover_source))
        }
        .sheet(isPresented: $studio.showProjectSwitcher) { ProjectSwitcher(studio: studio) }
        .sheet(item: $studio.reviewing) { LyricReviewSheet(studio: studio, candidate: $0) }
    }
}

private struct DropHighlight: View {
    let original: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            .background(Theme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay { Label(original ? "Drop lyrics or artwork" : "Drop recording, lyrics or artwork", systemImage: "arrow.down.circle.fill").font(.title2.weight(.semibold)).foregroundStyle(Theme.accent) }
            .padding(14)
            .allowsHitTesting(false)
    }
}

/// The step's heading, kept to a single plain line.
struct StepHeading: View {
    var title: String

    var body: some View {
        Text(title).font(.system(size: 28, weight: .bold, design: .rounded)).padding(.top, 8)
    }
}

/// Remains reachable while editing long lyrics, browsing styles or playing takes.
private struct WorkflowBar: View {
    let studio: Studio
    private var project: Project { studio.project }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                switch studio.step {
                case .song:
                    if project.isOriginal {
                        status(project.hasWords ? "Lyrics ready" : "Write or import lyrics to begin", "pencil.line")
                    } else if !project.hasSong {
                        status("Choose a recording to begin", "waveform")
                    } else if !project.hasWords {
                        status("Add lyrics to continue", "text.alignleft")
                    } else {
                        status("Song and lyrics ready", "checkmark.circle.fill")
                    }
                    Spacer(minLength: 4)
                    next("Choose Style", to: .style, enabled: (project.isOriginal || project.hasSong) && project.hasWords)
                case .style:
                    back("Song", to: .song)
                    let voice = Voice.named(project.voice)?.name ?? "Custom voice"
                    status(project.hasStyle ? [project.cover_preset.isEmpty ? "Custom style" : project.cover_preset, voice].joined(separator: " · ") : "Choose or describe a style", "music.mic")
                    Spacer(minLength: 4)
                    next("Review & Create", to: .create, enabled: project.hasStyle)
                case .create:
                    back("Style", to: .style)
                    Spacer(minLength: 4)
                    if studio.locked {
                        Button("Show Queue") { studio.showingQueue = true }.buttonStyle(.quiet)
                    } else if (!project.isOriginal && !project.hasSong) || !project.hasWords {
                        next(project.hasSong || project.isOriginal ? "Add Lyrics" : "Add Song", to: .song, enabled: true)
                    } else if !project.hasStyle {
                        next("Choose Style", to: .style, enabled: true)
                    } else {
                        AuditionControls(studio: studio, reviewing: false)
                        Button { Task { await studio.createCover() } } label: {
                            Label(studio.estimate?.memoryWarning != nil ? "Create Anyway" :
                                  studio.takes.isEmpty ? (project.isOriginal ? "Create Song" : "Create Cover") : "New Take",
                                  systemImage: "sparkles")
                        }
                        .buttonStyle(.primary).disabled(!studio.canCreate)
                        .help("Render the current settings (⌘Return)")
                    }
                }
            }
            .frame(maxWidth: Theme.contentWidth)
            .padding(.horizontal, 18).padding(.vertical, 12)
        }
    }

    private func status(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.callout).foregroundStyle(.secondary).lineLimit(1).help(text)
    }

    private func back(_ title: String, to step: CoverStep) -> some View {
        Button { studio.navigate(to: step) } label: { Label(title, systemImage: "chevron.left") }
            .buttonStyle(.quiet)
    }

    private func next(_ title: String, to step: CoverStep, enabled: Bool) -> some View {
        Button { studio.navigate(to: step) } label: {
            HStack { Text(title); Image(systemName: "arrow.right") }
        }
        .buttonStyle(.primary).disabled(!enabled).keyboardShortcut(.defaultAction)
    }
}
