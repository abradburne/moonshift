import SwiftUI

/// Every cover, most recently edited first.
struct SidebarView: View {
    @Bindable var studio: Studio
    @State private var deleting: Project?
    @State private var renaming: Project?
    @State private var newName = ""

    private var selection: Binding<String?> {
        // While the queue is shown no cover is selected, so choosing even the open one goes back to it.
        Binding(get: { studio.showingQueue ? nil : studio.project.id.isEmpty ? Self.draft : studio.project.id }, set: { id in
            studio.showingQueue = false
            guard let id, let target = studio.projects.first(where: { $0.id == id }) else { return }
            Task { await studio.open(target) }
        })
    }
    private static let draft = "draft"

    var body: some View {
        List(selection: selection) {
            Section("Covers") {
                // A cover that has not been saved yet still has a place in the list.
                if studio.project.id.isEmpty { CoverRow(studio: studio, project: studio.project).tag(Self.draft) }
                ForEach(studio.projects) { saved in
                    // The open cover shows its live edits.
                    let project = saved.id == studio.project.id ? studio.project : saved
                    CoverRow(studio: studio, project: project)
                        .tag(saved.id)
                        .contextMenu {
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
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            if let job = studio.runningJob { QueueRow(studio: studio, job: job) }
        }
        .alert("Rename Cover", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { project in
            TextField("Name", text: $newName)
            Button("Rename") { Task { await studio.rename(project, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete “\(deleting?.title ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { project in
            Button("Delete Cover", role: .destructive) { Task { await studio.delete(project) } }
        } message: { project in
            let takes = studio.takeCount(project.id)
            Text(takes == 0 ? "This cover and its imported song will be removed. This cannot be undone."
                 : "This cover, its imported song and \(takes == 1 ? "its take" : "its \(takes) takes") will be removed. This cannot be undone.")
        }
    }
}

private struct CoverRow: View {
    var studio: Studio
    var project: Project

    var body: some View {
        HStack(spacing: 8) {
            ArtworkView(url: studio.artworkURL(of: project), size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(project.title.trimmed.isEmpty ? Project.untitled : project.title).lineLimit(1)
                if !project.cover_preset.isEmpty || !project.songLabel.isEmpty {
                    Text(project.cover_preset.isEmpty ? project.songLabel : project.cover_preset)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if studio.isBusy(project.id) {
                ProgressView().controlSize(.small)
            } else {
                let takes = studio.takeCount(project.id)
                if takes > 0 { Text("\(takes)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
        }
        .padding(.vertical, 3)
    }
}

/// What is being made now, and how much waits behind it. Opens the queue.
private struct QueueRow: View {
    var studio: Studio
    var job: Job

    private var waiting: Int { studio.queue.count - 1 }

    var body: some View {
        Button { studio.showingQueue = true } label: {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 1) {
                    Text(studio.title(of: job)).font(.callout.weight(.medium)).lineLimit(1)
                    Text([job.status == "queued" ? "Waiting" : job.isTranscription ? "Listening" : job.isSeparation ? "Separating" : "Creating",
                          waiting > 0 ? "\(waiting) more queued" : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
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
        .help("Show the queue")
    }
}
