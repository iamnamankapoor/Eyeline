@testable import TrackingKit

/// The script read in the live traces: `SampleScript.body` from App/Support/SampleScript.swift.
enum SampleScript {
    static let body = """
    # Welcome

    This is Offbook. Your words sit right under the camera, so when you read them you are looking at the people you are talking to.

    Press play, or use Control Option Space, and read this out loud at your own pace. [breathe] There is no rush.

    # Make it yours

    Hover over the prompter to pause it and see the controls. You can change the speed, the size of the text, and jump between sections.

    Drag the bottom edge to show more lines. Drag a side to make it wider or narrower. Narrow is better: the less your eyes travel, the less anyone can tell you are reading.

    # Scripts and cards

    A script can scroll from top to bottom, which suits a recording. Or it can be a set of cards, one per heading, which suits a call where the questions come in any order.

    Brackets are for you, not for the audience. [smile] Use them for reminders about delivery.

    # That's it

    Close this and write your own. Everything you write is saved as a plain text file on this Mac and never leaves it.
    """

    /// The words the app's ScriptKit parser makes of `body`, which this target cannot import: heading words
    /// without the `#`, unspoken; `[cues]` unspoken; a new section at each heading.
    static let words: [ScriptWord] = {
        var words: [ScriptWord] = []
        var section = -1
        var inCue = false
        for line in body.split(separator: "\n") {
            if line.hasPrefix("#") {
                section += 1
                words += line.drop { $0 == "#" }.split(separator: " ").map { ScriptWord(text: String($0), isSpoken: false, section: section) }
                continue
            }
            for piece in line.split(separator: " ") {
                if piece.hasPrefix("[") { inCue = true }
                words.append(ScriptWord(text: String(piece), isSpoken: !inCue, section: section))
                if piece.contains("]") { inCue = false }
            }
        }
        return words
    }()

    static let script = PreparedScript(words: words)
}
