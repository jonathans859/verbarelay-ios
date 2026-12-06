import SwiftUI
import VerbaRelayKit

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings = SettingsStore.load()
    @State private var status: String?
    @State private var testing = false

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
                Toggle("Transcribe on this iPhone if the server is unavailable", isOn: $settings.deviceFallback)
                Toggle("Fix punctuation with Apple Intelligence", isOn: $settings.polish)
                Toggle("Add a summary with Apple Intelligence", isOn: $settings.summarize)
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
        current.summarize = settings.summarize
        current.keepHistory = settings.keepHistory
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
            report(try await client.status().summary)
        } catch {
            report(Transcription.message(error))
        }
    }

    private func report(_ message: String) {
        status = message
        Announcer.say(message, queued: false)
    }
}
