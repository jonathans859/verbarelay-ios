import SwiftUI
import UIKit
import VerbaRelayKit

/// The share sheet entry: transcribes the shared recordings right here, without opening
/// the app (an extension cannot open its app reliably). Several recordings are
/// transcribed one after another on one screen.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
            .flatMap { $0.attachments ?? [] }
        let model = ShareModel(providers: providers)
        let root = ShareRootView(model: model) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let host = UIHostingController(rootView: root)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
    }
}

@MainActor
@Observable
final class ShareModel {
    let providers: [NSItemProvider]
    var transcription: Transcription?
    var batch: TranscriptionBatch?
    var problem: String?
    /// Whether a notification can say the transcript is ready; nil while undecided (only
    /// the app can ask).
    var notificationsAllowed: Bool?
    private var started = false

    init(providers: [NSItemProvider]) {
        self.providers = providers
    }

    func start() {
        guard !started else { return }
        started = true
        let settings = SettingsStore.load()
        guard settings.canTranscribe else {
            problem = "Open the VerbaRelay app and enter the server address and API token first."
            Announcer.say(problem ?? "")
            return
        }
        let providers = self.providers
        Task {
            let pending = await AudioFiles.pending(from: providers)
            if pending.count > 1 {
                let batch = TranscriptionBatch(settings: settings, pending: pending)
                batch.start()
                self.batch = batch
            } else {
                // One recording, or none: the single screen says what went wrong.
                let transcription = Transcription(settings: settings)
                transcription.run { try await AudioFiles.upload(from: providers) }
                self.transcription = transcription
            }
        }
        Task { notificationsAllowed = await JobNotifications.allowed() }
    }

    var isBusy: Bool {
        transcription?.isBusy == true || batch?.isBusy == true
    }

    func stop() {
        transcription?.stop()
        batch?.stop()
    }

    /// What the footer says while the job runs.
    var busyFooter: String {
        guard let transcription, transcription.handedOff else {
            return "Keep this open until the transcript is complete. Closing it or locking the phone stops the transcription."
        }
        let keep = transcription.settings.keepHistory ? " It will be in History." : ""
        switch notificationsAllowed {
        case false?:
            return "You can close this or lock the phone; the server keeps transcribing.\(keep) Notifications for VerbaRelay are off, so nothing will say when it's ready."
        case nil:
            return "You can close this or lock the phone; the server keeps transcribing.\(keep) Open the VerbaRelay app once and allow notifications to be told when it's ready."
        case true?:
            return "You can close this or lock the phone; the server keeps transcribing, and a notification says when the transcript is ready.\(keep)"
        }
    }

    /// Closes the sheet. A job in the background transfer service carries on: the app
    /// finishes it, or this process if iOS keeps it around until then. A batch stops.
    func close() {
        if let batch {
            batch.stop()
            return
        }
        guard let transcription, transcription.isBusy else { return }
        if transcription.handedOff {
            // Nobody is looking: save and announce first, clean up when it is opened.
            transcription.isInBackground = { true }
            transcription.onEnd = { [weak transcription] in
                guard let transcription else { return }
                switch transcription.phase {
                case .done:
                    if let record = transcription.record {
                        JobNotifications.post(
                            title: "Transcript ready", body: JobNotifications.readyBody(record),
                            jobID: transcription.jobID)
                    }
                case .failed(let message):
                    JobNotifications.post(
                        title: "Transcription failed",
                        body: "\(transcription.filename ?? "The recording"): \(message)", jobID: transcription.jobID)
                default:
                    break
                }
            }
        } else {
            transcription.stop()
        }
    }
}

struct ShareRootView: View {
    let model: ShareModel
    let done: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if let batch = model.batch {
                    BatchView(
                        batch: batch,
                        busyFooter: "Keep this open until every recording is transcribed. Closing it or locking the phone stops the transcription.")
                } else if let transcription = model.transcription {
                    TranscriptionView(transcription: transcription, busyFooter: model.busyFooter)
                } else if let problem = model.problem {
                    Form { Text(problem) }
                } else {
                    Form { Label("Reading the file…", systemImage: "hourglass") }
                }
            }
            .navigationTitle("VerbaRelay")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(closeTitle) {
                        model.close()
                        done()
                    }
                }
            }
        }
        .task { model.start() }
    }

    private var closeTitle: String {
        if model.batch?.isBusy == true { return "Cancel" }
        guard let transcription = model.transcription, transcription.isBusy else { return "Done" }
        return transcription.handedOff ? "Close" : "Cancel"
    }
}
