import Foundation

/// Model selection and conservative memory forecasts. Estimates are planning
/// aids; the live guard in the job runner enforces the limit.
struct Estimator {
    var installed: (String) -> Bool
    var coversInstalled: () -> Bool
    var allowShortAuditions: () -> Bool = { false }

    init(paths: Paths) {
        installed = { paths.installed($0) }
        coversInstalled = { paths.coversInstalled }
        allowShortAuditions = { UserDefaults.standard.bool(forKey: "PressureAwareAuditions") }
    }

    init(installed: @escaping (String) -> Bool, coversInstalled: @escaping () -> Bool) {
        self.installed = installed
        self.coversInstalled = coversInstalled
    }

    /// Automatic prefers 8-bit, and falls back to whichever model is installed.
    func engine(for project: Project) -> String {
        if let choice = project.engine, Quality(rawValue: choice) != nil { return choice }
        return installed("metal-q8") || !installed("metal-q4") ? "metal-q8" : "metal-q4"
    }

    func estimate(_ project: Project, kind: String = "generate", memory: MemoryState, advisory: Bool = false) -> RenderEstimate {
        let engine = engine(for: project)
        let flash = kind == "generate" && project.quality == .flash
        let budget = flash ? min(15000, project.max_tokens) : project.max_tokens
        // Text and score prefix, with an allowance for planning the score when there is none.
        let text = [project.lyrics, project.style, project.vocal_prompt, project.abc].joined(separator: " ")
        let planning = project.cot != "off" && project.abc.trimmed.isEmpty ? 4096 : 256
        let prefix = Int(Double(text.utf8.count) / 3) + planning
        let branches = project.cfg_scale == 1 ? 1.0 : 2.0
        // Without guidance the first cache is always a full 5120-token chunk, so a short song costs as much as one.
        let cached = branches == 1 ? max(budget, 5120) : budget
        // Layers (28, or 38 for RS) * 8 KV heads * 128 dimensions * K+V * fp16 bytes.
        let layers = (Quality(rawValue: engine) ?? .high).layers
        let cache = flash ? 0 : Double(prefix + cached) * Double(layers * 4096) * branches / Machine.gib
        let low: Double, high: Double, label: String
        if kind == "step-base" || kind == "step-xl" {
            (low, high, label) = kind == "step-xl" ? (12, 20, "ACE-Step XL Base · MLX") : (7, 13, "ACE-Step Base · MLX")
        } else if let model = StemModel(rawValue: kind) {
            low = model == .demucs ? 2 : (model == .small ? 5 : 8)
            high = model.memoryCeiling
            label = (model == .demucs ? "Six stems · " : "Twelve stems · ") + model.name
        } else if kind == "apollo" {
            (low, high, label) = (2, 7, "Apollo")
        } else if kind == "enhance" {
            (low, high, label) = (0.1, 0.5, "Enhance")
        } else if kind == "mix" || kind == "smooth" {
            (low, high, label) = (0.1, 0.5, kind == "smooth" ? "Smooth" : "Mix")
        } else if kind == "transcribe" {
            // CPU FP32 transcription measured 2.38 GB; retain room for longer songs.
            (low, high, label) = (3.0, 6.0, "Reference transcription · CPU")
        } else if kind == "separate" {
            // Hybrid Demucs in ten-second windows, with the whole take's stems held at once.
            (low, high, label) = (2.0, 4.0, "Separation · CPU")
        } else if flash {
            // Upstream reports ~17 GB including the MLX cache for audio. Staged mode
            // releases the language model before loading the DiT and decoder.
            (low, high, label) = (16, 18, "ACE Music V1 Flash · MLX")
        } else {
            // RS 4.6B: its 8-bit weights are about 1.1 GB larger than the 3B's.
            let base = engine == Quality.standard.rawValue ? 5.8 : engine == Quality.rs.rawValue ? 8.5 : 7.4
            let name = engine == Quality.standard.rawValue ? "Metal · 4-bit" : engine == Quality.rs.rawValue ? "Metal · RS 4.6B" : "Metal · 8-bit"
            (low, high, label) = (base + cache, base + cache + 2.5, name)
        }
        var reasons: [String] = []
        if StemModel(rawValue: kind) != nil || ["step-base", "step-xl", "apollo"].contains(kind), !installed(kind) {
            reasons.append("Install the selected editing model before starting.")
        }
        if kind == "transcribe" || kind == "separate", !coversInstalled() { reasons.append("The transcription models are not installed yet. Install them in Settings.") }
        if kind == "generate", !installed(engine) { reasons.append("This music model is not installed yet. Install it in Settings.") }
        if flash, let problem = project.flashTextProblem { reasons.append(problem) }
        if flash && high > memory.limit_gib {
            reasons.append("ACE Flash needs an 18 GB render budget. Choose YuE2 Standard on this Mac.")
        } else if high > memory.limit_gib {
            reasons.append(String(format: "Estimated peak %.1f GB exceeds the %.1f GB memory limit. Choose 4-bit or a shorter length.", high, memory.limit_gib))
        }
        // For calibrated jobs the upper estimate already includes headroom.
        // Use it as the live cap instead of also reserving another 6 GiB.
        let normal = memory.total_gib >= 32 && memory.pressure == 1
        let short = kind == "generate" && budget <= 750 && project.takes == 1
        let standard = kind == "generate" && engine == Quality.standard.rawValue
            && budget <= CoverLength.full.rawValue && branches == 1 && prefix <= 8192
        let strict = high + memory.reserve_gib
        var required = strict
        if normal {
            if standard || kind == "transcribe" || (kind != "stems" && StemModel(rawValue: kind) != nil) { required = high }
            if short && standard { required = 8 }
            if short && flash { required = 10 }
            if short && allowShortAuditions() { required = 6 }
        }
        let shortfall = memory.available_gib < required
        let critical = (memory.pressure ?? 0) >= 4
        let warnOnly = advisory && !MemoryGuard.strained(memory)
        let temporary = reasons.isEmpty && (critical || (shortfall && !warnOnly))
        if critical {
            reasons.append("macOS reports critical memory pressure. Wait for it to ease.")
        } else if shortfall && !warnOnly {
            reasons.append(String(format: "Waiting for available memory. %.1f GiB available, %.1f GiB needed. Moonshift rechecks automatically.", memory.available_gib, ceil(required * 10) / 10))
        }
        let words = project.lyrics.replacingPattern(#"\[[^\]]+\]"#, with: "").split(whereSeparator: { $0.isWhitespace }).count
        let seconds = Double(words) / 100 * 60 + 30
        let suggested = min(16000, max(1500, Int(seconds * 25 / 500 + 0.999) * 500))
        func rounded(_ value: Double, _ places: Double = 10) -> Double { (value * places).rounded() / places }
        var result = RenderEstimate(engine: engine, engine_label: label, memory: memory,
                                    peak_low_gib: rounded(low), peak_high_gib: rounded(high), cache_gib: rounded(cache, 100),
                                    prompt_tokens_estimate: prefix, audio_tokens: budget, duration_ceiling_seconds: Double(budget) / 25,
                                    suggested_tokens: suggested, allowed: reasons.isEmpty, reason: reasons.joined(separator: " "))
        if advisory { result.advisoryMemory = true }
        if temporary { result.waitingForMemory = true }
        if result.allowed && shortfall {
            result.memoryWarning = String(format: "%.1f GiB available · %.1f GiB recommended. Rendering may slow your Mac or stop if memory pressure rises.", memory.available_gib, ceil(required * 10) / 10)
        } else if result.allowed && memory.available_gib < strict {
            result.pressureAware = true
            result.selection_note = "Normal macOS memory pressure. Live memory checks are active."
        }
        if kind == "generate", (project.engine ?? "auto") == "auto", engine == "metal-q8", (!reasons.isEmpty || result.memoryWarning != nil), installed("metal-q4") {
            var smaller = project
            smaller.engine = "metal-q4"
            var fitted = estimate(smaller, kind: kind, memory: memory, advisory: advisory)
            if fitted.allowed {
                fitted.selection_note = "Automatic chose 4-bit to fit available memory. You can choose 8-bit explicitly for more weight precision."
                return fitted
            }
        }
        return result
    }
}
