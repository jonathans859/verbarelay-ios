import Foundation

/// Groups transcript segments into paragraphs, so a screen reader moves through a long
/// transcript in readable pieces: neither one element per short Whisper segment nor one
/// element for an hour of text.
public enum Paragraphs {
    /// A paragraph ends at a sentence end once it holds `target` characters, or at any
    /// segment boundary once it holds `limit`.
    public static func group(_ segments: [Segment], target: Int = 400, limit: Int = 900) -> [String] {
        var paragraphs: [String] = []
        var current = ""
        for segment in segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            current += current.isEmpty ? text : " " + text
            let endsSentence = current.last.map { ".!?…".contains($0) } ?? false
            if (current.count >= target && endsSentence) || current.count >= limit {
                paragraphs.append(current)
                current = ""
            }
        }
        if !current.isEmpty { paragraphs.append(current) }
        return paragraphs
    }
}
