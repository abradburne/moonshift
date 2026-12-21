import AppKit
import SwiftUI

/// A scratchpad shared by covers and originals. Only Apply writes to the project.
struct StyleBuilder: View {
    let studio: Studio
    @Environment(\.dismiss) private var dismiss
    @State private var original: String
    @State private var target: UUID
    @State private var blend: Bool
    @State private var page = Page.character
    @State private var draft = ""
    @State private var previous: String?
    @State private var copied = false

    init(studio: Studio) {
        self.studio = studio
        _original = State(initialValue: studio.project.style)
        _target = State(initialValue: studio.lookupToken)
        let preset = studio.selectedPreset != nil
        _blend = State(initialValue: preset && studio.project.hasStyle)
        _draft = State(initialValue: preset ? "" : studio.project.style)
    }

    private enum Page: String, CaseIterable {
        case character = "Style", rhythm = "Rhythm", sound = "Sound", arrangement = "Arrangement"
    }

    private var result: String {
        let base = original.trimmed
        let extra = draft.trimmed
        guard blend, !base.isEmpty else { return extra }
        guard !extra.isEmpty else { return base }
        let separator = base.last == "," ? " " : base.last == "." ? "\n" : ", "
        return base + separator + extra
    }

    private var changed: Bool {
        studio.project.style != original || studio.lookupToken != target
    }

    private var limitMessage: String? {
        guard result.unicodeScalars.count <= 6000 else { return "Shorten the style to 6,000 characters to save it." }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3").foregroundStyle(Theme.accent).font(.title2)
                Text("Style Builder").font(.title2.weight(.semibold))
                Spacer()
                Button("Surprise Me", systemImage: "shuffle", action: surprise)
                    .help("Try a fresh combination. Undo restores your draft.")
            }
            .padding(.horizontal, 20).padding(.vertical, 15)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 14) {
                    Picker("Musical choices", selection: $page) {
                        ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            controls
                        }
                        .padding(.bottom, 12)
                    }
                    .id(page)
                }
                .padding(.horizontal, 18).padding(.top, 16)
                .frame(width: 452)
                Divider()
                editor.padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Theme.surface)
            }
            Divider()
            HStack(spacing: 12) {
                Button("Reset") { replaceDraft("") }.disabled(draft.isEmpty)
                    .help("Clear the draft and keep the existing project unchanged")
                if let previous {
                    Button("Undo", systemImage: "arrow.uturn.backward") {
                        draft = previous
                        self.previous = nil
                    }
                    .help("Restore the draft from before Reset or Surprise Me")
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply Style", action: apply)
                    .keyboardShortcut(.defaultAction).buttonStyle(.primary)
                    .disabled(studio.locked || changed || limitMessage != nil || result.isEmpty || result == original.trimmed)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 770, height: 520)
        .onChange(of: result) { copied = false }
    }

    @ViewBuilder private var controls: some View {
        switch page {
        case .character:
            choices("Genre", ["Indie pop", "Neo soul", "Folk", "Shoegaze", "Synth-pop", "R&B", "Hip-hop", "Disco", "House",
                              "Alt rock", "Metal", "Country", "Jazz", "Afrobeats", "Orchestral"])
            choices("Era", ["1960s", "1970s", "1980s", "1990s", "2000s", "Modern"], single: true)
            choices("Mood", ["Intimate", "Hopeful", "Wistful", "Playful", "Defiant", "Euphoric", "Nocturnal", "Haunting", "Dreamy"])
        case .rhythm:
            tempo
            choices("Groove", ["Straight eighths", "Loose swing", "Half-time", "Four on the floor", "Shuffle", "Syncopated",
                               "Boom bap", "Breakbeat", "Waltz"], single: true)
            choices("Rhythm section", ["Brushed drums", "Drum machine", "Live kit", "Hand percussion", "Muted kick", "Gated snare",
                                         "Walking bass", "Slap bass", "Deep sub bass"])
        case .sound:
            choices("Instruments", ["Felt piano", "Electric piano", "Hammond organ", "Acoustic guitar", "Pedal steel", "Fuzz guitar",
                                    "Analog synths", "Arpeggiator", "Airy pads", "String quartet", "Brass stabs", "Solo cello",
                                    "Muted trumpet", "Bowed bass", "Vibraphone"])
            choices("Production", ["Live room", "Tape saturation", "Radio polish", "Lo-fi", "Wide stereo", "Dry mix"])
            choices("Texture", ["Vinyl crackle", "Tape flutter", "Plate reverb", "Glass harmonics", "Soft distortion", "Slapback echo"])
        case .arrangement:
            choices("Opening", ["Cold open", "Piano intro", "Drum pickup", "Ambient intro", "Bass riff intro", "Chorus first"], single: true)
            choices("Song structure", ["Sparse verses", "Pre-chorus lift", "Big chorus", "Call and response", "Guitar solo", "Drum break",
                                        "Stripped bridge", "Key change", "Double chorus"])
            choices("Dynamics", ["Gentle swells", "Slow crescendo", "Quiet to loud", "Sudden stops", "Layered build", "Steady energy"])
            choices("Ending", ["Hard stop", "Slow fade", "A cappella outro"], single: true)
        }
    }

    /// Manual edits and chip selections share one source of truth. Removing a chip
    /// only removes a complete comma-delimited phrase, never part of a custom sentence.
    private var phrases: [String] {
        draft.split(separator: ",").map { String($0).trimmed }.filter { !$0.isEmpty }
    }

    private func choices(_ title: String, _ options: [String], single: Bool = false) -> some View {
        let active = Set(phrases.map { $0.lowercased() })
        return VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(options, id: \.self) { phrase in
                    let selected = active.contains(phrase.lowercased())
                    Button {
                        let removing = single ? options : [phrase]
                        var next = phrases.filter { item in !removing.contains { $0.caseInsensitiveCompare(item) == .orderedSame } }
                        if !selected { next.append(phrase) }
                        draft = next.joined(separator: ", ")
                    } label: {
                        HStack(spacing: 4) {
                            if selected { Image(systemName: "checkmark").font(.caption.bold()) }
                            Text(phrase).font(.callout).lineLimit(1).minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(selected ? Theme.accent : Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 27)
                    }
                    .buttonStyle(TileButtonStyle(selected: selected))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func bpm(_ phrase: String) -> Int? {
        guard phrase.lowercased().hasSuffix(" bpm") else { return nil }
        return Int(phrase.dropLast(4))
    }

    private func setTempo(_ value: Int?) {
        var next = phrases.filter { bpm($0) == nil }
        if let value { next.append("\(value) BPM") }
        draft = next.joined(separator: ", ")
    }

    private var tempo: some View {
        let value = phrases.compactMap(bpm).first
        let beats = min(220, max(40, value ?? 110))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("Tempo", isOn: Binding(get: { value != nil }, set: { setTempo($0 ? beats : nil) }))
                    .font(.headline)
                Spacer()
                Text("\(value ?? beats) BPM").monospacedDigit().foregroundStyle(value == nil ? Color.secondary : Theme.accent)
                Stepper("Tempo in BPM", value: Binding(get: { beats }, set: { setTempo($0) }), in: 40...220).labelsHidden()
            }
            Slider(value: Binding(get: { Double(beats) }, set: { setTempo(Int($0)) }), in: 40...220, step: 1)
                .accessibilityLabel("Tempo in BPM")
            Text(studio.project.isOriginal ? "BPM suggests a pace to the model. The performance may vary."
                 : "BPM is a style cue. Adjust playback timing with the Tempo control in Create.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !original.trimmed.isEmpty {
                Picker("Use existing style", selection: $blend) {
                    Text("Blend").tag(true)
                    Text("Replace").tag(false)
                }
                .pickerStyle(.segmented).labelsHidden()
                .onChange(of: blend) { _, mixing in
                    if mixing {
                        let base = original.trimmed
                        if draft == original { draft = "" }
                        else if draft.hasPrefix(base + ", ") { draft = String(draft.dropFirst(base.count + 2)) }
                    } else if draft.isEmpty { draft = original }
                }
                if blend {
                    Text("Current style").font(.headline)
                    ScrollView {
                        Text(original.trimmed).font(.callout).foregroundStyle(.secondary)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 68)
                }
            }
            HStack {
                Text(blend ? "Add to style" : "Style description").font(.headline)
                Spacer()
                Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(result, forType: .string)
                }
                .controlSize(.small).disabled(result.isEmpty)
                .help("Copy the complete style description")
            }
            TextEditor(text: $draft)
                .font(.body).lineSpacing(3)
                .scrollContentBackground(.hidden)
                .accessibilityLabel("Style description")
                .overlay(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text("Pick sounds or type your own details here.")
                            .foregroundStyle(.tertiary).padding(.horizontal, 5).allowsHitTesting(false)
                    }
                }
                .padding(8)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 9))
            if let limitMessage {
                Text(limitMessage).font(.callout).foregroundStyle(Theme.warning)
            } else if changed || studio.locked {
                Text("The project changed or is busy. Copy your style before closing.")
                    .font(.callout).foregroundStyle(Theme.warning)
            } else {
                Text("\(result.count) characters · Singer unchanged").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func replaceDraft(_ text: String) {
        previous = draft
        draft = text
    }

    private func surprise() {
        let ideas = [
            "Neo soul, 1970s, Loose swing, Electric piano, Walking bass, Brass stabs, Live room, Pre-chorus lift",
            "Synth-pop, 1980s, Nocturnal, Four on the floor, Analog synths, Gated snare, Wide stereo, Double chorus",
            "Indie pop, Wistful, Felt piano, String quartet, Tape flutter, Sparse verses, Layered build, Hard stop",
            "Shoegaze, Dreamy, Half-time, Fuzz guitar, Airy pads, Plate reverb, Slow crescendo, Slow fade",
            "Country, Hopeful, Shuffle, Pedal steel, Brushed drums, Tape saturation, Stripped bridge, A cappella outro",
            "Hip-hop, 1990s, Boom bap, Muted trumpet, Deep sub bass, Vinyl crackle, Drum break, Cold open"
        ]
        if let next = ideas.filter({ $0 != draft }).randomElement() { replaceDraft(next) }
    }

    private func apply() {
        guard !changed, limitMessage == nil, !studio.locked, !result.isEmpty else { return }
        studio.project.style = result
        studio.project.cover_preset = studio.selectedPreset?.name ?? ""
        dismiss()
    }
}
