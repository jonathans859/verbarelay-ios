import SwiftUI
import VerbaRelayKit

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings = SettingsStore.load()
    @State private var status: String?
    @State private var testing = false
    /// The server's computers, from its status; nil until it answered.
    @State private var peers: [ServerStatus.Peer]?

    var body: some View {
        Form {
            Section {
                TextField("Server address", text: $settings.serverURL)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("API token", text: $settings.token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Server").accessibilityAddTraits(.isHeader)
            } footer: {
                Text("For example transcribe.example.com:8443. Create a token on the server with: verbarelay-server tokens create iphone. The token is kept in the Keychain on this device.")
            }
            Section {
                ComputerPicker(settings: $settings, peers: peers)
                if !settings.peerID.isEmpty {
                    Toggle("Use another computer if it's busy or offline", isOn: $settings.peerFallback)
                }
            } header: {
                Text("Computer").accessibilityAddTraits(.isHeader)
            } footer: {
                Text(peers == nil
                    ? "The list of computers appears once the server answers. Choosing one needs allow_peer_selection = true on the server; otherwise the server chooses and the transcript says so."
                    : "Choosing one needs allow_peer_selection = true on the server; otherwise the server chooses and the transcript says so.")
            }
            Section {
                ParallelSlider(value: $settings.parallelTranscriptions)
            } header: {
                Text("Several recordings").accessibilityAddTraits(.isHeader)
            } footer: {
                Text("How many recordings are uploaded and transcribed at the same time when you share or choose several. 1 does them one after another. Transcription and punctuation on this iPhone still run one at a time.")
            }
            Section {
                Toggle("Transcribe on this iPhone if the server is unavailable", isOn: $settings.deviceFallback)
                Toggle("Fix punctuation with Apple Intelligence", isOn: $settings.polish)
                Toggle("Keep transcripts and recordings in History", isOn: $settings.keepHistory)
            } header: {
                Text("On this iPhone").accessibilityAddTraits(.isHeader)
            } footer: {
                Text(TextPolisher.unavailableReason
                    ?? "Apple Intelligence and the fallback transcription run on this iPhone; nothing is sent anywhere for them. The fallback uses the language chosen on the start screen, or the iPhone's language.")
            }
            Section {
                Button(testing ? "Testing…" : "Save and test the connection") {
                    Task { await saveAndTest() }
                }
                .disabled(testing)
                if let status {
                    Text(status)
                }
            }
        }
        .navigationTitle("Settings")
        .task { await loadPeers() }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    save()
                    dismiss()
                }
            }
        }
    }

    private func save() {
        var current = SettingsStore.load()
        current.serverURL = settings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        current.token = settings.token.trimmingCharacters(in: .whitespacesAndNewlines)
        current.deviceFallback = settings.deviceFallback
        current.polish = settings.polish
        current.keepHistory = settings.keepHistory
        current.peerID = settings.peerID
        current.peerName = settings.peerName
        current.peerFallback = settings.peerFallback
        current.parallelTranscriptions = settings.parallelTranscriptions
        SettingsStore.save(current)
    }

    private func saveAndTest() async {
        switch ServerConfig.normalizedURL(settings.serverURL) {
        case .failure(let error):
            report(error.message)
            return
        case .success(let url):
            settings.serverURL = url.absoluteString
        }
        save()
        guard let config = SettingsStore.load().config else {
            report("Enter the API token.")
            return
        }
        testing = true
        defer { testing = false }
        let client = VerbaRelayClient(config: config, transport: URLSessionTransport())
        do {
            let answer = try await client.status()
            peers = answer.peers
            report(answer.summary)
        } catch {
            report(Transcription.message(error))
        }
    }

    /// Quietly, when Settings opens with a server already set up.
    private func loadPeers() async {
        guard let config = SettingsStore.load().config else { return }
        let client = VerbaRelayClient(config: config, transport: URLSessionTransport())
        peers = try? await client.status().peers
    }

    private func report(_ message: String) {
        status = message
        Announcer.say(message, queued: false)
    }
}

/// From one recording at a time up to five side by side.
private struct ParallelSlider: View {
    @Binding var value: Int

    private var range: ClosedRange<Int> { ParallelLimit.range }

    var body: some View {
        VStack(alignment: .leading) {
            // VoiceOver reads this on the slider itself.
            Text("At the same time: \(value)")
                .accessibilityHidden(true)
            Slider(
                value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }),
                in: Double(range.lowerBound)...Double(range.upperBound), step: 1
            )
            .accessibilityLabel("Recordings at the same time")
            .accessibilityValue("\(value)")
            // One swipe is one recording, not a tenth of the slider.
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: value = ParallelLimit.clamped(value + 1)
                case .decrement: value = ParallelLimit.clamped(value - 1)
                @unknown default: break
                }
            }
        }
    }
}

/// Which of the server's computers transcribes. Its own view, so status updates elsewhere
/// don't rebuild the menu while it is open.
private struct ComputerPicker: View {
    @Binding var settings: AppSettings
    let peers: [ServerStatus.Peer]?

    /// Computers the server listed with an id (older servers send none: nothing to choose).
    private var choices: [(id: String, name: String, score: String)] {
        (peers ?? []).compactMap { peer in peer.id.map { ($0, peer.name, peer.scoreText) } }
    }

    var body: some View {
        Picker("Computer", selection: $settings.peerID) {
            Text("Any computer").tag("")
            ForEach(choices, id: \.id) { choice in
                Text("\(choice.name) · \(choice.score)").tag(choice.id)
            }
            // The saved one, while the server doesn't list it.
            if !settings.peerID.isEmpty, !choices.contains(where: { $0.id == settings.peerID }) {
                Text(peers == nil ? settings.peerName : "\(settings.peerName) (offline)").tag(settings.peerID)
            }
        }
        .pickerStyle(.menu)
        .onChange(of: settings.peerID) { _, id in
            settings.peerName = choices.first { $0.id == id }?.name ?? (id.isEmpty ? "" : settings.peerName)
        }
    }
}
