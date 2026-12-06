import Foundation

/// The platform-neutral half of cleaning up a transcript with a language model: cutting
/// it into pieces the on-device model can handle, deciding whether its answer only fixed
/// punctuation and capitalisation, and carrying the word times over to the new text.
public enum Polishing {
    /// Pieces of roughly `target` characters for the model, ending at sentence ends where
    /// possible. The on-device model has a small context, so pieces stay well below it.
    public static func chunks(_ words: [TimedWord], target: Int = 800, limit: Int = 1200) -> [ArraySlice<TimedWord>] {
        Paragraphs.groups(words, target: target, limit: limit).map { words[$0] }
    }

    /// A word reduced to what punctuation fixes must not change.
    static func normalized(_ word: String) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Normalized words, without pieces that were only punctuation.
    static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { normalized(String($0)) }.filter { !$0.isEmpty }
    }

    /// Length of the longest common subsequence of two word lists, and for each word of
    /// `a` the index of its partner in `b`.
    static func match(_ a: [String], _ b: [String]) -> (length: Int, partners: [Int?]) {
        let n = a.count, m = b.count
        guard n > 0, m > 0 else { return (0, Array(repeating: nil, count: n)) }
        var table = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var partners: [Int?] = Array(repeating: nil, count: n)
        var i = 0, j = 0
        while i < n, j < m {
            if a[i] == b[j] {
                partners[i] = j
                i += 1
                j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return (table[0][0], partners)
    }

    /// How much of the wording survived, from 0 to 1. Punctuation and capitalisation fixes
    /// keep it at 1; a model that rewrote or dropped words lowers it.
    public static func similarity(original: String, cleaned: String) -> Double {
        let a = tokens(original), b = tokens(cleaned)
        guard !a.isEmpty || !b.isEmpty else { return 1 }
        return Double(match(a, b).length) / Double(max(a.count, b.count))
    }

    /// Whether to use the model's text: it must keep practically every word.
    public static func accept(original: String, cleaned: String) -> Bool {
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && similarity(original: original, cleaned: trimmed) >= 0.9
    }

    /// The cleaned text as words, each with the time of its partner in the original.
    /// Words without a partner (a split or merged word) take the time of the word before.
    public static func align(cleaned: String, to original: ArraySlice<TimedWord>) -> [TimedWord] {
        let pieces = cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
        let originalTokens = original.map { normalized($0.text) }
        let (_, partners) = match(pieces.map(normalized), originalTokens)
        let times = original.map(\.startMs)
        var last = times.first ?? 0
        var result: [TimedWord] = []
        for (index, piece) in pieces.enumerated() {
            if let partner = partners[index] {
                last = max(last, times[partner])
            }
            result.append(TimedWord(text: piece, startMs: last))
        }
        return result
    }

    /// The instructions for the clean-up model.
    public static let cleanupInstructions = """
        You fix punctuation and capitalization in speech transcripts. \
        Keep every word exactly as it is, in the same order and in the same language. \
        Do not add, remove, translate, summarize or explain anything. \
        Reply with the corrected text only.
        """

    public static func cleanupPrompt(_ text: String) -> String {
        "Fix the punctuation and capitalization of this transcript:\n\n\(text)"
    }

    public static let summaryInstructions = """
        You summarize speech transcripts in a few short sentences, in the language of the \
        transcript. Mention the main points and any decisions, dates or tasks. \
        Reply with the summary only.
        """

    public static func summaryPrompt(_ text: String) -> String {
        "Summarize this transcript:\n\n\(text)"
    }

    public static func combinePrompt(_ summaries: [String]) -> String {
        "These are summaries of consecutive parts of one transcript. Combine them into one short summary:\n\n"
            + summaries.joined(separator: "\n\n")
    }
}
