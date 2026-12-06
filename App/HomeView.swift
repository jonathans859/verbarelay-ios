import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The start screen: choose a recording, pick the language.
struct HomeView: View {
    @Bindable var model: AppModel
    @State private var settings = SettingsStore.load()
    @State private var showImporter = false
    @State private var showSettings = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                if settings.config == nil {
                    Section {
                        Text(settings.deviceFallback
                            ? "No server is set up, so recordings are transcribed on this iPhone. Enter your server address and API token to use VerbaRelay."
                            : "Enter your server address and API token first.")
                        Button("Open settings") { showSettings = true }
                    }
                }
                Section {
                    Button {
                        showImporter = true
                    } label: {
                        Label("Choose audio files", systemImage: "waveform")
                    }
                    .disabled(!settings.canTranscribe)
                    NavigationLink {
                        HistoryView()
                    } label: {
                        Label("History", systemImage: "clock")
                    }
                }
                Section {
                    LanguagePicker(settings: $settings)
                } header: {
                    Text("Transcription").accessibilityAddTraits(.isHeader)
                }
                if let problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle")
                    }
                }
            }
            .navigationTitle("VerbaRelay")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Settings") { showSettings = true }
                }
            }
            .navigationDestination(item: $model.transcription) { transcription in
                TranscriptionView(
                    transcription: transcription,
                    busyFooter: "Keep VerbaRelay open until the transcript is complete.",
                    copy: { UIPasteboard.general.string = $0 })
                    .id(transcription.id)
                    .navigationTitle("Transcription")
                    .navigationBarTitleDisplayMode(.inline)
                    .onChange(of: transcription.isBusy, initial: true) { _, busy in
                        model.busyChanged(busy)
                    }
                    .onDisappear { model.busyChanged(false) }
            }
            .navigationDestination(item: $model.batch) { batch in
                BatchView(
                    batch: batch,
                    busyFooter: "Keep VerbaRelay open until every recording is transcribed.",
                    copy: { UIPasteboard.general.string = $0 })
                    .id(batch.id)
                    .navigationTitle("\(batch.items.count) recordings")
                    .navigationBarTitleDisplayMode(.inline)
                    .onChange(of: batch.isBusy, initial: true) { _, busy in
                        model.busyChanged(busy)
                    }
                    .onDisappear { model.busyChanged(false) }
            }
            .fileImporter(
                isPresented: $showImporter, allowedContentTypes: [.audiovisualContent],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    start(urls)
                case .failure:
                    report("The file could not be opened.")
                }
            }
            .sheet(isPresented: $showSettings, onDismiss: reloadSettings) {
                NavigationStack { SettingsView() }
            }
            .onChange(of: settings.language) { _, _ in saveChoices() }
        }
    }

    private func start(_ urls: [URL]) {
        problem = nil
        do {
            try model.transcribe(picked: urls)
        } catch {
            report("Enter your server address and API token first.")
        }
    }

    private func report(_ message: String) {
        problem = message
        Announcer.say(message)
    }

    private func saveChoices() {
        var saved = SettingsStore.load()
        saved.language = settings.language
        SettingsStore.save(saved)
    }

    private func reloadSettings() {
        settings = SettingsStore.load()
    }
}

/// Its own view, so nothing else on the screen rebuilds the menu while it is open.
private struct LanguagePicker: View {
    @Binding var settings: AppSettings

    var body: some View {
        Picker("Language", selection: $settings.language) {
            Text("Detect automatically").tag("")
            ForEach(Languages.all, id: \.code) { language in
                Text(language.name).tag(language.code)
            }
        }
        .pickerStyle(.menu)
    }
}
