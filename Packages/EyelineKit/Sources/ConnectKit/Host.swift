import Foundation
import ScriptKit

/// What the MCP tools and the phone remote need from the running app. The app implements it over its library
/// and prompter; tests implement it over a real `ScriptStore` in a temporary folder.
@MainActor
public protocol EyelineHost: AnyObject {
    /// Throws `HostUnavailable` when the app cannot be reached, so every tool that needs it fails with the same clear
    /// message. Called before each such tool runs.
    func checkAvailable() throws
    /// The active scripts folder, after taking in changes other apps made to it and saving any edits still waiting
    /// in the editor, so a tool reads and edits each file as it is on disk now.
    func library() -> ScriptStore
    /// The later of when a prompter session last showed the script and when its file last changed. Listing, reading
    /// and selecting it in the editor do not move it.
    func lastUsedDate(of summary: ScriptSummary) -> Date?
    var pace: SpeakingPace { get }
    /// Writes a script an AI tool made or changed, keeping what it replaces as a version, and shows the change in
    /// the library. `existing` is nil for a new script. Returns the file the script now lives in.
    func save(_ script: Script, at existing: URL?, change: ScriptChange) throws -> URL
    /// Opens the script paused. With a section, counted from zero among the script's own, it opens there, with
    /// `wordsIntoSection` of its spoken words before the reading line; opening another script than the one showing
    /// starts a new history for back.
    func openInPrompter(_ url: URL, section: Int?, wordsIntoSection: Int) throws
    func control(_ command: PrompterCommand) throws
    /// The running prompter, or nil when it is closed.
    var prompterState: PrompterSnapshot? { get }
}

public struct HostUnavailable: Error, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

public enum ScriptChange: Sendable, Equatable {
    case created
    case updated
}

/// The speaker's words per minute for estimates, and where that number comes from.
public struct SpeakingPace: Sendable, Equatable {
    public enum Source: String, Sendable {
        /// Measured while the prompter followed their voice.
        case measured
        /// The fixed speed the prompter is set to scroll at.
        case fixedSpeed = "fixed speed"
        /// No measurement yet.
        case standard
    }

    public var wordsPerMinute: Double
    public var source: Source

    public init(wordsPerMinute: Double, source: Source) {
        self.wordsPerMinute = wordsPerMinute
        self.source = source
    }

    public func seconds(forWords words: Int) -> Int {
        Int(exactSeconds(forWords: words).rounded())
    }

    /// Whole seconds for each part of a script that add up to `seconds(forWords:)` of the whole: each part gets the
    /// whole seconds it fills, and the seconds left over go to the parts with the largest remainders, earlier parts first.
    public func seconds(forParts words: [Int]) -> [Int] {
        let exact = words.map(exactSeconds(forWords:))
        var whole = exact.map { Int($0.rounded(.down)) }
        let left = seconds(forWords: words.reduce(0, +)) - whole.reduce(0, +)
        let remainder = exact.indices.map { exact[$0] - Double(whole[$0]) }
        let byRemainder = exact.indices.sorted { remainder[$0] != remainder[$1] ? remainder[$0] > remainder[$1] : $0 < $1 }
        for index in byRemainder.prefix(max(left, 0)) { whole[index] += 1 }
        return whole
    }

    private func exactSeconds(forWords words: Int) -> Double {
        Double(words) / max(wordsPerMinute, 1) * 60
    }
}

public enum PrompterCommand: Sendable, Equatable {
    case play
    case pause
    case togglePlaying
    case next
    case previous
    case back
    /// A section of the deck, counted from zero.
    case jump(Int)
    case faster
    case slower
    /// Shows the prompter with the script open in the editor.
    case show
    case hide
}

/// The prompter as a phone or an AI tool sees it.
public struct PrompterSnapshot: Sendable, Equatable {
    public struct Section: Sendable, Equatable {
        /// The heading, or the first words of a section without one.
        public var title: String
        /// Nil when the section has no heading of its own.
        public var heading: String?
        public var isPinned: Bool
        public init(title: String, heading: String?, isPinned: Bool) {
            self.title = title
            self.heading = heading
            self.isPinned = isPinned
        }
    }

    /// What the speaker has in front of them, as text.
    public struct OnScreen: Sendable, Equatable {
        public enum Extent: String, Sendable {
            /// The whole card on show: its heading, then its text.
            case card
            /// The sentence at the reading line and up to `sentencesAfter` spoken sentences after it, with any cues and
            /// headings between them. A scrolling prompter shows more
            /// around them, depending on the size of its window.
            case sentences
        }

        public static let sentencesAfter = 2
        public var extent: Extent
        /// Headings as `# Heading` lines; cues, which the speaker sees but does not say, in [square brackets].
        public var text: String

        public init(extent: Extent, text: String) {
            self.extent = extent
            self.text = text
        }
    }

    public enum FixedSpeed: Sendable, Equatable {
        /// The user chose fixed speed.
        case chosen
        /// A voice mode is chosen but voice is not working, for the reason given, so the prompter scrolls at the fixed speed.
        case voiceUnavailable(String)
    }

    /// Where the reading line is, worked out from the deck the prompter shows.
    public struct Place: Sendable, Equatable {
        public var scriptProgress: Double
        public var cardProgress: Double?
        public var onScreen: OnScreen
        public var readingLine: String
        /// Spoken words of the section on show before the reading line.
        public var wordsIntoSection: Int
        /// The sentence that holds the reading line.
        public var sentence: String
    }

    public var scriptID: UUID
    public var title: String
    public var layout: ScriptLayout
    public var isPlaying: Bool
    /// What the prompter's status light says, such as "Following you".
    public var status: String
    /// How it moves, such as "Follow my words".
    public var mode: String
    public var sections: [Section]
    /// Counted from zero.
    public var currentSection: Int
    /// Spoken words before the reading line, as a share of the script's own spoken words: 0 at its first word, 1 at
    /// its end. Headings, cues and pinned cards do not count.
    public var scriptProgress: Double
    /// The same within the card on show. Nil while a scroll script is on show.
    public var cardProgress: Double?
    public var onScreen: OnScreen
    /// About a line's worth of words from the reading line, for the phone remote.
    public var readingLine: String
    /// Spoken words of the section on show before the reading line.
    public var wordsIntoSection: Int
    /// The sentence that holds the reading line.
    public var sentence: String
    public var elapsed: TimeInterval
    public var target: TimeInterval?
    /// Seconds ahead of the target pace, negative when behind. Nil without a target, and until the prompter has
    /// played for `ReadingSchedule.leadAfter` seconds.
    public var lead: Int?
    /// The fixed speed setting, which faster and slower change.
    public var wordsPerMinute: Int
    /// Why the prompter moves at the fixed speed now, or nil while it follows the voice or moves by hand.
    public var fixedSpeed: FixedSpeed?
    public var canGoBack: Bool
    /// False once the script's file has left the scripts folder, moved or deleted in another app. The prompter keeps
    /// the text it has and writes nothing back.
    public var isInLibrary: Bool

    public init(scriptID: UUID, title: String, layout: ScriptLayout, isPlaying: Bool, status: String, mode: String, sections: [Section],
                currentSection: Int, place: Place, elapsed: TimeInterval, target: TimeInterval?, lead: Int?, wordsPerMinute: Int,
                fixedSpeed: FixedSpeed?, canGoBack: Bool, isInLibrary: Bool = true) {
        self.scriptID = scriptID
        self.title = title
        self.layout = layout
        self.isPlaying = isPlaying
        self.status = status
        self.mode = mode
        self.sections = sections
        self.currentSection = currentSection
        scriptProgress = place.scriptProgress
        cardProgress = place.cardProgress
        onScreen = place.onScreen
        readingLine = place.readingLine
        wordsIntoSection = place.wordsIntoSection
        sentence = place.sentence
        self.elapsed = elapsed
        self.target = target
        self.lead = lead
        self.wordsPerMinute = wordsPerMinute
        self.fixedSpeed = fixedSpeed
        self.canGoBack = canGoBack
        self.isInLibrary = isInLibrary
    }

    /// - Parameters:
    ///   - deck: the script's own sections, then any pinned cards, as the prompter holds them.
    ///   - ownTokens: how many of the deck's tokens are the script's own.
    ///   - section: the section on show, counted from zero.
    ///   - position: the reading line, in token units.
    ///   - ownPosition: the last place in the script's own text, which differs from `position` while a pinned card is up.
    ///   - showsCard: one card is on show, rather than the whole scrolling script.
    public static func place(in deck: ParsedScript, ownTokens: Int, section: Int, position: Double, ownPosition: Double, showsCard: Bool) -> Place {
        let counts = SpokenWordCounts(deck.tokens)
        let card = deck.sections.indices.contains(section) ? deck.sections[section].tokens : 0..<0
        let shown = showsCard ? card : 0..<ownTokens
        let here = min(max(Int(position), shown.lowerBound), max(shown.upperBound - 1, shown.lowerBound))
        let onScreen = showsCard
            ? OnScreen(extent: .card, text: deck.text(of: card))
            : OnScreen(extent: .sentences, text: deck.text(of: deck.sentences(at: here, following: OnScreen.sentencesAfter, within: shown)))
        let line = deck.tokens[here..<min(here + 14, shown.upperBound)].filter { $0.kind != .heading }.map(\.text)
        let sentence = deck.sentences(at: here, following: 0, within: shown).filter { deck.tokens[$0].kind != .heading }.map { deck.tokens[$0].text }
        return Place(
            scriptProgress: counts.fraction(at: ownPosition, within: 0..<ownTokens),
            cardProgress: showsCard ? counts.fraction(at: position, within: card) : nil,
            onScreen: onScreen,
            readingLine: line.joined(separator: " "),
            wordsIntoSection: Int(counts.words(before: min(max(position, Double(card.lowerBound)), Double(card.upperBound))) - counts.words(before: Double(card.lowerBound))),
            sentence: sentence.joined(separator: " ")
        )
    }
}
