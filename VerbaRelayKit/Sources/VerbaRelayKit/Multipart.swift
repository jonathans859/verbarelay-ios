import Foundation

/// Writes a multipart/form-data body to a file, copying the audio in chunks. Recordings
/// can be hundreds of megabytes and the share extension has little memory, so the body
/// never lives in memory as a whole; the transport streams it from disk.
public struct MultipartFile: Sendable {
    public let boundary: String
    public let url: URL
    public let length: Int64

    public var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    static let chunkSize = 1 << 20

    /// Writes text fields, then the file as the field `file`, to `destination`.
    public static func write(
        fields: [(name: String, value: String)], upload: AudioUpload, to destination: URL,
        boundary: String = "verbarelay-\(UUID().uuidString)"
    ) throws -> MultipartFile {
        let manager = FileManager.default
        if manager.fileExists(atPath: destination.path) {
            try manager.removeItem(at: destination)
        }
        guard manager.createFile(atPath: destination.path, contents: nil) else {
            throw VerbaRelayError("The upload could not be prepared.", code: "file")
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        let input: FileHandle
        do {
            input = try FileHandle(forReadingFrom: upload.fileURL)
        } catch {
            throw VerbaRelayError("The audio file could not be read.", code: "file")
        }
        defer { try? input.close() }

        var head = ""
        for field in fields {
            head += "--\(boundary)\r\n"
            head += "Content-Disposition: form-data; name=\"\(escape(field.name))\"\r\n\r\n"
            head += field.value + "\r\n"
        }
        head += "--\(boundary)\r\n"
        head += "Content-Disposition: form-data; name=\"file\"; filename=\"\(escape(upload.filename))\"\r\n"
        head += "Content-Type: \(upload.mimeType)\r\n\r\n"
        try output.write(contentsOf: Data(head.utf8))

        var copied: Int64 = 0
        while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
            copied += Int64(chunk.count)
        }
        if copied == 0 {
            throw VerbaRelayError("The audio file is empty.", code: "empty")
        }
        try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        let length = Int64(try output.offset())
        return MultipartFile(boundary: boundary, url: destination, length: length)
    }

    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\"", with: "%22")
    }
}
