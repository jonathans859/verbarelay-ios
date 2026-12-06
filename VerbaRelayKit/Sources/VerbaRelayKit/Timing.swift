import Foundation

/// One word of a transcript and where it starts in the recording. The server only times
/// whole segments, so word times inside a segment are estimated from the word's position
/// in the segment's text; that is close enough to start playback at a word.
public struct TimedWord: Codable, Equatable, Sendable {
    public var text: String
    public var startMs: UInt64

    public init(text: String, startMs: UInt64) {
        self.text = text
        self.startMs = startMs
    }

    /// The words of `segments`, with estimated start times.
    public static func words(from segments: [Segment]) -> [TimedWord] {
        var result: [TimedWord] = []
        for segment in segments {
            let text = segment.text
            let length = max(text.count, 1)
            let duration = segment.endMs > segment.startMs ? segment.endMs - segment.startMs : 0
            var offset = 0
            var current = ""
            var currentStart = 0
            for character in text {
                if character.isWhitespace {
                    if !current.isEmpty {
                        result.append(TimedWord(
                            text: current,
                            startMs: segment.startMs + duration * UInt64(currentStart) / UInt64(length)))
                        current = ""
                    }
                } else {
                    if current.isEmpty { currentStart = offset }
                    current.append(character)
                }
                offset += 1
            }
            if !current.isEmpty {
                result.append(TimedWord(
                    text: current, startMs: segment.startMs + duration * UInt64(currentStart) / UInt64(length)))
            }
        }
        return result
    }

    /// Whether this word ends a sentence.
    public var endsSentence: Bool {
        var last = text.last
        // A closing quote or bracket after the full stop: "Done." or (yes.)
        if let character = last, "\"'”’)]»".contains(character) {
            last = text.dropLast().last
        }
        return last.map { ".!?…".contains($0) } ?? false
    }
}

/// A paragraph as shown on screen, with where each word sits in its text (in UTF-16
/// units, which is what UIKit's text ranges count) and when it is spoken.
public struct TimedParagraph: Equatable, Sendable {
    public struct Anchor: Equatable, Sendable {
        public var location: Int
        public var length: Int
        public var startMs: UInt64
    }

    public var text: String
    public var anchors: [Anchor]

    public init(words: ArraySlice<TimedWord>) {
        var text = ""
        var anchors: [Anchor] = []
        for word in words {
            if !text.isEmpty { text += " " }
            anchors.append(Anchor(location: text.utf16.count, length: word.text.utf16.count, startMs: word.startMs))
            text += word.text
        }
        self.text = text
        self.anchors = anchors
    }

    public var startMs: UInt64 { anchors.first?.startMs ?? 0 }

    /// When the word at or before `location` (UTF-16 offset) is spoken.
    public func time(at location: Int) -> UInt64 {
        var result = startMs
        for anchor in anchors {
            if anchor.location > location { break }
            result = anchor.startMs
        }
        return result
    }
}
