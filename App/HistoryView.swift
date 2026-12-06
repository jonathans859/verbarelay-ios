import SwiftUI
import UIKit
import VerbaRelayKit

/// Every saved transcript, newest first, from the app and the share sheet.
struct HistoryView: View {
    @State private var records: [TranscriptRecord] = []
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            if records.isEmpty {
                Text("Transcripts appear here once a recording is transcribed.")
            }
            ForEach(records) { record in
                NavigationLink {
                    HistoryDetailView(record: record)
                } label: {
                    HistoryRow(record: record)
                }
            }
            .onDelete { offsets in
                for index in offsets { HistoryStore.delete(records[index].id) }
                records.remove(atOffsets: offsets)
            }
        }
        .navigationTitle("History")
        .onAppear(perform: reload)
        // The share sheet adds transcripts while the app is in the background.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reload() }
        }
    }

    private func reload() {
        records = HistoryStore.all()
    }
}

private struct HistoryRow: View {
    let record: TranscriptRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record.title)
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let preview {
                Text(preview)
                    .font(.footnote)
                    .lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        record.createdAt.formatted(date: .abbreviated, time: .shortened) + ", "
            + Durations.spoken(ms: record.durationMs)
    }

    /// The summary if there is one, otherwise the start of the text.
    private var preview: String? {
        let text = record.summary ?? record.text
        return text.isEmpty ? nil : String(text.prefix(160))
    }
}

/// One saved transcript, with playback like a fresh one.
struct HistoryDetailView: View {
    let record: TranscriptRecord
    @State private var paragraphs: [TimedParagraph] = []
    @State private var audioURL: URL?

    var body: some View {
        Form {
            RecordSections(
                record: record, paragraphs: paragraphs, audioURL: audioURL,
                copy: { UIPasteboard.general.string = $0 })
        }
        .navigationTitle(record.title)
        .navigationBarTitleDisplayMode(.inline)
        .playbackMagicTap(audioURL)
        .onAppear {
            if paragraphs.isEmpty { paragraphs = record.paragraphs }
            audioURL = HistoryStore.audioURL(record)
        }
        .onDisappear { AudioPlayer.shared.stop() }
    }
}
