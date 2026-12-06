import Foundation

/// Voice messages from WhatsApp, Telegram and Signal are Opus audio in an Ogg container.
/// iOS decodes Opus, but only inside Apple's own CAF container: AVAudioFile and
/// AVAudioPlayer refuse Ogg. This moves the Opus packets unchanged into a CAF file: no
/// decoding and no quality loss, fast even for long recordings.
public enum OggOpus {
    public struct Unsupported: Error, Equatable, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// Whether the data starts like an Ogg file (Opus or otherwise).
    public static func isOgg(_ data: Data) -> Bool {
        data.starts(with: Array("OggS".utf8))
    }

    /// The same audio as a CAF file. Throws `Unsupported` for anything but Ogg Opus with
    /// one or two channels (Ogg Vorbis, surround Opus, a damaged file).
    public static func caf(fromOgg data: Data) throws -> Data {
        let stream = try packets(Array(data))
        guard let head = stream.packets.first, head.starts(with: Array("OpusHead".utf8)), head.count >= 19 else {
            throw Unsupported("This Ogg file has no Opus audio.")
        }
        let channels = Int(head[9])
        let preSkip = Int(head[10]) | Int(head[11]) << 8
        guard channels == 1 || channels == 2, head[18] == 0 else {
            throw Unsupported("Only mono and stereo Opus can be converted.")
        }
        var audio = stream.packets.dropFirst()
        if let tags = audio.first, tags.starts(with: Array("OpusTags".utf8)) { audio = audio.dropFirst() }
        var packets: [[UInt8]] = []
        var frames: [Int] = []
        for packet in audio {
            guard let count = frameCount(packet) else { continue }
            packets.append(packet)
            frames.append(count)
        }
        guard !packets.isEmpty else { throw Unsupported("This Opus file has no audio.") }

        let total = frames.reduce(0, +)
        let priming = min(preSkip, total)
        // The last page's granule position says how much of the last packet is padding.
        var remainder = 0
        if stream.lastGranule >= Int64(priming), stream.lastGranule <= Int64(total) {
            remainder = total - Int(stream.lastGranule)
        }
        if remainder > frames[frames.count - 1] { remainder = 0 }
        let constant = frames.allSatisfy { $0 == frames[0] } ? frames[0] : 0
        return write(packets: packets, frames: frames, framesPerPacket: constant, channels: channels,
                     priming: priming, remainder: remainder)
    }

    /// The packets of the first logical stream, reassembled across pages, and the granule
    /// position of its last complete page. A cut-off end is dropped, not an error.
    static func packets(_ bytes: [UInt8]) throws -> (packets: [[UInt8]], lastGranule: Int64) {
        var offset = 0
        var serial: UInt32?
        var packets: [[UInt8]] = []
        var partial: [UInt8] = []
        var lastGranule: Int64 = -1
        while offset + 27 <= bytes.count {
            guard bytes[offset..<offset + 4].elementsEqual("OggS".utf8) else {
                if packets.isEmpty { throw Unsupported("This is not an Ogg file.") }
                break
            }
            let granule = Int64(bitPattern: littleEndian(bytes, offset + 6, 8))
            let pageSerial = UInt32(littleEndian(bytes, offset + 14, 4))
            let lacingStart = offset + 27
            let lacingEnd = lacingStart + Int(bytes[offset + 26])
            guard lacingEnd <= bytes.count else { break }
            let lacing = bytes[lacingStart..<lacingEnd]
            let bodyEnd = lacingEnd + lacing.reduce(0) { $0 + Int($1) }
            guard bodyEnd <= bytes.count else { break }
            if serial == nil { serial = pageSerial }
            if pageSerial == serial {
                var position = lacingEnd
                for value in lacing {
                    partial += bytes[position..<position + Int(value)]
                    position += Int(value)
                    if value < 255 {
                        packets.append(partial)
                        partial = []
                    }
                }
                if granule != -1 { lastGranule = granule }
            }
            offset = bodyEnd
        }
        return (packets, lastGranule)
    }

    /// Samples at 48 kHz in one Opus packet, from its TOC byte (RFC 6716, section 3.1).
    static func frameCount(_ packet: [UInt8]) -> Int? {
        guard let toc = packet.first else { return nil }
        let config = Int(toc >> 3)
        let frameSize: Int
        switch config {
        case 0..<12: frameSize = [480, 960, 1920, 2880][config & 3]   // SILK: 10, 20, 40, 60 ms
        case 12..<16: frameSize = [480, 960][config & 1]              // hybrid: 10, 20 ms
        default: frameSize = [120, 240, 480, 960][config & 3]         // CELT: 2.5 to 20 ms
        }
        switch toc & 3 {
        case 0: return frameSize
        case 1, 2: return frameSize * 2
        default:
            guard packet.count > 1, packet[1] & 0x3F > 0 else { return nil }
            return frameSize * Int(packet[1] & 0x3F)
        }
    }

    // MARK: - CAF (Apple's Core Audio Format Specification), all numbers big-endian

    static func write(packets: [[UInt8]], frames: [Int], framesPerPacket: Int, channels: Int,
                      priming: Int, remainder: Int) -> Data {
        var out: [UInt8] = Array("caff".utf8)
        append(1, 2, to: &out)  // version
        append(0, 2, to: &out)  // flags

        chunk("desc", to: &out) { body in
            append(Int(48000.0.bitPattern), 8, to: &body)    // Opus always decodes at 48 kHz
            body += Array("opus".utf8)
            append(0, 4, to: &body)                          // format flags
            append(0, 4, to: &body)                          // bytes per packet: variable
            append(framesPerPacket, 4, to: &body)            // 0: listed per packet
            append(channels, 4, to: &body)
            append(0, 4, to: &body)                          // bits per channel: compressed
        }
        chunk("chan", to: &out) { body in
            append(channels == 1 ? 0x0064_0001 : 0x0065_0002, 4, to: &body)  // mono or stereo tag
            append(0, 4, to: &body)                          // channel bitmap
            append(0, 4, to: &body)                          // channel descriptions
        }
        chunk("pakt", to: &out) { body in
            let total = frames.reduce(0, +)
            append(packets.count, 8, to: &body)
            append(total - priming - remainder, 8, to: &body)  // valid frames
            append(priming, 4, to: &body)
            append(remainder, 4, to: &body)
            for (packet, count) in zip(packets, frames) {
                appendVariable(packet.count, to: &body)
                if framesPerPacket == 0 { appendVariable(count, to: &body) }
            }
        }
        chunk("data", to: &out) { body in
            append(0, 4, to: &body)                          // edit count
            for packet in packets { body += packet }
        }
        return Data(out)
    }

    private static func chunk(_ type: String, to out: inout [UInt8], _ fill: (inout [UInt8]) -> Void) {
        var body: [UInt8] = []
        fill(&body)
        out += Array(type.utf8)
        append(body.count, 8, to: &out)
        out += body
    }

    private static func append(_ value: Int, _ size: Int, to out: inout [UInt8]) {
        let bits = UInt64(bitPattern: Int64(value))
        for index in stride(from: size - 1, through: 0, by: -1) {
            out.append(UInt8(truncatingIfNeeded: bits >> (UInt64(index) * 8)))
        }
    }

    /// CAF's variable-length integers: 7 bits per byte, most significant first, the high
    /// bit set on every byte but the last.
    static func appendVariable(_ value: Int, to out: inout [UInt8]) {
        var groups: [UInt8] = [UInt8(value & 0x7F)]
        var rest = value >> 7
        while rest > 0 {
            groups.append(UInt8(rest & 0x7F) | 0x80)
            rest >>= 7
        }
        out += groups.reversed()
    }

    private static func littleEndian(_ bytes: [UInt8], _ offset: Int, _ size: Int) -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<size { value |= UInt64(bytes[offset + index]) << (UInt64(index) * 8) }
        return value
    }
}
