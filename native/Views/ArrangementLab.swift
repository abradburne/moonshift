import SwiftUI

/// A stable miniature sleeve, so projects remain distinguishable without imported artwork.
struct RecordSleeve: View {
    let key: String
    var palette: Int? = nil

    var body: some View {
        let seed = key.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        let variant = palette ?? Int(seed % 5)
        let inks: [[Color]] = [
            [Color(red: 0.19, green: 0.10, blue: 0.34), .pink, Theme.accent],
            [Color(red: 0.04, green: 0.13, blue: 0.26), .teal, .mint],
            [Color(red: 0.10, green: 0.08, blue: 0.26), .indigo, Theme.cool],
            [Color(red: 0.27, green: 0.09, blue: 0.16), .orange, .yellow],
            [Color(red: 0.12, green: 0.08, blue: 0.29), .purple, .pink]
        ]
        let ink = inks[variant % inks.count]
        Canvas { context, size in
            let w = size.width, h = size.height
            let phase = Double(seed % 360) * .pi / 180
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [ink[0], ink[1]]), startPoint: .zero, endPoint: CGPoint(x: w * 0.25, y: h)))
            let sun = min(w, h) * 0.47
            let center = w * (0.5 + 0.23 * sin(phase))
            let disk = Path(ellipseIn: CGRect(x: center - sun / 2, y: 0.17 * h, width: sun, height: sun))
            context.fill(disk, with: .linearGradient(Gradient(colors: [.white, ink[2]]), startPoint: .zero, endPoint: CGPoint(x: 0, y: 0.54 * h)))
            for i in 0..<8 {
                var ridge = Path()
                for j in 0...48 {
                    let x = Double(j) / 48
                    let swell = sin(x * 6 + phase + Double(i) * 0.26) * 0.11 + cos(x * 12 + phase) * 0.05
                    let point = CGPoint(x: w * x, y: h * (0.53 + Double(i) * 0.067 + swell))
                    if j == 0 { ridge.move(to: point) } else { ridge.addLine(to: point) }
                }
                var fill = ridge
                fill.addLine(to: CGPoint(x: w, y: h))
                fill.addLine(to: CGPoint(x: 0, y: h))
                fill.closeSubpath()
                context.fill(fill, with: .color(ink[0].opacity(0.42)))
                context.stroke(ridge, with: .color(ink[2].opacity(0.85 - Double(i) * 0.08)), lineWidth: max(0.55, h / 95))
            }
        }.accessibilityHidden(true)
    }
}

struct ArrangementLab: View {
    let studio: Studio
    @Environment(\.dismiss) private var dismiss
    @State private var direction = ""
    @State private var ideas: [ArrangementIdea] = [
        .init(id: 0, name: "After Hours", style: "Acoustic soul, felt piano, slow brushed drums and close harmonies, intimate room sound", voice: "echo"),
        .init(id: 1, name: "Night Drive", style: "Disco pop, syncopated electric bass, muted rhythm guitar, wide analog synths and a bright chorus", voice: "ember"),
        .init(id: 2, name: "Wide Horizon", style: "Cinematic folk, fingerpicked guitar, low cello swells, spacious toms, a soaring string finale", voice: "halo")
    ]
    @State private var previous: [ArrangementIdea]?
    @State private var generating: Task<Void, Never>?
    @State private var message = ""
    @State private var target: UUID
    @State private var original: Project

    init(studio: Studio) {
        self.studio = studio
        _target = State(initialValue: studio.lookupToken)
        _original = State(initialValue: studio.project)
    }

    private var changed: Bool { studio.lookupToken != target || original.content != studio.project.content }
    private var ready: Bool { !changed && !studio.locked && generating == nil }
    private var canPreview: Bool {
        ready && studio.canAudition && ideas.allSatisfy { !$0.style.trimmed.isEmpty && !$0.name.trimmed.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Three arrangements").font(.title2.bold())
                Spacer()
                if previous != nil {
                    Button("Undo Suggestions") {
                        if let previous { ideas = previous; self.previous = nil }
                    }.disabled(!ready)
                }
            }
            HStack {
                TextField("Optional direction, e.g. take the chorus from bedroom pop to a stadium", text: $direction)
                    .textFieldStyle(.roundedBorder).disabled(!ready)
                if generating != nil {
                    ProgressView().controlSize(.small)
                    Button("Stop") { generating?.cancel(); generating = nil }
                } else {
                    Button("Suggest for Song", systemImage: "sparkles", action: suggest)
                        .disabled(!ready || !LyricWriter.isAvailable)
                        .help("Use Apple Intelligence on this Mac to interpret your title and lyrics")
                }
            }
            HStack(spacing: 12) {
                ForEach($ideas) { $idea in
                    VStack(alignment: .leading, spacing: 10) {
                        RecordSleeve(key: idea.name, palette: idea.id)
                            .frame(height: 84).clipShape(RoundedRectangle(cornerRadius: 10))
                        TextField("Name", text: $idea.name).font(.headline).textFieldStyle(.plain)
                        TextEditor(text: $idea.style)
                            .scrollContentBackground(.hidden).font(.callout).lineSpacing(2)
                            .padding(6).background(Theme.background, in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityLabel("Arrangement description")
                        Picker("Singer", selection: $idea.voice) {
                            ForEach(Voice.all) { Text($0.name + " · " + $0.character).tag($0.id) }
                        }
                        Button { use(idea) } label: {
                            Text("Use This Style").frame(maxWidth: .infinity)
                        }
                        .disabled(idea.style.trimmed.isEmpty || idea.name.trimmed.isEmpty)
                    }
                    .card(padding: 12)
                }
            }.disabled(!ready)
            if !message.isEmpty { Text(message).foregroundStyle(Theme.warning).lineLimit(2).help(message) }
            HStack(spacing: 12) {
                Text(note).font(.callout).foregroundStyle(.secondary).lineLimit(3).help(note)
                Spacer(minLength: 4)
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Audition 3 Choruses") {
                    let styles = ideas.map(\.preset)
                    dismiss()
                    studio.navigate(to: .create)
                    Task { await studio.nightShift(styles, chorus: true) }
                }.buttonStyle(.primary).disabled(!canPreview)
            }
        }
        .padding(20).frame(width: 790, height: 528)
        .onDisappear { generating?.cancel() }
    }

    private var note: String {
        if changed { return "Project changed. Reopen the arrangements to use the latest version." }
        if !LyricWriter.isAvailable { return LyricWriter.unavailableReason + " You can edit the three styles manually." }
        if !studio.canAudition { return "Choose a style now. Finish song setup to audition all three." }
        return "Edit any card or ask Apple Intelligence for new ideas. Auditioning queues three takes and keeps your current style."
    }

    private func suggest() {
        message = ""
        generating = Task {
            defer { if !Task.isCancelled { generating = nil } }
            do {
                let suggestions = try await ArrangementIdea.suggest(for: original, direction: direction)
                guard !Task.isCancelled else { return }
                previous = ideas
                ideas = suggestions
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    private func use(_ idea: ArrangementIdea) {
        guard ready else { return }
        let preset = idea.preset
        var project = studio.project
        project.style = preset.style
        project.voice = preset.voice
        project.vocal_prompt = preset.vocal
        project.cover_preset = ""
        do {
            try project.validate()
            studio.project = project
            dismiss()
        } catch { message = error.localizedDescription }
    }
}
