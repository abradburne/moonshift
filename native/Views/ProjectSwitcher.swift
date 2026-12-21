import AppKit
import SwiftUI

/// Jump directly to any variation, even when its song is collapsed in the library.
struct ProjectSwitcher: View {
    let studio: Studio
    @AppStorage("PinnedProjects") private var pins = ""
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selectedID: String?
    @State private var opening = false

    private struct Match: Identifiable {
        let project: Project
        let name: String
        let detail: String
        let pinned: Bool
        let rank: Int
        var id: String { project.id }
    }

    private var matches: [Match] {
        let pinned = Set(pins.split(separator: ",").map(String.init))
        let keys = studio.sourceGroupKeys
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        // An untagged import can still be found by the artist on another copy.
        var titles: [String: String] = [:]
        for project in studio.projects where !project.isOriginal && !project.song_title.isEmpty {
            if let key = keys[project.cover_source], titles[key] == nil || !project.song_artist.isEmpty {
                titles[key] = project.songLabel
            }
        }
        var projects = studio.projects.map { studio.live($0) }
        if studio.project.id.isEmpty { projects.insert(studio.project, at: 0) }
        return projects.compactMap { project -> Match? in
            let name = studio.name(of: project)
            let group = keys[project.cover_source].flatMap { titles[$0] }
            let source = project.isOriginal ? "Original" : group ?? project.songLabel
            let style = project.cover_preset.isEmpty ? project.style.trimmed : project.cover_preset
            let marked = pinned.contains(project.id)
            let fields = [name, source, project.songLabel, project.cover_name, project.cover_preset, project.style,
                          project.isOriginal ? "Original" : "Cover", marked ? "Pinned" : ""]
            guard terms.allSatisfy({ term in fields.contains { $0.localizedStandardContains(term) } }) else { return nil }
            let subtitle = [source.isEmpty ? "Cover" : source, style].filter { !$0.isEmpty }.joined(separator: " · ")
            let exact = !terms.isEmpty && name.localizedCaseInsensitiveCompare(query.trimmed) == .orderedSame
            let titleMatch = terms.allSatisfy { name.localizedStandardContains($0) }
            let rank = (exact ? 4 : titleMatch ? 2 : 0) + (marked ? 1 : 0)
            return Match(project: project, name: name, detail: subtitle, pinned: marked, rank: rank)
        }
        .sorted { $0.rank > $1.rank } // Equal ranks retain the library's recency order.
    }

    var body: some View {
        let items = matches
        let index = items.firstIndex { $0.id == selectedID } ?? 0
        let current = items.isEmpty ? nil : items[index]
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
                SwitcherField(text: $query, move: { offset in
                    guard !items.isEmpty else { return }
                    selectedID = items[(index + offset + items.count) % items.count].id
                }, submit: {
                    if let current { open(current) }
                }, cancel: { dismiss() })
                .frame(height: 25)
                if opening { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(opening)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            Divider()
            if items.isEmpty {
                ContentUnavailableView("No matching projects", systemImage: "magnifyingglass",
                                       description: Text("Try a song title, artist, preset or style."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(items) { item in
                                row(item, selected: item.id == current?.id)
                                    .id(item.id)
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: current?.id) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                    .onChange(of: query) { _, _ in
                        if let first = items.first { proxy.scrollTo(first.id, anchor: .top) }
                    }
                }
            }
            Divider()
            HStack(spacing: 16) {
                Text(items.count == 1 ? "1 project" : "\(items.count) projects").monospacedDigit()
                Spacer()
                Label("Select", systemImage: "arrow.up.arrow.down")
                Label("Open", systemImage: "return")
            }
            .font(.callout).foregroundStyle(.secondary)
            .padding(.horizontal, 18).padding(.vertical, 10)
        }
        .frame(width: 600, height: 440)
        .onChange(of: query) { selectedID = nil }
        .interactiveDismissDisabled(opening)
    }

    private func row(_ item: Match, selected: Bool) -> some View {
        let takes = studio.takeCount(item.id)
        return Button { open(item) } label: {
            HStack(spacing: 12) {
                ArtworkView(url: studio.artworkURL(of: item.project), size: 36, identity: item.project.id)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if item.pinned {
                            Image(systemName: "pin.fill").font(.caption).foregroundStyle(Theme.accent)
                                .accessibilityLabel("Pinned")
                        }
                        Text(item.name).font(.body.weight(.semibold)).lineLimit(1)
                        if item.id == studio.project.id {
                            Text("Current").font(.caption).foregroundStyle(Theme.cool)
                        }
                    }
                    Text(item.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 2)
                Text(takes == 1 ? "1 take" : "\(takes) takes").monospacedDigit()
                    .font(.callout).foregroundStyle(.secondary).fixedSize()
                Image(systemName: "return").foregroundStyle(Theme.accent).opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .buttonStyle(TileButtonStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(item.name + "\n" + item.detail)
        .disabled(opening)
    }

    private func open(_ item: Match) {
        guard !opening else { return }
        opening = true
        Task {
            if item.id == studio.project.id {
                studio.navigate(to: studio.step)
            } else if let target = studio.projects.first(where: { $0.id == item.id }) {
                await studio.open(target)
            }
            dismiss()
        }
    }
}

/// Keep arrow keys in the search field while moving the result selection.
private struct SwitcherField: NSViewRepresentable {
    @Binding var text: String
    let move: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = "Find a project, song or style"
        field.setAccessibilityLabel("Find a project, song or style")
        field.font = .systemFont(ofSize: 18)
        field.isBordered = false
        field.drawsBackground = false
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.focusRingType = .none
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SwitcherField
        init(_ parent: SwitcherField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { parent.text = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch commandSelector {
            case #selector(NSResponder.moveDown(_:)): parent.move(1)
            case #selector(NSResponder.moveUp(_:)): parent.move(-1)
            case #selector(NSResponder.insertNewline(_:)): parent.submit()
            case #selector(NSResponder.cancelOperation(_:)): parent.cancel()
            default: return false
            }
            return true
        }
    }
}
