import AVFoundation
import Foundation

@main
enum StemBenchmark {
    static func main() {
        setlinebuf(stdout)
        do { try benchmark() }
        catch {
            FileHandle.standardError.write(Data(("Benchmark failed. " + error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    static func benchmark() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let paths = Paths(root: root, code: root)
        var args = Array(CommandLine.arguments.dropFirst())
        let backend: StemBackend = args.first == "--cpu" ? .cpu : .mlx
        if args.first == "--cpu" || args.first == "--mlx" { args.removeFirst() }
        guard args.count <= 1 else { throw ServiceError("Use [--mlx|--cpu] [stereo-file].") }
        if backend == .mlx {
            guard paths.deformerMLXInstalled else { throw ServiceError("Install DeFormer MLX in Mix first.") }
            guard paths.metalAvailable else { throw ServiceError("No accessible Metal GPU. No MLX timings recorded.") }
        }
        let source = URL(fileURLWithPath: args.first ?? "build/Paper Satellites/yue.flac")
        let input = try AVAudioFile(forReading: source)
        guard input.processingFormat.sampleRate == 48000, input.processingFormat.channelCount == 2,
              input.length > 0 else { throw ServiceError("Use a stereo 48 kHz file.") }
        let destination = root.appendingPathComponent("build/StemBench/" + UUID().uuidString)
        let duration = Double(input.length) / 48000
        print("Audio \(duration)s · \(source.lastPathComponent) · \(destination.path)")
        for model in StemModel.allCases {
            guard paths.editInstalled(model.rawValue) else {
                throw ServiceError("Missing \(model.name) runtime or checkpoint.")
            }
            let out = destination.appendingPathComponent(model.rawValue)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let process = Process()
            process.currentDirectoryURL = root
            process.environment = paths.environment
            if model == .demucs {
                process.executableURL = paths.stemsPython
                process.arguments = [root.appendingPathComponent("studio/stems.py").path, source.path, out.path]
            } else {
                process.executableURL = paths.deformerPython
                process.arguments = paths.deformerArguments(model, backend: backend, input: source, output: out)
            }
            let cap = min(Machine.memory().limit_gib, model.memoryCeiling)
            let start = ProcessInfo.processInfo.systemUptime
            var peak = 0.0
            try process.run()
            while process.isRunning {
                let used = Machine.footprint(process.processIdentifier)
                if let used { peak = max(peak, Double(used) / Machine.gib) }
                let memory = Machine.memory()
                if process.isRunning && !Machine.isZombie(process.processIdentifier)
                    && (used == nil || peak > cap || (memory.pressure ?? 0) >= 2 || MemoryGuard.strained(memory)) {
                    process.terminate()
                    process.waitUntilExit()
                    throw ServiceError("Stopped \(model.name) due to pressure, memory limit or missing telemetry. Peak \(peak) GiB.")
                }
                Thread.sleep(forTimeInterval: 0.2)
            }
            process.waitUntilExit()
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            guard process.terminationStatus == 0 else { throw ServiceError("\(model.name) failed.") }
            let folder = model == .demucs ? out : out.appendingPathComponent(source.deletingPathExtension().lastPathComponent)
            for part in model.parts {
                let file = try AVAudioFile(forReading: folder.appendingPathComponent(part + ".flac"))
                guard file.length == input.length, file.processingFormat.sampleRate == 48000,
                      file.processingFormat.channelCount == 2 else { throw ServiceError("Misaligned \(part)") }
            }
            let processor: StemBackend = model == .demucs ? .cpu : backend
            print(String(format: "%@ (%@) · %d stems · %.2f s · %.2fx real time · %.2f GiB peak",
                         model.name, processor.label, model.parts.count, elapsed, duration / elapsed, peak))
        }
    }
}
