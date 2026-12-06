import Foundation
import Testing
@testable import VerbaRelayKit

/// 1.3 s of a 440 Hz tone, mono, made with: ffmpeg -f lavfi -i sine=frequency=440:duration=1.3
/// -ac 1 -c:a libopus -b:a 16k -application voip voice.ogg (66 packets of 20 ms, pre-skip 312).
let voiceOgg = Data(base64Encoded: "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")!

/// Reads a CAF file back into its chunks.
func cafChunks(_ data: Data) -> [String: [UInt8]] {
    let bytes = Array(data)
    var chunks: [String: [UInt8]] = [:]
    var offset = 8
    while offset + 12 <= bytes.count {
        let type = String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
        let size = Int(bigEndian(bytes, offset + 4, 8))
        chunks[type] = Array(bytes[offset + 12..<offset + 12 + size])
        offset += 12 + size
    }
    return chunks
}

func bigEndian(_ bytes: [UInt8], _ offset: Int, _ size: Int) -> UInt64 {
    bytes[offset..<offset + size].reduce(0) { $0 << 8 | UInt64($1) }
}

/// An Ogg page with the given segments (no CRC: the converter does not check it).
func oggPage(_ segments: [UInt8], body: [UInt8], granule: Int64, sequence: UInt32, flags: UInt8 = 0) -> [UInt8] {
    var page: [UInt8] = Array("OggS".utf8) + [0, flags]
    page += (0..<8).map { UInt8(truncatingIfNeeded: UInt64(bitPattern: granule) >> (UInt64($0) * 8)) }
    page += [1, 0, 0, 0]
    page += (0..<4).map { UInt8(truncatingIfNeeded: sequence >> (UInt32($0) * 8)) }
    page += [0, 0, 0, 0, UInt8(segments.count)] + segments + body
    return page
}

let opusHead: [UInt8] = Array("OpusHead".utf8) + [1, 1, 0x38, 0x01, 0x80, 0xBB, 0, 0, 0, 0, 0]

@Test func oggOpusBecomesCaf() throws {
    let caf = try OggOpus.caf(fromOgg: voiceOgg)
    #expect(Array(caf.prefix(8)) == Array("caff".utf8) + [0, 1, 0, 0])
    let chunks = cafChunks(caf)
    let desc = try #require(chunks["desc"])
    #expect(Double(bitPattern: bigEndian(desc, 0, 8)) == 48000)
    #expect(String(decoding: desc[8..<12], as: UTF8.self) == "opus")
    #expect(bigEndian(desc, 20, 4) == 960)  // frames per packet
    #expect(bigEndian(desc, 24, 4) == 1)    // channels
    #expect(try #require(chunks["chan"]) == [0, 0x64, 0, 1] + [UInt8](repeating: 0, count: 8))
    let pakt = try #require(chunks["pakt"])
    #expect(bigEndian(pakt, 0, 8) == 66)        // packets
    #expect(bigEndian(pakt, 8, 8) == 62400)     // 1.3 s at 48 kHz
    #expect(bigEndian(pakt, 16, 4) == 312)      // the Opus pre-skip
    #expect(bigEndian(pakt, 20, 4) == 648)      // padding in the last packet
    // The data chunk holds every packet unchanged, after a 4-byte edit count.
    let packets = try OggOpus.packets(Array(voiceOgg)).packets.dropFirst(2)
    #expect(try #require(chunks["data"]) == [0, 0, 0, 0] + packets.flatMap { $0 })
}

@Test func packetsAcrossPagesAndMixedLengths() throws {
    let long = [UInt8(31 << 3)] + [UInt8](repeating: 7, count: 299)  // CELT 20 ms, 300 bytes
    let short: [UInt8] = [UInt8(1 << 3), 1, 2]                       // SILK 20 ms
    let double: [UInt8] = [UInt8(3 << 3 | 1), 9]                     // SILK 60 ms, two frames
    var ogg = oggPage([19], body: opusHead, granule: 0, sequence: 0, flags: 2)
    ogg += oggPage([8], body: Array("OpusTags".utf8), granule: 0, sequence: 1)
    // The long packet starts on one page and ends on the next.
    ogg += oggPage([255], body: Array(long[0..<255]), granule: -1, sequence: 2)
    ogg += oggPage([45, 3, 2], body: Array(long[255...]) + short + double, granule: 960 + 960 + 5760, sequence: 3, flags: 1)
    let caf = try OggOpus.caf(fromOgg: Data(ogg))
    let chunks = cafChunks(caf)
    #expect(bigEndian(try #require(chunks["desc"]), 20, 4) == 0)  // variable: listed per packet
    let pakt = try #require(chunks["pakt"])
    #expect(bigEndian(pakt, 0, 8) == 3)
    #expect(bigEndian(pakt, 16, 4) == 312)
    #expect(bigEndian(pakt, 8, 8) == UInt64(7680 - 312))
    // Sizes and frame counts as variable-length numbers: 300 = 0x82 0x2C, 960 = 0x87 0x40.
    #expect(Array(pakt[24...]) == [0x82, 0x2C, 0x87, 0x40, 3, 0x87, 0x40, 2, 0xAD, 0x00])
    #expect(try #require(chunks["data"]) == [0, 0, 0, 0] + long + short + double)
}

@Test func opusPacketDurations() {
    #expect(OggOpus.frameCount([0 << 3]) == 480)          // SILK 10 ms
    #expect(OggOpus.frameCount([3 << 3]) == 2880)         // SILK 60 ms
    #expect(OggOpus.frameCount([13 << 3]) == 960)         // hybrid 20 ms
    #expect(OggOpus.frameCount([16 << 3]) == 120)         // CELT 2.5 ms
    #expect(OggOpus.frameCount([31 << 3 | 2]) == 1920)    // two 20 ms frames
    #expect(OggOpus.frameCount([31 << 3 | 3, 3]) == 2880) // three frames, counted in byte 2
    #expect(OggOpus.frameCount([]) == nil)
}

@Test func otherFilesAreRefused() {
    #expect(!OggOpus.isOgg(Data("RIFF....WAVE".utf8)))
    #expect(OggOpus.isOgg(voiceOgg))
    #expect(throws: OggOpus.Unsupported.self) { try OggOpus.caf(fromOgg: Data("RIFF....WAVEfmt and more bytes".utf8)) }
    let vorbis = oggPage([7], body: [1] + Array("vorbis".utf8), granule: 0, sequence: 0, flags: 2)
    #expect(throws: OggOpus.Unsupported.self) { try OggOpus.caf(fromOgg: Data(vorbis)) }
}

/// Converts every .ogg in VERBARELAY_OGG_DIR to .caf next to it, so ffmpeg can check
/// that the audio decodes unchanged. Does nothing without the variable.
@Test func convertFilesForChecking() throws {
    guard let folder = ProcessInfo.processInfo.environment["VERBARELAY_OGG_DIR"] else { return }
    let url = URL(fileURLWithPath: folder)
    for file in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
    where file.pathExtension == "ogg" {
        try OggOpus.caf(fromOgg: Data(contentsOf: file)).write(to: file.deletingPathExtension().appendingPathExtension("caf"))
    }
}
