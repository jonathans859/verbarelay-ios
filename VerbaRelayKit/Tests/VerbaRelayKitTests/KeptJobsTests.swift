import Foundation
import Testing

@testable import VerbaRelayKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private let jobID = UUID(uuidString: "0B9C7E57-5D2A-4C1E-9F00-8D7A1B2C3D4E")!

@Test func keptUploadCarriesTheJobIDAndDoesNotStream() throws {
    let (client, upload, dir) = try setUp(FakeTransport(status: 202, body: ""))
    let bodyURL = dir.appendingPathComponent("body.multipart")
    let request = try client.keptUploadRequest(
        upload, options: .init(language: "de"), jobID: jobID, bodyURL: bodyURL)
    #expect(request.httpMethod == "POST")
    #expect(request.url?.absoluteString == "https://vr.example.com/api/v1/transcriptions")
    #expect(request.value(forHTTPHeaderField: "VerbaRelay-Job-Id") == jobID.uuidString)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
    let body = String(decoding: try Data(contentsOf: bodyURL), as: UTF8.self)
    #expect(body.contains("name=\"language\""))
    #expect(!body.contains("name=\"stream\""))
    #expect(body.contains("AUDIO"))
    #expect(request.value(forHTTPHeaderField: "Content-Length") == String(body.utf8.count))
}

@Test func aChosenComputerIsPreferredOrRequired() {
    func fields(_ options: TranscriptionOptions) -> [String] {
        VerbaRelayClient.fields(options, stream: false).map { "\($0.name)=\($0.value)" }
    }
    #expect(fields(.init(language: "de")) == ["language=de"])
    #expect(fields(.init(peer: "7f3c")) == ["peer=7f3c", "peer_mode=prefer"])
    #expect(fields(.init(peer: "7f3c", peerFallback: false)) == ["peer=7f3c", "peer_mode=require"])
    #expect(fields(.init(peer: "  ")) == [])
}

@Test func peersCarryTheirIDs() throws {
    let json = #"{"version":"0.1.0","peers":[{"id":"7f3c","name":"desk","accelerator":"cuda","backend":"cuda","working":false}]}"#
    let status = try EventDecoding.decoder.decode(ServerStatus.self, from: Data(json.utf8))
    #expect(status.peers.first?.id == "7f3c")
    let old = #"{"version":"0.1.0","peers":[{"name":"desk","working":true}]}"#
    #expect(try EventDecoding.decoder.decode(ServerStatus.self, from: Data(old.utf8)).peers.first?.id == nil)
}

@Test func peersCarryTheirScores() throws {
    let json = #"{"version":"0.1.0","peers":[{"id":"a","name":"desk","score":25.37,"working":false},{"id":"b","name":"laptop","score":2.54,"working":false},{"id":"c","name":"old","score":3.0,"working":false},{"id":"d","name":"new","score":null,"working":false},{"id":"e","name":"older","working":false}]}"#
    let peers = try EventDecoding.decoder.decode(ServerStatus.self, from: Data(json.utf8)).peers
    #expect(peers[0].score == 25.37)
    #expect(peers.map(\.scoreText) == [
        "25× real time", "2.5× real time", "3× real time", "not measured yet", "not measured yet",
    ])
}

/// A peer reports its own benchmark: audio_ms = u64::MAX over processing_ms 0 makes the
/// server store a score past Int.max. Formatting it must not crash.
@Test func aHugeScoreStillFormats() throws {
    let json = #"{"version":"0.1.0","peers":[{"id":"a","name":"forged","score":1.8446744073709552e19,"working":false}]}"#
    let peer = try #require(try EventDecoding.decoder.decode(ServerStatus.self, from: Data(json.utf8)).peers.first)
    #expect(peer.scoreText == "18446744073709551616× real time")
}

@Test func resultAndStopRequestsNameTheJob() throws {
    let (client, _, _) = try setUp(FakeTransport(status: 200, body: ""))
    let path = "https://vr.example.com/api/v1/transcriptions/\(jobID.uuidString)"
    #expect(client.resultRequest(jobID: jobID, wait: true).url?.absoluteString == path + "?wait=true")
    #expect(client.resultRequest(jobID: jobID, wait: false).url?.absoluteString == path)
    let stop = client.stopRequest(jobID: jobID)
    #expect(stop.httpMethod == "DELETE")
    #expect(stop.url?.absoluteString == path)
}

@Test func jobStateIsReadWithTheSpacesBeforeIt() throws {
    let done = """
               {"id":"x","status":"done","transcript":{"id":"j","text":" Hallo.","language":"de","model":null,\
    "duration_ms":1000,"words":1,"parts":1,"segments":[{"start_ms":0,"end_ms":900,"text":" Hallo."}],"notices":[]}}

    """
    guard case .done(let transcript) = try VerbaRelayClient.jobState(status: 200, body: Data(done.utf8)) else {
        Issue.record("expected done")
        return
    }
    #expect(transcript.cleanText == "Hallo.")
    #expect(transcript.segments.count == 1)

    let failed = #"{"id":"x","status":"failed","error":"no peer could finish the job"}"#
    #expect(try VerbaRelayClient.jobState(status: 200, body: Data(failed.utf8))
        == .failed(VerbaRelayError("No peer could finish the job.", code: "job_failed")))
    #expect(try VerbaRelayClient.jobState(status: 202, body: Data(#"{"status":"queued"}"#.utf8)) == .queued)
    #expect(try VerbaRelayClient.jobState(status: 200, body: Data(#"{"status":"running"}"#.utf8)) == .running)
    #expect(try VerbaRelayClient.jobState(status: 200, body: Data(#"  {"status":"unknown"}"#.utf8)) == .unknown)
    #expect(try VerbaRelayClient.jobState(status: 404, body: Data()) == .unknown)
    #expect(throws: VerbaRelayError.self) {
        try VerbaRelayClient.jobState(status: 200, body: Data("   ".utf8))
    }
    #expect(throws: VerbaRelayError.self) {
        try VerbaRelayClient.jobState(status: 401, body: Data())
    }
}

@Test func jobStateIsAskedForOnce() async throws {
    let transport = FakeTransport(status: 200, body: #"{"id":"x","status":"running"}"#)
    let (client, _, _) = try setUp(transport)
    #expect(try await client.jobState(jobID: jobID) == .running)
    #expect(transport.lastRequest.value?.url?.query == nil)
    let (missing, _, _) = try setUp(FakeTransport(status: 404, body: #"{"error":"there is no job with this id"}"#))
    #expect(try await missing.jobState(jobID: jobID) == .unknown)
}

@Test func uploadAnswersAreErrorsOnlyWhenRefused() {
    #expect(VerbaRelayClient.uploadError(status: 202, body: Data()) == nil)
    #expect(VerbaRelayClient.uploadError(status: 413, body: Data())?.code == "too_large")
    #expect(VerbaRelayClient.uploadError(status: 401, body: Data())?.code == "unauthorized")
}

@Test func eventsOfAKeptJobAreFollowedWithoutAnUpload() async throws {
    let transport = FakeTransport(status: 200, body: """
    : keep-alive

    event: queued
    data: {"job_id":"j","duration_ms":1000,"parts":1,"notices":[]}

    event: segment
    data: {"part":0,"start_ms":0,"end_ms":900,"text":" Hallo."}

    event: done
    data: {"id":"j","text":" Hallo.","language":"de","model":null,"duration_ms":1000,"words":1,"parts":1,"segments":[],"notices":[]}

    """)
    let (client, _, _) = try setUp(transport)
    var names: [String] = []
    for try await event in client.events(jobID: jobID) {
        switch event {
        case .queued: names.append("queued")
        case .segment: names.append("segment")
        case .done: names.append("done")
        default: names.append("other")
        }
    }
    #expect(names == ["queued", "segment", "done"])
    #expect(transport.lastRequest.value?.httpMethod == "GET")
    #expect(transport.lastRequest.value?.url?.path == "/api/v1/transcriptions/\(jobID.uuidString)/events")
    #expect(transport.lastBody.value == nil)
}

@Test func aFailedKeptJobEndsItsEventsWithTheReason() async throws {
    let transport = FakeTransport(status: 200, body: """
    event: error
    data: {"error":"the job was stopped"}

    """)
    let (client, _, _) = try setUp(transport)
    await #expect(throws: VerbaRelayError("The job was stopped.", code: "job_failed")) {
        for try await _ in client.events(jobID: jobID) {}
    }
}
