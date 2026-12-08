import AVFoundation
import CoreMedia
import Foundation
import Speech
import VerbaRelayKit

/// Transcribes on the phone with Apple's speech model (SpeechAnalyzer, iOS 26), for when
/// the VerbaRelay server can't be used.
enum LocalTranscriber {
    struct Result {
        var segments: [Segment]
        var language: String
        var durationMs: UInt64
    }

    /// - language: a code such as "de"; nil uses the phone's language (the on-device model
    ///   does not detect the language itself).
    /// - status: progress sentences, such as the model download.
    /// - duration: the recording's length, as soon as the file is open.
    /// - segment: each finished piece of text as it arrives.
    static func transcribe(
        _ url: URL, language: String?,
        status: @escaping @MainActor (String) -> Void,
        duration: @escaping @MainActor (UInt64) -> Void,
        segment: @escaping @MainActor (Segment) -> Void
    ) async throws -> Result {
        let wanted = language.map { Locale(identifier: $0) } ?? Locale.current
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else {
            let name = Locale.current.localizedString(forIdentifier: wanted.identifier) ?? wanted.identifier
            throw VerbaRelayError("This iPhone can't transcribe \(name) on its own.", code: "device_locale")
        }

        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw VerbaRelayError(
                "This iPhone can't read this audio format on its own; only the server can.", code: "device_format")
        }
        let sampleRate = file.processingFormat.sampleRate
        let durationMs = sampleRate > 0 ? UInt64(Double(file.length) / sampleRate * 1000) : 0
        await duration(durationMs)

        let transcriber = SpeechTranscriber(
            locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            await status("Downloading Apple's speech model for this language…")
            try await request.downloadAndInstall()
        }
        await status("Transcribing on this iPhone…")

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        // Collect results while the file is analysed, or they are missed.
        let collector = Task { () throws -> [Segment] in
            var segments: [Segment] = []
            for try await result in transcriber.results {
                let text = String(result.text.characters)
                let range = result.range
                let piece = Segment(
                    startMs: milliseconds(range.start), endMs: milliseconds(range.end), text: text)
                segments.append(piece)
                await segment(piece)
            }
            return segments
        }
        do {
            _ = try await analyzer.analyzeSequence(from: file)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            collector.cancel()
            throw VerbaRelayError("This iPhone could not transcribe the recording.", code: "device_failed")
        }
        let segments = try await collector.value
        return Result(
            segments: segments, language: locale.language.languageCode?.identifier ?? "", durationMs: durationMs)
    }

    static func milliseconds(_ time: CMTime) -> UInt64 {
        let seconds = time.seconds
        return seconds.isFinite && seconds > 0 ? UInt64(seconds * 1000) : 0
    }
}
