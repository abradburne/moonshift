import SwiftUI

/// Step two: the sound of the cover, who sings it, and how closely it follows the original.
struct StyleStep: View {
    @Bindable var studio: Studio
    @State private var building = false
    @State private var suggesting = false
    @State private var naming: PresetName?
    @State private var family = "essentials"
    @State private var query = ""

    /// A preset being named: a new one, or an existing one being renamed.
    struct PresetName: Identifiable {
        var id: String { existing?.id ?? "new" }
        var existing: CoverPreset?
        var text = ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack {
                StepHeading(title: "Shape the sound")
                Spacer()
                Button { suggesting = true } label: { Label("Try 3 Styles…", systemImage: "square.stack.3d.up") }
                    .buttonStyle(.quiet).disabled(studio.locked)
                    .help("Compare three arrangements or ask for suggestions based on this song")
                Button { building = true } label: { Label("Style Builder…", systemImage: "slider.horizontal.3") }
                    .buttonStyle(.quiet).disabled(studio.locked)
                    .help("Build a custom style from genre, mood, instruments and production")
            }
            if studio.activeJob != nil { LockedBanner(studio: studio) }

            Group {
                presets
                style
                singer
                if !studio.project.isOriginal { fidelity }
            }
            .disabled(studio.locked)
        }
        .sheet(isPresented: $suggesting) { ArrangementLab(studio: studio) }
        .sheet(isPresented: $building) { StyleBuilder(studio: studio) }
        .sheet(item: $naming) { PresetNameSheet(studio: studio, naming: $0) }
    }

    // MARK: Presets

    private var presets: some View {
        let selected = studio.selectedPreset
        let families = CoverPreset.families
        let term = query.trimmed
        let items: [CoverPreset]
        if !term.isEmpty {
            items = studio.presets.presets.filter {
                $0.name.localizedStandardContains(term) || $0.style.localizedStandardContains(term)
            }
        } else if let section = families.first(where: { $0.id == family }) {
            items = studio.presets.presets(in: section)
        } else if family == "custom" {
            items = studio.presets.custom
        } else {
            items = studio.presets.presets
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text("Presets").font(.title3.weight(.semibold))
                Picker("Style family", selection: $family) {
                    ForEach(families) { Text($0.title).tag($0.id) }
                    Divider()
                    if !studio.presets.custom.isEmpty { Text("My presets").tag("custom") }
                    Text("All styles").tag("all")
                }
                .labelsHidden().fixedSize().onChange(of: family) { query = "" }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search all styles", text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear style search")
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .frame(maxWidth: 210).background(Theme.surface, in: Capsule())
            }
            if items.isEmpty {
                Text("No matches. Try another genre or describe your own style below.").foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 198), spacing: 10)], spacing: 10) {
                ForEach(items) { presetTile($0, selected: $0 == selected) }
            }
        }
        .onChange(of: studio.lookupToken, initial: true) { _, _ in
            query = ""
            family = families.first(where: { group in group.presets.contains { $0.id == selected?.id } })?.id
                ?? (selected == nil ? "essentials" : "custom")
        }
        .onChange(of: studio.presets.custom.isEmpty) { _, empty in
            if empty && family == "custom" { family = "essentials" }
        }
    }

    private func presetTile(_ preset: CoverPreset, selected: Bool) -> some View {
        let color = preset.color ?? Theme.accent
        return Button { choose(preset) } label: {
            HStack(spacing: 10) {
                Image(systemName: preset.symbol).font(.system(size: 12)).foregroundStyle(color)
                    .frame(width: 26, height: 26).background(color.opacity(0.16), in: Circle())
                Text(preset.name).fontWeight(.medium).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9).frame(height: 44)
        }
        .buttonStyle(TileButtonStyle(selected: selected, tint: color))
        .help(preset.name + " · " + preset.style)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button("Rename…", systemImage: "pencil") { naming = PresetName(existing: preset, text: preset.name) }
            Button("Update with Current Style", systemImage: "arrow.triangle.2.circlepath") {
                studio.project.cover_preset = studio.presets.save(name: preset.name, from: studio.project, replacing: preset.id).name
            }
            .disabled(selected || !studio.project.hasStyle)
            if preset.isBuiltin {
                Button("Restore Original", systemImage: "arrow.uturn.backward") { studio.presets.remove(preset) }
                    .disabled(!studio.presets.isModified(preset))
            } else {
                Button("Delete", systemImage: "trash", role: .destructive) { studio.presets.remove(preset) }
            }
        }
    }

    private func choose(_ preset: CoverPreset) {
        studio.project.style = preset.style
        studio.project.voice = preset.voice
        studio.project.vocal_prompt = preset.vocal
        studio.project.cover_preset = preset.name
    }

    // MARK: Style

    private var style: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Style") {
                // Edits made after picking a preset can be kept as a new one.
                if studio.selectedPreset == nil, studio.project.hasStyle {
                    Button("Save as Preset…", systemImage: "plus") { naming = PresetName() }
                }
            }
            TextField("Genre, instruments, mood, production…", text: $studio.project.style, axis: .vertical)
                .lineLimit(3...6).textFieldStyle(.plain).lineSpacing(3)
                .card(padding: 14)
                .onChange(of: studio.project.style) { syncPresetName() }
        }
    }

    /// The cover remembers the preset it came from only while it still matches it.
    private func syncPresetName() {
        let name = studio.selectedPreset?.name ?? ""
        if studio.project.cover_preset != name { studio.project.cover_preset = name }
    }

    // MARK: Singer

    private var singer: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Singer")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 198), spacing: 10)], spacing: 10) {
                ForEach(Voice.all) { voice in
                    Button {
                        studio.project.voice = voice.id
                        studio.project.vocal_prompt = voice.prompt
                        syncPresetName()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: voice.symbol).font(.system(size: 13)).foregroundStyle(voice.color)
                                .frame(width: 28, height: 28).background(voice.color.opacity(0.16), in: Circle())
                            VStack(alignment: .leading, spacing: 1) {
                                Text(voice.name).fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.85)
                                Text(voice.character).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10).frame(height: 50)
                    }
                    .buttonStyle(TileButtonStyle(selected: studio.project.voice == voice.id, tint: voice.color))
                }
            }
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Vocal direction").font(.caption).foregroundStyle(.secondary)
                    TextField("How they should sing", text: $studio.project.vocal_prompt, axis: .vertical)
                        .lineLimit(2...4).textFieldStyle(.plain).lineSpacing(3)
                        .onChange(of: studio.project.vocal_prompt) { syncPresetName() }
                }
                .card(padding: 12)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Language").font(.caption).foregroundStyle(.secondary)
                    TextField("English", text: $studio.project.language).textFieldStyle(.plain)
                }
                .card(padding: 12)
                .frame(width: 150)
            }
            Text("The singer is a new voice shaped by this description, not a copy of anyone's.").font(.caption).foregroundStyle(.tertiary)
        }
    }

    // MARK: Fidelity

    private var fidelity: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Keep from the original")
            HStack(spacing: 10) {
                option("melody", symbol: "music.note", title: "Melody", detail: "New chords and accompaniment. The style has the most freedom.")
                option("full", symbol: "music.quarternote.3", title: "Melody and harmony", detail: "Follows the original chord progression as well.")
            }
        }
    }

    private func option(_ value: String, symbol: String, title: String, detail: String) -> some View {
        Button { studio.project.cot = value } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol).font(.title3).foregroundStyle(studio.project.cot == value ? Theme.accent : .secondary).frame(width: 26)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).fontWeight(.medium)
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .buttonStyle(TileButtonStyle(selected: studio.project.cot == value))
    }
}

private struct PresetNameSheet: View {
    var studio: Studio
    @State var naming: StyleStep.PresetName
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(naming.existing == nil ? "Save as Preset" : "Rename Preset").font(.title3.weight(.semibold))
            TextField("Preset name", text: $naming.text).textFieldStyle(.roundedBorder).onSubmit(commit)
            if naming.existing == nil {
                Text("Keeps this style, singer and vocal direction together.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: commit).buttonStyle(.primary).disabled(naming.text.trimmed.isEmpty).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 380)
        .background(Theme.background)
        .preferredColorScheme(.dark)
    }

    private func commit() {
        guard !naming.text.trimmed.isEmpty else { return }
        if let existing = naming.existing {
            studio.presets.rename(existing, to: naming.text)
            if studio.project.cover_preset == existing.name { studio.project.cover_preset = naming.text.trimmed }
        } else {
            studio.project.cover_preset = studio.presets.save(name: naming.text, from: studio.project).name
        }
        dismiss()
    }
}
