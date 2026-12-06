import Foundation
import UniformTypeIdentifiers
import VerbaRelayKit

/// Gets shared or picked recordings onto disk as uploads. Files are copied, never loaded
/// into memory: a recording can be far larger than a share extension may use.
enum AudioFiles {
    /// Where copies and upload bodies live while a transcription runs.
    static var workDirectory: URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("VerbaRelay", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let notAudio = "There is no audio or video file in what was shared."

    /// Copies the first audio or video file among shared items.
    static func upload(from providers: [NSItemProvider]) async throws -> AudioUpload {
        for provider in providers {
            if let type = mediaType(of: provider) {
                return try await copy(from: provider, type: type)
            }
        }
        // Some apps share a link to the file instead of the file itself.
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let url = await loadFileURL(provider), let type = UTType(filenameExtension: url.pathExtension),
               type.conforms(to: .audiovisualContent) {
                return try copy(url, type: type, name: url.lastPathComponent)
            }
        }
        throw VerbaRelayError(notAudio, code: "no_audio")
    }

    /// A recording that is read only when its turn comes, so a batch doesn't copy every
    /// file before the first one is transcribed.
    struct Pending {
        /// The name to show before the file is read; nil when unknown.
        let name: String?
        let load: @MainActor () async throws -> AudioUpload
    }

    /// Every audio or video file among shared items, in the order they were shared. Links
    /// to files count only when no file was shared itself, as in `upload(from:)`.
    static func pending(from providers: [NSItemProvider]) async -> [Pending] {
        let media: [Pending] = providers.compactMap { provider in
            guard let type = mediaType(of: provider) else { return nil }
            return Pending(name: provider.suggestedName) { try await copy(from: provider, type: type) }
        }
        if !media.isEmpty { return media }
        var linked: [Pending] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let url = await loadFileURL(provider), let type = UTType(filenameExtension: url.pathExtension),
               type.conforms(to: .audiovisualContent) {
                linked.append(Pending(name: url.lastPathComponent) {
                    try copy(url, type: type, name: url.lastPathComponent)
                })
            }
        }
        return linked
    }

    /// Files chosen in the app's file picker, copied off the main thread when their turn
    /// comes: a file still in iCloud is downloaded first.
    static func pending(fromPicked urls: [URL]) -> [Pending] {
        urls.map { url in
            Pending(name: url.lastPathComponent) {
                try await Task.detached { try upload(fromPicked: url) }.value
            }
        }
    }

    /// Copies a file chosen in the app's file picker.
    static func upload(fromPicked url: URL) throws -> AudioUpload {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let type = UTType(filenameExtension: url.pathExtension) ?? .audio
        return try copy(url, type: type, name: url.lastPathComponent)
    }

    /// The best type to ask for: audio before video, specific before generic.
    static func mediaType(of provider: NSItemProvider) -> UTType? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        return types.first { $0.conforms(to: .audio) }
            ?? types.first { $0.conforms(to: .audiovisualContent) }
    }

    private static func copy(from provider: NSItemProvider, type: UTType) async throws -> AudioUpload {
        let suggested = provider.suggestedName
        return try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<AudioUpload, Error>) in
            // The file only exists until this handler returns, so it is copied right here.
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url else {
                    continuation.resume(throwing: VerbaRelayError(
                        "The shared file could not be read.", code: "file"))
                    return
                }
                continuation.resume(with: Result {
                    try copy(url, type: type, name: suggested ?? url.lastPathComponent)
                })
            }
        }
    }

    private static func loadFileURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data {
                    continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    static func copy(_ source: URL, type: UTType, name: String) throws -> AudioUpload {
        let filename = Self.filename(name, type: type)
        let folder = workDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = folder.appendingPathComponent(filename)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            throw VerbaRelayError("The file could not be read.", code: "file")
        }
        return AudioUpload(
            fileURL: destination, filename: filename,
            mimeType: type.preferredMIMEType ?? "application/octet-stream")
    }

    /// A file iOS can play and transcribe. Opus voice messages (WhatsApp, Telegram, Signal)
    /// come in an Ogg container that iOS can't open; they are rewrapped as CAF next to the
    /// original, without re-encoding. Anything else, or a file that can't be converted, is
    /// returned as it is.
    static func playable(_ url: URL) -> URL {
        let caf = url.deletingPathExtension().appendingPathExtension("caf")
        if FileManager.default.fileExists(atPath: caf.path) { return caf }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return url }
        let start = try? handle.read(upToCount: 4)
        try? handle.close()
        guard let start, OggOpus.isOgg(start),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let converted = try? OggOpus.caf(fromOgg: data),
              (try? converted.write(to: caf, options: .atomic)) != nil
        else { return url }
        return caf
    }

    /// Removes an upload's copy once it is no longer needed.
    static func remove(_ upload: AudioUpload) {
        try? FileManager.default.removeItem(at: upload.fileURL.deletingLastPathComponent())
    }

    /// Keeps the name the user knows, and makes sure it ends in the format's extension:
    /// the server uses it to recognise the format.
    static func filename(_ name: String, type: UTType) -> String {
        var base = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        if base.isEmpty { base = "Recording" }
        let ext = (base as NSString).pathExtension
        if ext.isEmpty, let preferred = type.preferredFilenameExtension {
            base += "." + preferred
        }
        return base
    }
}
