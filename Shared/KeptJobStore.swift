import Foundation
import VerbaRelayKit

/// A server job handed to iOS's background transfer service. Written down in the App Group
/// container with its recording, because the result may reach a different process than
/// the one that started it: the share extension starts a job and is closed; iOS then wakes
/// the app when the transcript is ready.
struct KeptJob: Codable, Equatable {
    enum State: Codable, Equatable {
        /// Uploading, or on the server.
        case running
        /// The server failed; the recording waits for the phone to transcribe it.
        case needsDevice(String)
        /// Done while History is off: the transcript waits here to be shown once.
        case finished(TranscriptRecord)
    }

    var id: UUID
    var createdAt = Date()
    var filename: String
    var mimeType: String
    /// The recording's file name inside the job's folder.
    var audioName: String
    /// The background session the job's tasks belong to.
    var session: String
    var state = State.running
    /// The server took the upload (202).
    var uploaded = false
    /// How often the result was asked for again after a lost connection.
    var resultRetries = 0
    /// The wait for the result broke before the upload was through: ask again after it.
    var resultLost = false
    // The settings that matter after the transcript arrives. The token stays in the
    // Keychain: this file is not protected like it.
    var language: String?
    /// The chosen computer (optional, for jobs written before there was a choice).
    var peer: String?
    var peerFallback: Bool?
    var polish: Bool
    var summarize: Bool
    var keepHistory: Bool
    var deviceFallback: Bool

    var audioURL: URL { KeptJobStore.folder(id).appendingPathComponent(audioName) }
    var bodyURL: URL { KeptJobStore.folder(id).appendingPathComponent("body.multipart") }

    var upload: AudioUpload { AudioUpload(fileURL: audioURL, filename: filename, mimeType: mimeType) }

    var options: TranscriptionOptions {
        TranscriptionOptions(language: language, peer: peer, peerFallback: peerFallback ?? true)
    }
}

enum KeptJobStore {
    static var root: URL {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: HistoryStore.group)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("Jobs", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func folder(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private static func fileURL(_ id: UUID) -> URL {
        folder(id).appendingPathComponent("job.json")
    }

    /// Moves a recording into a new job's folder and writes the job down.
    static func create(
        id: UUID, upload: AudioUpload, session: String, settings: AppSettings
    ) throws -> KeptJob {
        let manager = FileManager.default
        try manager.createDirectory(at: folder(id), withIntermediateDirectories: true)
        let audioName = upload.fileURL.lastPathComponent
        let destination = folder(id).appendingPathComponent(audioName)
        if upload.fileURL != destination {
            try manager.moveItem(at: upload.fileURL, to: destination)
            // A converted copy (Ogg voice messages) goes along, so it isn't made twice.
            let caf = upload.fileURL.deletingPathExtension().appendingPathExtension("caf")
            if caf != upload.fileURL, manager.fileExists(atPath: caf.path) {
                try? manager.moveItem(at: caf, to: destination.deletingPathExtension().appendingPathExtension("caf"))
            }
            try? manager.removeItem(at: upload.fileURL.deletingLastPathComponent())
        }
        let job = KeptJob(
            id: id, filename: upload.filename, mimeType: upload.mimeType, audioName: audioName,
            session: session, language: settings.options.language, peer: settings.options.peer,
            peerFallback: settings.peerFallback, polish: settings.polish,
            summarize: settings.summarize, keepHistory: settings.keepHistory,
            deviceFallback: settings.deviceFallback)
        try save(job)
        return job
    }

    static func save(_ job: KeptJob) throws {
        let data = try JSONEncoder().encode(job)
        try data.write(to: fileURL(job.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func load(_ id: UUID) -> KeptJob? {
        guard let data = try? Data(contentsOf: fileURL(id)) else { return nil }
        return try? JSONDecoder().decode(KeptJob.self, from: data)
    }

    /// Changes a saved job; nothing happens when it is gone.
    static func update(_ id: UUID, _ change: (inout KeptJob) -> Void) {
        guard var job = load(id) else { return }
        change(&job)
        try? save(job)
    }

    static func all() -> [KeptJob] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { UUID(uuidString: $0.lastPathComponent).flatMap(load) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// Forgets the job but keeps its recording where it is, for a transcript on screen that
    /// still plays from there. `removeLeftovers` clears such folders later.
    static func forget(_ id: UUID) {
        try? FileManager.default.removeItem(at: fileURL(id))
        try? FileManager.default.removeItem(at: folder(id).appendingPathComponent("body.multipart"))
    }

    static func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    /// Folders of forgotten jobs, a day after they were last touched.
    static func removeLeftovers() {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders where !manager.fileExists(atPath: folder.appendingPathComponent("job.json").path) {
            let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified.timeIntervalSinceNow < -86_400 {
                try? manager.removeItem(at: folder)
            }
        }
    }
}
