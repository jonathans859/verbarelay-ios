import SwiftUI
import VerbaRelayKit

/// Several recordings at once: the summary of all of them at the top, then each recording
/// under its own heading, with its summary folded away behind a button and its transcript
/// below. The headings let VoiceOver's rotor jump from recording to recording.
struct BatchView: View {
    let batch: TranscriptionBatch
    /// Shown under the status while the batch runs, e.g. that closing stops it.
    var busyFooter: String?
    /// Copies text to the clipboard; nil in the share extension.
    var copy: ((String) -> Void)?

    var body: some View {
        Form {
            Section {
                BatchStatusRow(batch: batch)
                if batch.expectsSummary {
                    OverallSummary(batch: batch)
                }
                if batch.isBusy {
                    Button("Stop all", role: .destructive) { batch.stop() }
                } else {
                    BatchActions(batch: batch, copy: copy)
                }
            } header: {
                Text("All recordings").accessibilityAddTraits(.isHeader)
            } footer: {
                if batch.isBusy, let busyFooter {
                    Text(busyFooter)
                }
            }

            ForEach(Array(batch.items.enumerated()), id: \.offset) { index, item in
                BatchItemSection(title: batch.title(index), transcription: item)
            }
        }
        .accessibilityAction(.magicTap) {
            let first = batch.items.first { $0.audioURL != nil }?.audioURL
            if let problem = AudioPlayer.shared.resumeOrPause(fallback: first) {
                Announcer.say(problem)
            }
        }
        .onDisappear { AudioPlayer.shared.stop() }
    }
}

/// Its own view, so the status updates do not rebuild the rest of the screen.
private struct BatchStatusRow: View {
    let batch: TranscriptionBatch

    var body: some View {
        Group {
            if batch.isBusy {
                Label(batch.statusText, systemImage: "hourglass")
            } else if batch.stopped {
                Label(batch.statusText, systemImage: "stop.circle")
            } else {
                Label(batch.statusText, systemImage: "checkmark.circle")
            }
        }
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// The summary of all recordings together, or what is happening to it.
private struct OverallSummary: View {
    let batch: TranscriptionBatch

    var body: some View {
        if let summary = batch.summary {
            VStack(alignment: .leading, spacing: 6) {
                Text("Summary of all recordings")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(summary)
                    .textSelection(.enabled)
            }
        } else if batch.summarizing {
            Label("Writing a summary of all recordings…", systemImage: "hourglass")
        } else if batch.isBusy {
            Label("A summary of all recordings follows once they are transcribed.", systemImage: "text.alignleft")
        } else {
            Text("A summary of all recordings couldn't be written.")
        }
    }
}

/// Copy and share everything, and the playback speed.
private struct BatchActions: View {
    let batch: TranscriptionBatch
    var copy: ((String) -> Void)?
    @State private var copied = false

    var body: some View {
        if let copy {
            Button(copied ? "Copied" : "Copy everything") {
                copy(batch.text)
                copied = true
            }
        }
        ShareLink("Share everything", item: batch.text)
        if batch.items.contains(where: { $0.audioURL != nil }) {
            SpeedPicker()
        }
    }
}

/// One recording: its heading, status, the summary behind a button, and the transcript.
private struct BatchItemSection: View {
    let title: String
    let transcription: Transcription
    @State private var showSummary = false

    var body: some View {
        Section {
            StatusRow(transcription: transcription)
            ForEach(transcription.notices, id: \.self) { notice in
                Label(notice, systemImage: "info.circle")
            }
            if let record = transcription.record {
                if transcription.summarizing || record.summary != nil {
                    DisclosureGroup("Summary", isExpanded: $showSummary) {
                        if let summary = record.summary {
                            Text(summary).textSelection(.enabled)
                        } else {
                            Label("Writing a summary…", systemImage: "hourglass")
                        }
                    }
                }
                if transcription.paragraphs.isEmpty {
                    Text("No speech was found in the recording.")
                }
                ForEach(Array(transcription.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                    TimedText(paragraph: paragraph) { ms in
                        RecordSections.play(transcription.audioURL, from: ms)
                    }
                }
            } else {
                ForEach(transcription.live) { item in
                    Text(item.segment.text.trimmingCharacters(in: .whitespaces))
                }
            }
        } header: {
            Text(title)
                .font(.headline)
                .textCase(nil)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
        } footer: {
            if let record = transcription.record {
                Text(record.details)
            }
        }
    }
}
