import Foundation
import VerbaRelayKit

/// Finished transcripts and their recordings, one folder each, in the App Group container
/// so the share extension can add to the history the app shows.
enum HistoryStore {
    static let group = "group.com.jonathan859.verbarelay"

    static var root: URL {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("History", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func folder(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private static func recordURL(_ id: UUID) -> URL {
        folder(id).appendingPathComponent("record.json")
    }

    /// Saves a new record and moves its recording into the record's folder.
    /// Returns false when nothing could be written.
    @discardableResult
    static func add(_ record: TranscriptRecord, audio: URL?) -> Bool {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: folder(record.id), withIntermediateDirectories: true)
            if let audio, let name = record.audioFilename {
                try manager.moveItem(at: audio, to: folder(record.id).appendingPathComponent(name))
            }
            try write(record)
            return true
        } catch {
            return false
        }
    }

    /// Rewrites a record that is already saved, e.g. when its summary arrives.
    static func update(_ record: TranscriptRecord) {
        guard FileManager.default.fileExists(atPath: folder(record.id).path) else { return }
        try? write(record)
    }

    private static func write(_ record: TranscriptRecord) throws {
        let data = try JSONEncoder().encode(record)
        try data.write(to: recordURL(record.id), options: .atomic)
    }

    /// Every saved record, newest first.
    static func all() -> [TranscriptRecord] {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("record.json")) else { return nil }
            return try? decoder.decode(TranscriptRecord.self, from: data)
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    /// One saved record, if it exists.
    static func record(_ id: UUID) -> TranscriptRecord? {
        guard let data = try? Data(contentsOf: recordURL(id)) else { return nil }
        return try? JSONDecoder().decode(TranscriptRecord.self, from: data)
    }

    static func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    /// The saved recording, if it was kept and still exists. Voice messages saved before
    /// they were converted on arrival get a playable copy the first time.
    static func audioURL(_ record: TranscriptRecord) -> URL? {
        guard let name = record.audioFilename else { return nil }
        let url = folder(record.id).appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? AudioFiles.playable(url) : nil
    }
}
