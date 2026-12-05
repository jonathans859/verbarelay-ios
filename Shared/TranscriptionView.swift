import SwiftUI
import VerbaRelayKit

/// Progress, live text and the finished transcript of one recording.
struct TranscriptionView: View {
    let transcription: Transcription
    /// Shown under the status while the job runs, e.g. that closing stops it.
    var busyFooter: String?
    /// Copies text to the clipboard. Only the app passes it: UIPasteboard is off limits
    /// in an extension, and there the share sheet offers Copy anyway.
    var copy: ((String) -> Void)?
    @AccessibilityFocusState private var transcriptFocused: Bool
    @State private var copied = false

    var body: some View {
        Form {
            Section {
                StatusRow(transcription: transcription)
                ForEach(transcription.notices, id: \.self) { notice in
                    Label(notice, systemImage: "info.circle")
                }
                if transcription.isBusy {
                    Button("Stop", role: .destructive) { transcription.stop() }
                }
            } header: {
                Text(transcription.filename ?? "Recording").accessibilityAddTraits(.isHeader)
            } footer: {
                if transcription.isBusy, let busyFooter {
                    Text(busyFooter)
                }
            }

            if transcription.transcript != nil {
                transcriptSection
            } else if !transcription.live.isEmpty {
                Section {
                    ForEach(transcription.live) { item in
                        Text(item.segment.text.trimmingCharacters(in: .whitespaces))
                    }
                } header: {
                    Text("Text so far").accessibilityAddTraits(.isHeader)
                }
            }
        }
        .onChange(of: transcription.focusRequest) { _, request in
            guard request != nil else { return }
            // Give the finished text a moment to appear before VoiceOver moves to it.
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                transcriptFocused = true
            }
        }
    }

    @ViewBuilder
    private var transcriptSection: some View {
        let text = transcription.transcript?.cleanText ?? ""
        Section {
            // One row per paragraph, so VoiceOver moves through the text piece by piece.
            ForEach(Array(transcription.paragraphs.enumerated()), id: \.offset) { index, paragraph in
                if index == 0 {
                    Text(paragraph)
                        .textSelection(.enabled)
                        .accessibilityFocused($transcriptFocused)
                } else {
                    Text(paragraph)
                        .textSelection(.enabled)
                }
            }
        } header: {
            Text("Transcript").accessibilityAddTraits(.isHeader)
        } footer: {
            if let details = transcription.details {
                Text(details)
            }
        }
        if !text.isEmpty {
            Section {
                if let copy {
                    Button(copied ? "Copied" : "Copy the transcript") {
                        copy(text)
                        copied = true
                    }
                }
                ShareLink("Share the transcript", item: text)
            }
        }
    }
}

/// Its own view, so the status updates do not rebuild the rest of the screen (a menu or
/// focused row nearby would lose VoiceOver focus).
private struct StatusRow: View {
    let transcription: Transcription

    var body: some View {
        Group {
            switch transcription.phase {
            case .done:
                Label(transcription.statusText, systemImage: "checkmark.circle")
            case .failed:
                Label(transcription.statusText, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            default:
                Label(transcription.statusText, systemImage: "hourglass")
            }
        }
        .accessibilityAddTraits(.updatesFrequently)
    }
}
