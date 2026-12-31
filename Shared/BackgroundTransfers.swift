import Foundation
import VerbaRelayKit

/// How a kept server job ended.
enum KeptOutcome: Equatable {
    case done(Transcript)
    case failed(VerbaRelayError)
}

/// Hands a server job to iOS's background transfer service: the upload, and a request that
/// waits for the result. iOS carries both on with the share sheet closed, the app
/// suspended or the phone locked, and wakes the app when they finish.
///
/// Two tasks per job, both started while the user is looking (tasks started in the
/// background may be postponed by iOS for a long time):
/// - the upload, with the job's id in a header; the server answers 202 at once and keeps
///   the job running whoever listens;
/// - `GET /api/v1/transcriptions/{id}?wait=true`, a download whose answer comes when the
///   job has ended.
///
/// A server without kept jobs ignores the header: it answers the upload with the whole
/// transcript once done (the background service holds that connection open meanwhile) and
/// doesn't know the result address (404). Both answers are understood.
///
/// The app uses one session; the share extension one per job, so that it never holds a
/// session the app wants (iOS lets only one process connect to a session at a time). When
/// the extension is gone, iOS hands its session's events to the app.
final class BackgroundTransfers: NSObject, URLSessionDataDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = BackgroundTransfers()

    private static let base = "com.jonathan859.verbarelay"
    private static let appSession = "\(base).transfers"
    private static let isExtension = Bundle.main.bundlePath.hasSuffix(".appex")

    private let lock = NSLock()
    private var sessions: [String: URLSession] = [:]
    /// Response bodies by task, as they arrive.
    private var bodies: [String: Data] = [:]
    private var finishHandlers: [String: () -> Void] = [:]
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "VerbaRelay background transfers"
        return queue
    }()

    /// The session a new job belongs to, in this process.
    static func sessionIdentifier(for jobID: UUID) -> String {
        isExtension ? "\(base).share.\(jobID.uuidString)" : appSession
    }

    // MARK: Sessions

    private func session(_ identifier: String) -> URLSession {
        lock.lock()
        defer { lock.unlock() }
        if let session = sessions[identifier] { return session }
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        // Required for a session an extension starts; shared so the app can take it over.
        configuration.sharedContainerIdentifier = HistoryStore.group
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        // Up to five jobs side by side, each with an upload and a waiting result request:
        // more than the default of six connections, or uploads would queue behind waits.
        configuration.httpMaximumConnectionsPerHost = 2 * ParallelLimit.range.upperBound + 2
        // A limit on silence, not on the job. The result request sets its own, shorter one
        // (the server sends a space every 15 seconds); a server without kept jobs is
        // silent on the upload until the transcript is done.
        configuration.timeoutIntervalForRequest = 3600
        configuration.timeoutIntervalForResource = 6 * 3600
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        sessions[identifier] = session
        return session
    }

    /// Reconnects the app's own session at launch, so events of tasks started before the
    /// app was last closed are delivered.
    func connect() {
        guard !Self.isExtension else { return }
        _ = session(Self.appSession)
    }

    /// iOS woke the app for a session's events (`handleEventsForBackgroundURLSession`).
    /// `completion` is called once they are all handled.
    func reconnect(_ identifier: String, completion: @escaping () -> Void) {
        lock.lock()
        finishHandlers[identifier] = completion
        lock.unlock()
        _ = session(identifier)
    }

    // MARK: Jobs

    /// Writes the upload body and starts both tasks.
    func start(_ job: KeptJob, client: VerbaRelayClient) throws {
        let request = try client.keptUploadRequest(
            job.upload, options: job.options, jobID: job.id, bodyURL: job.bodyURL)
        let session = session(job.session)
        let upload = session.uploadTask(with: request, fromFile: job.bodyURL)
        upload.taskDescription = Kind.upload.describe(job.id)
        let result = session.downloadTask(with: client.resultRequest(jobID: job.id, wait: true))
        result.taskDescription = Kind.result.describe(job.id)
        upload.resume()
        result.resume()
    }

    /// Cancels whatever of a job's tasks is still running in this process's sessions.
    func cancel(_ jobID: UUID) {
        lock.lock()
        let open = Array(sessions.values)
        lock.unlock()
        for session in open {
            session.getAllTasks { tasks in
                for task in tasks where Kind.parse(task.taskDescription)?.1 == jobID {
                    task.cancel()
                }
            }
        }
    }

    // MARK: Delegate

    private enum Kind: String {
        case upload, result

        func describe(_ id: UUID) -> String { "\(rawValue) \(id.uuidString)" }

        static func parse(_ description: String?) -> (Kind, UUID)? {
            let parts = description?.split(separator: " ") ?? []
            guard parts.count == 2, let kind = Kind(rawValue: String(parts[0])),
                  let id = UUID(uuidString: String(parts[1])) else { return nil }
            return (kind, id)
        }
    }

    private func key(_ session: URLSession, _ task: URLSessionTask) -> String {
        "\(session.configuration.identifier ?? "")/\(task.taskIdentifier)"
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let key = key(session, dataTask)
        lock.lock()
        bodies[key, default: Data()].append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file is gone when this returns. The answer is small: a transcript's JSON.
        let data = (try? Data(contentsOf: location)) ?? Data()
        let key = key(session, downloadTask)
        lock.lock()
        bodies[key] = data
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let key = key(session, task)
        lock.lock()
        let body = bodies.removeValue(forKey: key) ?? Data()
        lock.unlock()
        guard let (kind, jobID) = Kind.parse(task.taskDescription) else { return }
        if let error = error as? URLError, error.code == .cancelled { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let failure = error.map { ($0 as? URLError).map(URLSessionTransport.describe)
            ?? VerbaRelayError("The connection to the VerbaRelay server failed.", code: "network") }
        let identifier = session.configuration.identifier ?? ""
        // Hold the process awake while the outcome is handled: iOS may suspend it as soon
        // as the session's events are done.
        let release = ExpiringActivity.begin("Finishing a transcription")
        Task { @MainActor in
            defer { release() }
            switch kind {
            case .upload: self.uploadEnded(jobID, status: status, body: body, failure: failure, session: identifier)
            case .result: self.resultEnded(jobID, status: status, body: body, failure: failure, session: identifier)
            }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        guard let identifier = session.configuration.identifier else { return }
        Task { @MainActor in
            // After the outcomes queued before this one.
            await Task.yield()
            let (handler, handedOver) = self.lock.withLock {
                (
                    self.finishHandlers.removeValue(forKey: identifier),
                    // An extension's session, handed over: done with it.
                    identifier != Self.appSession && !Self.isExtension
                        ? self.sessions.removeValue(forKey: identifier) : nil
                )
            }
            handedOver?.finishTasksAndInvalidate()
            handler?()
        }
    }

    // MARK: Outcomes

    @MainActor
    private func uploadEnded(_ id: UUID, status: Int?, body: Data, failure: VerbaRelayError?, session: String) {
        if let failure {
            cancel(id)
            JobWaiters.deliver(id, .failed(failure))
            return
        }
        let status = status ?? 0
        if let refusal = VerbaRelayClient.uploadError(status: status, body: body) {
            cancel(id)
            JobWaiters.deliver(id, .failed(refusal))
            return
        }
        if status == 202 {
            let lostResult = KeptJobStore.load(id)?.resultLost ?? false
            KeptJobStore.update(id) {
                $0.uploaded = true
                $0.resultLost = false
            }
            JobWaiters.uploaded(id)
            if lostResult { askForResultAgain(id, session: session) }
            return
        }
        // A server without kept jobs: the answer is the transcript itself.
        if let transcript = try? Self.decoder.decode(Transcript.self, from: body) {
            cancel(id)
            JobWaiters.deliver(id, .done(transcript))
        } else {
            JobWaiters.deliver(id, .failed(VerbaRelayError(
                "The server's answer did not reach this iPhone. Update the VerbaRelay server, then try again.",
                code: "lost_answer")))
        }
    }

    @MainActor
    private func resultEnded(_ id: UUID, status: Int?, body: Data, failure: VerbaRelayError?, session: String) {
        let job = KeptJobStore.load(id)
        if failure != nil || status == nil {
            // The connection broke; the job may still be running on the server.
            guard let job else { return }
            if job.uploaded {
                askForResultAgain(id, session: session)
            } else {
                KeptJobStore.update(id) { $0.resultLost = true }
            }
            return
        }
        do {
            switch try VerbaRelayClient.jobState(status: status ?? 0, body: body) {
            case .done(let transcript):
                cancel(id)
                JobWaiters.deliver(id, .done(transcript))
            case .failed(let error):
                cancel(id)
                JobWaiters.deliver(id, .failed(error))
            case .queued, .running:
                askForResultAgain(id, session: session)
            case .unknown:
                // An old server has no result address; its upload answer carries the result.
                // A new one that doesn't know an uploaded job has lost it (an hour passed).
                if job?.uploaded == true {
                    JobWaiters.deliver(id, .failed(VerbaRelayError(
                        "The server no longer has this recording.", code: "job_gone")))
                }
            }
        } catch let error as VerbaRelayError {
            JobWaiters.deliver(id, .failed(error))
        } catch {
            JobWaiters.deliver(id, .failed(VerbaRelayError("The transcription failed.", code: "unknown")))
        }
    }

    @MainActor
    private func askForResultAgain(_ id: UUID, session identifier: String) {
        guard let job = KeptJobStore.load(id), job.resultRetries < 3,
              let config = SettingsStore.load().config else {
            JobWaiters.deliver(id, .failed(VerbaRelayError(
                "The connection to the VerbaRelay server was lost.", code: "offline")))
            return
        }
        KeptJobStore.update(id) { $0.resultRetries += 1 }
        let client = VerbaRelayClient(config: config, transport: URLSessionTransport())
        let task = session(identifier).downloadTask(with: client.resultRequest(jobID: id, wait: true))
        task.taskDescription = Kind.result.describe(id)
        task.resume()
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()
}

/// Connects outcomes to the transcription waiting for them in this process; anything
/// nobody waits for (the share sheet was closed, the app was relaunched) is finished by
/// `BackgroundFinisher`.
@MainActor
enum JobWaiters {
    private static var live: Set<UUID> = []
    private static var waiting: [UUID: CheckedContinuation<KeptOutcome, Never>] = [:]
    private static var early: [UUID: KeptOutcome] = [:]
    private static var uploadHandlers: [UUID: () -> Void] = [:]
    /// Keeps the process awake from an outcome until its transcription has finished with it.
    private static var holds: [UUID: @Sendable () -> Void] = [:]

    /// Marks a job as followed here, before its tasks start.
    static func follow(_ id: UUID, onUpload: @escaping () -> Void) {
        live.insert(id)
        uploadHandlers[id] = onUpload
    }

    static func isFollowed(_ id: UUID) -> Bool { live.contains(id) }

    /// The job's outcome; cancelling the caller answers `.failed` with code "cancelled".
    static func outcome(_ id: UUID) async -> KeptOutcome {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let outcome = early.removeValue(forKey: id) {
                    continuation.resume(returning: outcome)
                } else {
                    waiting[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in
                resolve(id, .failed(VerbaRelayError("Stopped.", code: "cancelled")))
            }
        }
    }

    /// Ends following, whatever happened. Call it when the transcription has ended.
    static func stopFollowing(_ id: UUID) {
        holds.removeValue(forKey: id)?()
        live.remove(id)
        early.removeValue(forKey: id)
        uploadHandlers.removeValue(forKey: id)
        waiting.removeValue(forKey: id)?.resume(returning: .failed(VerbaRelayError("Stopped.", code: "cancelled")))
    }

    /// An outcome from the live event stream or from the background tasks; the first wins.
    static func resolve(_ id: UUID, _ outcome: KeptOutcome) {
        guard live.contains(id) else { return }
        if holds[id] == nil {
            holds[id] = ExpiringActivity.begin("Finishing a transcription", seconds: 30)
        }
        if let continuation = waiting.removeValue(forKey: id) {
            continuation.resume(returning: outcome)
        } else if early[id] == nil {
            early[id] = outcome
        }
    }

    static func deliver(_ id: UUID, _ outcome: KeptOutcome) {
        if live.contains(id) {
            resolve(id, outcome)
        } else {
            BackgroundFinisher.finish(id, outcome)
        }
    }

    static func uploaded(_ id: UUID) {
        uploadHandlers[id]?()
    }
}

/// Keeps the process from being suspended for a while, in the app and in extensions alike.
enum ExpiringActivity {
    /// Returns the function that ends it; it also ends by itself after `seconds`.
    static func begin(_ reason: String, seconds: TimeInterval = 20) -> @Sendable () -> Void {
        let done = DispatchSemaphore(value: 0)
        ProcessInfo.processInfo.performExpiringActivity(withReason: reason) { expired in
            guard !expired else { return }
            _ = done.wait(timeout: .now() + seconds)
        }
        return { done.signal() }
    }
}
