import Foundation
import Observation
import UIKit
import VerbaRelayKit

/// State shared by the screens: the transcription or batch on screen.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    /// The transcription on screen; setting it opens the transcription screen.
    var transcription: Transcription? {
        didSet { oldValue?.stop() }
    }
    /// Keeps the transcription on screen going when the user leaves the app.
    private(set) var background: BackgroundJob?
    /// Whether a notification can say the transcript is ready; nil while the user hasn't
    /// decided.
    private(set) var notificationsAllowed: Bool?

    /// Several recordings on screen; setting it opens their screen.
    var batch: TranscriptionBatch? {
        didSet { oldValue?.stop() }
    }

    struct NotConfigured: Error {}

    private init() {
        // At launch, before any notification response or background transfer event.
        Notifier.shared.install()
        BackgroundTransfers.shared.connect()
    }

    /// Starts transcribing picked files and shows the progress: one file on its own
    /// screen, several one after another on one screen.
    func transcribe(picked urls: [URL]) throws {
        let settings = SettingsStore.load()
        guard settings.canTranscribe else { throw NotConfigured() }
        let pending = AudioFiles.pending(fromPicked: urls)
        if pending.count == 1 {
            let transcription = Transcription(settings: settings)
            transcription.run(pending[0].load)
            show(transcription)
        } else if pending.count > 1 {
            let batch = TranscriptionBatch(settings: settings, pending: pending)
            batch.start()
            self.batch = batch
        }
        Task { notificationsAllowed = await Notifier.shared.askIfNeeded() }
    }

    private func show(_ transcription: Transcription) {
        transcription.isInBackground = { UIApplication.shared.applicationState == .background }
        self.transcription = transcription
        // Straight after the user's action: iOS only starts the background task for that.
        background = transcription.isBusy ? BackgroundJob(transcription: transcription) : nil
    }

    /// Whether the user may leave the app or lock the phone while `transcription` runs.
    func canLeave(_ transcription: Transcription) -> Bool {
        transcription.handedOff
            || (background?.transcription === transcription && background?.state == .running)
    }

    /// Keeps the screen on while a job runs: work on the phone may still stop when it locks.
    func busyChanged(_ busy: Bool) {
        UIApplication.shared.isIdleTimerDisabled = busy
    }

    /// Asks for notifications the first time the app is opened: the share sheet relies on
    /// them and can't ask itself.
    func askForNotifications() async {
        notificationsAllowed = await Notifier.shared.askIfNeeded()
    }

    func becameActive() {
        if let transcription {
            // The result is on screen now; the notification about it has nothing more to say.
            if !transcription.isBusy { JobNotifications.withdraw(transcription.jobID) }
            transcription.cleanUpIfPending()
        }
        Task { notificationsAllowed = await JobNotifications.allowed() }
        checkKeptJobs()
    }

    // MARK: Jobs that ended while nobody was looking

    /// A tap on a notification: shows that job's transcript, or transcribes its recording
    /// on the phone when the server failed. A job running on screen is never replaced.
    func open(_ id: UUID) {
        JobNotifications.withdraw(id)
        guard transcription?.jobID != id, transcription?.isBusy != true, batch?.isBusy != true else { return }
        if let record = HistoryStore.record(id) {
            showFinished(record, audioURL: HistoryStore.audioURL(record))
        } else if let job = KeptJobStore.load(id) {
            resume(job)
        }
    }

    /// Picks up what background transfers left behind: results to show, recordings for the
    /// phone to transcribe, and jobs whose wake-up never came (the app was force-quit).
    private func checkKeptJobs() {
        KeptJobStore.removeLeftovers()
        let jobs = KeptJobStore.all().filter { !JobWaiters.isFollowed($0.id) }
        for job in jobs where job.state == .running && job.createdAt.timeIntervalSinceNow < -60 {
            Task { await refresh(job) }
        }
        // Opening the app after "open VerbaRelay to transcribe it on this iPhone" starts it.
        if transcription?.isBusy != true, batch?.isBusy != true,
           let job = jobs.first(where: { if case .running = $0.state { false } else { true } }) {
            resume(job)
        }
    }

    private func resume(_ job: KeptJob) {
        switch job.state {
        case .running:
            break
        case .finished(let record):
            // History is off: shown once from a temporary copy, then forgotten.
            let folder = AudioFiles.workDirectory.appendingPathComponent(job.id.uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let audio = AudioFiles.playable(job.audioURL)
            let copy = folder.appendingPathComponent(audio.lastPathComponent)
            let moved = (try? FileManager.default.moveItem(at: audio, to: copy)) != nil
            KeptJobStore.remove(job.id)
            showFinished(record, audioURL: moved ? copy : nil)
        case .needsDevice:
            transcribeOnDevice(job)
        }
    }

    private func showFinished(_ record: TranscriptRecord, audioURL: URL?) {
        let transcription = Transcription(settings: SettingsStore.load(), finished: record, audioURL: audioURL)
        show(transcription)
        transcription.cleanUpIfPending()
    }

    /// The server failed while the app was closed: transcribe the kept recording here.
    private func transcribeOnDevice(_ job: KeptJob) {
        var settings = SettingsStore.load()
        guard settings.deviceFallback else { return }
        // Without a token there is no server to try again: straight to the phone.
        settings.token = ""
        KeptJobStore.forget(job.id)
        let transcription = Transcription(settings: settings, jobID: job.id)
        let upload = job.upload
        transcription.run { upload }
        show(transcription)
    }

    /// Asks the server once about a job whose result never woke the app.
    private func refresh(_ job: KeptJob) async {
        guard let config = SettingsStore.load().config else { return }
        let client = VerbaRelayClient(config: config, transport: URLSessionTransport())
        guard let state = try? await client.jobState(jobID: job.id) else { return }
        switch state {
        case .done(let transcript):
            BackgroundFinisher.finish(job.id, .done(transcript))
        case .failed(let error):
            BackgroundFinisher.finish(job.id, .failed(error))
        case .unknown:
            // A server without kept jobs never knows the id; give its upload time.
            if job.uploaded || job.createdAt.timeIntervalSinceNow < -6 * 3600 {
                BackgroundTransfers.shared.cancel(job.id)
                BackgroundFinisher.finish(job.id, .failed(VerbaRelayError(
                    "The server no longer has this recording.", code: "job_gone")))
            }
        case .queued, .running:
            break
        }
    }
}
