import SwiftUI

extension Paths {
    var artPython: URL { root.appendingPathComponent(".runtime/art-venv/bin/python") }
    var hasArtModel: Bool {
        FileManager.default.isExecutableFile(atPath: artPython.path) &&
        FileManager.default.fileExists(atPath: models.appendingPathComponent("tiny-sd/.installed").path)
    }

    func makeSleeve(prompt: String) throws -> Data {
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        var env = environment
        func run(_ executable: String, _ args: [String]) throws {
            let child = try ChildProcess.spawn(executable, args, environment: env, directory: code)
            var last = ""
            child.readLines { if !$0.trimmed.isEmpty { last = String($0.suffix(300)) } }
            guard child.wait() == 0 else { throw ServiceError(last.isEmpty ? "Could not create local artwork." : last) }
        }
        if !hasArtModel {
            env["HF_HUB_OFFLINE"] = "0"
            env["PATH"] = NSHomeDirectory() + "/.local/bin:" + (env["PATH"] ?? "")
            if let helpers { env["MOONSHIFT_UV"] = helpers.appendingPathComponent("uv").path }
            try run("/bin/zsh", [code.appendingPathComponent("scripts/setup-art.sh").path])
        }
        env["HF_HUB_OFFLINE"] = "1"
        let output = temporary.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: output) }
        try run(artPython.path, [code.appendingPathComponent("studio/art.py").path, prompt, output.path])
        return try Data(contentsOf: output)
    }
}

struct LocalArtwork: View {
    let studio: Studio
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var image: Data?
    @State private var working = false
    @State private var problem = ""
    @State private var ready = false
    @State private var projectID = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Cover Art").font(.title2.bold())
            ZStack {
                if let image, let art = NSImage(data: image) {
                    Image(nsImage: art).resizable().frame(width: 300, height: 300).clipShape(RoundedRectangle(cornerRadius: 14))
                } else {
                    ArtworkView(url: studio.artworkURL(of: studio.project), size: 300, identity: studio.project.id)
                }
                if working {
                    ProgressView(ready ? "Drawing on this Mac…" : "Installing Tiny-SD…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }.frame(maxWidth: .infinity)
            TextField("Describe the cover", text: $prompt, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder).disabled(working)
            HStack {
                Link("Tiny-SD", destination: URL(string: "https://huggingface.co/segmind/tiny-sd")!)
                Text(ready ? "512 × 512 · Runs locally" : "1.06 GB of weights plus runtime · Runs locally")
            }.font(.callout).foregroundStyle(.secondary)
            if !problem.isEmpty { Text(problem).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Spacer()
                Button(!ready ? "Install & Generate" : image == nil ? "Generate" : "Try Again") {
                    let paths = studio.service.paths, description = prompt.trimmed
                    working = true
                    problem = ""
                    Task {
                        defer { working = false; ready = paths.hasArtModel }
                        do { image = try await Task.detached { try paths.makeSleeve(prompt: description) }.value }
                        catch { problem = error.localizedDescription }
                    }
                }.disabled(working || prompt.trimmed.isEmpty || studio.locked)
                Button("Use Cover") {
                    guard let image, studio.project.id == projectID else { return }
                    Task { await studio.applyArtwork(image); dismiss() }
                }.buttonStyle(.primary).disabled(working || image == nil || studio.project.id != projectID)
            }
        }.frame(width: 440).padding(24).interactiveDismissDisabled(working)
        .onAppear {
            projectID = studio.project.id
            ready = studio.service.paths.hasArtModel
            let ideas = studio.artworkIdeas
            prompt = "\(ideas.title), \(ideas.style), vinyl album cover illustration, atmospheric lighting, bold graphic composition"
        }
    }
}
