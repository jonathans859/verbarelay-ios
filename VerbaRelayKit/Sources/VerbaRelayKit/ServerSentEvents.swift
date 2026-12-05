import Foundation

/// Reads server-sent events line by line: `event:` and `data:` fields, a blank line ends
/// an event, lines starting with `:` are comments (the server's keep-alives).
public struct ServerSentEventParser: Sendable {
    public struct Event: Equatable, Sendable {
        public var name: String
        public var data: String
    }

    private var name = "message"
    private var data: [String] = []

    public init() {}

    /// Feed one line without its line break. Returns an event when the line completes one.
    public mutating func feed(_ line: String) -> Event? {
        var line = line
        if line.hasSuffix("\r") { line.removeLast() }
        if line.isEmpty {
            defer { name = "message"; data = [] }
            return data.isEmpty ? nil : Event(name: name, data: data.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "event": name = String(value)
        case "data": data.append(String(value))
        default: break
        }
        return nil
    }

    /// Call at the end of the stream: returns an event that was not followed by a blank line.
    public mutating func finish() -> Event? {
        feed("")
    }
}

enum EventDecoding {
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private struct Queued: Decodable { var durationMs: UInt64; var parts: Int; var notices: [String]? }
    private struct Notice: Decodable { var message: String }
    private struct Assigned: Decodable { var part: Int; var peer: String }
    private struct SegmentEvent: Decodable { var part: Int; var startMs: UInt64; var endMs: UInt64; var text: String }
    struct Failure: Decodable { var error: String }

    /// Turns a server event into a transcription event. `nil` for unknown events; throws
    /// for an `error` event.
    static func event(_ event: ServerSentEventParser.Event) throws -> TranscriptionEvent? {
        let data = Data(event.data.utf8)
        do {
            switch event.name {
            case "queued":
                let queued = try decoder.decode(Queued.self, from: data)
                return .queued(durationMs: queued.durationMs, parts: queued.parts, notices: queued.notices ?? [])
            case "notice":
                return .notice(try decoder.decode(Notice.self, from: data).message)
            case "assigned":
                let assigned = try decoder.decode(Assigned.self, from: data)
                return .assigned(part: assigned.part, peer: assigned.peer)
            case "segment":
                let segment = try decoder.decode(SegmentEvent.self, from: data)
                return .segment(
                    part: segment.part,
                    Segment(startMs: segment.startMs, endMs: segment.endMs, text: segment.text))
            case "done":
                return .done(try decoder.decode(Transcript.self, from: data))
            case "error":
                let failure = try decoder.decode(Failure.self, from: data)
                throw VerbaRelayError(Sentences.fromServer(failure.error), code: "job_failed")
            default:
                return nil
            }
        } catch let error as VerbaRelayError {
            throw error
        } catch {
            throw VerbaRelayError("The server sent an answer this app cannot read.", code: "bad_event")
        }
    }
}

/// The server writes short lowercase phrases ("no peer could finish the job"); the app
/// reads full sentences.
enum Sentences {
    static func fromServer(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = value.first else { return "The transcription failed." }
        value = first.uppercased() + value.dropFirst()
        if let last = value.last, !".!?".contains(last) { value += "." }
        return value
    }
}
