import SwiftUI
import UIKit
import VerbaRelayKit

/// The share sheet entry: transcribes the shared recording right here, without opening
/// the app (an extension cannot open its app reliably).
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
    var problem: String?
    private var started = false

    init(providers: [NSItemProvider]) {
        self.providers = providers
    }

    func start() {
        guard !started else { return }
        started = true
        let settings = SettingsStore.load()
        guard let config = settings.config else {
            problem = "Open the VerbaRelay app and enter the server address and API token first."
            Announcer.say(problem ?? "")
            return
        }
        let transcription = Transcription(
            client: VerbaRelayClient(config: config, transport: URLSessionTransport()),
            options: settings.options)
        let providers = self.providers
        transcription.run { try await AudioFiles.upload(from: providers) }
        self.transcription = transcription
    }
}

struct ShareRootView: View {
    let model: ShareModel
    let done: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if let transcription = model.transcription {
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
                    Button(model.transcription?.isBusy == true ? "Cancel" : "Done") {
                        model.transcription?.stop()
                        done()
                    }
                }
            }
        }
        .task { model.start() }
    }
}
