import SwiftUI

/// Every project, most recently edited first.
struct SidebarView: View {
    @Bindable var studio: Studio
    @State private var deleting: Project?
    @State private var renaming: Project?
    @State private var newName = ""

    @State private var search = ""
    @AppStorage("PinnedProjects") private var pins = ""

    private var pinned: Set<String> { Set(pins.split(separator: ",").map(String.init)) }

    private func togglePin(_ id: String) {
        var ids = pinned
        if !ids.insert(id).inserted { ids.remove(id) }
        pins = ids.sorted().joined(separator: ",")
    }

    @AppStorage("GroupCoversBySong") private var grouped = true
    @State private var expansion: [String: Bool] = [:]
    @State private var searchExpansion: [String: Bool] = [:]

    private struct SongGroup: Identifiable {
        let id: String
        let title: String
        var projects: [Project] = []
        var count = 0
    }

    private func groupID(_ project: Project, keys: [String: String]) -> String {
        let source = project.cover_source
        guard grouped, !project.isOriginal, !source.isEmpty else { return "cover:" + project.id }
        return "source:" + (keys[source] ?? source)
    }

    /// Append in library order. A group's newest cover determines its position.
    private var groups: [SongGroup] {
        let keys = grouped ? studio.sourceGroupKeys : [:]
        let query = search.trimmed
        var indices: [String: Int] = [:]
        var result: [SongGroup] = []
        for saved in studio.projects {
            let project = saved.id == studio.project.id ? studio.project : saved
            let id = groupID(project, keys: keys)
            let index = indices[id] ?? result.count
            if index == result.count {
                indices[id] = index
                let title = project.songLabel.isEmpty ? (project.cover_source as NSString).lastPathComponent : project.songLabel
                result.append(SongGroup(id: id, title: title))
            }
            result[index].count += 1
            if query.isEmpty || result[index].title.localizedStandardContains(query) || matches(project) {
                result[index].projects.append(project)
            }
        }
        let visible = result.filter { !$0.projects.isEmpty }
        let ids = pinned
        guard grouped && !ids.isEmpty else { return visible }
        // Lift the whole song, keeping its variations together.
        return visible.sorted { a, b in
            a.projects.contains { ids.contains($0.id) } && !b.projects.contains { ids.contains($0.id) }
        }
    }

    private func matches(_ project: Project) -> Bool {
        let query = search.trimmed
        return query.isEmpty || [project.isOriginal ? "Original" : "Cover", studio.name(of: project), project.songLabel, project.cover_name, project.cover_preset, project.style]
            .contains { $0.localizedStandardContains(query) }
    }

    private func expanded(_ key: String, selected: Bool) -> Binding<Bool> {
        // Keep large libraries compact on launch. Searching has its own disclosure state.
        let searching = !search.trimmed.isEmpty
        let state = searching ? $searchExpansion : $expansion
        let initial = searching || selected || studio.projects.count <= 12
        return Binding(get: { state.wrappedValue[key] ?? initial }, set: { state.wrappedValue[key] = $0 })
    }

    private func expandAll(_ open: Bool) {
        let state = search.trimmed.isEmpty ? $expansion : $searchExpansion
        state.wrappedValue = Dictionary(uniqueKeysWithValues: groups.filter { $0.count > 1 }.map { ($0.id, open) })
    }

    private func revealSelection(_ proxy: ScrollViewProxy) {
        guard !studio.showingQueue else { return }
        let project = studio.project
        if !matches(project) && !groups.contains(where: { $0.projects.contains { $0.id == project.id } }) {
            search = ""
        }
        let key = groupID(project, keys: studio.sourceGroupKeys)
        if grouped && !project.cover_source.isEmpty {
            expansion[key] = true
            searchExpansion[key] = true
        }
        // Give List a layout pass to insert the previously collapsed rows.
        DispatchQueue.main.async {
            guard let id = selection.wrappedValue else { return }
            proxy.scrollTo(id)
        }
    }

    private var selection: Binding<String?> {
        // While the queue is shown no cover is selected, so choosing even the open one goes back to it.
        Binding(get: { studio.showingQueue ? nil : studio.project.id.isEmpty ? Self.draft : studio.project.id }, set: { id in
            // Filtering can hide the selected row without leaving the open cover.
            guard let id else { return }
            if id == Self.draft { studio.showingQueue = false; return }
            guard let target = studio.projects.first(where: { $0.id == id }) else { return }
            studio.showingQueue = false
            Task { await studio.open(target) }
        })
    }
    private static let draft = "draft"

    private var header: some View {
        HStack(spacing: 6) {
            Text("Library")
            Spacer()
            Menu {
                Picker("View", selection: $grouped) {
                    Text("Group by Song").tag(true)
                    Text("All Projects by Recency").tag(false)
                }
                .pickerStyle(.inline)
                if grouped {
                    Divider()
                    Button("Expand All Songs") { expandAll(true) }
                    Button("Collapse All Songs") { expandAll(false) }
                }
            } label: {
                Label("Organize Library", systemImage: "line.3.horizontal.decrease.circle").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Group by song or show all projects by recency")
        }
    }

    // Separate actions stay above the scrolling list, including during search.
    private var newProjects: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { creationButtons }
            VStack(spacing: 6) { creationButtons }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var creationButtons: some View {
        Button {
            search = ""
            Task { await studio.newOriginal() }
        } label: {
            Label("New Song", systemImage: "plus")
                .fixedSize().frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).tint(Theme.accent).foregroundStyle(Theme.onAccent)
        .help("Write an original song (⇧⌘N)")
        Button {
            search = ""
            Task { await studio.newCover() }
        } label: {
            Label("New Cover", systemImage: "waveform")
                .fixedSize().frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .help("Start a cover from a recording (⌘N)")
    }

    private func cover(_ project: Project) -> some View {
        CoverRow(studio: studio, project: project, isPinned: pinned.contains(project.id))
            .tag(project.id)
            .id(project.id)
            .contextMenu {
                let isPinned = pinned.contains(project.id)
                Button(isPinned ? "Unpin Project" : "Pin Project", systemImage: isPinned ? "pin.slash" : "pin") {
                    togglePin(project.id)
                    if !grouped && !isPinned { grouped = true }
                }
                Button("Rename…", systemImage: "pencil") {
                    newName = project.title
                    renaming = project
                }
                Button("Duplicate", systemImage: "plus.square.on.square") { Task { await studio.duplicate(project) } }
                Divider()
                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = project }
                    .disabled(studio.isBusy(project.id))
            }
    }

    @ViewBuilder private func rows(_ group: SongGroup) -> some View {
        if group.count > 1 {
            let selected = group.projects.contains { $0.id == studio.project.id }
            let marked = group.projects.contains { pinned.contains($0.id) }
            let open = expanded(group.id, selected: selected || marked)
            DisclosureGroup(isExpanded: open) {
                ForEach(group.projects) { cover($0) }
            } label: {
                HStack(spacing: 6) {
                    if marked {
                        Image(systemName: "pin.fill").foregroundStyle(Theme.accent).accessibilityLabel("Pinned song")
                    } else if selected && !open.wrappedValue && !studio.showingQueue {
                        Image(systemName: "music.note.list").foregroundStyle(Theme.accent)
                            .accessibilityLabel("Contains current project")
                    } else {
                        Image(systemName: "music.note.list").foregroundStyle(Theme.cool)
                    }
                    Text(group.title).fontWeight(.medium).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(group.count == group.projects.count ? "\(group.count)" : "\(group.projects.count)/\(group.count)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityLabel("\(group.projects.count) of \(group.count) covers")
                }
                .help("\(group.title) · \(group.count) covers")
            }
        } else if let project = group.projects.first {
            cover(project)
        }
    }

    var body: some View {
        let draft = studio.project.id.isEmpty && matches(studio.project)
        let visible = groups
        ScrollViewReader { proxy in
            List(selection: selection) {
                Section {
                    if !draft && visible.isEmpty && !search.trimmed.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("No matching projects").foregroundStyle(.secondary)
                            Button("Clear Search") { search = "" }.buttonStyle(.link)
                        }
                        .padding(.vertical, 6)
                    }
                    if draft {
                        CoverRow(studio: studio, project: studio.project).tag(Self.draft).id(Self.draft)
                    }
                    ForEach(visible) { rows($0) }
                } header: { header }
            }
            .listStyle(.sidebar)
            .searchable(text: $search, placement: .sidebar, prompt: "Search library")
            .onChange(of: search) { _, text in
                searchExpansion.removeAll()
                if text.trimmed.isEmpty { revealSelection(proxy) }
            }
            .onChange(of: selection.wrappedValue, initial: true) { _, _ in revealSelection(proxy) }
            .onChange(of: studio.project.isOriginal) { _, _ in revealSelection(proxy) }
            .onChange(of: grouped) { _, _ in revealSelection(proxy) }
        }
        .safeAreaInset(edge: .top, spacing: 0) { newProjects }
        .safeAreaInset(edge: .bottom) { QueueRow(studio: studio) }
        .alert("Rename Project", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { project in
            TextField("Name", text: $newName)
            Button("Rename") { Task { await studio.rename(project, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete “\(deleting?.title ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { project in
            Button("Delete Project", role: .destructive) { Task { await studio.delete(project) } }
        } message: { project in
            let takes = studio.takeCount(project.id)
            let subject = project.isOriginal ? "This original song" : "This cover"
            let details = takes == 1 ? " and its take" : takes > 1 ? " and its \(takes) takes" : ""
            let recording = project.cover_source.hasPrefix("imports/") ? " Moonshift also deletes its imported copy if no other project uses it." : ""
            Text("\(subject)\(details) will be deleted.\(recording) This cannot be undone.")
        }
    }
}

private struct CoverRow: View {
    var studio: Studio
    var project: Project
    var isPinned = false

    var body: some View {
        HStack(spacing: 8) {
            ArtworkView(url: studio.artworkURL(of: project), size: 30, identity: project.id)
            VStack(alignment: .leading, spacing: 2) {
                Text(studio.name(of: project)).lineLimit(1)
                if project.isOriginal {
                    Label(project.cover_preset.isEmpty ? "Original" : "Original · " + project.cover_preset,
                          systemImage: "square.and.pencil")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else if !project.cover_preset.isEmpty || !project.songLabel.isEmpty {
                    Text(project.cover_preset.isEmpty ? project.songLabel : project.cover_preset)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if isPinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(Theme.accent).accessibilityLabel("Pinned") }
            if studio.project.id == project.id && studio.hasUnsavedChanges {
                Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(Theme.accent)
                    .help("Unsaved changes").accessibilityLabel("Unsaved changes")
            } else if studio.isBusy(project.id) {
                ProgressView().controlSize(.small)
            } else {
                let takes = studio.takeCount(project.id)
                if takes > 0 { Text("\(takes)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
        }
        .padding(.vertical, 3)
        .help([studio.name(of: project), project.isOriginal ? "Original" : project.songLabel, project.cover_preset]
            .filter { !$0.isEmpty }.joined(separator: "\n"))
    }
}

/// What is being made now, and how much waits behind it. Opens the queue.
private struct QueueRow: View {
    var studio: Studio

    var body: some View {
        let jobs = studio.queue
        Button { studio.showingQueue = true } label: {
            HStack(spacing: 10) {
                if jobs.isEmpty {
                    Image(systemName: "list.bullet").foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Queue").font(.body.weight(.medium))
                    if let job = jobs.first {
                        let action = job.status == "queued" ? "Waiting" : job.isTranscription ? "Listening" : job.isSeparation ? "Separating" : "Creating"
                        Text("\(action) · \(studio.title(of: job))")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if !jobs.isEmpty {
                    Text("\(jobs.count)").font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Theme.surfaceRaised, in: Capsule())
                }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(10)
            .background(studio.showingQueue ? Theme.surfaceRaised : Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                if studio.showingQueue { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.accent.opacity(0.4)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(10)
        .help("Show Queue (⌘4)")
    }
}
