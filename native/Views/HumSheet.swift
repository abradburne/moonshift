import AVFoundation
import SwiftUI

struct HumSheet: View {
    let studio: Studio
    @Environment(\.dismiss) private var dismiss
    @State private var recorder: AVAudioRecorder?
    @State private var listening: AVAudioPlayer?
    @State private var recording = false
    @State private var working = false
    @State private var problem = ""
    @State private var url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "mic.circle.fill").font(.system(size: 48)).foregroundStyle(recording ? Theme.warning : Theme.accent)
            Text("Hum a Melody").font(.title2.bold())
            Text("Sing or hum a clear phrase, up to one minute. Moonshift will use this recording as a cover source and transcribe the notes locally.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if recording {
                    TimelineView(.periodic(from: .now, by: 0.25)) { context in
                        Text(clockText(recorder?.currentTime ?? 0)).monospacedDigit()
                            .onChange(of: context.date) { if recorder?.isRecording != true { recording = false } }
                    }
                    Button("Stop") { recorder?.stop(); recording = false }.buttonStyle(.primary)
                } else {
                    Button(recorder == nil ? "Record" : "Try Again") { Task { await record() } }
                    if recorder != nil {
                        Button("Play") { listening = try? AVAudioPlayer(contentsOf: url); listening?.play() }
                        Button("Use Melody") {
                            listening?.stop()
                            working = true
                            Task {
                                if await studio.importSong(url, hummed: true) {
                                    dismiss()
                                    await studio.listen()
                                }
                                working = false
                            }
                        }.buttonStyle(.primary)
                    }
                }
            }.disabled(working)
        }.padding(26).frame(width: 465)
        .interactiveDismissDisabled(working)
        .onDisappear { recorder?.stop(); listening?.stop(); try? FileManager.default.removeItem(at: url) }
    }

    private func record() async {
        working = true
        defer { working = false }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            problem = "Allow microphone access for Moonshift in System Settings → Privacy & Security."
            return
        }
        studio.player.pause()
        listening?.stop()
        do {
            let input = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
            guard input.record(forDuration: 60) else { throw ServiceError("No microphone input is available.") }
            recorder = input
            recording = true
            problem = ""
        } catch { problem = error.localizedDescription }
    }
}
