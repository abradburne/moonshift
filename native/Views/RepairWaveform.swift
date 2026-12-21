import SwiftUI

struct RepairWaveform: View {
    let track: AudioTrack
    let url: URL
    let player: Player
    @Binding var start: Double
    @Binding var end: Double
    @Binding var window: RepairViewport?
    @State private var drag: RepairDrag?
    @State private var detail: [Double] = []
    private var view: RepairViewport {
        window ?? RepairViewport(duration: track.duration, center: 0, span: track.duration)
    }

    private func zoom(_ span: Double) {
        window = view.zoom(span, start: start, end: end)
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button { zoom(view.span * 2) } label: { Image(systemName: "minus.magnifyingglass") }
                    .disabled(view.span >= track.duration).help("Zoom out")
                Button { zoom(view.span / 2) } label: { Image(systemName: "plus.magnifyingglass") }
                    .disabled(view.span <= 1).help("Zoom in on selection")
                Button("Fit Selection") { zoom((end - start) * 1.5) }
                Button("Full Song") { window = nil }.disabled(view.span >= track.duration)
                Spacer()
                Text(time(view.offset) + " – " + time(view.offset + view.span))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }.controlSize(.small)
            if view.span < track.duration { overview }
            waveform
        }
        .task(id: view) {
            detail = []
            guard view.span < track.duration else { return }
            let current = view, source = url
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) { try current.peaks(source) }
            let samples = await withTaskCancellationHandler {
                try? await worker.value
            } onCancel: { worker.cancel() }
            if !Task.isCancelled { detail = samples ?? [] }
        }
    }

    private func time(_ seconds: Double) -> String {
        let tenths = Int((seconds * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
    }

    private var overview: some View {
        GeometryReader { proxy in
            let scale = max(1, proxy.size.width) / track.duration
            ZStack(alignment: .leading) {
                WaveformView(samples: track.waveform, tint: .secondary).allowsHitTesting(false)
                Rectangle().fill(Theme.accent).frame(width: max(1, (end-start)*scale), height: 3).offset(x: start*scale)
                RoundedRectangle(cornerRadius: 3).fill(Theme.cool.opacity(0.22))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.cool))
                    .frame(width: max(2, view.span * scale)).offset(x: view.offset * scale)
            }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { value in
                window = RepairViewport(duration: track.duration, center: value.location.x / scale, span: view.span)
            })
        }.frame(height: 18).help("Click or drag to navigate the song")
    }

    private var samples: [Double] {
        if !detail.isEmpty { return detail }
        let count = track.waveform.count
        let first = Int(view.offset * Double(count) / track.duration)
        let last = min(count, Int(ceil((view.offset + view.span) * Double(count) / track.duration)))
        return Array(track.waveform[first..<last])
    }

    private var waveform: some View {
        GeometryReader { proxy in
            let scale = max(1, proxy.size.width - 24) / view.span
            let left = max(-12, (start - view.offset) * scale)
            let right = min(proxy.size.width - 12, (end - view.offset) * scale)
            ZStack(alignment: .leading) {
                WaveformView(samples: samples, tint: Theme.cool)
                    .padding(.horizontal, 12).padding(.vertical, 5).allowsHitTesting(false)
                if right > left {
                    Rectangle().fill(Theme.accent.opacity(0.23))
                    .overlay(Rectangle().strokeBorder(Theme.accent, lineWidth: 1))
                    .frame(width: max(1, right - left)).offset(x: 12 + left)
                }
                grip.offset(x: left)
                grip.offset(x: 12 + right)
                if player.selection != nil && player.source == track.audio {
                    Rectangle().fill(.primary).frame(width: 1.5).offset(x: 12 + (player.position - view.offset) * scale)
                }
            }
            .frame(width: proxy.size.width, alignment: .leading).clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { value in
                let current = drag ?? RepairDrag(start: start, end: end, duration: track.duration,
                    scale: scale, x: value.startLocation.x - 12 + view.offset * scale)
                drag = current
                (start, end) = current.bounds(translation: value.translation.width)
            }.onEnded { _ in drag = nil })
            .help("Drag a handle to trim, the selection to move, or elsewhere to draw a new range.")
        }.frame(height: 58)
    }

    private var grip: some View {
        RoundedRectangle(cornerRadius: 4).fill(Theme.accent).frame(width: 12)
            .overlay(Capsule().fill(Theme.onAccent.opacity(0.65)).frame(width: 2, height: 16))
    }
}
