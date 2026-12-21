import SwiftUI

/// Everything still to be made: the job running now, then the ones waiting, in the order they will run.
struct QueueView: View {
    var studio: Studio

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            let jobs = studio.queue
            HStack {
                StepHeading(title: "Queue")
                Spacer()
                Button { studio.navigate(to: studio.step) } label: {
                    Label("Back to Project", systemImage: "chevron.left")
                }
                .buttonStyle(.quiet)
                .help("Return to \(studio.name(of: studio.project))")
            }
            if jobs.isEmpty {
                ContentUnavailableView("Queue is empty", systemImage: "list.bullet",
                                       description: Text("When you create several takes, Moonshift works on one job at a time."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    ForEach(Array(jobs.enumerated()), id: \.element.id) { index, job in
                        QueueItem(studio: studio, job: job, position: index)
                    }
                }
            }
        }
    }
}

private struct QueueItem: View {
    var studio: Studio
    var job: Job
    /// 0 for the job running now.
    var position: Int

    private var running: Bool { job.status == "running" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(studio.title(of: job)).font(.headline).lineLimit(1)
                    Text(summary).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 12)
                if running, let started = job.started { ElapsedText(since: started).font(.callout).foregroundStyle(.secondary) }
                Button("Show Project") { Task { await studio.show(job) } }
                    .buttonStyle(.quiet).controlSize(.small)
                    .disabled(!studio.projects.contains { $0.id == job.request.project.id })
                Button("Cancel") { Task { await studio.cancel(job) } }
                    .buttonStyle(.quiet).controlSize(.small)
                    .help(running ? "Stop this job" : "Remove this job from the queue")
            }
            if running {
                VStack(alignment: .leading, spacing: 6) {
                    if let progress = job.progress {
                        ProgressView(value: min(1, max(0, progress))).tint(Theme.accent)
                    } else {
                        ProgressView().progressViewStyle(.linear).tint(Theme.accent)
                    }
                    Text(job.stage.isEmpty ? "Working" : job.stage).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Label(waiting, systemImage: "clock").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 16)
        .overlay {
            if running { RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.accent.opacity(0.35)) }
        }
    }

    /// What the job makes.
    private var summary: String {
        let cover = job.request.project
        let work: String
        if let edit = job.request.edit { return edit.title + " · " + (job.estimate?.engine_label ?? "Edit") }
        if job.isSeparation {
            work = "Separating the instrumental from the vocals"
        } else if job.isTranscription {
            work = studio.leadsToCover(job) ? "Listening to the song, then creating the cover" : "Listening to the song"
        } else if job.request.fullSong != nil {
            work = "Auditioning the chorus"
        } else if job.request.continuing {
            work = "Extending a take"
        } else if !job.request.resume_from.isEmpty {
            work = "Rendering a take again"
        } else {
            work = cover.takes == 1 ? "Creating a take" : "Creating \(cover.takes) takes"
        }
        let style = job.isTranscription ? nil : cover.cover_preset.isEmpty ? nil : cover.cover_preset
        let game = studio.relay(for: cover.id).map { "Telephone, round \($0.round) of \($0.rounds)" }
        let model = cover.quality == .flash ? "ACE Flash" : cover.isDraftRender ? "YuE2 Draft" : cover.quality == .rs ? "YuE2 RS" : "YuE2"
        let engine = job.isGeneration && job.request.comparison == nil ? model : nil
        return [game ?? work, engine, game == nil ? style : nil].compactMap { $0 }.joined(separator: " · ")
    }

    private var waiting: String {
        // A job can also be waiting for Moonwire, or for a cancelled engine to let go of its memory.
        if job.stage != "Queued", !job.stage.isEmpty { return job.stage }
        return position == 1 ? "Up next" : "Waiting · \(position.ordinal) in line"
    }
}

private extension Int {
    var ordinal: String {
        let suffix: String
        switch (self % 10, self % 100) {
        case (_, 11...13): suffix = "th"
        case (1, _): suffix = "st"
        case (2, _): suffix = "nd"
        case (3, _): suffix = "rd"
        default: suffix = "th"
        }
        return "\(self)\(suffix)"
    }
}
