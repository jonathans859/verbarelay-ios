import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where a job the server keeps stands, from `GET /api/v1/transcriptions/{id}`.
public enum KeptJobState: Equatable, Sendable {
    /// Uploaded; no computer has started yet.
    case queued
    case running
    case done(Transcript)
    case failed(VerbaRelayError)
    /// The server doesn't know the job: the upload never arrived, or it ended more than an
    /// hour ago.
    case unknown
}

/// Jobs the server keeps when the phone disconnects. The phone picks the job's id and
/// sends it in a header with the upload; the server then runs the job to the end whoever
/// listens, keeps the result for an hour, and never starts a second job for the same id.
/// That lets iOS's background transfer service do the upload and wait for the result
/// while the app is closed or the phone locked.
extension VerbaRelayClient {
    public static let jobIDHeader = "VerbaRelay-Job-Id"

    /// The upload of a kept job, for a background upload task: writes the request body to
    /// `bodyURL` and returns the request to send it with. The server answers 202 right away.
    public func keptUploadRequest(
        _ upload: AudioUpload, options: TranscriptionOptions, jobID: UUID, bodyURL: URL
    ) throws -> URLRequest {
        let body = try MultipartFile.write(fields: Self.fields(options, stream: false), upload: upload, to: bodyURL)
        var request = makeRequest("transcriptions", method: "POST")
        request.setValue(body.contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(String(body.length), forHTTPHeaderField: "Content-Length")
        request.setValue(jobID.uuidString, forHTTPHeaderField: Self.jobIDHeader)
        // A server without kept jobs answers only when the transcript is done, silent
        // until then; one with them answers at once.
        request.timeoutInterval = 3600
        return request
    }

    /// Asks for a kept job's state. With `wait`, the server answers once the job has ended,
    /// sending a space every 15 seconds until then, and waits for an upload still on its
    /// way: one request covers the whole job, which suits a background download task.
    public func resultRequest(jobID: UUID, wait: Bool) -> URLRequest {
        var request = makeRequest("transcriptions/\(jobID.uuidString)")
        if wait, let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = [URLQueryItem(name: "wait", value: "true")]
            request.url = components.url
        }
        // A limit on silence between the server's spaces, not on the whole job.
        request.timeoutInterval = 120
        return request
    }

    /// Asks once where a kept job stands, without waiting.
    public func jobState(jobID: UUID) async throws -> KeptJobState {
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(resultRequest(jobID: jobID, wait: false))
        } catch {
            throw Self.transportError(error)
        }
        return try Self.jobState(status: response.statusCode, body: data)
    }

    /// Stops a kept job on the server: disconnecting doesn't.
    public func stopRequest(jobID: UUID) -> URLRequest {
        makeRequest("transcriptions/\(jobID.uuidString)", method: "DELETE")
    }

    /// Stops a kept job; failures are ignored (the job then runs to its end on the server).
    public func stop(jobID: UUID) async {
        _ = try? await transport.send(stopRequest(jobID: jobID))
    }

    /// A kept job's events, from its first one, then live, until `done` (or an error). The
    /// server waits for an upload still on its way. Disconnecting stops nothing.
    public func events(jobID: UUID) -> AsyncThrowingStream<TranscriptionEvent, Error> {
        let transport = self.transport
        var request = makeRequest("transcriptions/\(jobID.uuidString)/events")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 120
        let finalRequest = request
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (response, lines) = try await transport.lines(finalRequest, bodyFile: nil)
                    try await Self.readEvents(response, lines, into: continuation)
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: Self.transportError(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// What a finished upload request's answer means: nil when the server took the job.
    public static func uploadError(status: Int, body: Data) -> VerbaRelayError? {
        (200..<300).contains(status) ? nil : error(status: status, body: body)
    }

    /// Reads the answer to `resultRequest` (or to the upload), with any spaces before it.
    public static func jobState(status: Int, body: Data) throws -> KeptJobState {
        if status == 404 { return .unknown }
        guard (200..<300).contains(status) else { throw error(status: status, body: body) }
        struct Answer: Decodable {
            var status: String
            var transcript: Transcript?
            var error: String?
        }
        guard let answer = try? EventDecoding.decoder.decode(Answer.self, from: body) else {
            throw VerbaRelayError("The server sent an answer this app cannot read.", code: "bad_response")
        }
        switch answer.status {
        case "queued":
            return .queued
        case "running":
            return .running
        case "done":
            guard let transcript = answer.transcript else {
                throw VerbaRelayError("The server sent an answer this app cannot read.", code: "bad_response")
            }
            return .done(transcript)
        case "failed":
            return .failed(VerbaRelayError(Sentences.fromServer(answer.error ?? ""), code: "job_failed"))
        default:
            return .unknown
        }
    }
}
