import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// How requests reach the server. The app uses URLSession; tests use a fake.
public protocol HTTPTransport: Sendable {
    /// Sends a request and returns the whole body.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// Sends a request, with its body streamed from `bodyFile` if there is one, and returns
    /// the response body line by line, as it arrives.
    func lines(
        _ request: URLRequest, bodyFile: URL?
    ) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>)
}

/// The VerbaRelay server's API, as far as this app uses it.
public struct VerbaRelayClient: Sendable {
    public let config: ServerConfig
    let transport: HTTPTransport

    public init(config: ServerConfig, transport: HTTPTransport) {
        self.config = config
        self.transport = transport
    }

    /// Checks the address and the token, and lists the computers that are online.
    public func status() async throws -> ServerStatus {
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(makeRequest("status"))
        } catch let error as VerbaRelayError {
            throw error
        } catch {
            throw Self.transportError(error)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw Self.error(status: response.statusCode, body: data)
        }
        do {
            return try EventDecoding.decoder.decode(ServerStatus.self, from: data)
        } catch {
            throw VerbaRelayError(
                "The server answered, but it does not look like VerbaRelay.", code: "bad_response")
        }
    }

    /// Throws when nothing answers at the server's address within `timeout` seconds. Any
    /// answer will do, even a refusal: the upload then gets the same one, with its reason.
    public func checkReachable(timeout: TimeInterval = 5) async throws {
        var request = makeRequest("status")
        request.timeoutInterval = timeout
        do {
            _ = try await transport.send(request)
        } catch {
            throw Self.transportError(error)
        }
    }

    /// Uploads a recording and reports the job's progress until the transcript is done.
    /// `workDirectory` holds the upload body while it is sent; the file is removed at the end.
    public func transcribe(
        _ upload: AudioUpload, options: TranscriptionOptions, workDirectory: URL
    ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
        let transport = self.transport
        var request = makeRequest("transcriptions", method: "POST")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        // Between keep-alives (every 15 seconds) the server is silent; this is the limit
        // for that silence, not for the whole job.
        request.timeoutInterval = 120
        let baseRequest = request

        return AsyncThrowingStream { continuation in
            let task = Task {
                let bodyURL = workDirectory.appendingPathComponent("body-\(UUID().uuidString).multipart")
                defer { try? FileManager.default.removeItem(at: bodyURL) }
                do {
                    let body = try MultipartFile.write(
                        fields: Self.fields(options), upload: upload, to: bodyURL)
                    var request = baseRequest
                    request.setValue(body.contentType, forHTTPHeaderField: "Content-Type")
                    request.setValue(String(body.length), forHTTPHeaderField: "Content-Length")
                    let (response, lines) = try await transport.lines(request, bodyFile: body.url)
                    try await Self.readEvents(response, lines, into: continuation)
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let error as VerbaRelayError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: Self.transportError(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Reads server-sent events into `continuation` until `done`; throws for an `error`
    /// event, a refused request or a stream that ends early.
    static func readEvents(
        _ response: HTTPURLResponse, _ lines: AsyncThrowingStream<String, Error>,
        into continuation: AsyncThrowingStream<TranscriptionEvent, Error>.Continuation
    ) async throws {
        if response.statusCode != 200 {
            var collected = ""
            for try await line in lines { collected += line + "\n" }
            throw error(status: response.statusCode, body: Data(collected.utf8))
        }
        var parser = ServerSentEventParser()
        var finished = false
        func handle(_ event: ServerSentEventParser.Event) throws {
            guard let decoded = try EventDecoding.event(event) else { return }
            continuation.yield(decoded)
            if case .done = decoded { finished = true }
        }
        for try await line in lines {
            try Task.checkCancellation()
            if let event = parser.feed(line) { try handle(event) }
            if finished { break }
        }
        if !finished, let event = parser.finish() { try handle(event) }
        if !finished {
            throw VerbaRelayError(
                "The connection ended before the transcript was complete.", code: "incomplete")
        }
    }

    static func fields(_ options: TranscriptionOptions, stream: Bool = true) -> [(name: String, value: String)] {
        var fields: [(name: String, value: String)] = stream ? [("stream", "true")] : []
        if let language = options.language?.trimmingCharacters(in: .whitespaces), !language.isEmpty {
            fields.append(("language", language))
        }
        if options.translate { fields.append(("translate", "true")) }
        if let peer = options.peer?.trimmingCharacters(in: .whitespaces), !peer.isEmpty {
            fields.append(("peer", peer))
            fields.append(("peer_mode", options.peerFallback ? "prefer" : "require"))
        }
        return fields
    }

    // MARK: Helpers

    func makeRequest(_ path: String, method: String = "GET") -> URLRequest {
        let url = config.baseURL.appendingPathComponent("api/v1").appendingPathComponent(path)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        return request
    }

    /// A sentence for a failed request: the server's own words where it sent some.
    static func error(status: Int, body: Data) -> VerbaRelayError {
        struct Envelope: Decodable { var error: String }
        let serverMessage = (try? JSONDecoder().decode(Envelope.self, from: body)).map {
            Sentences.fromServer($0.error)
        }
        switch status {
        case 401:
            return VerbaRelayError("The server did not accept the API token.", code: "unauthorized")
        case 404:
            return VerbaRelayError("There is no VerbaRelay server at this address.", code: "not_found")
        case 413:
            return VerbaRelayError("The file is larger than the server accepts.", code: "too_large")
        case 429:
            return VerbaRelayError(
                (serverMessage ?? "The server is busy.") + " Try again in a moment.", code: "rate_limited")
        default:
            if let serverMessage { return VerbaRelayError(serverMessage, code: "http_\(status)") }
            return VerbaRelayError("The server answered with status \(status).", code: "http_\(status)")
        }
    }

    static func transportError(_ error: Error) -> VerbaRelayError {
        if let error = error as? VerbaRelayError { return error }
        return VerbaRelayError("The connection to the server failed.", code: "network")
    }
}
