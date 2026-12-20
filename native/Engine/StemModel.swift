import Foundation
import Metal

enum StemBackend: String, Codable {
    case cpu, mlx

    var label: String { self == .mlx ? "MLX · GPU" : "CPU" }
}

enum StemModel: String, Codable, CaseIterable {
    case demucs = "stems"
    case small = "deformer-s"
    case medium = "deformer-m"

    // M4 Max CPU peaks for one window were 1.59, 5.55 and 8.19 GiB.
    // Include room for overlap-add buffers on longer takes.
    var memoryCeiling: Double {
        switch self {
        case .demucs: return 7
        case .small: return 9
        case .medium: return 12
        }
    }

    var name: String {
        switch self {
        case .demucs: return "Demucs"
        case .small: return "DeFormer-S"
        case .medium: return "DeFormer-M"
        }
    }

    var parts: [String] {
        if self == .demucs { return ["vocals", "drums", "bass", "guitar", "piano", "other"] }
        return ["vocals", "drums", "bass", "ac_guitar", "e_guitar", "piano",
                "keys", "strings", "wind", "pitched_perc", "sitar", "sfx"]
    }

    static func label(_ part: String) -> String {
        switch part {
        case "ac_guitar": return "Acoustic Guitar"
        case "e_guitar": return "Electric Guitar"
        case "pitched_perc": return "Pitched Percussion"
        case "sfx": return "Effects"
        default: return part.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

extension Paths {
    var deformer: URL { root.appendingPathComponent(".deformer") }
    var deformerPython: URL { deformer.appendingPathComponent("venv/bin/python") }
    var deformerMLXInstalled: Bool {
        let site = deformer.appendingPathComponent("venv/lib/python3.12/site-packages")
        let files = ["deformer_mlx.dylib", "mlx/lib/libmlx.dylib", "mlx/lib/mlx.metallib"]
        return FileManager.default.fileExists(atPath: deformer.appendingPathComponent("ready-mlx-v1").path)
            && files.allSatisfy { FileManager.default.fileExists(atPath: site.appendingPathComponent($0).path) }
    }

    var metalAvailable: Bool { MTLCreateSystemDefaultDevice() != nil }
    func checkpoint(_ model: StemModel) -> URL {
        let file = model.rawValue.replacingOccurrences(of: "-", with: "_") + ".pt"
        return deformer.appendingPathComponent("weights/" + file)
    }

    func deformerInstalled(_ model: StemModel) -> Bool {
        let fm = FileManager.default
        return model != .demucs && fm.isExecutableFile(atPath: deformerPython.path)
            && fm.fileExists(atPath: deformer.appendingPathComponent("venv/lib/python3.12/site-packages/deformer/cli.py").path)
            && fm.fileExists(atPath: deformer.appendingPathComponent("ready-v1").path)
            && fm.fileExists(atPath: checkpoint(model).path)
            && fm.fileExists(atPath: checkpoint(model).appendingPathExtension("verified").path)
    }

    func deformerArguments(_ model: StemModel, backend: StemBackend, input: URL, output: URL) -> [String] {
        ["-I", "-u", "-m", "deformer.cli", "--device", backend.rawValue, "--ckpt", checkpoint(model).path,
         "--format", "flac", "-o", output.path, input.path]
    }
}
