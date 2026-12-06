import SwiftUI
import VerbaRelayKit

/// A finished transcript inside a Form: the paragraphs (each a VoiceOver stop that plays
/// the recording from where the rotor is), the summary below, then copy, share and
/// playback. Used for a fresh transcript and for one opened from the history.
struct RecordSections: View {
    let record: TranscriptRecord
    let paragraphs: [TimedParagraph]
    let audioURL: URL?
    var summarizing = false
    var focusToken: UUID?
    /// Copies text to the clipboard; nil in the share extension (UIPasteboard is off
    /// limits there, and the share sheet offers Copy anyway).
    var copy: ((String) -> Void)?
    @State private var copied = false
    @State private var showTranscribed = false

    /// The paragraphs on screen: as transcribed, or with the clean-up.
    private var shown: [TimedParagraph] {
        guard showTranscribed, let words = record.transcribedWords else { return paragraphs }
        return Paragraphs.build(words)
    }

    var body: some View {
        Section {
            if paragraphs.isEmpty {
                Text("No speech was found in the recording.")
            }
            if record.transcribedWords != nil {
                Toggle("Show the text as transcribed, without Apple Intelligence", isOn: $showTranscribed)
            }
            ForEach(Array(shown.enumerated()), id: \.offset) { index, paragraph in
                TimedText(paragraph: paragraph, focusToken: index == 0 ? focusToken : nil) { ms in
                    play(from: ms)
                }
            }
        } header: {
            Text("Transcript").accessibilityAddTraits(.isHeader)
        } footer: {
            Text(record.details)
        }

        if summarizing || record.summary != nil {
            Section {
                if let summary = record.summary {
                    Text(summary).textSelection(.enabled)
                } else {
                    Label("Writing a summary…", systemImage: "hourglass")
                }
            } header: {
                Text("Summary").accessibilityAddTraits(.isHeader)
            }
        }

        Section {
            if let copy {
                Button(copied ? "Copied" : "Copy the transcript") {
                    copy(record.text)
                    copied = true
                }
            }
            ShareLink("Share the transcript", item: shareText)
            if let audioURL {
                PlayButton(url: audioURL)
                SpeedPicker()
            }
        } footer: {
            if audioURL != nil {
                Text("Double-tap a paragraph to play the recording from there, and again to pause. The rotor moves by word, sentence or line, and playback starts where it is. A two-finger double-tap pauses or continues.")
            }
        }
    }

    private var shareText: String {
        guard let summary = record.summary else { return record.text }
        return record.text + "\n\nSummary: " + summary
    }

    private func play(from ms: UInt64) {
        Self.play(audioURL, from: ms)
    }

    /// A press on a paragraph: plays the recording from there, or pauses it.
    static func play(_ audioURL: URL?, from ms: UInt64) {
        guard let audioURL else {
            Announcer.say("The recording wasn't kept, so it can't be played.")
            return
        }
        if let problem = AudioPlayer.shared.toggle(url: audioURL, fromMs: ms) {
            Announcer.say(problem)
        }
    }
}

extension TranscriptRecord {
    /// Language, where it was transcribed, the clean-up and the length, for under the text.
    var details: String {
        let record = self
        var items = [Languages.name(record.language)]
        if record.translated { items.append("translated into English") }
        items.append(record.source == .device ? "transcribed on this iPhone" : (record.model ?? "VerbaRelay"))
        if record.polished {
            let changed = record.changedWordCount
            items.append(changed == 0
                ? "punctuation fixed by Apple Intelligence, no words changed"
                : "punctuation fixed by Apple Intelligence, \(changed) words differ from the transcription")
        }
        items.append(Durations.spoken(ms: record.durationMs))
        return items.joined(separator: ", ")
    }
}

/// Play or pause the whole recording. Its own view: playback changes rebuild only this.
private struct PlayButton: View {
    let url: URL
    @State private var player = AudioPlayer.shared

    var body: some View {
        Button(player.isPlaying ? "Pause the recording" : "Play the recording") {
            if let problem = player.resumeOrPause(url: url) {
                Announcer.say(problem)
            }
        }
    }
}

/// Its own view, so nothing else rebuilds the menu while it is open.
struct SpeedPicker: View {
    @State private var rate = AudioPlayer.shared.rate

    var body: some View {
        Picker("Playback speed", selection: $rate) {
            ForEach(AudioPlayer.rates, id: \.self) { rate in
                Text(AudioPlayer.label(rate)).tag(rate)
            }
        }
        .pickerStyle(.menu)
        .onChange(of: rate) { _, rate in AudioPlayer.shared.setRate(rate) }
    }
}

extension View {
    /// Magic tap (two-finger double-tap) pauses or continues the recording.
    func playbackMagicTap(_ url: URL?) -> some View {
        accessibilityAction(.magicTap) {
            guard let url else { return }
            if let problem = AudioPlayer.shared.resumeOrPause(url: url) {
                Announcer.say(problem)
            }
        }
    }
}
