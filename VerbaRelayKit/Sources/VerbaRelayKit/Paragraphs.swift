import Foundation

/// Splits a transcript into short paragraphs, each its own VoiceOver stop, so a long
/// transcript can be swiped through a few sentences at a time instead of being read as
/// a wall of text.
public enum Paragraphs {
    /// Groups words into runs of at most `limit` characters. A run ends after the sentence
    /// that brings it to `target` characters. When the next word would pass `limit`, the run
    /// ends at its last sentence end and the unfinished sentence moves on; a run with no
    /// sentence end at all (Whisper sometimes writes no punctuation) is cut between words.
    public static func groups(_ words: [TimedWord], target: Int, limit: Int) -> [Range<Int>] {
        var groups: [Range<Int>] = []
        var start = 0
        var length = 0
        var lastSentenceEnd: Int?
        var index = 0
        while index < words.count {
            let word = words[index]
            let added = (length == 0 ? 0 : 1) + word.text.count
            if length > 0, length + added > limit {
                let end = (lastSentenceEnd ?? (index - 1)) + 1
                groups.append(start..<end)
                start = end
                lastSentenceEnd = nil
                length = 0
                // Re-measure what moved on.
                index = start
                continue
            }
            length += added
            if word.endsSentence {
                lastSentenceEnd = index
                if length >= target {
                    groups.append(start..<(index + 1))
                    start = index + 1
                    lastSentenceEnd = nil
                    length = 0
                }
            }
            index += 1
        }
        if start < words.count { groups.append(start..<words.count) }
        return groups
    }

    /// The paragraphs shown on screen.
    public static func build(_ words: [TimedWord], target: Int = 150, limit: Int = 350) -> [TimedParagraph] {
        groups(words, target: target, limit: limit).map { TimedParagraph(words: words[$0]) }
    }

    /// The paragraph texts of `segments`.
    public static func group(_ segments: [Segment], target: Int = 150, limit: Int = 350) -> [String] {
        build(TimedWord.words(from: segments), target: target, limit: limit).map(\.text)
    }
}
