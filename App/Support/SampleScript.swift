import ScriptKit

enum SampleScript {
    static let title = "Start here"

    /// The first thing a new user reads aloud. It teaches the prompter by using it: the bracketed lines are
    /// directions the reader sees but does not say, and each section asks for one thing the introduction ticks off.
    static let body = """
    # Follow along

    [Press ⌃⌥Space, then read aloud]

    This is Eyeline. Your words sit just under your camera, so while you read them, you are looking at the people you are talking to.

    Read at your own pace. The prompter follows your voice, not a clock. [breathe]

    # Go off script

    Now stop reading for a moment and say something that is not written here, like what you had for breakfast. [Talk off script]

    Welcome back. The prompter held still while you were off script, and carried on when you returned.

    # Skip ahead

    Next, skip the paragraph below and read the one after it. [Skip the next paragraph]

    This paragraph is here to be skipped, so nobody needs to hear it. Jump straight past it to the next one.

    Here you are, past it. Talks rarely go to plan, so Eyeline finds your place from your words, and moves only once it is sure.

    # Your turn

    That is the whole idea. Hover over the prompter to pause it, change the speed or make the text bigger. Then close it and write your own script.
    """

    static var script: Script { Script(title: title, body: body) }
}
