import Foundation
import UserNotifications
import VerbaRelayKit

/// Finishes a kept job whose result arrived with no transcription screen waiting for it:
/// the share sheet was closed, or iOS woke the app in the background. Saves the transcript,
/// says so in a notification, and leaves the clean-up and summary for when it is opened
/// (Apple Intelligence is not something to start in a few seconds of background time).
@MainActor
enum BackgroundFinisher {
    static func finish(_ id: UUID, _ outcome: KeptOutcome) {
        guard let job = KeptJobStore.load(id), job.state == .running else { return }
        switch outcome {
        case .done(let transcript):
            finish(job, transcript)
        case .failed(let error):
            if job.deviceFallback, Transcription.deviceCanTry(error) {
                KeptJobStore.update(id) { $0.state = .needsDevice(error.message) }
                JobNotifications.post(
                    title: "Transcription failed on the server",
                    body: "\(job.filename): \(error.message) Open VerbaRelay to transcribe it on this iPhone.",
                    jobID: id)
            } else {
                KeptJobStore.remove(id)
                JobNotifications.post(
                    title: "Transcription failed", body: "\(job.filename): \(error.message)", jobID: id)
            }
        }
    }

    private static func finish(_ job: KeptJob, _ transcript: Transcript) {
        // The record takes the job's id, so the notification leads to it.
        var record = TranscriptRecord(
            id: job.id, title: job.filename, audioFilename: nil, durationMs: transcript.durationMs,
            language: transcript.language, model: transcript.model, source: .server, translated: false,
            words: TimedWord.words(from: transcript.segments), notices: transcript.notices)
        record.cleanUpPending = (job.polish || job.summarize) && !record.words.isEmpty ? true : nil
        var saved = false
        if job.keepHistory {
            let audio = AudioFiles.playable(job.audioURL)
            record.audioFilename = audio.lastPathComponent
            saved = HistoryStore.add(record, audio: audio)
        }
        if saved {
            KeptJobStore.remove(job.id)
        } else {
            record.audioFilename = nil
            KeptJobStore.update(job.id) { $0.state = .finished(record) }
        }
        JobNotifications.post(title: "Transcript ready", body: JobNotifications.readyBody(record), jobID: job.id)
    }
}

/// Notifications about transcriptions, from the app or the share extension.
enum JobNotifications {
    /// The job's id, in `userInfo`, so a tap can open its transcript.
    static let jobKey = "job"

    static func post(title: String, body: String, jobID: UUID) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = [jobKey: jobID.uuidString]
        let request = UNNotificationRequest(identifier: jobID.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    static func readyBody(_ record: TranscriptRecord) -> String {
        record.words.isEmpty
            ? "No speech was found in \(record.title)."
            : "\(record.title): \(record.wordCount) words from \(Durations.spoken(ms: record.durationMs))."
    }

    static func withdraw(_ jobID: UUID) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [jobID.uuidString])
    }

    /// Whether a notification can be shown; nil while the user hasn't been asked.
    static func allowed() async -> Bool? {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: nil
        case .denied: false
        default: true
        }
    }
}
