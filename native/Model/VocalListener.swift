import AVFoundation
import Foundation
#if canImport(Speech)
import Speech
#endif

/// Hears the words in a take's separated vocals, with when each was sung, using
/// the speech recogniser built into macOS. Nothing leaves the Mac.
enum VocalListener {
    static var isAvailable: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    /// The words heard, or none where the system cannot listen in the song's language.
    static func words(in vocals: URL, language: String) async throws -> [LyricTiming.Heard] {
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            guard let locale = await locale(for: language) else { return [] }
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
            // The language's speech model is downloaded once, if it is not on the Mac yet.
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let file = try AVAudioFile(forReading: vocals)
            async let heard: [LyricTiming.Heard] = {
                var words: [LyricTiming.Heard] = []
                for try await result in transcriber.results {
                    for run in result.text.runs {
                        guard let range = run.audioTimeRange else { continue }
                        let text = String(result.text[run.range].characters)
                        for word in text.split(whereSeparator: \.isWhitespace) {
                            words.append(LyricTiming.Heard(word: String(word), start: range.start.seconds))
                        }
                    }
                }
                return words
            }()
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAnalysis(before: .zero)
            }
            return try await heard
        }
        #endif
        return []
    }

    #if canImport(Speech)
    @available(macOS 26.0, *)
    private static func locale(for language: String) async -> Locale? {
        let english = Locale(identifier: "en")
        let code = Locale.LanguageCode.isoLanguageCodes.first { english.localizedString(forLanguageCode: $0.identifier) == language }?.identifier
            ?? (language.isEmpty ? "en" : nil)
        guard let code else { return nil }
        return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: code))
    }
    #endif
}
