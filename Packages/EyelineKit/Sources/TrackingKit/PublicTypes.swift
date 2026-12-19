import Foundation

/// One whitespace-delimited word of the script as displayed.
public struct ScriptWord: Sendable, Equatable {
    /// Display text with punctuation attached, e.g. "$39," or "[pause]".
    public var text: String
    /// False for stage directions and headings; such words are never matched against speech.
    public var isSpoken: Bool
    /// Index of the section this word belongs to.
    public var section: Int

    public init(text: String, isSpoken: Bool = true, section: Int = 0) {
        self.text = text
        self.isSpoken = isSpoken
        self.section = section
    }
}

/// One recogniser delivery.
public struct TranscriptUpdate: Sendable, Equatable {
    /// Words that became final since the previous update (raw recogniser words, any casing or punctuation).
    public var finalized: [String]
    /// The complete current unfinalised hypothesis. Replaces the previous volatile words and may be revised.
    public var volatile: [String]

    public init(finalized: [String] = [], volatile: [String] = []) {
        self.finalized = finalized
        self.volatile = volatile
    }
}

public enum TrackingState: Sendable, Equatable {
    /// Nothing has been matched since the tracker was created.
    case idle
    /// Recent speech matches the script at the current position.
    case tracking
    /// The speaker has been talking off-script; the position is held.
    case waiting
}

public struct TrackerSnapshot: Sendable, Equatable {
    /// Index into `PreparedScript.words` of the word the speaker is on or about to say.
    /// Words before it are spoken. Range `0...words.count`.
    public var position: Int
    public var state: TrackingState
    /// 0...1.
    public var confidence: Double
    /// True on the update where the position moved by a re-acquisition (skip or return) or a seek,
    /// so the UI can animate the move instead of scrolling through it.
    public var didJump: Bool

    public init(position: Int, state: TrackingState, confidence: Double, didJump: Bool) {
        self.position = position
        self.state = state
        self.confidence = confidence
        self.didJump = didJump
    }
}
