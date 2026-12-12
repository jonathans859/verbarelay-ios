import Foundation

/// Where the server is and which API token to use.
public struct ServerConfig: Codable, Equatable, Sendable {
    public var baseURL: URL
    public var token: String

    public init(baseURL: URL, token: String) {
        self.baseURL = baseURL
        self.token = token
    }

    /// Turns what someone typed into the server's root address, or explains why not.
    /// Accepts a bare host (with or without a port), a trailing slash, or a pasted
    /// `/api/v1` or OpenAI-style `/v1` address.
    public static func normalizedURL(_ text: String) -> Result<URL, VerbaRelayError> {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            return .failure(VerbaRelayError("Enter the server address.", code: "invalid_url"))
        }
        if !value.contains("://") {
            value = "https://" + value
        }
        guard var components = URLComponents(string: value),
              let host = components.host, !host.isEmpty
        else {
            return .failure(VerbaRelayError("This is not a valid address.", code: "invalid_url"))
        }
        guard components.scheme?.lowercased() == "https" else {
            return .failure(VerbaRelayError(
                "The address must start with https://.", code: "invalid_url"))
        }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        for suffix in ["/api/v1/transcriptions", "/api/v1", "/v1"] where path.hasSuffix(suffix) {
            path.removeLast(suffix.count)
            break
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        guard let url = components.url else {
            return .failure(VerbaRelayError("This is not a valid address.", code: "invalid_url"))
        }
        return .success(url)
    }
}

/// An error with a short sentence that can be read aloud.
public struct VerbaRelayError: Error, Equatable, Sendable, CustomStringConvertible {
    public let message: String
    public let code: String

    public init(_ message: String, code: String) {
        self.message = message
        self.code = code
    }

    public var description: String { message }
}

/// One piece of the transcript with its place in the recording.
public struct Segment: Codable, Equatable, Sendable {
    public var startMs: UInt64
    public var endMs: UInt64
    public var text: String

    public init(startMs: UInt64, endMs: UInt64, text: String) {
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
    }
}

/// The complete result of a transcription.
public struct Transcript: Codable, Equatable, Sendable {
    public var id: String
    public var text: String
    public var language: String
    public var model: String?
    public var durationMs: UInt64
    public var words: Int
    public var parts: Int
    public var segments: [Segment]
    public var notices: [String]

    public init(
        id: String, text: String, language: String, model: String?, durationMs: UInt64,
        words: Int, parts: Int, segments: [Segment], notices: [String]
    ) {
        self.id = id
        self.text = text
        self.language = language
        self.model = model
        self.durationMs = durationMs
        self.words = words
        self.parts = parts
        self.segments = segments
        self.notices = notices
    }

    /// The text without the leading space Whisper puts before each segment.
    public var cleanText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// What happens while a recording is transcribed, in the order the server reports it.
public enum TranscriptionEvent: Equatable, Sendable {
    /// The server has the whole file and queued the job, possibly split into parts.
    case queued(durationMs: UInt64, parts: Int, notices: [String])
    case notice(String)
    /// A computer took one part of the job.
    case assigned(part: Int, peer: String)
    /// A finished piece of text. Parts of a split recording can interleave.
    case segment(part: Int, Segment)
    case done(Transcript)
}

/// What to ask the server for.
public struct TranscriptionOptions: Equatable, Sendable {
    /// A language code such as "de"; nil detects the language.
    public var language: String?
    /// Translate into English.
    public var translate: Bool
    /// The id of the computer that should transcribe; nil lets the server choose. Needs
    /// `allow_peer_selection` on the server, which otherwise ignores it with a notice.
    public var peer: String?
    /// With `peer`: use another computer when that one is busy, offline or declines,
    /// instead of failing.
    public var peerFallback: Bool

    public init(language: String? = nil, translate: Bool = false, peer: String? = nil, peerFallback: Bool = true) {
        self.language = language
        self.translate = translate
        self.peer = peer
        self.peerFallback = peerFallback
    }
}

/// An audio or video file on disk, ready to upload.
public struct AudioUpload: Equatable, Sendable {
    public var fileURL: URL
    /// The name the server sees; its extension helps the server recognise the format.
    public var filename: String
    public var mimeType: String

    public init(fileURL: URL, filename: String, mimeType: String) {
        self.fileURL = fileURL
        self.filename = filename
        self.mimeType = mimeType
    }
}

/// The server's `GET /api/v1/status`, as far as the app shows it.
public struct ServerStatus: Decodable, Equatable, Sendable {
    public struct Peer: Decodable, Equatable, Sendable {
        /// Stable across renames; older servers may not send it.
        public var id: String?
        public var name: String
        public var accelerator: String?
        public var backend: String?
        /// Transcription speed in multiples of real time, measured by the server; nil until
        /// this computer is benchmarked (or after its backend or the enforced model changed).
        public var score: Double?
        public var working: Bool

        /// The score for reading: "25× real time", "2.5× real time", "not measured yet".
        public var scoreText: String {
            guard let score, score.isFinite, score > 0 else { return "not measured yet" }
            let rounded = score >= 10 ? score.rounded() : (score * 10).rounded() / 10
            // Formatted, not converted to Int: peers report their own benchmark, so a score
            // can exceed Int.max, and Int(_:) would crash the app.
            var number = String(format: "%.1f", rounded)
            if number.hasSuffix(".0") { number.removeLast(2) }
            return "\(number)× real time"
        }
    }

    public struct Policy: Decodable, Equatable, Sendable {
        public var defaultModel: String?
    }

    public var version: String
    public var policy: Policy?
    public var peers: [Peer]

    /// A sentence for the settings screen.
    public var summary: String {
        var text = "Connected to VerbaRelay \(version)."
        switch peers.count {
        case 0:
            text += " No computer is online to transcribe right now."
        case 1:
            text += " 1 computer is online: \(Self.describe(peers[0]))."
        default:
            text += " \(peers.count) computers are online: "
                + peers.map(Self.describe).joined(separator: ", ") + "."
        }
        if let model = policy?.defaultModel, !model.isEmpty {
            text += " Model: \(model)."
        }
        return text
    }

    static func describe(_ peer: Peer) -> String {
        var text = peer.name
        if let backend = peer.backend, !backend.isEmpty { text += " (\(backend))" }
        if peer.working { text += ", busy" }
        return text
    }
}

/// Formats a duration in milliseconds for reading: "42 seconds", "3 minutes 5 seconds".
public enum Durations {
    public static func spoken(ms: UInt64) -> String {
        let total = Int((ms + 500) / 1000)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        var parts: [String] = []
        if hours > 0 { parts.append(hours == 1 ? "1 hour" : "\(hours) hours") }
        if minutes > 0 { parts.append(minutes == 1 ? "1 minute" : "\(minutes) minutes") }
        if seconds > 0 || parts.isEmpty {
            parts.append(seconds == 1 ? "1 second" : "\(seconds) seconds")
        }
        return parts.joined(separator: " ")
    }
}
