import BackgroundTasks
import Foundation
import Observation
import VerbaRelayKit

/// Keeps one transcription going after the user leaves the app, with iOS 26's continued
/// processing task. iOS shows its progress in a Live Activity, where the user can also stop
/// it. When the job ends while the app isn't on screen, a notification says so.
///
/// The work itself stays in `Transcription`: the task only keeps the app from being
/// suspended, so the server connection and the on-device model keep running.
@MainActor
@Observable
final class BackgroundJob {
    enum State: Equatable {
        /// Asked for; iOS hasn't started it yet.
        case requested
        /// The app may be left: iOS keeps it running.
        case running
        /// iOS refused (the simulator, too many tasks at once); the app has to stay open.
        case unavailable
        case ended
    }

    private(set) var state = State.requested
    let transcription: Transcription

    @ObservationIgnored private var task: BGContinuedProcessingTask?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var notified = false
    /// What the Live Activity shows, out of `total`. It never goes back.
    @ObservationIgnored private var units: Int64 = 0
    @ObservationIgnored private var shownTitle = ""
    @ObservationIgnored private var shownSubtitle = ""

    private static let total: Int64 = 1000

    /// Must be created right after the user's action (picking the file): iOS only starts a
    /// continued processing task for something the user just asked for, with the app open.
    init(transcription: Transcription) {
        self.transcription = transcription
        submit()
        watch()
        // At once, not at the next tick: woken in the background for a server result,
        // the app may have only seconds.
        transcription.onEnd = { [weak self] in self?.notifyEnd() }
    }

    // MARK: The task

    private func submit() {
        // The identifier starts with the bundle id and matches the wildcard in Info.plist
        // (BGTaskSchedulerPermittedIdentifiers). One handler per job, registered just
        // before its request: a single handler for the wildcard is refused by design.
        let prefix = Bundle.main.bundleIdentifier ?? "com.jonathan859.verbarelay"
        let identifier = "\(prefix).transcribe.\(transcription.jobID.uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) {
            [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.started(task)
            }
        }
        guard registered else {
            state = .unavailable
            return
        }
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier, title: title, subtitle: transcription.statusText)
        // Start now or not at all: the screen tells the user whether the app may be left.
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            state = .unavailable
        }
    }

    private func started(_ task: BGContinuedProcessingTask) {
        guard state != .ended else {
            // Finished before iOS got round to starting the task.
            task.setTaskCompleted(success: transcription.phase == .done)
            return
        }
        self.task = task
        state = .running
        // The total first, then the count; an indeterminate bar until then.
        task.progress.totalUnitCount = Self.total
        task.progress.completedUnitCount = units
        shownTitle = task.title
        shownSubtitle = task.subtitle
        // Called when the user stops it in the Live Activity or iOS ends it; iOS doesn't
        // say which. The thread is unspecified.
        task.expirationHandler = { [weak self] in
            Task { @MainActor in self?.expired() }
        }
        update()
    }

    private func expired() {
        guard state == .running else { return }
        // Only work on the phone needs this task. A server job goes on in the background
        // transfer service (stopping it here would be wrong when iOS merely ended the task
        // because the phone locked), and the clean-up just waits for the app to be back.
        if case .onDevice = transcription.phase {
            notified = true
            Notifier.shared.post(
                title: "Transcription stopped",
                body: "\(name) was stopped before the transcript was complete.",
                id: transcription.jobID)
            transcription.stop()
        }
        finish(success: false)
    }

    private func finish(success: Bool) {
        watcher?.cancel()
        task?.setTaskCompleted(success: success)
        task = nil
        state = .ended
    }

    // MARK: Following the transcription

    /// Every two seconds: the Live Activity's progress and text, and the end of the job.
    /// A system that sees no progress for a while ends the task, so this keeps it current.
    private func watch() {
        watcher = Task {
            while !Task.isCancelled, state != .ended {
                tick()
                try? await Task.sleep(for: .seconds(2), tolerance: .seconds(1))
            }
        }
    }

    private func tick() {
        let transcription = self.transcription
        // The summary comes after the transcript; the task lasts until it is written.
        if !transcription.isBusy, !transcription.summarizing {
            update()
            finish(success: transcription.phase == .done)
            return
        }
        update()
    }

    private func notifyEnd() {
        guard !notified else { return }
        notified = true
        let transcription = self.transcription
        switch transcription.phase {
        case .done:
            guard let record = transcription.record else { return }
            Notifier.shared.post(
                title: "Transcript ready", body: JobNotifications.readyBody(record), id: transcription.jobID)
        case .failed(let message):
            Notifier.shared.post(title: "Transcription failed", body: "\(name): \(message)", id: transcription.jobID)
        default:
            break
        }
    }

    private func update() {
        guard let task else { return }
        let (low, high) = Self.share(of: transcription.phase)
        var next = max(units, low)
        if let fraction = transcription.progress {
            next = max(next, low + Int64(Double(high - low) * fraction))
        } else {
            // Steps with no measure (uploading, the server's queue, the model download):
            // edge forward within the step's share, never reaching its end, so the bar shows
            // the job is alive without claiming more than it knows.
            next += max(high - next, 0) / 40
        }
        units = min(next, Self.total)
        task.progress.completedUnitCount = units

        let subtitle = transcription.phase == .done && transcription.summarizing
            ? "Done. Writing a summary…" : transcription.statusText
        if title != shownTitle || subtitle != shownSubtitle {
            shownTitle = title
            shownSubtitle = subtitle
            task.updateTitle(title, subtitle: subtitle)
        }
    }

    /// Each step's share of the bar, out of `total`.
    private static func share(of phase: Transcription.Phase) -> (Int64, Int64) {
        switch phase {
        case .waiting, .preparing, .uploading, .queued: (0, 100)
        case .transcribing, .onDevice: (100, 900)
        case .polishing: (900, 990)
        case .done, .failed: (990, 1000)
        }
    }

    private var name: String { transcription.filename ?? "The recording" }
    private var title: String { "Transcribing \(transcription.filename ?? "a recording")" }
}
