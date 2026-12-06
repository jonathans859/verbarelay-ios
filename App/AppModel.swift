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

    /// Several recordings on screen; setting it opens their screen.
    var batch: TranscriptionBatch? {
        didSet { oldValue?.stop() }
    }

    struct NotConfigured: Error {}

    /// Starts transcribing picked files and shows the progress: one file on its own
    /// screen, several one after another on one screen.
    func transcribe(picked urls: [URL]) throws {
        let settings = SettingsStore.load()
        guard settings.canTranscribe else { throw NotConfigured() }
        let pending = AudioFiles.pending(fromPicked: urls)
        if pending.count == 1 {
            let transcription = Transcription(settings: settings)
            transcription.run(pending[0].load)
            self.transcription = transcription
        } else if pending.count > 1 {
            let batch = TranscriptionBatch(settings: settings, pending: pending)
            batch.start()
            self.batch = batch
        }
    }

    /// Keeps the screen on while a job runs: when the phone locks, the app is suspended,
    /// the connection drops and the server stops the job.
    func busyChanged(_ busy: Bool) {
        UIApplication.shared.isIdleTimerDisabled = busy
    }
}
