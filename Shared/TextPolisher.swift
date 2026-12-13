import Foundation
import FoundationModels
import VerbaRelayKit

/// Fixes punctuation and writes summaries with Apple Intelligence's on-device model.
/// Every failure (unsupported language, a refusal, a full context) leaves the text as it
/// was: clean-up and summary are extras, never a reason to lose a transcript.
enum TextPolisher {
    /// Transforming the user's own text, so the permissive guardrails: a transcript about
    /// anything sensitive should still get its commas.
    static var model: SystemLanguageModel {
        SystemLanguageModel(guardrails: .permissiveContentTransformations)
    }

    static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    /// Why Apple Intelligence can't be used, as a sentence; nil when it can.
    static var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return "This iPhone doesn't support Apple Intelligence, so the text is shown as the transcription delivered it."
            case .appleIntelligenceNotEnabled:
                return "Turn on Apple Intelligence in the Settings app to fix punctuation and get summaries."
            case .modelNotReady:
                return "Apple Intelligence is still getting ready on this iPhone. Try again later."
            @unknown default:
                return "Apple Intelligence isn't available right now."
            }
        @unknown default:
            return "Apple Intelligence isn't available right now."
        }
    }

    /// A language code as an English name for the model's instructions: "de" → "German".
    static func languageName(_ code: String) -> String? {
        guard !code.isEmpty else { return nil }
        return Locale(identifier: "en_US").localizedString(forLanguageCode: code)
    }

    /// The piece with fixed punctuation, or nil to keep it as it was. The words and their
    /// times stay the transcribed ones; only punctuation and case come from the model.
    static func clean(_ words: ArraySlice<TimedWord>, language: String) async -> [TimedWord]? {
        let original = TimedParagraph(words: words).text
        guard !original.isEmpty else { return nil }
        // A new session per piece: the context stays small and pieces don't influence
        // each other.
        let session = LanguageModelSession(
            model: model, instructions: Polishing.cleanupInstructions(language: languageName(language)))
        do {
            let response = try await session.respond(
                to: Polishing.cleanupPrompt(original), options: GenerationOptions(temperature: 0))
            let cleaned = response.content
            guard Polishing.accept(original: original, cleaned: cleaned) else { return nil }
            return Polishing.transfer(cleaned: cleaned, onto: words)
        } catch {
            return nil
        }
    }

    /// A short summary, or nil when none could be written. Long transcripts are summarized
    /// in parts first, then the parts' summaries are combined.
    static func summarize(_ words: [TimedWord], language: String) async -> String? {
        let instructions = Polishing.summaryInstructions(language: languageName(language))
        let parts = Polishing.chunks(words, target: 4000, limit: 5000).map { TimedParagraph(words: $0).text }
        guard !parts.isEmpty else { return nil }
        var summaries: [String] = []
        for part in parts {
            if Task.isCancelled { return nil }
            guard let summary = await respond(instructions, Polishing.summaryPrompt(part)) else {
                return nil
            }
            summaries.append(summary)
        }
        if summaries.count == 1 { return summaries[0] }
        return await respond(instructions, Polishing.combinePrompt(summaries))
    }

    /// One summary of several recordings, from each one's summary (or the start of its
    /// transcript when it has none). Many recordings are summarized in groups first, then
    /// the groups' summaries are combined.
    static func summarizeRecordings(_ texts: [String], language: String) async -> String? {
        let instructions = Polishing.summaryInstructions(language: languageName(language))
        let groups = Polishing.groups(texts)
        guard !groups.isEmpty else { return nil }
        var summaries: [String] = []
        var first = 1
        for group in groups {
            if Task.isCancelled { return nil }
            guard let summary = await respond(instructions, Polishing.recordingsPrompt(group, first: first)) else {
                return nil
            }
            summaries.append(summary)
            first += group.count
        }
        if summaries.count == 1 { return summaries[0] }
        if Task.isCancelled { return nil }
        return await respond(instructions, Polishing.combineRecordingsPrompt(summaries))
    }

    private static func respond(_ instructions: String, _ prompt: String) async -> String? {
        let session = LanguageModelSession(model: model, instructions: instructions)
        do {
            // Low temperature: a list of what was said, not a creative retelling.
            let content = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.2)).content
            let text = Polishing.tidySummary(content)
            return text.isEmpty ? nil : text
        } catch {
            return nil
        }
    }
}
