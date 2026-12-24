import Foundation
import FoundationModels
import VerbaRelayKit

/// Fixes punctuation with Apple Intelligence's on-device model. Every failure (unsupported
/// language, a refusal, a full context) leaves the text as it was: the clean-up is an
/// extra, never a reason to lose a transcript.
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
                return "Turn on Apple Intelligence in the Settings app to fix punctuation."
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
}
