import Foundation
import Observation
import VerbaRelayKit

/// Several recordings shared or chosen together: transcribed one after another, each with
/// its own transcript. Each recording is saved to the history on its own, as if it had
/// been shared alone. Used by the app and the share extension.
@MainActor
@Observable
final class TranscriptionBatch: Identifiable, Hashable {
    let items: [Transcription]
    /// The recording being transcribed now.
    private(set) var current: Int?
    private(set) var isBusy = true
    private(set) var stopped = false

    private let loads: [@MainActor () async throws -> AudioUpload]
    private var task: Task<Void, Never>?

    init(settings: AppSettings, pending: [AudioFiles.Pending]) {
        items = pending.map { Transcription(settings: settings, filename: $0.name, waiting: true) }
        loads = pending.map(\.load)
    }

    nonisolated static func == (lhs: TranscriptionBatch, rhs: TranscriptionBatch) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    /// The heading of one recording: its number and file name.
    func title(_ index: Int) -> String {
        "\(index + 1). " + (items[index].filename ?? "Recording")
    }

    /// One sentence for the status row at the top.
    var statusText: String {
        let count = items.count
        if let current {
            return "Transcribing recording \(current + 1) of \(count)…"
        }
        let records = items.compactMap { $0.record }
        if stopped {
            return "Stopped. " + transcribed(records.count)
        }
        if isBusy {
            return "Starting…"
        }
        let length = Durations.spoken(ms: records.map(\.durationMs).reduce(0, +))
        return records.count == count
            ? "Done. \(count) recordings, \(length) together."
            : "Done. " + transcribed(records.count)
    }

    private func transcribed(_ done: Int) -> String {
        done == items.count
            ? "All \(done) recordings are transcribed."
            : "\(done) of \(items.count) recordings were transcribed."
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in await self?.run() }
    }

    func stop() {
        guard isBusy else { return }
        stopped = true
        task?.cancel()
        items.forEach { $0.stop() }
    }

    private func run() async {
        // What happened to the previous recording, said together with the start of the
        // next one: starting a recording interrupts VoiceOver.
        var outcome: String?
        for index in items.indices {
            if stopped { break }
            current = index
            let position = "Recording \(index + 1) of \(items.count)."
            items[index].run(loads[index], intro: [outcome, position].compactMap { $0 }.joined(separator: " "))
            await items[index].waitForTranscript()
            outcome = self.outcome(index)
        }
        current = nil
        if stopped {
            items.forEach { $0.skip() }
            isBusy = false
            return
        }

        Announcer.say([outcome, "All recordings are transcribed."].compactMap { $0 }.joined(separator: " "))
        isBusy = false
    }

    private func outcome(_ index: Int) -> String? {
        let item = items[index]
        switch item.phase {
        case .done:
            return item.paragraphs.isEmpty
                ? "No speech was found in recording \(index + 1)."
                : "Recording \(index + 1) is done."
        case .failed(let message):
            return "Recording \(index + 1): \(message)"
        default:
            return nil
        }
    }

    /// Everything as text for Copy and Share: each recording's heading and transcript.
    var text: String {
        var parts: [String] = []
        for (index, item) in items.enumerated() {
            guard item.record != nil else { continue }
            let transcript = item.paragraphs.map(\.text).joined(separator: "\n\n")
            parts.append(title(index) + "\n\n"
                + (transcript.isEmpty ? "No speech was found in the recording." : transcript))
        }
        return parts.joined(separator: "\n\n\n")
    }
}
