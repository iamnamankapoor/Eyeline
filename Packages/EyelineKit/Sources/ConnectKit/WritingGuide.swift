import Foundation

/// What a model needs to know to write a script that reads well in Eyeline.
public enum WritingGuide {
    public static let text = """
    # Writing for Eyeline

    Eyeline is a teleprompter. The speaker reads the script from a strip just under their camera while Eyeline follows their voice. Write for the ear, in the speaker's own voice, so they can say it without rewording.

    ## Structure
    - The title is stored separately. Do not repeat it as a heading at the top.
    - A line starting with `#` is a heading and starts a new section. In a cards script each section is one card; in a scroll script headings are places the speaker can jump to. A line of three dashes `---` starts a section without a heading.
    - Headings are shown, not said: they are not counted as spoken words and add no time.
    - Blank lines separate paragraphs. Keep paragraphs short.

    ## Marks
    - `[text in brackets]` is a cue: shown to the speaker, never expected to be said, so it is not counted as spoken words and adds no time. Use cues for stage directions such as [pause], [next slide], [smile]. Keep them short.
    - `*word*` emphasizes a word or a phrase.
    - `<!-- comments -->` are hidden from the prompter.
    - Lines starting with `- ` or `1. ` show as list items. Links, tables, images and code show as plain text, so leave them out.

    ## Speakable text
    - Short sentences, one idea each. Break long sentences where the speaker would breathe.
    - Write what the speaker will say. Numbers can stay as digits: Eyeline follows "2026", "$40" and "15%" when they are read aloud. Spell out names or terms the speaker should say a particular way.
    - In a scroll script, write full sentences rather than bullet fragments.

    ## Layouts
    - scroll: one continuous text read from top to bottom. For talks, videos and presentations.
    - cards: one section on screen at a time, for calls, demos and Q&A, where the speaker moves between topics in any order. Keep each card glanceable: a heading and a few short lines, about 60 words at most. Use headings people would search for, because the speaker finds cards by typing part of a heading.

    ## Timing
    - Call estimate_duration to check how long a script takes, and how many words to add or cut to fit a time. It counts spoken words only: headings, cues and comments are left out.
    - Estimates use the user's measured speaking pace once Eyeline has one, otherwise a standard 150 words a minute. Each result says which, so do not call a standard estimate the user's own pace.
    - Set targetSeconds when the speaker has a time limit. While they read, Eyeline shows whether they are ahead or behind it.
    - For a scroll script the target is a length to hit. For cards it is a ceiling, the most time the conversation should take: a deck under it fits, so never pad cards to reach it.
    """

    /// For the server's `instructions`: when to use the tools, in two sentences.
    public static let instructions = "Eyeline is the user's teleprompter on this Mac. Use these tools to write, read and change the scripts in the user's Eyeline library and to drive the prompter; call get_writing_guide before writing a new script."

    /// The `write_script` prompt: turns material the user gives into a script and saves it.
    public static func prompt(material: String?, minutes: String?) -> String {
        var parts = ["Write a script for Eyeline, my teleprompter, and save it with the create_script tool."]
        if let minutes, !minutes.trimmingCharacters(in: .whitespaces).isEmpty {
            parts.append("It should take about \(minutes.trimmingCharacters(in: .whitespaces)) minutes to say at my pace: check with estimate_duration and set targetSeconds.")
        }
        parts.append("Follow this guide:\n\n" + text)
        if let material, !material.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("Work from this material:\n\n" + material)
        } else {
            parts.append("Ask me what the script is for if it is not clear from our conversation.")
        }
        return parts.joined(separator: "\n\n")
    }
}
