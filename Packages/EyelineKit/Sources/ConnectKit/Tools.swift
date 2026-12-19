import Foundation
import ScriptKit

/// A failure a model can act on: a wrong argument, a missing script. Reported as a tool result with `isError`.
public struct ToolFailure: Error, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// One argument a tool takes. The tool's JSON Schema and the checks on what arrives are both made from this,
/// so they cannot disagree.
struct Parameter {
    enum Kind {
        case string(maxLength: Int)
        case integer(ClosedRange<Int>)
        case choice([String])
    }

    var name: String
    var kind: Kind
    var description: String
    var required = false
    /// For a number parameter: the text parameter that takes the value instead when a model sends words.
    /// Found in a live session: asked to choose a section, a model passes its heading as `section`.
    var wordsGoTo: String?

    var schema: JSONValue {
        switch kind {
        case .string(let maxLength): ["type": "string", "description": .string(description), "maxLength": .integer(maxLength)]
        case .integer(let range): ["type": "integer", "description": .string(description), "minimum": .integer(range.lowerBound), "maximum": .integer(range.upperBound)]
        case .choice(let values): ["type": "string", "description": .string(description), "enum": .array(values.map(JSONValue.string))]
        }
    }
}

/// Arguments after they have been checked against the tool's parameters.
struct Arguments {
    private var values: [String: JSONValue]

    init(_ raw: [String: JSONValue], for parameters: [Parameter]) throws(ToolFailure) {
        let known = Set(parameters.map(\.name))
        if let unknown = raw.keys.sorted().first(where: { !known.contains($0) }) {
            let list = parameters.map(\.name).joined(separator: ", ")
            throw ToolFailure(parameters.isEmpty ? "This tool takes no arguments, but got `\(unknown)`." : "Unknown argument `\(unknown)`. This tool takes: \(list).")
        }
        var values: [String: JSONValue] = [:]
        for parameter in parameters {
            guard let value = raw[parameter.name], value != .null else {
                if parameter.required { throw ToolFailure("Missing `\(parameter.name)`: \(parameter.description)") }
                continue
            }
            switch parameter.kind {
            case .string(let maxLength):
                guard let text = value.string else { throw ToolFailure("`\(parameter.name)` must be a string.") }
                guard text.count <= maxLength else { throw ToolFailure("`\(parameter.name)` is \(text.count) characters; the limit is \(maxLength).") }
                values[parameter.name] = .string(text)
            case .integer(let range):
                // Models sometimes send numbers as strings; "300" means 300.
                let number = value.int ?? value.string.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) })
                if number == nil, let words = value.string, let other = parameter.wordsGoTo, values[other] == nil {
                    values[other] = .string(words)
                    continue
                }
                guard let number, range.contains(number) else {
                    throw ToolFailure("`\(parameter.name)` must be a whole number from \(range.lowerBound) to \(range.upperBound).")
                }
                values[parameter.name] = .integer(number)
            case .choice(let choices):
                guard let text = value.string?.lowercased(), choices.contains(text) else {
                    throw ToolFailure("`\(parameter.name)` must be one of: \(choices.joined(separator: ", ")).")
                }
                values[parameter.name] = .string(text)
            }
        }
        self.values = values
    }

    func string(_ name: String) -> String? { values[name]?.string }
    func int(_ name: String) -> Int? { values[name]?.int }
    func has(_ name: String) -> Bool { values[name] != nil }
}

/// What a tool returns: text for the model to read, and the same facts as structured data.
struct ToolOutput {
    var text: String
    var structured: JSONValue
}

struct ToolAnnotations {
    var readOnly: Bool
    var destructive = false
    var idempotent = false

    var json: JSONValue {
        var object: [String: JSONValue] = ["readOnlyHint": .bool(readOnly), "openWorldHint": false]
        if !readOnly {
            object["destructiveHint"] = .bool(destructive)
            object["idempotentHint"] = .bool(idempotent)
        }
        return .object(object)
    }
}

struct Tool {
    var name: String
    var title: String
    var description: String
    var parameters: [Parameter]
    var annotations: ToolAnnotations
    /// False only for tools that work without the app, such as the writing guide.
    var needsApp = true
    var run: @MainActor (Arguments, EyelineHost) throws -> ToolOutput

    var definition: JSONValue {
        var schema: [String: JSONValue] = [
            "type": "object",
            "properties": .object(Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0.schema) })),
            "additionalProperties": false,
        ]
        let required = parameters.filter(\.required).map { JSONValue.string($0.name) }
        if !required.isEmpty { schema["required"] = .array(required) }
        return [
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": .object(schema),
            "annotations": annotations.json,
        ]
    }
}

// MARK: The tools

enum Tools {
    static let all: [Tool] = [
        listScripts, readScript, createScript, updateScript, updateSection, estimateDuration, writingGuide,
        openInPrompter, prompterControl, prompterState,
    ]

    static func named(_ name: String) -> Tool? { all.first { $0.name == name } }

    private static let id = Parameter(name: "id", kind: .string(maxLength: 64), description: "The script's id, from list_scripts.")
    private static let titleLimit = 120
    private static let bodyLimit = 500_000
    private static let targetRange = 0...36_000

    /// The one change made to a body a tool sends: `cleanBody`.
    private static let bodyClause = "The text is saved exactly as sent, except that Windows line endings (\\r\\n) become \\n."

    /// What `lastUsed` means, so a model can tell why an order changed.
    private static let lastUsedClause = "lastUsed is the later of when the script was last shown in the prompter and when its file last changed; listing, reading or opening it in the editor does not move it."

    /// How every tool that gives a time says where the speed comes from.
    private static let paceClause = "at the user's measured speaking pace once Eyeline has one, otherwise at a standard 150 words a minute (or at the prompter's fixed speed when it is set to scroll at one); the result says which"

    static let listScripts = Tool(
        name: "list_scripts",
        title: "List scripts",
        description: "Lists every script in the user's Eyeline library, most recently used first, with its id, layout, spoken word count, how long it takes to say \(paceClause), and, for a script with a target time, whether it fits. \(lastUsedClause)",
        parameters: [],
        annotations: ToolAnnotations(readOnly: true)
    ) { _, host in
        let store = host.library()
        let pace = host.pace
        let summaries = try store.list().sorted { (host.lastUsedDate(of: $0) ?? .distantPast) > (host.lastUsedDate(of: $1) ?? .distantPast) }
        let scripts: [JSONValue] = summaries.map { summary in
            var row: [String: JSONValue] = [
                "id": .string(summary.id.uuidString),
                "title": .string(summary.title),
                "layout": .string(summary.layout.rawValue),
                "words": .integer(summary.wordCount),
                "estimatedSeconds": .integer(pace.seconds(forWords: summary.wordCount)),
                "lastUsed": JSONValue(host.lastUsedDate(of: summary).map(iso)),
            ]
            if summary.isPinnedCards { row["pinnedCards"] = true }
            if let fit = fit(summary.wordCount, summary.targetDuration, summary.layout, pace) { row.merge(fit.fields) { $1 } }
            return .object(row)
        }
        let lines = summaries.map { summary in
            let pinned = summary.isPinnedCards ? ", pinned cards" : ""
            let target = fit(summary.wordCount, summary.targetDuration, summary.layout, pace).map { ". \($0.advice)" } ?? ""
            return "- “\(summary.title)” (id \(summary.id.uuidString)): \(summary.layout.rawValue)\(pinned), \(summary.wordCount) words, about \(clock(pace.seconds(forWords: summary.wordCount)))\(target)"
        }
        let header = summaries.isEmpty ? "The library is empty." : "\(summaries.count) \(summaries.count == 1 ? "script" : "scripts"), most recently used first. Times are \(paceDescription(pace))."
        return ToolOutput(text: ([header] + lines).joined(separator: "\n"), structured: [
            "scripts": .array(scripts),
            "pace": paceJSON(pace),
        ])
    }

    static let readScript = Tool(
        name: "read_script",
        title: "Read a script",
        description: "Returns a script's text in Eyeline's Markdown, exactly as saved, with its layout, sections, how long it takes to say \(paceClause), and its target time and whether it fits. Give the id, or the exact title.",
        parameters: [id, Parameter(name: "title", kind: .string(maxLength: 200), description: "The script's exact title, if you do not have its id.")],
        annotations: ToolAnnotations(readOnly: true)
    ) { arguments, host in
        let store = host.library()
        let (_, script) = try find(arguments, in: store)
        let described = describe(script, pace: host.pace)
        var structured = described.structured
        structured["body"] = .string(script.body)
        return ToolOutput(text: described.text + "\n\n" + script.body, structured: .object(structured))
    }

    static let createScript = Tool(
        name: "create_script",
        title: "Create a script",
        description: "Saves a new script in the user's Eyeline library and shows it there. Write the body in Eyeline's Markdown (see get_writing_guide). If the title is taken, the script gets a numbered title, which the result reports. \(bodyClause) Returns the script's id, sections and word counts, how long it takes to say \(paceClause), and whether it fits its target time if it has one; not its text.",
        parameters: [
            Parameter(name: "title", kind: .string(maxLength: 200), description: "A short title. It is also the file name.", required: true),
            Parameter(name: "body", kind: .string(maxLength: bodyLimit), description: "The script in Eyeline's Markdown, without the title.", required: true),
            Parameter(name: "layout", kind: .choice(["scroll", "cards"]), description: "scroll for a talk read top to bottom (the default); cards for a call, one section at a time."),
            Parameter(name: "targetSeconds", kind: .integer(targetRange), description: "How long the speaker has, in seconds. Leave it out, or send 0, for no target."),
        ],
        annotations: ToolAnnotations(readOnly: false, destructive: false, idempotent: false)
    ) { arguments, host in
        let store = host.library()
        let wanted = try cleanTitle(arguments.string("title") ?? "")
        let title = store.uniqueTitle(startingWith: wanted)
        var script = Script(title: title, layout: ScriptLayout(rawValue: arguments.string("layout") ?? "scroll") ?? .scroll, body: cleanBody(arguments.string("body") ?? ""))
        script.targetDuration = arguments.int("targetSeconds").flatMap { $0 > 0 ? TimeInterval($0) : nil }
        _ = try host.save(script, at: nil, change: .created)
        let described = describe(script, pace: host.pace)
        let renamed = title == wanted ? "" : " A script called “\(wanted)” already exists, so this one is called “\(title)”."
        var structured = described.structured
        if title != wanted { structured["requestedTitle"] = .string(wanted) }
        return ToolOutput(text: "Created “\(title)”.\(renamed) It is in the user's library now.\n" + described.text, structured: .object(structured))
    }

    static let updateScript = Tool(
        name: "update_script",
        title: "Update a script",
        description: "Changes a script's title, text, layout or target time. Send only what changes. The text it replaces is kept in the script's versions, so the user can go back. \(bodyClause) A body that differs from the saved text in any other way, even only by a final newline, is a change. Returns what changed; when the text changed, the spoken words and time before and after; the sections and word counts, how long it takes to say \(paceClause), and whether it fits its target time if it has one; not the text, which read_script returns.",
        parameters: [
            Parameter(name: "id", kind: .string(maxLength: 64), description: "The script's id, from list_scripts.", required: true),
            Parameter(name: "title", kind: .string(maxLength: 200), description: "A new title. It is also the file name, so it must not be taken."),
            Parameter(name: "body", kind: .string(maxLength: bodyLimit), description: "The whole new text in Eyeline's Markdown. To change one section, use update_section."),
            Parameter(name: "layout", kind: .choice(["scroll", "cards"]), description: "scroll or cards."),
            Parameter(name: "targetSeconds", kind: .integer(targetRange), description: "How long the speaker has, in seconds; 0 removes the target."),
        ],
        annotations: ToolAnnotations(readOnly: false, destructive: true, idempotent: true)
    ) { arguments, host in
        let (summary, original) = try find(arguments, in: host.library())
        guard ["title", "body", "layout", "targetSeconds"].contains(where: arguments.has) else {
            throw ToolFailure("Nothing to change. Send at least one of: title, body, layout, targetSeconds.")
        }
        var script = original
        var changed: [String] = []
        if let title = arguments.string("title") {
            let cleaned = try cleanTitle(title)
            if cleaned != script.title {
                script.title = cleaned
                changed.append("title")
            }
        }
        if let body = arguments.string("body").map(cleanBody), body != script.body {
            script.body = body
            changed.append("body")
        }
        if let layout = arguments.string("layout").flatMap(ScriptLayout.init), layout != script.layout {
            script.layout = layout
            changed.append("layout")
        }
        if let seconds = arguments.int("targetSeconds") {
            let target = seconds > 0 ? TimeInterval(seconds) : nil
            if target != script.targetDuration {
                script.targetDuration = target
                changed.append("targetSeconds")
            }
        }
        do {
            if !changed.isEmpty { _ = try host.save(script, at: summary.url, change: .updated) }
        } catch ScriptStoreError.titleTaken(let title) {
            throw ToolFailure("A script called “\(title)” already exists. Choose another title.")
        }
        let pace = host.pace
        let described = describe(script, pace: pace)
        var structured = described.structured
        structured["changed"] = .array(changed.map(JSONValue.string))
        var lead = changed.isEmpty ? "Nothing changed: “\(script.title)” already says that." : "Updated \(changed.joined(separator: ", ")) of “\(script.title)”. The previous text is in its versions."
        if changed.contains("body") {
            let before = ScriptParser.parse(original.body).spokenWordCount
            let after = ScriptParser.parse(script.body).spokenWordCount
            structured["wordsBefore"] = .integer(before)
            structured["wordsAfter"] = .integer(after)
            structured["estimatedSecondsBefore"] = .integer(pace.seconds(forWords: before))
            structured["estimatedSecondsAfter"] = .integer(pace.seconds(forWords: after))
            lead += " \(words(after)) now (about \(clock(pace.seconds(forWords: after)))), \(before) before (about \(clock(pace.seconds(forWords: before))))."
        }
        return ToolOutput(text: lead + "\n" + described.text, structured: .object(structured))
    }

    static let updateSection = Tool(
        name: "update_section",
        title: "Update one section",
        description: "Replaces the text of one section of a script and leaves the rest of the file byte for byte as it is, including its blank lines. The section's heading stays; give the new text under it. Choose the section by number (from read_script) or by heading. \(headingClause) The result names the section it changed. Sending a section's current text changes nothing. The text it replaces is kept in the script's versions. Returns the section's word count before and after, every section's word count, how long the script takes to say \(paceClause), and whether it fits its target time if it has one; not the text.",
        parameters: [
            Parameter(name: "id", kind: .string(maxLength: 64), description: "The script's id, from list_scripts.", required: true),
            Parameter(name: "section", kind: .integer(1...10_000), description: "The section's number, counting from 1, as read_script lists them.", wordsGoTo: "heading"),
            Parameter(name: "heading", kind: .string(maxLength: 200), description: "The section's heading, or part of it, as in the `heading` of read_script's sections, if you do not give its number."),
            Parameter(name: "body", kind: .string(maxLength: bodyLimit), description: "The new text of the section, without its heading. A `#` heading inside it starts a new section.", required: true),
        ],
        annotations: ToolAnnotations(readOnly: false, destructive: true, idempotent: true)
    ) { arguments, host in
        let store = host.library()
        let (summary, original) = try find(arguments, in: store)
        let parsed = ScriptParser.parse(original.body)
        guard let index = try section(arguments, of: original.title, in: parsed) else {
            throw ToolFailure("Give either `section` (a number) or `heading`, not both or neither.")
        }
        guard let body = SectionEditing.replacingBody(ofSection: index, in: original.body, with: cleanBody(arguments.string("body") ?? "")) else {
            throw ToolFailure("Section \(index + 1) could not be found.")
        }
        var script = original
        script.body = body
        if body != original.body { _ = try host.save(script, at: summary.url, change: .updated) }
        let after = ScriptParser.parse(body)
        let wordsBefore = parsed.spokenWordCount(in: index)
        let wordsAfter = after.sections.indices.contains(index) ? after.spokenWordCount(in: index) : 0
        let described = describe(script, pace: host.pace)
        var structured = described.structured
        structured["updatedSection"] = [
            "number": .integer(index + 1),
            "heading": JSONValue(heading(of: index, in: parsed)),
            "wordsBefore": .integer(wordsBefore),
            "wordsAfter": .integer(wordsAfter),
        ]
        structured["changed"] = body == original.body ? [] : ["body"]
        let lead = body == original.body
            ? "Nothing changed: section \(index + 1) already says that."
            : "Updated section \(index + 1) (\(parsed.title(of: index))) of “\(script.title)”: \(words(wordsAfter)) now, \(wordsBefore) before. The previous text is in its versions."
        return ToolOutput(text: lead + "\n" + described.text, structured: .object(structured))
    }

    static let estimateDuration = Tool(
        name: "estimate_duration",
        title: "Estimate speaking time",
        description: "Counts the words a speaker would say in a script or in some text, and estimates how long that takes \(paceClause), section by section. Only spoken words count: headings and [cues in brackets] are shown to the speaker but not said, so they add no words and no time. Section times are rounded so that they add up to the total. Give a target, or use the script's own, to see whether it fits and, when it does not, how many words to add or cut. \(TargetFit.rules).",
        parameters: [
            Parameter(name: "id", kind: .string(maxLength: 64), description: "A script's id. Give this or `text`."),
            Parameter(name: "text", kind: .string(maxLength: bodyLimit), description: "Text in Eyeline's Markdown, such as a draft not saved yet."),
            Parameter(name: "targetSeconds", kind: .integer(1...36_000), description: "A time to fit, in seconds. Defaults to the script's own target, if it has one."),
            Parameter(name: "layout", kind: .choice(["scroll", "cards"]), description: "For `text`: scroll (the default) or cards, which decides how the target is judged. A script's own layout is used with `id`."),
        ],
        annotations: ToolAnnotations(readOnly: true)
    ) { arguments, host in
        let pace = host.pace
        let body: String
        var target = arguments.int("targetSeconds")
        var layout = ScriptLayout.scroll
        var name = "This text"
        switch (arguments.string("id"), arguments.string("text")) {
        case (_?, nil):
            if arguments.has("layout") { throw ToolFailure("`layout` is only for `text`; a script's own layout is used with `id`.") }
            let (_, script) = try find(arguments, in: host.library())
            body = script.body
            name = "“\(script.title)”"
            layout = script.layout
            if target == nil { target = script.targetDuration.map { Int($0) } }
        case (nil, let text?):
            body = text
            layout = arguments.string("layout").flatMap(ScriptLayout.init) ?? .scroll
        default:
            throw ToolFailure("Give either `id` or `text`, not both or neither.")
        }
        let parsed = ScriptParser.parse(body)
        let words = parsed.spokenWordCount
        let seconds = pace.seconds(forWords: words)
        var structured: [String: JSONValue] = [
            "words": .integer(words),
            "estimatedSeconds": .integer(seconds),
            "pace": paceJSON(pace),
            "sections": .array(sections(of: parsed, pace: pace)),
        ]
        var lines = ["\(name): \(words) spoken words, about \(clock(seconds)) \(paceDescription(pace))."]
        if let target {
            let fit = TargetFit(words: words, targetSeconds: target, layout: layout, pace: pace)
            structured.merge(fit.fields) { $1 }
            lines.append(fit.advice)
        }
        if parsed.sections.count > 1 {
            lines.append("Sections:")
            let times = pace.seconds(forParts: parsed.sections.indices.map(parsed.spokenWordCount(in:)))
            for index in parsed.sections.indices {
                lines.append("\(index + 1). \(parsed.title(of: index)): \(parsed.spokenWordCount(in: index)) words, about \(clock(times[index]))")
            }
        }
        return ToolOutput(text: lines.joined(separator: "\n"), structured: .object(structured))
    }

    static let writingGuide = Tool(
        name: "get_writing_guide",
        title: "How to write for Eyeline",
        description: "Explains Eyeline's script format and how to write text that is easy to say from a teleprompter: sections and cards, cues, emphasis, layouts and timing. Read it before writing a script.",
        parameters: [],
        annotations: ToolAnnotations(readOnly: true),
        needsApp: false
    ) { _, _ in
        ToolOutput(text: WritingGuide.text, structured: ["guide": .string(WritingGuide.text)])
    }

    static let openInPrompter = Tool(
        name: "open_in_prompter",
        title: "Open in the prompter",
        description: """
        Opens a script in Eyeline's prompter under the camera, paused, so the user can start reading when ready: at the start, \
        or at `section` (a number, or its heading), and `wordsIntoSection` spoken words into it, to return to a place. \(headingClause) \
        Playing listens through the microphone, so it does not start by itself. \
        \(historyClause) When it replaces another script, the result's previouslyShowing names that script, the section that was showing, \
        how many of its spoken words were before the reading line and the sentence there, and the text says how to open it there again. \
        Returns the prompter's state, as get_prompter_state does.
        """,
        parameters: [
            Parameter(name: "id", kind: .string(maxLength: 64), description: "The script's id, from list_scripts.", required: true),
            Parameter(name: "section", kind: .integer(1...10_000), description: "The section to open at, counting from 1, as read_script lists them. Leave it out to open at the start.", wordsGoTo: "heading"),
            Parameter(name: "heading", kind: .string(maxLength: 200), description: "The heading of the section to open at, or part of it, if you do not give its number."),
            Parameter(name: "wordsIntoSection", kind: .integer(0...100_000), description: "With a section: how many of its spoken words to put before the reading line, as wordsIntoSection in get_prompter_state and previouslyShowing. 0, the default, opens at its first word."),
        ],
        annotations: ToolAnnotations(readOnly: false, destructive: false, idempotent: true)
    ) { arguments, host in
        let (summary, script) = try find(arguments, in: host.library())
        let parsed = ScriptParser.parse(script.body)
        let index = try section(arguments, of: script.title, in: parsed)
        let wordsIn = arguments.int("wordsIntoSection") ?? 0
        if let index {
            let count = parsed.spokenWordCount(in: index)
            guard wordsIn <= count else { throw ToolFailure("Section \(index + 1) of “\(script.title)” has \(count) spoken words, so `wordsIntoSection` can be at most \(count).") }
        } else if wordsIn > 0 {
            throw ToolFailure("`wordsIntoSection` needs `section`: give the section it counts into.")
        }
        let before = host.prompterState
        try host.openInPrompter(summary.url, section: index, wordsIntoSection: wordsIn)
        let state = host.prompterState
        var text = "“\(script.title)” is open in the prompter, paused. The user starts it with the play button or their play shortcut, or you can call prompter_control with play."
        var structured = prompterJSON(state)
        if let before, before.scriptID != script.id {
            let id = before.scriptID.uuidString
            let shown = before.sections.indices.contains(before.currentSection) ? before.sections[before.currentSection] : nil
            if shown?.isPinned == true {
                structured["previouslyShowing"] = ["scriptId": .string(id), "title": .string(before.title), "section": sectionJSON(before)]
                text += " Before this, “\(before.title)” was showing with a pinned card up. To return to it, call open_in_prompter with id \(id)."
            } else {
                let number = before.currentSection + 1
                structured["previouslyShowing"] = [
                    "scriptId": .string(id), "title": .string(before.title), "section": sectionJSON(before),
                    "wordsIntoSection": .integer(before.wordsIntoSection), "sentenceAtReadingLine": .string(before.sentence),
                ]
                let sentence = before.sentence.isEmpty ? "" : ", at “\(before.sentence)”"
                text += " Before this, “\(before.title)” was showing at section \(number) (\(shown?.title ?? "")), \(words(before.wordsIntoSection)) in\(sentence)"
                    + " To return there, call open_in_prompter with id \(id), section \(number), wordsIntoSection \(before.wordsIntoSection)."
            }
        }
        return ToolOutput(text: text + "\n" + describe(state), structured: .object(structured))
    }

    /// What back can reach, said where a model would look for it.
    private static let historyClause = "back works within the script that is open; opening another script starts a new history, so back cannot return to the script before it."

    static let prompterControl = Tool(
        name: "prompter_control",
        title: "Control the prompter",
        description: """
        Plays, pauses, moves or closes the prompter, and returns its state afterwards, as get_prompter_state does. \
        play starts it; in a voice mode that turns on the microphone so the prompter follows the speaker. pause stops it. \
        next and previous step one section, staying within the script's own sections (or within the pinned cards while one is up); \
        next on the last and previous on the first stay where they are and say so. \
        jump goes to `section`, by number from get_prompter_state or by heading, starting at its first spoken word. \(headingClause) \
        back undoes the most recent move between sections, whether a next, previous or jump, or in cards the prompter following the speaker into another card: \
        it returns to the section, and the place in it, where the reading line was just before that move. Each back undoes one move, up to the last 20; \
        it does not undo reading forward within a section. \(historyClause) To return to a script that was open before, use open_in_prompter with its id and section. \
        close closes the prompter and turns off the microphone; the script stays in the library. \
        Every result carries moved: true when the reading line went to another section or another place in one, false when it stayed.
        """,
        parameters: [
            Parameter(name: "action", kind: .choice(["play", "pause", "next", "previous", "back", "jump", "close"]), description: "play, pause, next, previous, back (undo the last move between sections), jump (to `section`), or close.", required: true),
            Parameter(name: "section", kind: .integer(1...10_000), description: "For jump: the section's number, counting from 1.", wordsGoTo: "heading"),
            Parameter(name: "heading", kind: .string(maxLength: 200), description: "For jump: the section's heading, or part of it, if you do not give its number."),
        ],
        annotations: ToolAnnotations(readOnly: false, destructive: false, idempotent: false)
    ) { arguments, host in
        let action = arguments.string("action") ?? ""
        if action != "jump", arguments.has("section") || arguments.has("heading") { throw ToolFailure("`section` and `heading` are only for jump.") }
        let closed = prompterJSON(nil).merging(["moved": false]) { $1 }
        guard let before = host.prompterState else {
            if action == "close" { return ToolOutput(text: "The prompter is already closed.", structured: .object(closed)) }
            throw ToolFailure("The prompter is not open. Open a script with open_in_prompter first.")
        }
        let command: PrompterCommand
        switch action {
        case "play": command = .play
        case "pause": command = .pause
        case "next": command = .next
        case "previous": command = .previous
        case "close": command = .hide
        case "back":
            guard before.canGoBack else { throw ToolFailure("There is nothing to go back to: the prompter has not moved between sections since it opened, or every move has been undone.") }
            command = .back
        default:
            if let number = arguments.int("section"), !before.sections.indices.contains(number - 1) {
                throw ToolFailure("There is no section \(number); the prompter has \(before.sections.count).")
            }
            guard let index = try section(arguments, of: before.title, headings: before.sections.map(\.heading)) else {
                throw ToolFailure("jump needs `section`, a number from 1 to \(before.sections.count), or `heading`.")
            }
            command = .jump(index)
        }
        try host.control(command)
        let after = host.prompterState
        if command == .hide {
            guard after == nil else { throw ToolFailure("The prompter did not close.") }
            return ToolOutput(text: "Closed the prompter. The microphone is off. “\(before.title)” is still in the library.", structured: .object(closed))
        }
        let moved = after.map { ($0.currentSection, $0.wordsIntoSection, $0.scriptProgress, $0.cardProgress) != (before.currentSection, before.wordsIntoSection, before.scriptProgress, before.cardProgress) } ?? false
        var structured = prompterJSON(after)
        structured["moved"] = .bool(moved)
        let stayed = !moved && (command == .next || command == .previous) ? endNote(before, last: command == .next) + "\n" : ""
        return ToolOutput(text: stayed + describe(after), structured: .object(structured))
    }

    /// Why a step went nowhere: the section on show is already the last, or the first, of its group.
    private static func endNote(_ state: PrompterSnapshot, last: Bool) -> String {
        let pinned = state.sections.indices.contains(state.currentSection) && state.sections[state.currentSection].isPinned
        let group = state.sections.indices.filter { state.sections[$0].isPinned == pinned }
        let place = (group.firstIndex(of: state.currentSection) ?? 0) + 1
        let noun = pinned ? "pinned card" : state.layout == .cards ? "card" : "section"
        return "Already on the \(last ? "last" : "first") \(noun), \(place) of \(group.count)."
    }

    static let prompterState = Tool(
        name: "get_prompter_state",
        title: "Prompter state",
        description: """
        Reports what the prompter is doing and what is on screen. Fields: open; scriptId, title, layout; inLibrary (false once \
        the script's file was moved out of the scripts folder or deleted: the prompter keeps the text it has and saves nothing back); \
        playing, status, mode; section (number, and heading as in read_script's sections, or a null heading and opensWith, its first words) and sectionCount, which counts pinned cards too; \
        wordsIntoSection, the section's spoken words before the reading line, which open_in_prompter takes to return to this place, and sentenceAtReadingLine; \
        scriptProgress, the share of the script's spoken words before the reading line, from 0 at its first word to 1 at its end, not counting headings, cues or pinned cards; \
        cardProgress, the same within the card on show, or null when a scroll script is on show; \
        onScreen: with kind "card", text is the whole card on show, its heading as a `# ` line and then its text; with kind "sentences", \
        text is the sentence at the reading line and the next two spoken sentences; cues and headings between them stay in place and are not counted as sentences, \
        while the scrolling prompter shows more around them; in both, cues the speaker sees but does not say are in [square brackets]; \
        elapsedSeconds, targetSeconds, and leadSeconds (ahead of the target pace when positive, behind when negative; null without a target and until the prompter has played for \(Int(ReadingSchedule.leadAfter)) seconds); \
        fixedSpeedWordsPerMinute, only while the prompter scrolls at its fixed speed, which is not the user's speaking pace: when the user chose fixed speed, \
        or when a voice mode is chosen but voice is unavailable, with voiceUnavailable saying why; canGoBack.
        """,
        parameters: [],
        annotations: ToolAnnotations(readOnly: true)
    ) { _, host in
        let state = host.prompterState
        return ToolOutput(text: describe(state), structured: .object(prompterJSON(state)))
    }

    // MARK: Helpers

    /// The section `section` (a number) or `heading` names, counted from zero, or nil when neither is given. Words sent
    /// as `section` arrive as `heading`, and are matched as `headingClause` says. `headings` holds each section's own
    /// heading, or nil for one without.
    private static func section(_ arguments: Arguments, of title: String, headings: [String?]) throws -> Int? {
        switch (arguments.int("section"), arguments.string("heading")) {
        case (nil, nil):
            return nil
        case (let number?, nil):
            guard headings.indices.contains(number - 1) else {
                throw ToolFailure("“\(title)” has \(headings.count) \(headings.count == 1 ? "section" : "sections"); there is no section \(number).")
            }
            return number - 1
        case (nil, let heading?):
            let listed = { (indices: [Int]) in indices.map { "\($0 + 1). “\(headings[$0] ?? "")”" }.joined(separator: ", ") }
            switch SectionEditing.section(headed: heading, among: headings) {
            case .found(let index):
                return index
            case .ambiguous(let indices):
                throw ToolFailure("“\(heading)” matches more than one section of “\(title)”: \(listed(indices)). Give the section's number as `section`, or more of its heading.")
            case .none:
                let titled = headings.indices.filter { headings[$0] != nil }
                throw ToolFailure("No section of “\(title)” has a heading that matches “\(heading)”. Its headings are: \(titled.isEmpty ? "none" : listed(titled)). Use `section` with a number instead.")
            }
        default:
            throw ToolFailure("Give either `section` (a number) or `heading`, not both.")
        }
    }

    private static func section(_ arguments: Arguments, of title: String, in parsed: ParsedScript) throws -> Int? {
        try section(arguments, of: title, headings: parsed.sections.indices.map { heading(of: $0, in: parsed) })
    }

    /// How words that name a section are matched, said in every tool that takes them.
    private static let headingClause = "Part of a heading works: an exact heading wins, then the one heading that starts with the words, then the one that contains them all; when several match, nothing happens and the result lists them."

    private static func find(_ arguments: Arguments, in store: ScriptStore) throws -> (ScriptSummary, Script) {
        let summaries = try store.list()
        let summary: ScriptSummary
        if let id = arguments.string("id") {
            guard let uuid = UUID(uuidString: id.trimmingCharacters(in: .whitespaces)) else {
                throw ToolFailure("“\(id)” is not a script id. Ids look like 9F1C2D3E-…; call list_scripts to see them.")
            }
            guard let found = summaries.first(where: { $0.id == uuid }) else {
                throw ToolFailure("No script has the id \(uuid.uuidString). It may have been renamed outside Eyeline or deleted; call list_scripts.")
            }
            summary = found
        } else if let title = arguments.string("title") {
            let exact = summaries.filter { $0.title == title }
            let loose = summaries.filter { $0.title.caseInsensitiveCompare(title.trimmingCharacters(in: .whitespaces)) == .orderedSame }
            guard let found = exact.count == 1 ? exact[0] : loose.count == 1 ? loose[0] : nil else {
                throw ToolFailure("No script is titled “\(title)”. Call list_scripts to see the titles.")
            }
            summary = found
        } else {
            throw ToolFailure("Give the script's `id` (from list_scripts) or its exact `title`.")
        }
        return (summary, try store.load(summary.url))
    }

    private static func cleanTitle(_ title: String) throws(ToolFailure) -> String {
        let printable = String(String.UnicodeScalarView(title.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : $0 }))
        let cleaned = printable.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        guard !cleaned.isEmpty else { throw ToolFailure("The title is empty.") }
        guard cleaned.count <= titleLimit else { throw ToolFailure("The title is \(cleaned.count) characters; keep it under \(titleLimit).") }
        guard !cleaned.hasPrefix(".") else { throw ToolFailure("A title cannot start with a dot.") }
        return cleaned
    }

    /// Windows line endings become `\n`; nothing else changes, as `bodyClause` tells the model.
    private static func cleanBody(_ body: String) -> String {
        body.replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// A section's own heading, or nil when it has none.
    private static func heading(of index: Int, in parsed: ParsedScript) -> String? {
        parsed.sections[index].title.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Every section with its words and seconds. The seconds add up to the script's `estimatedSeconds`.
    private static func sections(of parsed: ParsedScript, pace: SpeakingPace) -> [JSONValue] {
        let times = pace.seconds(forParts: parsed.sections.indices.map(parsed.spokenWordCount(in:)))
        return parsed.sections.indices.map { index in
            var section: [String: JSONValue] = [
                "number": .integer(index + 1),
                "heading": JSONValue(heading(of: index, in: parsed)),
                "words": .integer(parsed.spokenWordCount(in: index)),
                "estimatedSeconds": .integer(times[index]),
            ]
            if heading(of: index, in: parsed) == nil { section["opensWith"] = .string(parsed.title(of: index)) }
            return .object(section)
        }
    }

    /// A script without its text: what the write tools return, and what read_script returns along with the text.
    private static func describe(_ script: Script, pace: SpeakingPace) -> (text: String, structured: [String: JSONValue]) {
        let parsed = ScriptParser.parse(script.body)
        let words = parsed.spokenWordCount
        let target = script.targetDuration.map { ", target \(clock(Int($0)))" } ?? ""
        var lines = ["“\(script.title)” (id \(script.id.uuidString)): \(script.layout.rawValue)\(target), \(words) spoken words, about \(clock(pace.seconds(forWords: words))) \(paceDescription(pace))."]
        if parsed.sections.count > 1 || parsed.sections.first?.title != nil {
            lines.append("Sections: " + parsed.sections.indices.map { "\($0 + 1). \(parsed.title(of: $0)) (\(parsed.spokenWordCount(in: $0)) words)" }.joined(separator: "; "))
        }
        var structured: [String: JSONValue] = [
            "id": .string(script.id.uuidString),
            "title": .string(script.title),
            "layout": .string(script.layout.rawValue),
            "targetSeconds": JSONValue(script.targetDuration.map { Int($0) }),
            "words": .integer(words),
            "estimatedSeconds": .integer(pace.seconds(forWords: words)),
            "pace": paceJSON(pace),
            "sections": .array(sections(of: parsed, pace: pace)),
        ]
        if script.isPinnedCards { structured["pinnedCards"] = true }
        if let fit = fit(words, script.targetDuration, script.layout, pace) {
            structured.merge(fit.fields) { $1 }
            lines.append(fit.advice)
        }
        return (lines.joined(separator: "\n"), structured)
    }

    private static func fit(_ words: Int, _ target: TimeInterval?, _ layout: ScriptLayout, _ pace: SpeakingPace) -> TargetFit? {
        target.map { TargetFit(words: words, targetSeconds: Int($0), layout: layout, pace: pace) }
    }

    static func prompterJSON(_ state: PrompterSnapshot?) -> [String: JSONValue] {
        guard let state else { return ["open": false] }
        var json: [String: JSONValue] = [
            "open": true,
            "scriptId": .string(state.scriptID.uuidString),
            "title": .string(state.title),
            "layout": .string(state.layout.rawValue),
            "inLibrary": .bool(state.isInLibrary),
            "playing": .bool(state.isPlaying),
            "status": .string(state.status),
            "mode": .string(state.mode),
            "section": sectionJSON(state),
            "wordsIntoSection": .integer(state.wordsIntoSection),
            "sentenceAtReadingLine": .string(state.sentence),
            "sectionCount": .integer(state.sections.count),
            "scriptProgress": .number(rounded(state.scriptProgress)),
            "cardProgress": state.cardProgress.map { .number(rounded($0)) } ?? .null,
            "onScreen": ["kind": .string(state.onScreen.extent.rawValue), "text": .string(state.onScreen.text)],
            "elapsedSeconds": .integer(Int(state.elapsed)),
            "targetSeconds": JSONValue(state.target.map { Int($0) }),
            "leadSeconds": JSONValue(state.lead),
            "canGoBack": .bool(state.canGoBack),
        ]
        if let fixedSpeed = state.fixedSpeed {
            json["fixedSpeedWordsPerMinute"] = .integer(state.wordsPerMinute)
            if case .voiceUnavailable(let reason) = fixedSpeed { json["voiceUnavailable"] = .string(reason) }
        }
        return json
    }

    /// The section on show, named as read_script names sections: its heading, or null and its first words.
    private static func sectionJSON(_ state: PrompterSnapshot) -> JSONValue {
        guard state.sections.indices.contains(state.currentSection) else { return ["number": .integer(state.currentSection + 1), "heading": .null] }
        let section = state.sections[state.currentSection]
        var json: [String: JSONValue] = ["number": .integer(state.currentSection + 1), "heading": JSONValue(section.heading)]
        if section.heading == nil { json["opensWith"] = .string(section.title) }
        return .object(json)
    }

    private static func words(_ count: Int) -> String {
        count == 1 ? "1 word" : "\(count) words"
    }

    private static func rounded(_ fraction: Double) -> Double {
        (fraction * 100).rounded() / 100
    }

    private static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    private static func describe(_ state: PrompterSnapshot?) -> String {
        guard let state else { return "The prompter is closed." }
        var lines: [String] = []
        if !state.isInLibrary {
            lines.append("The file of “\(state.title)” is no longer in the scripts folder: it was moved or deleted outside Eyeline. The prompter keeps showing the text it has and saves nothing back. Close it with prompter_control close.")
        }
        var moves = "“\(state.title)” is in the prompter, \(state.isPlaying ? "playing (\(state.status.lowercased()))" : "paused"). It moves by: \(state.mode)."
        switch state.fixedSpeed {
        case .chosen: moves += " It scrolls at a fixed \(state.wordsPerMinute) words a minute."
        case .voiceUnavailable(let reason): moves += " Voice is unavailable (\(reason)), so it scrolls at the fixed speed of \(state.wordsPerMinute) words a minute instead."
        case nil: break
        }
        lines.append(moves)
        let current = state.sections.indices.contains(state.currentSection) ? state.sections[state.currentSection] : nil
        let own = state.sections.filter { !$0.isPinned }.count
        let place = current?.isPinned == true
            ? "A pinned card is up: \(current?.title ?? "")."
            : "\(state.layout == .cards ? "Card" : "Section") \(state.currentSection + 1) of \(own): \(current?.title ?? "")."
        var progress = "\(words(state.wordsIntoSection)) into it; \(percent(state.scriptProgress)) of the script's spoken words are before the reading line"
        if let card = state.cardProgress { progress += ", \(percent(card)) of this card's" }
        lines.append(place + " " + progress + ".")
        var time = "Elapsed \(clock(Int(state.elapsed)))"
        if let target = state.target { time += " of \(clock(Int(target)))" }
        if let lead = state.lead { time += ", " + (abs(lead) < 5 ? "on time" : "\(clock(abs(lead))) \(lead > 0 ? "ahead" : "behind")") }
        lines.append(time + ".")
        if !state.onScreen.text.isEmpty {
            lines.append(state.onScreen.extent == .card
                ? "On screen, the whole card (cues in [brackets] are not said):\n\(state.onScreen.text)"
                : "At the reading line, this sentence and the next \(PrompterSnapshot.OnScreen.sentencesAfter) spoken ones, with any cues and headings between them; the prompter shows more around them (cues in [brackets] are not said):\n\(state.onScreen.text)")
        }
        return lines.joined(separator: "\n")
    }

    static func clock(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// Where the speed in an estimate comes from, said so that no one takes a standard speed for the user's own.
    private static func paceDescription(_ pace: SpeakingPace) -> String {
        let wpm = Int(pace.wordsPerMinute.rounded())
        return switch pace.source {
        case .measured: "at the user's measured pace of \(wpm) words a minute"
        case .fixedSpeed: "at the prompter's fixed speed of \(wpm) words a minute, which the user has chosen to read at"
        case .standard: "at a standard \(wpm) words a minute, because Eyeline has not measured the user's pace yet"
        }
    }

    private static func paceJSON(_ pace: SpeakingPace) -> JSONValue {
        ["wordsPerMinute": .integer(Int(pace.wordsPerMinute.rounded())), "source": .string(pace.source.rawValue)]
    }

    private static func iso(_ date: Date) -> String {
        date.formatted(.iso8601)
    }
}
