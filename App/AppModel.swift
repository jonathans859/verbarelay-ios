import Foundation
import Observation
import UIKit
import VerbaRelayKit

/// State shared by the screens: the transcription on screen.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    /// The transcription on screen; setting it opens the transcription screen.
    var transcription: Transcription? {
        didSet { oldValue?.stop() }
    }

    struct NotConfigured: Error {}

    /// Starts transcribing a picked file and shows the progress.
    func transcribe(picked url: URL) throws {
        let settings = SettingsStore.load()
        guard let config = settings.config else { throw NotConfigured() }
        let transcription = Transcription(
            client: VerbaRelayClient(config: config, transport: URLSessionTransport()),
            options: settings.options)
        // Copied off the main thread: a file still in iCloud is downloaded first.
        transcription.run { try await Task.detached { try AudioFiles.upload(fromPicked: url) }.value }
        self.transcription = transcription
    }

    /// Keeps the screen on while a job runs: when the phone locks, the app is suspended,
    /// the connection drops and the server stops the job.
    func busyChanged(_ busy: Bool) {
        UIApplication.shared.isIdleTimerDisabled = busy
    }
}
