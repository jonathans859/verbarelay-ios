import Foundation

/// Splits a transcript into short paragraphs, each its own VoiceOver stop, so a long
/// transcript can be swiped through a few sentences at a time instead of being read as
/// a wall of text.
public enum Paragraphs {
    /// A paragraph ends after the sentence that brings it to `target` characters. It never
    /// grows past `limit`: then it ends before the next sentence, and a single sentence
    /// longer than that (Whisper sometimes writes no punctuation at all) is cut between words.
    public static func group(_ segments: [Segment], target: Int = 150, limit: Int = 350) -> [String] {
        let text = segments
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        var paragraphs: [String] = []
        var current = ""
        for sentence in sentences(text).flatMap({ cut($0, limit: limit) }) {
            if !current.isEmpty, current.count + 1 + sentence.count > limit {
                paragraphs.append(current)
                current = ""
            }
            current += current.isEmpty ? sentence : " " + sentence
            if current.count >= target {
                paragraphs.append(current)
                current = ""
            }
        }
        if !current.isEmpty { paragraphs.append(current) }
        return paragraphs
    }

    /// Sentences end at . ! ? or … followed by white space. A decimal point or a dot
    /// inside a name is not followed by a space, so it does not end one.
    static func sentences(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var previous: Character?
        for character in text {
            if character.isWhitespace, let previous, ".!?…".contains(previous) {
                append(&current, to: &result)
            } else {
                current.append(character)
            }
            previous = character
        }
        append(&current, to: &result)
        return result
    }

    private static func append(_ current: inout String, to result: inout [String]) {
        let trimmed = current.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { result.append(trimmed) }
        current = ""
    }

    /// Cuts a sentence longer than `limit` into pieces, between words.
    static func cut(_ sentence: String, limit: Int) -> [String] {
        guard sentence.count > limit else { return [sentence] }
        var pieces: [String] = []
        var current = ""
        for word in sentence.split(separator: " ") {
            if !current.isEmpty, current.count + 1 + word.count > limit {
                pieces.append(current)
                current = ""
            }
            current += current.isEmpty ? String(word) : " " + word
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }
}
