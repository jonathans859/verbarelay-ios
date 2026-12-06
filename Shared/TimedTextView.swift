import SwiftUI
import UIKit
import VerbaRelayKit

/// One paragraph of a transcript that knows when each word is spoken.
///
/// VoiceOver: the rotor offers Words, Sentences and Lines inside the paragraph. A double
/// tap plays the recording from the word, sentence or line the rotor last moved to (from
/// the paragraph's start when it wasn't used), and pauses when it is already playing.
/// The rotors are our own, not VoiceOver's built-in text navigation, because only our
/// own rotor tells the app where the user is.
///
/// Without VoiceOver: a tap plays from the tapped word; a long press selects text.
final class TimedTextView: UITextView, UIGestureRecognizerDelegate {
    var paragraph = TimedParagraph(words: []) {
        didSet {
            text = paragraph.text
            rotorOffset = nil
            invalidateIntrinsicContentSize()
        }
    }

    /// Called with the time to play from.
    var onActivate: ((UInt64) -> Void)?

    /// Where the rotor last moved to, in UTF-16 units.
    private var rotorOffset: Int?
    private var positionSetAt = Date.distantPast

    init() {
        super.init(frame: .zero, textContainer: nil)
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        font = .preferredFont(forTextStyle: .body)
        adjustsFontForContentSizeCategory = true
        // VoiceOver stays quiet on a double tap: the recording itself is the answer.
        accessibilityTraits.insert(.startsMediaSession)
        accessibilityHint = "Double-tap to play from here. Use the rotor to move by word, sentence or line."
        accessibilityCustomRotors = [
            rotor("Words") { $0.ranges(.byWords) },
            rotor("Sentences") { $0.ranges(.bySentences) },
            rotor("Lines") { $0.lineRanges() },
        ]
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    // MARK: VoiceOver

    override func accessibilityActivate() -> Bool {
        onActivate?(paragraph.time(at: rotorOffset ?? 0))
        return true
    }

    override func accessibilityElementDidBecomeFocused() {
        super.accessibilityElementDidBecomeFocused()
        // Arriving from elsewhere starts at the paragraph's beginning again. A rotor move
        // inside the paragraph may report focus too; that one must keep its position.
        if Date().timeIntervalSince(positionSetAt) > 0.5 {
            rotorOffset = nil
        }
    }

    private func rotor(_ name: String, units: @escaping (TimedTextView) -> [NSRange]) -> UIAccessibilityCustomRotor {
        UIAccessibilityCustomRotor(name: name) { [weak self] predicate in
            guard let self else { return nil }
            let ranges = units(self)
            var current: Int?
            if (predicate.currentItem.targetElement as? TimedTextView) === self,
               let range = predicate.currentItem.targetRange {
                current = self.offset(from: self.beginningOfDocument, to: range.start)
            }
            let found: NSRange?
            if predicate.searchDirection == .next {
                found = ranges.first { current == nil || $0.location > current! }
            } else {
                found = ranges.last { current == nil || $0.location < current! }
            }
            guard let found,
                  let start = self.position(from: self.beginningOfDocument, offset: found.location),
                  let end = self.position(from: start, offset: found.length),
                  let textRange = self.textRange(from: start, to: end)
            else { return nil }
            self.rotorOffset = found.location
            self.positionSetAt = Date()
            return UIAccessibilityCustomRotorItemResult(targetElement: self, targetRange: textRange)
        }
    }

    private func ranges(_ unit: NSString.EnumerationOptions) -> [NSRange] {
        let string = paragraph.text as NSString
        var result: [NSRange] = []
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: [unit, .substringNotRequired]) {
            _, range, _, _ in
            result.append(range)
        }
        return result
    }

    private func lineRanges() -> [NSRange] {
        var result: [NSRange] = []
        let glyphs = layoutManager.glyphRange(for: textContainer)
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, glyphRange, _ in
            let characters = self.layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            result.append(characters)
        }
        return result
    }

    // MARK: Touch

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        var point = recognizer.location(in: self)
        point.x -= textContainerInset.left
        point.y -= textContainerInset.top
        let index = layoutManager.characterIndex(
            for: point, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        onActivate?(paragraph.time(at: index))
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

/// The paragraph view in SwiftUI.
struct TimedText: UIViewRepresentable {
    let paragraph: TimedParagraph
    /// When this changes to a new value, VoiceOver moves to the paragraph.
    var focusToken: UUID?
    let onActivate: (UInt64) -> Void

    final class Coordinator {
        var focusToken: UUID?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> TimedTextView {
        let view = TimedTextView()
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: TimedTextView, context: Context) {
        if view.paragraph != paragraph { view.paragraph = paragraph }
        view.onActivate = onActivate
        if let focusToken, context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            // Give the text a moment to appear before VoiceOver moves to it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak view] in
                guard let view, view.window != nil else { return }
                UIAccessibility.post(notification: .layoutChanged, argument: view)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TimedTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }
}
