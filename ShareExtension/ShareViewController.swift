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
    }

    var isBusy: Bool {
        transcription?.isBusy == true || batch?.isBusy == true
    }

    func stop() {
        transcription?.stop()
        batch?.stop()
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
                    TranscriptionView(
                        transcription: transcription,
                        busyFooter: "Keep this open until the transcript is complete. Closing it or locking the phone stops the transcription.")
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
                    Button(model.isBusy ? "Cancel" : "Done") {
                        model.stop()
                        done()
                    }
                }
            }
        }
        .task { model.start() }
    }
}
