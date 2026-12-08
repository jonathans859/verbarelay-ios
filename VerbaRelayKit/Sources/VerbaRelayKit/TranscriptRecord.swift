import Foundation

/// A finished transcription as kept in the history.
public struct TranscriptRecord: Codable, Identifiable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        /// Transcribed by the VerbaRelay server.
        case server
        /// Transcribed on the phone because the server was unavailable.
        case device
    }

    public var id: UUID
    public var createdAt: Date
    /// The file name the recording was shared with.
    public var title: String
    /// The recording's file name inside the record's folder; nil when it was not kept.
    public var audioFilename: String?
    public var durationMs: UInt64
    public var language: String
    public var model: String?
    public var source: Source
    public var translated: Bool
    /// The transcript, after clean-up if that ran.
    public var words: [TimedWord]
    /// Whether the punctuation was fixed by the language model.
    public var polished: Bool
    /// The words exactly as transcribed, kept when the clean-up changed anything, so both
    /// versions of one run can be compared.
    public var transcribedWords: [TimedWord]?
    public var summary: String?
    public var notices: [String]
    /// Set when the transcript arrived while the app was in the background: the clean-up and
    /// the summary still have to run, the next time the transcript is on screen.
    public var cleanUpPending: Bool?

    public init(
        id: UUID = UUID(), createdAt: Date = Date(), title: String, audioFilename: String?,
        durationMs: UInt64, language: String, model: String?, source: Source, translated: Bool,
        words: [TimedWord], polished: Bool = false, transcribedWords: [TimedWord]? = nil,
        summary: String? = nil, notices: [String] = []
    ) {
        self.id = id
        self.createdAt = createdAt
        self.title = title
        self.audioFilename = audioFilename
        self.durationMs = durationMs
        self.language = language
        self.model = model
        self.source = source
        self.translated = translated
        self.words = words
        self.polished = polished
        self.transcribedWords = transcribedWords
        self.summary = summary
        self.notices = notices
    }

    public var text: String { words.map(\.text).joined(separator: " ") }

    public var paragraphs: [TimedParagraph] { Paragraphs.build(words) }

    public var wordCount: Int { words.count }

    /// How many words the clean-up changed beyond punctuation and case; 0 without clean-up.
    public var changedWordCount: Int {
        transcribedWords.map { Polishing.changedWords(original: $0, polished: words) } ?? 0
    }
}
