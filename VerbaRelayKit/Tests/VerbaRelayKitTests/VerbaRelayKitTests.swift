import Foundation
import Testing

@testable import VerbaRelayKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: Addresses

@Test func addressesAreNormalized() {
    func url(_ text: String) -> String? { try? ServerConfig.normalizedURL(text).get().absoluteString }
    #expect(url("transcribe.example.com:8443") == "https://transcribe.example.com:8443")
    #expect(url(" https://transcribe.example.com:8443/ ") == "https://transcribe.example.com:8443")
    #expect(url("https://example.com/vr/api/v1") == "https://example.com/vr")
    #expect(url("https://example.com/v1") == "https://example.com")
    #expect(url("https://example.com/api/v1/transcriptions") == "https://example.com")
    #expect(url("http://example.com") == nil)
    #expect(url("") == nil)
    if case .failure(let error) = ServerConfig.normalizedURL("http://example.com") {
        #expect(error.message == "The address must start with https://.")
    }
}

// MARK: Server-sent events

@Test func parserReadsEvents() {
    var parser = ServerSentEventParser()
    #expect(parser.feed(":") == nil)
    #expect(parser.feed("event: segment") == nil)
    #expect(parser.feed("data: {\"part\":0}\r") == nil)
    #expect(parser.feed("") == .init(name: "segment", data: "{\"part\":0}"))
    #expect(parser.feed("") == nil)
    #expect(parser.feed("data: a") == nil)
    #expect(parser.feed("data: b") == nil)
    #expect(parser.finish() == .init(name: "message", data: "a\nb"))
}

@Test func serverErrorsBecomeSentences() throws {
    let event = ServerSentEventParser.Event(name: "error", data: "{\"error\":\"no peer could finish the job\"}")
    #expect(throws: VerbaRelayError("No peer could finish the job.", code: "job_failed")) {
        _ = try EventDecoding.event(event)
    }
    #expect(try EventDecoding.event(.init(name: "something-new", data: "{}")) == nil)
}

// MARK: Upload body

@Test func multipartBodyIsWrittenToDisk() throws {
    let dir = try temporaryDirectory()
    let audio = dir.appendingPathComponent("memo.m4a")
    try Data("AUDIO".utf8).write(to: audio)
    let upload = AudioUpload(fileURL: audio, filename: "Memo \"1\".m4a", mimeType: "audio/mp4")
    let body = try MultipartFile.write(
        fields: [("stream", "true"), ("language", "de")], upload: upload,
        to: dir.appendingPathComponent("body"), boundary: "B")
    let text = String(decoding: try Data(contentsOf: body.url), as: UTF8.self)
    #expect(text == """
        --B\r
        Content-Disposition: form-data; name="stream"\r
        \r
        true\r
        --B\r
        Content-Disposition: form-data; name="language"\r
        \r
        de\r
        --B\r
        Content-Disposition: form-data; name="file"; filename="Memo %221%22.m4a"\r
        Content-Type: audio/mp4\r
        \r
        AUDIO\r
        --B--\r

        """)
    #expect(body.length == Int64(text.utf8.count))
    #expect(body.contentType == "multipart/form-data; boundary=B")
}

@Test func emptyAudioIsRefused() throws {
    let dir = try temporaryDirectory()
    let audio = dir.appendingPathComponent("empty.wav")
    try Data().write(to: audio)
    let upload = AudioUpload(fileURL: audio, filename: "empty.wav", mimeType: "audio/wav")
    #expect(throws: VerbaRelayError("The audio file is empty.", code: "empty")) {
        _ = try MultipartFile.write(fields: [], upload: upload, to: dir.appendingPathComponent("body"))
    }
}

@Test func optionsBecomeFields() {
    #expect(VerbaRelayClient.fields(.init()).map(\.name) == ["stream"])
    let fields = VerbaRelayClient.fields(.init(language: "de", translate: true))
    #expect(fields.map(\.name) == ["stream", "language", "translate"])
    #expect(fields.map(\.value) == ["true", "de", "true"])
}

// MARK: Transcription stream

@Test func transcriptionStreamsEventsUntilDone() async throws {
    let transport = FakeTransport(status: 200, body: """
        event: queued
        data: {"job_id":"j","duration_ms":61000,"parts":2,"notices":[]}

        :

        event: assigned
        data: {"part":0,"peer":"desk"}

        event: segment
        data: {"part":0,"start_ms":0,"end_ms":4000,"text":" Hello there."}

        event: done
        data: {"id":"j","text":" Hello there.","language":"en","model":"large-v3-turbo","duration_ms":61000,"words":2,"parts":2,"segments":[{"start_ms":0,"end_ms":4000,"text":" Hello there."}],"notices":[]}

        """)
    let (client, upload, dir) = try setUp(transport)
    var events: [TranscriptionEvent] = []
    for try await event in client.transcribe(upload, options: .init(language: "en"), workDirectory: dir) {
        events.append(event)
    }
    #expect(events.count == 4)
    #expect(events[0] == .queued(durationMs: 61000, parts: 2, notices: []))
    #expect(events[1] == .assigned(part: 0, peer: "desk"))
    #expect(events[2] == .segment(part: 0, Segment(startMs: 0, endMs: 4000, text: " Hello there.")))
    guard case .done(let transcript) = events[3] else {
        Issue.record("no transcript")
        return
    }
    #expect(transcript.cleanText == "Hello there.")
    #expect(transcript.model == "large-v3-turbo")

    let request = try #require(transport.lastRequest.value)
    #expect(request.url?.absoluteString == "https://vr.example.com/api/v1/transcriptions")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
    let sent = String(decoding: try #require(transport.lastBody.value), as: UTF8.self)
    #expect(sent.contains("name=\"language\"\r\n\r\nen\r\n"))
    #expect(sent.contains("AUDIO"))
    // The upload body is removed afterwards; only the audio file stays.
    let left = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    #expect(left == ["memo.m4a"])
}

@Test func rejectedTokenIsExplained() async throws {
    let transport = FakeTransport(status: 401, body: "{\"error\":\"missing or invalid token\"}")
    let (client, upload, dir) = try setUp(transport)
    await #expect(throws: VerbaRelayError("The server did not accept the API token.", code: "unauthorized")) {
        for try await _ in client.transcribe(upload, options: .init(), workDirectory: dir) {}
    }
}

@Test func failedJobIsExplained() async throws {
    let transport = FakeTransport(status: 200, body: """
        event: queued
        data: {"job_id":"j","duration_ms":1000,"parts":1,"notices":[]}

        event: error
        data: {"error":"no peer could finish the job"}

        """)
    let (client, upload, dir) = try setUp(transport)
    var received = 0
    await #expect(throws: VerbaRelayError("No peer could finish the job.", code: "job_failed")) {
        for try await _ in client.transcribe(upload, options: .init(), workDirectory: dir) { received += 1 }
    }
    #expect(received == 1)
}

@Test func truncatedStreamIsAnError() async throws {
    let transport = FakeTransport(status: 200, body: "event: queued\ndata: {\"duration_ms\":1,\"parts\":1}\n\n")
    let (client, upload, dir) = try setUp(transport)
    await #expect(throws: VerbaRelayError(
        "The connection ended before the transcript was complete.", code: "incomplete")) {
        for try await _ in client.transcribe(upload, options: .init(), workDirectory: dir) {}
    }
}

// MARK: Status

@Test func statusIsSummarized() async throws {
    let transport = FakeTransport(status: 200, body: """
        {"version":"0.9.0","policy":{"enforce":true,"default_model":"large-v3-turbo","allow_request_override":false,"allowed_models":[]},
         "peers":[{"id":"1","name":"desk","accelerator":"RTX 4070","backend":"cuda","score":31.5,"working":false,"models":[]},
                  {"id":"2","name":"laptop","accelerator":null,"backend":"cpu","score":null,"working":true,"models":[]}]}
        """)
    let client = VerbaRelayClient(
        config: ServerConfig(baseURL: URL(string: "https://vr.example.com")!, token: "secret"),
        transport: transport)
    let status = try await client.status()
    #expect(status.summary
        == "Connected to VerbaRelay 0.9.0. 2 computers are online: desk (cuda), laptop (cpu), busy. Model: large-v3-turbo.")
    #expect(transport.lastRequest.value?.url?.absoluteString == "https://vr.example.com/api/v1/status")
}

@Test func statusWithoutPeers() throws {
    let status = ServerStatus(version: "1.0", policy: nil, peers: [])
    #expect(status.summary == "Connected to VerbaRelay 1.0. No computer is online to transcribe right now.")
}

// MARK: Reading

// MARK: Timing

@Test func wordTimesAreEstimatedInsideSegments() {
    let words = TimedWord.words(from: [
        Segment(startMs: 1000, endMs: 2000, text: " Hello world"),
        Segment(startMs: 2000, endMs: 4000, text: " Again."),
    ])
    #expect(words.map(\.text) == ["Hello", "world", "Again."])
    // " Hello world" is 12 characters: "Hello" starts at 1, "world" at 7.
    #expect(words.map(\.startMs) == [1083, 1583, 2285])
    #expect(!words[0].endsSentence)
    #expect(words[2].endsSentence)
    #expect(TimedWord(text: "done.\"", startMs: 0).endsSentence)
}

@Test func paragraphTimesFollowTheWords() {
    let words = [
        TimedWord(text: "Grüße", startMs: 100), TimedWord(text: "an", startMs: 500),
        TimedWord(text: "alle.", startMs: 900),
    ]
    let paragraph = TimedParagraph(words: words[...])
    #expect(paragraph.text == "Grüße an alle.")
    #expect(paragraph.anchors.map(\.location) == [0, 6, 9])
    #expect(paragraph.time(at: 0) == 100)
    #expect(paragraph.time(at: 7) == 500)
    #expect(paragraph.time(at: 13) == 900)
    #expect(paragraph.startMs == 100)
}

// MARK: Clean-up

@Test func cleanupMayOnlyFixPunctuation() {
    let original = "hello how are you i am fine thanks"
    #expect(Polishing.accept(original: original, cleaned: "Hello, how are you? I am fine, thanks."))
    #expect(!Polishing.accept(original: original, cleaned: "Hi! How's it going? Great."))
    #expect(!Polishing.accept(original: "ich bin heute in berlin", cleaned: "I am in Berlin today."))
    #expect(!Polishing.accept(original: original, cleaned: "  "))
    #expect(Polishing.similarity(original: "a b c d", cleaned: "a b c d") == 1)
}

@Test func onlyPunctuationAndCaseAreTaken() {
    let original = [
        TimedWord(text: "hello", startMs: 0), TimedWord(text: "how", startMs: 400),
        TimedWord(text: "are", startMs: 600), TimedWord(text: "you", startMs: 800),
    ]
    #expect(Polishing.transfer(cleaned: "Hello, how are you?", onto: original[...]) == [
        TimedWord(text: "Hello,", startMs: 0), TimedWord(text: "how", startMs: 400),
        TimedWord(text: "are", startMs: 600), TimedWord(text: "you?", startMs: 800),
    ])
    // Replaced, added and split words are ignored: the original words stay, with their times.
    let changed = Polishing.transfer(cleaned: "Hi, how are you doing? Ah re", onto: original[...])
    #expect(changed.map(\.text) == ["hello", "how", "are", "you"])
    #expect(changed.map(\.startMs) == [0, 400, 600, 800])
    // Apostrophes and capitals are punctuation and case.
    let german = [TimedWord(text: "dont", startMs: 0), TimedWord(text: "berlin", startMs: 5)]
    #expect(Polishing.transfer(cleaned: "Don't Berlin.", onto: german[...]).map(\.text) == ["Don't", "Berlin."])
}

@Test func instructionsNameTheLanguage() {
    #expect(Polishing.cleanupInstructions(language: "German").contains("The transcript is in German"))
    #expect(!Polishing.cleanupInstructions(language: nil).contains("transcript is in"))
    #expect(Polishing.summaryInstructions(language: "German").contains("Write the summary in German"))
}

@Test func cleanupChunksStayBelowTheLimit() {
    let sentence = (0..<9).map { TimedWord(text: "word\($0)", startMs: 0) } + [TimedWord(text: "end.", startMs: 0)]
    let words = Array(repeating: sentence, count: 40).flatMap { $0 }
    let chunks = Polishing.chunks(words)
    #expect(chunks.allSatisfy { TimedParagraph(words: $0).text.count <= 1200 })
    #expect(chunks.allSatisfy { $0.last?.endsSentence == true })
    #expect(chunks.map(\.count).reduce(0, +) == words.count)
}

@Test func recordsSurviveSaving() throws {
    let record = TranscriptRecord(
        title: "Memo.m4a", audioFilename: "Memo.m4a", durationMs: 5000, language: "de",
        model: "large-v3-turbo", source: .server, translated: false,
        words: [TimedWord(text: "Hallo.", startMs: 0)], polished: true, summary: "Ein Gruß.")
    let data = try JSONEncoder().encode(record)
    #expect(try JSONDecoder().decode(TranscriptRecord.self, from: data) == record)
    #expect(record.text == "Hallo.")
    #expect(record.paragraphs.map(\.text) == ["Hallo."])
}

@Test func paragraphsAreShort() {
    // Whisper segments do not follow sentences: one sentence spans two segments here.
    let segments = [
        Segment(startMs: 0, endMs: 0, text: " First sentence here. Second one"),
        Segment(startMs: 0, endMs: 0, text: " goes on. Third."),
        Segment(startMs: 0, endMs: 0, text: " Fourth sentence."),
    ]
    #expect(Paragraphs.group(segments, target: 30, limit: 60)
        == ["First sentence here. Second one goes on.", "Third. Fourth sentence."])
    // Everything fits into one short paragraph.
    #expect(Paragraphs.group(segments) == ["First sentence here. Second one goes on. Third. Fourth sentence."])
    #expect(Paragraphs.group([Segment(startMs: 0, endMs: 0, text: "  ")]).isEmpty)
}

@Test func paragraphsNeverPassTheLimit() {
    // Many sentences: no paragraph grows past the limit, none is cut mid-sentence.
    let sentence = "This sentence is exactly fifty characters long ok."
    let many = (0..<20).map { _ in Segment(startMs: 0, endMs: 0, text: " " + sentence) }
    let paragraphs = Paragraphs.group(many)
    #expect(paragraphs.allSatisfy { $0.count <= 350 && $0.hasSuffix(".") })
    #expect(paragraphs.joined(separator: " ") == Array(repeating: sentence, count: 20).joined(separator: " "))
    // No punctuation at all: cut between words.
    let runOn = (0..<100).map { _ in Segment(startMs: 0, endMs: 0, text: " and then") }
    let pieces = Paragraphs.group(runOn)
    #expect(pieces.count == 3)
    #expect(pieces.allSatisfy { $0.count <= 350 && !$0.hasPrefix(" ") && !$0.hasSuffix(" ") })
}

@Test func durationsAreSpoken() {
    #expect(Durations.spoken(ms: 0) == "0 seconds")
    #expect(Durations.spoken(ms: 1_000) == "1 second")
    #expect(Durations.spoken(ms: 185_400) == "3 minutes 5 seconds")
    #expect(Durations.spoken(ms: 3_600_000) == "1 hour")
}

// MARK: Helpers

final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T?
    var value: T? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

struct FakeTransport: HTTPTransport {
    let status: Int
    let body: String
    let lastRequest = Box<URLRequest>()
    let lastBody = Box<Data>()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lastRequest.value = request
        return (Data(body.utf8), response(request))
    }

    func lines(
        _ request: URLRequest, bodyFile: URL?
    ) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        lastRequest.value = request
        lastBody.value = try bodyFile.map { try Data(contentsOf: $0) }
        let lines = body.components(separatedBy: "\n")
        let stream = AsyncThrowingStream<String, Error> { continuation in
            for line in lines { continuation.yield(line) }
            continuation.finish()
        }
        return (response(request), stream)
    }

    private func response(_ request: URLRequest) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
    }
}

func temporaryDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vrk-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

func setUp(_ transport: FakeTransport) throws -> (VerbaRelayClient, AudioUpload, URL) {
    let dir = try temporaryDirectory()
    let audio = dir.appendingPathComponent("memo.m4a")
    try Data("AUDIO".utf8).write(to: audio)
    let client = VerbaRelayClient(
        config: ServerConfig(baseURL: URL(string: "https://vr.example.com")!, token: "secret"),
        transport: transport)
    return (client, AudioUpload(fileURL: audio, filename: "memo.m4a", mimeType: "audio/mp4"), dir)
}

@Test func changedWordsAreCounted() {
    let original = ["hello", "locatification", "works"].map { TimedWord(text: $0, startMs: 0) }
    let punctuated = ["Hello,", "Locatification", "works."].map { TimedWord(text: $0, startMs: 0) }
    let changed = ["Hello,", "Locatizitation", "works."].map { TimedWord(text: $0, startMs: 0) }
    #expect(Polishing.changedWords(original: original, polished: punctuated) == 0)
    #expect(Polishing.changedWords(original: original, polished: changed) == 1)
    // The transfer can never produce a changed word, whatever the model answers.
    let transferred = Polishing.transfer(cleaned: "Hello, Locatizitation works.", onto: original[...])
    #expect(Polishing.changedWords(original: original, polished: transferred) == 0)
    #expect(transferred.map(\.text) == ["Hello,", "locatification", "works."])
    var record = TranscriptRecord(
        title: "a", audioFilename: nil, durationMs: 0, language: "en", model: nil, source: .server,
        translated: false, words: changed, polished: true, transcribedWords: original)
    #expect(record.changedWordCount == 1)
    record.transcribedWords = nil
    #expect(record.changedWordCount == 0)
}

// MARK: Several recordings

@Test func recordingsAreNumberedInThePrompt() {
    let prompt = Polishing.recordingsPrompt(["About the trip.", "About the budget."], first: 3)
    #expect(prompt.hasPrefix("These are 2 separate recordings"))
    #expect(prompt.contains("Recording 3:\nAbout the trip."))
    #expect(prompt.contains("Recording 4:\nAbout the budget."))
}

@Test func summaryInstructionsAskForKeyPointsOnly() {
    let instructions = Polishing.summaryInstructions(language: nil)
    #expect(instructions.contains("Only state what was actually said"))
    #expect(instructions.contains("do not tell it as a story"))
}

@Test func summariesAreTidiedIntoPlainPoints() {
    let answer = """
    **Key points:**

    1. Meeting moved to **Friday**, 10 am.
    * Anna sends the budget.
    • Open question: which room?
    ## Next steps
    - Call the landlord
    """
    #expect(Polishing.tidySummary(answer) == """
    - Meeting moved to Friday, 10 am.
    - Anna sends the budget.
    - Open question: which room?
    - Next steps
    - Call the landlord
    """)
    // Lines without a marker still become points; a number that isn't a list item stays.
    #expect(Polishing.tidySummary("Rent is 900 euros.\n2026 budget approved.") == "- Rent is 900 euros.\n- 2026 budget approved.")
}

@Test func recordingGroupsStayBelowTheLimit() {
    let texts = ["aaaa", "bbbb", "cccc", "dd", String(repeating: "e", count: 20)]
    let groups = Polishing.groups(texts, limit: 10)
    #expect(groups == [["aaaa", "bbbb"], ["cccc", "dd"], [String(repeating: "e", count: 10)]])
    #expect(Polishing.groups([], limit: 10).isEmpty)
    #expect(Polishing.groups(["a", "b"]) == [["a", "b"]])
}

@Test func mainLanguageIsTheMostCommon() {
    #expect(Polishing.mainLanguage(["de", "en", "de", ""]) == "de")
    #expect(Polishing.mainLanguage(["en", "de"]) == "en")
    #expect(Polishing.mainLanguage(["", ""]) == "")
}
