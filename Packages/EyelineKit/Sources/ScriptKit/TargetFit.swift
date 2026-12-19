import Foundation

/// Whether a script's spoken words fit its target time. The AI tools and the editor's footer both judge by this.
///
/// A scroll script is a talk read top to bottom, so its target is a length to hit: speakers run long, so it fits when
/// its estimate is at most the target and no more than the tolerance under it. Cards are talking points for a
/// conversation, so their target is a ceiling: they fit at or under it, and a short deck is never told to grow.
public struct TargetFit: Sendable, Equatable {
    public enum Rule: String, Sendable {
        /// At most the target and no more than the tolerance under it.
        case length
        /// At most the target.
        case ceiling
    }

    public let words: Int
    public let estimatedSeconds: Int
    public let targetSeconds: Int
    /// The spoken words that would take the target time exactly.
    public let wordsForTarget: Int
    public let rule: Rule

    public init(words: Int, targetSeconds: Int, wordsPerMinute: Double, layout: ScriptLayout) {
        self.words = words
        self.targetSeconds = targetSeconds
        estimatedSeconds = Int((Double(words) / max(wordsPerMinute, 1) * 60).rounded())
        wordsForTarget = Int((Double(targetSeconds) * wordsPerMinute / 60).rounded())
        rule = layout == .cards ? .ceiling : .length
    }

    /// Seconds over the target, negative when under.
    public var secondsOver: Int { estimatedSeconds - targetSeconds }

    /// How far under the target a scroll script may be and still fit: 5% of the target, or 5 seconds if that is more.
    /// Nil for cards, which may be any amount under.
    public var toleranceSeconds: Int? {
        rule == .length ? max(5, Int((Double(targetSeconds) * 0.05).rounded())) : nil
    }

    public var fits: Bool { secondsOver <= 0 && -secondsOver <= (toleranceSeconds ?? .max) }

    /// Only for a scroll script that is too short.
    public var wordsToAdd: Int? { !fits && secondsOver < 0 ? wordsForTarget - words : nil }

    public var wordsToCut: Int? { secondsOver > 0 ? max(words - wordsForTarget, 1) : nil }
}
