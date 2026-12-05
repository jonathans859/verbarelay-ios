import Foundation
import Observation
import VerbaRelayKit

/// One recording on its way through the server: upload, queue, the computers working on
/// it, live text, and finally the transcript. Used by the app and by the share extension.
@MainActor
@Observable
final class Transcription: Identifiable, Hashable {
    enum Phase: Equatable {
        case preparing
        case uploading
        case queued
        case transcribing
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
    private(set) var transcript: Transcript?
    private(set) var paragraphs: [String] = []
    /// Set when the transcript is complete and VoiceOver should move to it.
    private(set) var focusRequest: UUID?

    let client: VerbaRelayClient
    let options: TranscriptionOptions
    private var task: Task<Void, Never>?

    init(client: VerbaRelayClient, options: TranscriptionOptions) {
        self.client = client
        self.options = options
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
        case .done:
            guard let transcript else { return "Done." }
            return "Done. \(transcript.words) words from \(Durations.spoken(ms: transcript.durationMs))."
        case .failed(let message):
            return message
        }
    }

    private var lengthSuffix: String {
        durationMs.map { ", \(Durations.spoken(ms: $0)) of audio" } ?? ""
    }

    /// Language, model and length of the finished transcript.
    var details: String? {
        guard let transcript else { return nil }
        var items = [Languages.name(transcript.language)]
        if options.translate { items.append("translated into English") }
        if let model = transcript.model, !model.isEmpty { items.append(model) }
        if transcript.parts > 1 { items.append("\(transcript.parts) parts") }
        return items.joined(separator: ", ")
    }

    /// Reads the file with `load`, then uploads and follows the job.
    func run(_ load: @escaping @MainActor () async throws -> AudioUpload) {
        Announcer.say("Uploading.", queued: false)
        task = Task { [weak self] in
            let upload: AudioUpload
            do {
                upload = try await load()
            } catch {
                self?.fail(Self.message(error))
                return
            }
            defer { AudioFiles.remove(upload) }
            guard let self else { return }
            if Task.isCancelled {
                self.fail("Stopped.")
                return
            }
            self.filename = upload.filename
            self.phase = .uploading
            do {
                let events = self.client.transcribe(
                    upload, options: self.options, workDirectory: AudioFiles.workDirectory)
                for try await event in events {
                    self.handle(event)
                }
                if self.phase != .done {
                    self.fail(Task.isCancelled ? "Stopped." : "The transcription ended early.")
                }
            } catch is CancellationError {
                self.fail("Stopped.")
            } catch {
                self.fail(Self.message(error))
            }
        }
    }

    func stop() {
        task?.cancel()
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
        case .done(let transcript):
            self.transcript = transcript
            paragraphs = Paragraphs.group(transcript.segments)
            if paragraphs.isEmpty, !transcript.cleanText.isEmpty { paragraphs = [transcript.cleanText] }
            notices = transcript.notices
            phase = .done
            if paragraphs.isEmpty {
                Announcer.say("Done. No speech was found in the recording.")
            } else {
                // Moving VoiceOver to the text says enough; an announcement would be cut off.
                focusRequest = UUID()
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
