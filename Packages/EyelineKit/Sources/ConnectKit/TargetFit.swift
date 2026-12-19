import Foundation
import ScriptKit

/// The fit of a script to its target, as the tools say it.
extension TargetFit {
    static let rules = "For a scroll script the target is a length to hit. It fits when it is at most the target and no more than 5% of the target, or 5 seconds if that is more, under it, since speakers run long. For cards the target is a ceiling: \(ceilingReason) A deck fits at or under it and is never told to add words. targetRule says which rule applied. Under the length rule wordsForTarget is the spoken words that take the target time; under the ceiling it is maxWordsForTarget, the most spoken words that fit it"

    /// Why cards are judged by a ceiling, in the words every cards result ends with.
    static let ceilingReason = "Cards are talking points for a conversation, so the target is the most time they should take."

    init(words: Int, targetSeconds: Int, layout: ScriptLayout, pace: SpeakingPace) {
        self.init(words: words, targetSeconds: targetSeconds, wordsPerMinute: pace.wordsPerMinute, layout: layout)
    }

    /// One or two sentences: whether it fits, by how much, and when it does not, how many words to add or cut.
    var advice: String {
        let target = Tools.clock(targetSeconds)
        let estimate = "about \(Tools.clock(estimatedSeconds))"
        let tolerance = toleranceSeconds.map { ", within the \($0)-second tolerance" } ?? ""
        let verdict: String
        if secondsOver == 0 {
            verdict = "That fits \(target): \(estimate), on the target."
        } else if fits {
            verdict = "That fits \(target): \(estimate), \(Self.seconds(-secondsOver)) under\(tolerance)."
        } else if let wordsToAdd, let toleranceSeconds {
            verdict = "Too short for \(target): \(estimate), \(Self.seconds(-secondsOver)) under, more than the \(toleranceSeconds)-second tolerance. Add about \(wordsToAdd) words, to about \(wordsForTarget)."
        } else {
            verdict = "Too long for \(target): \(estimate), \(Self.seconds(secondsOver)) over. Cut about \(wordsToCut ?? 1) words, to about \(wordsForTarget)."
        }
        return rule == .ceiling ? verdict + " " + Self.ceilingReason : verdict
    }

    /// The same facts for `structuredContent`. Differences are named by direction and always positive.
    var fields: [String: JSONValue] {
        var fields: [String: JSONValue] = [
            "targetSeconds": .integer(targetSeconds),
            "targetRule": .string(rule.rawValue),
            "fitsTarget": .bool(fits),
            rule == .ceiling ? "maxWordsForTarget" : "wordsForTarget": .integer(wordsForTarget),
            "advice": .string(advice),
        ]
        if let toleranceSeconds { fields["toleranceSeconds"] = .integer(toleranceSeconds) }
        if secondsOver > 0 { fields["secondsOverTarget"] = .integer(secondsOver) }
        if secondsOver < 0 { fields["secondsUnderTarget"] = .integer(-secondsOver) }
        if let wordsToAdd { fields["wordsToAdd"] = .integer(wordsToAdd) }
        if let wordsToCut { fields["wordsToCut"] = .integer(wordsToCut) }
        return fields
    }

    private static func seconds(_ count: Int) -> String {
        count == 1 ? "1 second" : "\(count) seconds"
    }
}
