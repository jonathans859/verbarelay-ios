import SwiftUI
import VerbaRelayKit

/// Progress, live text and the finished transcript of one recording.
struct TranscriptionView: View {
    let transcription: Transcription
    /// Shown under the status while the job runs, e.g. that closing stops it.
    var busyFooter: String?
    /// A link shown with the Stop button while the job runs, e.g. to notification settings.
    var busyLink: (title: String, url: URL)?
    var copy: ((String) -> Void)?

    var body: some View {
        Form {
            Section {
                StatusRow(transcription: transcription)
                ForEach(transcription.notices, id: \.self) { notice in
                    Label(notice, systemImage: "info.circle")
                }
                if transcription.isBusy {
                    if let busyLink {
                        Link(busyLink.title, destination: busyLink.url)
                    }
                    Button("Stop", role: .destructive) { transcription.stop() }
                }
            } header: {
                Text(transcription.filename ?? "Recording").accessibilityAddTraits(.isHeader)
            } footer: {
                if transcription.isBusy, let busyFooter {
                    Text(busyFooter)
                }
            }

            if let record = transcription.record {
                RecordSections(
                    record: record, paragraphs: transcription.paragraphs, audioURL: transcription.audioURL,
                    summarizing: transcription.summarizing, focusToken: transcription.focusRequest, copy: copy)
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
        .playbackMagicTap(transcription.audioURL)
        .onDisappear { AudioPlayer.shared.stop() }
    }
}

/// Its own view, so the status updates do not rebuild the rest of the screen (a menu or
/// focused row nearby would lose VoiceOver focus).
struct StatusRow: View {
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
