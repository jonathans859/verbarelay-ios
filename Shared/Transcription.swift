import Foundation
import Observation
import VerbaRelayKit

/// One recording on its way to a transcript: on the server (upload, queue, the computers
/// working on it, live text) or, when the server can't be used, on the phone; then the
/// punctuation clean-up, the history and the summary. Used by the app and the share
/// extension.
@MainActor
@Observable
final class Transcription: Identifiable, Hashable {
    enum Phase: Equatable {
        /// In a batch, until the recordings before it are done.
        case waiting
        case preparing
        case uploading
        case queued
        case transcribing
        case onDevice(String)
        case polishing(Int, Int)
        case done
        case failed(String)
    }

    struct LiveSegment: Identifiable, Equatable {
        let id = UUID()
        var part: Int
        var segment: Segment
    }

    private(set) var phase = Phase.preparing
    private(set) var filename: String?
    private(set) var durationMs: UInt64?
    private(set) var parts = 1
    /// Which computer works on which part.
    private(set) var peers: [Int: String] = [:]
    /// Text as it arrives, in recording order.
    private(set) var live: [LiveSegment] = []
    private(set) var notices: [String] = []
    /// The finished transcript.
    private(set) var record: TranscriptRecord?
    private(set) var paragraphs: [TimedParagraph] = []
    /// Where the recording can be played from.
    private(set) var audioURL: URL?
    private(set) var summarizing = false
    /// Set when the transcript is complete and VoiceOver should move to it.
    private(set) var focusRequest: UUID?

    let settings: AppSettings
    private let client: VerbaRelayClient?
    private var task: Task<Void, Never>?
    private var summaryTask: Task<Void, Never>?

    /// `filename` is shown until the file is read; `waiting` holds it in a batch until
    /// its turn.
    init(settings: AppSettings, filename: String? = nil, waiting: Bool = false) {
        self.settings = settings
        client = settings.config.map { VerbaRelayClient(config: $0, transport: URLSessionTransport()) }
        self.filename = filename
        if waiting { phase = .waiting }
    }

    nonisolated static func == (lhs: Transcription, rhs: Transcription) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    var isBusy: Bool {
        switch phase {
        case .done, .failed: false
        default: true
        }
    }

    /// One sentence for the status row; it is also what VoiceOver reads there.
    var statusText: String {
        switch phase {
        case .waiting:
            return "Waiting for the recordings before it."
        case .preparing:
            return "Reading the file…"
        case .uploading:
            return "Uploading \(filename ?? "the recording")…"
        case .queued:
            return "Waiting for a free computer" + lengthSuffix + "…"
        case .transcribing:
            let names = Array(Set(peers.values)).sorted()
            let on = names.isEmpty ? "" : " on " + names.joined(separator: ", ")
            let partsText = parts > 1 ? " in \(parts) parts" : ""
            // Split parts report their own times, so progress is only clear for one part.
            let progress = live.isEmpty || parts > 1
                ? "" : ", \(Durations.spoken(ms: live.map(\.segment.endMs).max() ?? 0)) so far"
            return "Transcribing\(on)\(partsText)\(progress)…"
        case .onDevice(let text):
            guard !live.isEmpty, text.hasPrefix("Transcribing") else { return text }
            let done = Durations.spoken(ms: live.map(\.segment.endMs).max() ?? 0)
            return "Transcribing on this iPhone, \(done) so far…"
        case .polishing(let index, let count):
            return count > 1 ? "Fixing punctuation, part \(index) of \(count)…" : "Fixing punctuation…"
        case .done:
            guard let record else { return "Done." }
            return "Done. \(record.wordCount) words from \(Durations.spoken(ms: record.durationMs))."
        case .failed(let message):
            return message
        }
    }

    private var lengthSuffix: String {
        durationMs.map { ", \(Durations.spoken(ms: $0)) of audio" } ?? ""
    }

    /// Reads the file with `load`, then transcribes it. `intro` is said first, e.g. which
    /// recording of a batch this is.
    func run(_ load: @escaping @MainActor () async throws -> AudioUpload, intro: String? = nil) {
        phase = .preparing
        let start = client == nil ? "Transcribing on this iPhone." : "Uploading."
        Announcer.say(intro.map { "\($0) \(start)" } ?? start, queued: false)
        task = Task { [weak self] in
            let upload: AudioUpload
            do {
                upload = try await load()
            } catch {
                self?.fail(Self.message(error))
                return
            }
            guard let self else {
                AudioFiles.remove(upload)
                return
            }
            do {
                try Task.checkCancellation()
                self.filename = upload.filename
                var record = try await self.transcribe(upload)
                if self.settings.polish, TextPolisher.isAvailable, !record.words.isEmpty {
                    record = try await self.polish(record)
                }
                try Task.checkCancellation()
                self.finish(record, upload: upload)
            } catch is CancellationError {
                AudioFiles.remove(upload)
                self.fail("Stopped.")
            } catch {
                AudioFiles.remove(upload)
                self.fail(Self.message(error))
            }
        }
    }

    func stop() {
        task?.cancel()
        summaryTask?.cancel()
    }

    /// Returns once the transcript is done or failed; the summary may still be coming.
    func waitForTranscript() async {
        await task?.value
    }

    /// Returns once the summary is written, or there won't be one.
    func waitForSummary() async {
        await summaryTask?.value
    }

    /// A batch was stopped before this recording's turn.
    func skip() {
        guard phase == .waiting else { return }
        phase = .failed("Not transcribed: stopped before its turn.")
    }

    // MARK: Transcribing

    private func transcribe(_ upload: AudioUpload) async throws -> TranscriptRecord {
        if let client {
            do {
                return try await transcribeOnServer(client, upload)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as VerbaRelayError where settings.deviceFallback && Self.deviceCanTry(error) {
                notices.append("\(error.message) This iPhone transcribed the recording instead.")
                Announcer.say("\(error.message) Transcribing on this iPhone.")
                live = []
                peers = [:]
                return try await transcribeOnDevice(upload)
            }
        }
        guard settings.deviceFallback else {
            throw VerbaRelayError("Enter your server address and API token first.", code: "not_configured")
        }
        return try await transcribeOnDevice(upload)
    }

    /// Server failures the phone may do better at. A file that can't be read at all is
    /// unreadable on the phone too.
    nonisolated static func deviceCanTry(_ error: VerbaRelayError) -> Bool {
        !["empty", "file", "no_audio"].contains(error.code)
    }

    private func transcribeOnServer(_ client: VerbaRelayClient, _ upload: AudioUpload) async throws -> TranscriptRecord {
        phase = .uploading
        var transcript: Transcript?
        let events = client.transcribe(upload, options: settings.options, workDirectory: AudioFiles.workDirectory)
        for try await event in events {
            if case .done(let result) = event {
                transcript = result
            } else {
                handle(event)
            }
        }
        guard let transcript else {
            if Task.isCancelled { throw CancellationError() }
            throw VerbaRelayError("The transcription ended early.", code: "incomplete")
        }
        return TranscriptRecord(
            title: upload.filename, audioFilename: nil, durationMs: transcript.durationMs,
            language: transcript.language, model: transcript.model, source: .server,
            translated: false, words: TimedWord.words(from: transcript.segments),
            notices: notices + transcript.notices.filter { !notices.contains($0) })
    }

    private func transcribeOnDevice(_ upload: AudioUpload) async throws -> TranscriptRecord {
        phase = .onDevice("Transcribing on this iPhone…")
        let result = try await LocalTranscriber.transcribe(
            AudioFiles.playable(upload.fileURL), language: settings.options.language,
            status: { [weak self] text in self?.phase = .onDevice(text) },
            segment: { [weak self] segment in self?.live.append(LiveSegment(part: 0, segment: segment)) })
        try Task.checkCancellation()
        durationMs = result.durationMs
        return TranscriptRecord(
            title: upload.filename, audioFilename: nil, durationMs: result.durationMs,
            language: result.language, model: nil, source: .device, translated: false,
            words: TimedWord.words(from: result.segments), notices: notices)
    }

    private func handle(_ event: TranscriptionEvent) {
        switch event {
        case .queued(let durationMs, let parts, _):
            self.durationMs = durationMs
            self.parts = max(parts, 1)
            phase = .queued
            let split = parts > 1 ? ", split into \(parts) parts" : ""
            Announcer.say("Uploaded. \(Durations.spoken(ms: durationMs)) of audio\(split).")
        case .notice(let message):
            notices.append(message)
        case .assigned(let part, let peer):
            let first = peers.isEmpty
            peers[part] = peer
            phase = .transcribing
            if first { Announcer.say("Transcribing on \(peer).") }
        case .segment(let part, let segment):
            phase = .transcribing
            live.append(LiveSegment(part: part, segment: segment))
            live.sort { ($0.part, $0.segment.startMs) < ($1.part, $1.segment.startMs) }
        case .done:
            break
        }
    }

    // MARK: After transcribing

    private func polish(_ record: TranscriptRecord) async throws -> TranscriptRecord {
        let chunks = Polishing.chunks(record.words)
        Announcer.say("Fixing punctuation.")
        var words: [TimedWord] = []
        var changed = false
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            phase = .polishing(index + 1, chunks.count)
            if let cleaned = await TextPolisher.clean(chunk, language: record.language) {
                words += cleaned
                changed = true
            } else {
                words += chunk
            }
        }
        var result = record
        result.words = words
        result.polished = changed
        if changed { result.transcribedWords = record.words }
        return result
    }

    private func finish(_ record: TranscriptRecord, upload: AudioUpload) {
        var record = record
        // A voice message is kept as CAF: the Ogg original can't be played on the iPhone.
        let audio = AudioFiles.playable(upload.fileURL)
        if settings.keepHistory {
            record.audioFilename = audio.lastPathComponent
            if HistoryStore.add(record, audio: audio) {
                AudioFiles.remove(upload)
                audioURL = HistoryStore.audioURL(record)
            } else {
                record.audioFilename = nil
                audioURL = audio
            }
        } else {
            // Kept in the temporary folder for this session only.
            audioURL = audio
        }
        self.record = record
        paragraphs = record.paragraphs
        phase = .done
        if paragraphs.isEmpty {
            Announcer.say("Done. No speech was found in the recording.")
            return
        }
        // Moving VoiceOver to the text says enough; an announcement would be cut off.
        focusRequest = UUID()
        if settings.summarize, TextPolisher.isAvailable {
            summarizing = true
            let words = record.words
            let language = record.language
            let keep = settings.keepHistory
            summaryTask = Task { [weak self] in
                let summary = await TextPolisher.summarize(words, language: language)
                guard let self else { return }
                self.summarizing = false
                guard let summary, !Task.isCancelled, self.record != nil else { return }
                self.record?.summary = summary
                if keep, let record = self.record { HistoryStore.update(record) }
            }
        }
    }

    private func fail(_ message: String) {
        phase = .failed(message)
        Announcer.say(message)
    }

    nonisolated static func message(_ error: Error) -> String {
        (error as? VerbaRelayError)?.message ?? "The transcription failed."
    }
}
