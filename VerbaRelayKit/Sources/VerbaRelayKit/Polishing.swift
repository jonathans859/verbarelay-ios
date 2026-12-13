import Foundation

/// The platform-neutral half of cleaning up a transcript with a language model: cutting
/// it into pieces the on-device model can handle, and taking only punctuation and
/// capitalisation from its answer. The words themselves always stay the transcribed ones:
/// a model told to fix commas still swaps words now and then.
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

    /// Whether the model's answer is close enough to the original to take punctuation
    /// from. Below this it answered something else (a translation, a rewrite) and its
    /// commas would land in the wrong places.
    public static func accept(original: String, cleaned: String) -> Bool {
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && similarity(original: original, cleaned: trimmed) >= 0.8
    }

    /// The original words with the punctuation and capitalisation of the model's answer.
    /// A word takes the model's spelling only when it is the same word apart from case and
    /// punctuation ("dont" may become "don't", "berlin" "Berlin,"). Words the model changed,
    /// added, dropped, split or merged are ignored: the result has exactly the original
    /// words, in order, with their times.
    public static func transfer(cleaned: String, onto original: ArraySlice<TimedWord>) -> [TimedWord] {
        let pieces = cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
        let originalWords = Array(original)
        let (_, partners) = match(originalWords.map { normalized($0.text) }, pieces.map(normalized))
        return originalWords.enumerated().map { index, word in
            guard let partner = partners[index], !normalized(word.text).isEmpty else { return word }
            return TimedWord(text: pieces[partner], startMs: word.startMs)
        }
    }

    /// How many words differ in more than punctuation and case. Clean-up should always
    /// give 0; anything else is shown to the user.
    public static func changedWords(original: [TimedWord], polished: [TimedWord]) -> Int {
        let a = original.map { normalized($0.text) }, b = polished.map { normalized($0.text) }
        return max(a.count, b.count) - match(a, b).length
    }

    /// The instructions for the clean-up model. `language` is the transcript's language
    /// in English ("German"), as the transcription detected it; nil when unknown.
    public static func cleanupInstructions(language: String?) -> String {
        let languageLine = language.map { "The transcript is in \($0); keep it in \($0). " } ?? ""
        return "You fix punctuation and capitalization in speech transcripts. " + languageLine
            + "Keep every word exactly as it is, in the same order. Never replace, correct, add, remove "
            + "or translate a word, even if it looks wrong. Only add or change punctuation marks and "
            + "upper or lower case. Reply with the corrected text only."
    }

    public static func cleanupPrompt(_ text: String) -> String {
        "Fix only the punctuation and capitalization of this transcript:\n\n\(text)"
    }

    /// The instructions for every summary call. A summary is a plain list of what was
    /// said, not a retelling: the small on-device model otherwise narrates ("The speaker
    /// excitedly explains…") and fills gaps with guesses.
    public static func summaryInstructions(language: String?) -> String {
        let languageLine = language.map { "Write the summary in \($0), the language of the transcript. " }
            ?? "Write the summary in the language of the transcript. "
        return "You list the key points of speech transcripts. " + languageLine
            + "Write each point as one short, plain statement on its own line, starting with \"- \". "
            + "Keep every concrete fact that was said: names, numbers, amounts, dates, times, places, "
            + "decisions, tasks, requests and open questions. "
            + "Only state what was actually said. Do not guess who is speaking, to whom, why, or how anyone "
            + "feels. Do not add background, explanations, conclusions or opinions, and do not tell it as a "
            + "story: write \"Meeting moved to Friday, 10 am\", not \"The speaker explains that the meeting "
            + "has been moved\". If something is unclear, leave it out. "
            + "No title, no introduction, no closing sentence, no bold or other formatting. Reply with the list only."
    }

    public static func summaryPrompt(_ text: String) -> String {
        "List the key points of this transcript:\n\n\(text)"
    }

    public static func combinePrompt(_ summaries: [String]) -> String {
        "These are the key points of consecutive parts of one transcript. Merge them into one list in the "
            + "same order: keep every fact, drop repeats, add nothing.\n\n"
            + summaries.joined(separator: "\n\n")
    }

    // MARK: Several recordings

    /// The prompt for one summary of several separate recordings. Each entry is a
    /// recording's summary, or the start of its transcript when it has none; `first` is
    /// the number of the first entry, for groups after the first.
    public static func recordingsPrompt(_ texts: [String], first: Int = 1) -> String {
        let items = texts.enumerated().map { index, text in "Recording \(first + index):\n\(text)" }
        return "These are \(texts.count) separate recordings, each given as its key points or the start of its "
            + "transcript. Write one list of the key points of all of them together. Keep every concrete fact, "
            + "decision, date and task; drop repeats; add nothing. Put \"(Recording N)\" after a point only "
            + "where it matters which recording it comes from.\n\n" + items.joined(separator: "\n\n")
    }

    /// The prompt that joins the summaries of groups of recordings into one.
    public static func combineRecordingsPrompt(_ summaries: [String]) -> String {
        "These are the key points of consecutive groups of separate recordings. Merge them into one list: "
            + "keep every fact, drop repeats, add nothing.\n\n" + summaries.joined(separator: "\n\n")
    }

    /// The model's summary as plain text for a `Text` view and VoiceOver: one point per
    /// line, each as "- point", without the markdown the model adds anyway (bold, headings,
    /// numbered or starred items) and without an introduction line ending in a colon.
    public static func tidySummary(_ text: String) -> String {
        var lines: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
                .trimmingCharacters(in: .whitespaces)
            while line.hasPrefix("#") { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            var isPoint = false
            for marker in ["- ", "* ", "• ", "– "] where line.hasPrefix(marker) {
                line = String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
                isPoint = true
                break
            }
            if !isPoint, let dot = line.firstIndex(where: { $0 == "." || $0 == ")" }),
               line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty,
               line.index(after: dot) < line.endIndex, line[line.index(after: dot)] == " " {
                line = String(line[line.index(dot, offsetBy: 2)...]).trimmingCharacters(in: .whitespaces)
                isPoint = true
            }
            guard !line.isEmpty else { continue }
            // "Here are the key points:" and the like: an introduction, not a point.
            if !isPoint, line.hasSuffix(":"), lines.isEmpty { continue }
            lines.append("- " + line)
        }
        return lines.joined(separator: "\n")
    }

    /// Consecutive groups of texts of at most `limit` characters together, so each group
    /// fits the on-device model's small context. A text longer than `limit` is cut to it.
    public static func groups(_ texts: [String], limit: Int = 5000) -> [[String]] {
        var groups: [[String]] = []
        var current: [String] = []
        var length = 0
        for text in texts {
            let text = String(text.prefix(limit))
            if !current.isEmpty, length + text.count > limit {
                groups.append(current)
                current = []
                length = 0
            }
            current.append(text)
            length += text.count
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    /// The language most of the recordings are in, for the summary of all of them;
    /// empty when none is known. Ties go to the language that comes first.
    public static func mainLanguage(_ codes: [String]) -> String {
        let known = codes.filter { !$0.isEmpty }
        let counts = Dictionary(known.map { ($0, 1) }, uniquingKeysWith: +)
        return known.max { counts[$0, default: 0] < counts[$1, default: 0] } ?? ""
    }
}
