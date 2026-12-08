#if canImport(Darwin)
import Foundation

/// The real transport, on Apple platforms. (URLSession's streaming API, `bytes(for:)`,
/// does not exist in the open-source Foundation, so this file is Apple-only.)
public struct URLSessionTransport: HTTPTransport {
    let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw VerbaRelayError("The server's answer was not understood.", code: "network")
            }
            return (data, http)
        } catch let error as URLError {
            throw Self.describe(error)
        }
    }

    public func lines(
        _ request: URLRequest, bodyFile: URL?
    ) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        var request = request
        if let bodyFile {
            // Streamed from disk: the body is as large as the recording.
            guard let stream = InputStream(url: bodyFile) else {
                throw VerbaRelayError("The upload could not be prepared.", code: "file")
            }
            request.httpBodyStream = stream
        }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch let error as URLError {
            throw Self.describe(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw VerbaRelayError("The server's answer was not understood.", code: "network")
        }
        let lines = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    // Split on \n ourselves: AsyncBytes.lines skips the blank lines that
                    // end server-sent events.
                    var buffer: [UInt8] = []
                    for try await byte in bytes {
                        if byte == 0x0A {
                            continuation.yield(String(decoding: buffer, as: UTF8.self))
                            buffer.removeAll(keepingCapacity: true)
                        } else {
                            buffer.append(byte)
                        }
                    }
                    if !buffer.isEmpty { continuation.yield(String(decoding: buffer, as: UTF8.self)) }
                    continuation.finish()
                } catch let error as URLError {
                    continuation.finish(throwing: Self.describe(error))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (http, lines)
    }

    public static func describe(_ error: URLError) -> VerbaRelayError {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            VerbaRelayError("The connection was lost.", code: "offline")
        case .cannotFindHost, .dnsLookupFailed:
            VerbaRelayError("The server address could not be found.", code: "unreachable")
        case .cannotConnectToHost:
            VerbaRelayError("Cannot reach the VerbaRelay server.", code: "unreachable")
        case .timedOut:
            VerbaRelayError("The VerbaRelay server stopped answering.", code: "timeout")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            VerbaRelayError("The server's certificate could not be verified.", code: "tls")
        case .cancelled:
            VerbaRelayError("Cancelled.", code: "cancelled")
        default:
            VerbaRelayError("The connection to the VerbaRelay server failed.", code: "network")
        }
    }
}
#endif
