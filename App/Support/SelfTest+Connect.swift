#if DEBUG
import AppKit
import ConnectKit
import ScriptKit

/// Checks for the ways into Eyeline from outside: AI tools through the real library, the MCP and phone remote
/// listeners over loopback, the scripts folder and its watcher, and the display choice.
extension SelfTest {
    static func connectChecks() {
        toolsThroughTheLibrary()
        prompterThroughTheTools()
        restAndReopening()
        missingFileWhileInThePrompter()
        unchangedScriptsStayUntouched()
        toolsWorkOnTheFileAsItIsNow()
        lastUsedMovesOnlyForASessionOrAChange()
        externalEdits()
        movingScripts()
        mcpOverLoopback()
        remoteOverLoopback()
        remoteCommands()
        displayChoice()
        connectSettingsRoundTrip()
    }

    /// Calls a tool through an MCP server whose host is the real app model.
    private static func call(_ server: MCPServer, _ tool: String, _ arguments: [String: JSONValue]) -> JSONValue {
        let body = JSONValue.object(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(tool), "arguments": .object(arguments)]]).encoded()
        guard case .reply(let reply, _) = server.handle(body, headers: nil) else { return .null }
        return reply["result"] ?? .null
    }

    private static func toolsThroughTheLibrary() {
        let (model, folder) = scratchModel()
        let server = MCPServer(host: model, version: "test")
        let open = model.draft
        let created = call(server, "create_script", ["title": "From an AI tool", "body": "# One\n\nHello.\n\n# Two\n\nAgain."])
        let id = created["structuredContent"]?["id"]?.string.flatMap(UUID.init)
        check(model.summaries.contains { $0.title == "From an AI tool" }, "a script an AI tool creates is in the library at once")
        check(model.draft?.id == open?.id, "creating a script does not take the editor away from the open one")
        check(id.map { model.toolChanges[$0] == .created } == true, "and the new script is marked as added by an AI tool")
        model.selection = model.summaries.first { $0.title == "From an AI tool" }?.url
        check(model.editorNote?.text == "Added by an AI tool." && id.map { model.toolChanges[$0] == nil } == true, "opening it shows the note once")

        model.draft?.body = model.draft?.body.replacingOccurrences(of: "Hello.", with: "Hello. My own line.") ?? ""
        let updated = call(server, "update_section", ["id": .string(id?.uuidString ?? ""), "section": 2, "body": "Changed by the tool."])
        check(updated["isError"] == false && model.draft?.body.contains("Changed by the tool.") == true, "a change to the open script shows in the editor")
        check(model.draft?.body.contains("Hello. My own line.") == true, "edits not yet saved are saved first, not overwritten")
        check(model.editorNote?.text.hasPrefix("Changed by an AI tool just now") == true, "and a note says an AI tool changed it")
        check(model.versionHistory().contains { model.script(at: $0)?.body.contains("My own line.") == true && model.script(at: $0)?.body.contains("Again.") == true }, "the text before the change is kept as a version")
        try? FileManager.default.removeItem(at: folder)
    }

    /// Four cards of 8, 11, 19 and 25 spoken words: 19 of the 63 come before card 3.
    private static let deck = Script(title: "Four cards", layout: .cards, body: """
    # Opening
    Thanks for making time today. [smile] How are you?

    # Pricing
    It is thirty-nine dollars once, per person. No subscription at all.

    # Objection: we already use notes
    Notes pull your eyes away from people you see. This sits under the camera, so you keep eye contact.

    # Close
    Shall we set up a trial for your team this week? I can send the link now, and we can talk again on Friday afternoon.
    """)

    /// What a model reads about the running prompter: the progress it reports, the text on screen, and closing it.
    private static func prompterThroughTheTools() {
        let (model, folder) = scratchModel()
        model.settings.defaultMode = .fixed
        let server = MCPServer(host: model, version: "test")
        _ = try? model.store.save(deck, at: nil)
        model.loadLibrary()
        let id = JSONValue.string(deck.id.uuidString)

        let opened = call(server, "open_in_prompter", ["id": id])["structuredContent"]
        check(opened?["scriptProgress"] == 0.0 && opened?["cardProgress"] == 0.0 && model.session?.progress == 0, "a deck opens at 0% of the script and of the card, and so does the progress line (\(model.session?.progress ?? -1))")
        check(opened?["onScreen"]?["text"]?.string == "# Opening\nThanks for making time today. [smile] How are you?", "the whole first card is on screen, cue in brackets")
        let third = call(server, "prompter_control", ["action": "jump", "section": 3])["structuredContent"]
        check(third?["scriptProgress"] == 0.3 && third?["cardProgress"] == 0.0, "card 3 of 4 is 30% through the script by spoken words (\(third?["scriptProgress"] ?? .null))")
        check(model.session?.progress == 0, "the progress line starts a card at its first spoken word, not after its heading")
        check(third?["onScreen"]?["text"]?.string?.hasSuffix("so you keep eye contact.") == true, "and card 3 is on screen whole")
        let back = call(server, "prompter_control", ["action": "back"])["structuredContent"]
        check(back?["section"]?["number"] == 1 && back?["scriptProgress"] == 0.0 && back?["cardProgress"] == 0.0, "back returns to card 1 at 0% (\(back?["scriptProgress"] ?? .null))")

        model.draft?.layout = .scroll
        model.flushSave()
        model.startPrompter()
        let scroll = call(server, "get_prompter_state", [:])["structuredContent"]
        check(scroll?["onScreen"]?["kind"] == "sentences" && scroll?["onScreen"]?["text"]?.string == "Thanks for making time today. [smile] How are you?\n\n# Pricing\nIt is thirty-nine dollars once, per person.", "a scrolling script reports three whole spoken sentences at the reading line, the heading between them in place (\(scroll?["onScreen"]?["text"]?.string ?? "-"))")
        check(scroll?["cardProgress"] == .null, "and no card progress")
        let midway = call(server, "open_in_prompter", ["id": id, "section": 3, "wordsIntoSection": 5])["structuredContent"]
        check(midway?["section"]?["number"] == 3 && midway?["wordsIntoSection"] == 5 && midway?["sentenceAtReadingLine"] == "Notes pull your eyes away from people you see.",
              "a scrolling script opens 5 words into section 3 and reports that place (\(midway?["wordsIntoSection"] ?? .null))")
        _ = call(server, "prompter_control", ["action": "jump", "section": 4])
        let end = call(server, "prompter_control", ["action": "next"])
        check(end["structuredContent"]?["moved"] == false && end["content"]?.array?.first?["text"]?.string?.hasPrefix("Already on the last section, 4 of 4.") == true, "next on the last section says it stayed")

        let closed = call(server, "prompter_control", ["action": "close"])
        check(closed["isError"] == false && model.prompterState == nil && model.session == nil, "close closes the prompter")
        model.stopPrompter()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Third MCP pass: no ahead or behind before the prompter has played, the same for both layouts and after a jump;
    /// opening at a section and saying what was replaced; and the fixed speed only while the prompter moves at it.
    private static func restAndReopening() {
        let (model, folder) = scratchModel()
        model.settings.defaultMode = .tracking
        let server = MCPServer(host: model, version: "test")
        var timedDeck = deck
        timedDeck.targetDuration = 90
        let talk = Script(title: "Timed talk", layout: .scroll, targetDuration: 90, body: "# Intro\nGood morning, everyone.\n\n# Numbers\nRevenue grew twelve percent this year.\n\n# Close\nThank you.")
        _ = try? model.store.save(timedDeck, at: nil)
        _ = try? model.store.save(talk, at: nil)
        model.loadLibrary()

        let scroll = call(server, "open_in_prompter", ["id": .string(talk.id.uuidString)])["structuredContent"]
        check(scroll?["leadSeconds"] == .null && model.session?.lead == nil, "a scroll script just opened has no lead (\(scroll?["leadSeconds"] ?? .null))")
        check(scroll?["fixedSpeedWordsPerMinute"] == nil && scroll?["mode"] == "Follow my words", "following the voice, no fixed speed is reported")
        let cards = call(server, "open_in_prompter", ["id": .string(timedDeck.id.uuidString)])["structuredContent"]
        check(cards?["leadSeconds"] == .null && model.session?.lead == nil, "a deck that replaces it has no lead either (\(cards?["leadSeconds"] ?? .null))")
        check(cards?["previouslyShowing"]?["title"] == "Timed talk" && cards?["previouslyShowing"]?["section"]?["number"] == 1, "and the result names the script it replaced")
        let jumped = call(server, "prompter_control", ["action": "jump", "section": 3])["structuredContent"]
        check(jumped?["leadSeconds"] == .null && model.session?.lead == nil, "a jump before anyone has spoken is not being ahead (\(jumped?["leadSeconds"] ?? .null))")
        model.session?.simulateElapsed(ReadingSchedule.leadAfter - 1)
        check(model.session?.lead == nil, "nor a few seconds in")
        model.session?.simulateElapsed(ReadingSchedule.leadAfter)
        check(model.session?.lead != nil && model.prompterState?.lead != nil, "after \(Int(ReadingSchedule.leadAfter)) seconds of playing the lead is shown")

        let reopened = call(server, "open_in_prompter", ["id": .string(talk.id.uuidString), "section": "numbers"])["structuredContent"]
        check(reopened?["section"]?["number"] == 2 && model.session?.currentSection == 1 && reopened?["canGoBack"] == false, "a script opens at a section named by its heading, with a new history")
        check(reopened?["previouslyShowing"]?["title"] == "Four cards" && reopened?["previouslyShowing"]?["section"]?["number"] == 3, "and says the deck was on card 3")
        check(reopened?["leadSeconds"] == .null, "opening another script clears the lead")

        model.session?.simulateVoice(.unavailable(.microphoneDenied))
        let fallback = call(server, "get_prompter_state", [:])["structuredContent"]
        check(fallback?["fixedSpeedWordsPerMinute"]?.int == Int(model.settings.wordsPerMinute) && fallback?["voiceUnavailable"] == "Microphone is off.", "with voice unavailable, the fixed speed is reported and why")
        model.session?.mode = .fixed
        let fixed = call(server, "get_prompter_state", [:])["structuredContent"]
        check(fixed?["fixedSpeedWordsPerMinute"]?.int == Int(model.settings.wordsPerMinute) && fixed?["voiceUnavailable"] == nil, "in fixed speed, the speed is reported")
        model.session?.mode = .manual
        check(call(server, "get_prompter_state", [:])["structuredContent"]?["fixedSpeedWordsPerMinute"] == nil, "moving by hand, it is not")
        model.stopPrompter()
        try? FileManager.default.removeItem(at: folder)
    }

    /// The script in the prompter loses its file to another app: the prompter keeps going on the text it has, says the
    /// file is gone, and nothing writes it back.
    private static func missingFileWhileInThePrompter() {
        let (model, folder) = scratchModel()
        model.settings.defaultMode = .fixed
        let server = MCPServer(host: model, version: "test")
        let url = try? model.store.save(deck, at: nil)
        model.loadLibrary()
        _ = call(server, "open_in_prompter", ["id": .string(deck.id.uuidString)])
        let away = FileManager.default.temporaryDirectory.appending(path: "self-test-away-\(UUID().uuidString).md")
        if let url { try? FileManager.default.moveItem(at: url, to: away) }
        // A tool call can arrive before the folder watcher reports the move.
        _ = call(server, "list_scripts", [:])
        check(url.map { !FileManager.default.fileExists(atPath: $0.path) } == true, "a tool call before the watcher notices does not write the file back")
        model.folderChanged()
        let state = call(server, "get_prompter_state", [:])
        check(state["structuredContent"]?["inLibrary"] == false && state["structuredContent"]?["title"]?.string == deck.title, "the prompter keeps the script and says its file is gone")
        check(state["content"]?.array?.first?["text"]?.string?.contains("no longer in the scripts folder") == true, "in words too")
        _ = call(server, "list_scripts", [:])
        _ = call(server, "prompter_control", ["action": "next"])
        check(url.map { !FileManager.default.fileExists(atPath: $0.path) } == true, "nothing writes the file back")
        check(call(server, "prompter_control", ["action": "close"])["isError"] == false && model.session == nil, "and it closes")
        model.stopPrompter()
        try? FileManager.default.removeItem(at: away)
        try? FileManager.default.removeItem(at: folder)
    }

    /// Found in a live session on 2026-12-19: "Start here" was re-stamped while a model worked on other scripts.
    /// A script nobody changed keeps its bytes and its modification date through opening it, a session, tool calls on
    /// other scripts, a change in the folder, and a relaunch.
    private static func unchangedScriptsStayUntouched() {
        let (model, folder) = scratchModel()
        let settings = model.settings
        settings.defaultMode = .fixed
        let plain = folder.appending(path: "Plain notes.md")
        try? "# Notes\n\nWritten in another editor, with no front matter.\n".write(to: plain, atomically: true, encoding: .utf8)
        model.loadLibrary()
        guard let sample = model.summaries.first(where: { $0.title == SampleScript.title })?.url else { return check(false, "the sample script is there") }
        let past = Date(timeIntervalSince1970: 1_700_000_000)
        func stamp(_ url: URL) -> (Data?, Date?) {
            (try? Data(contentsOf: url), (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date)
        }
        for url in [sample, plain] { try? FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: url.path) }
        let before = [stamp(sample), stamp(plain)]

        var server = MCPServer(host: model, version: "test")
        model.selection = plain
        model.selection = sample
        func lastUsed() -> JSONValue? {
            call(server, "list_scripts", [:])["structuredContent"]?["scripts"]?.array?.first { $0["title"]?.string == SampleScript.title }?["lastUsed"]
        }
        let used = lastUsed()
        let other = call(server, "create_script", ["title": "Other", "body": "# One\nHello.\n\n# Two\nAgain."])["structuredContent"]?["id"] ?? .null
        _ = call(server, "update_section", ["id": other, "section": 2, "body": "Changed."])
        _ = call(server, "read_script", ["title": .string(SampleScript.title)])
        _ = call(server, "estimate_duration", ["id": other])
        check(used == .string(past.formatted(.iso8601)) && lastUsed() == used, "tool calls on other scripts do not move the open script's last used date (\(lastUsed() ?? .null))")
        model.startPrompter()
        _ = call(server, "open_in_prompter", ["id": other])
        _ = call(server, "get_prompter_state", [:])
        _ = call(server, "prompter_control", ["action": "close"])
        model.folderChanged()
        model.stopPrompter()

        let relaunched = AppModel(settings: settings, scriptsFolder: folder)
        server = MCPServer(host: relaunched, version: "test")
        relaunched.selection = plain
        _ = call(server, "list_scripts", [:])
        relaunched.selection = sample
        relaunched.flushSave()
        let after = [stamp(sample), stamp(plain)]
        check(after[0].0 == before[0].0 && after[0].1 == past, "the sample script's bytes and modification date are untouched (\(after[0].1.map { "\($0)" } ?? "-"))")
        check(after[1].0 == before[1].0 && after[1].1 == past, "a Markdown file from another editor gets no front matter and keeps its date")
        try? FileManager.default.removeItem(at: folder)
    }

    /// Found in a live session on 2026-12-19: after a newline was added to a script in another app, the next section
    /// edit dropped it. A tool works on the file as it is on disk now, whether or not the folder watcher has reported
    /// the change, and keeps every byte outside the section it edits.
    private static func toolsWorkOnTheFileAsItIsNow() {
        let (model, folder) = scratchModel()
        let server = MCPServer(host: model, version: "test")
        let id = call(server, "create_script", ["title": "Talk", "body": "# One\n\nHello there.\n\n# Two\n\nAny questions?"])["structuredContent"]?["id"] ?? .null
        guard let url = model.summaries.first(where: { $0.title == "Talk" })?.url else { return check(false, "the tool's script is in the library") }
        model.selection = url
        func append(_ text: String) {
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
            try? handle.close()
        }
        append("\n")
        let appended = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        _ = call(server, "update_section", ["id": id, "section": 2, "body": "Any questions now?"])
        let edited = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        check(edited == appended.replacingOccurrences(of: "Any questions?", with: "Any questions now?"), "a section edit after another app added a final newline keeps it (\(edited.suffix(20).debugDescription))")
        check(model.draft?.body.hasSuffix("Any questions now?\n") == true, "and the editor shows the file as it is")

        // The user typed moments after a version was kept, and another app saved before the watcher said so.
        model.draft?.body += "Typed first."
        model.flushSave(keepingVersion: true)
        model.draft?.body += " Typed, not saved yet."
        append("Written in another app.\n")
        let theirs = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        _ = call(server, "list_scripts", [:])
        check(model.versionHistory().contains { (try? String(contentsOf: $0.url, encoding: .utf8)) == theirs }, "a tool call before the watcher reports another app's save keeps that save as a version")
        check(model.draft?.body.hasSuffix("Typed, not saved yet.") == true && model.editorNote?.text.hasPrefix("Another app changed this script") == true, "and keeps the user's typing, with a note")
        try? FileManager.default.removeItem(at: folder)
    }

    /// Found in a live session on 2026-12-19: “Start here” showed a later last used date though the model never opened
    /// it. Last used is the later of the last prompter session that showed a script and its file's last change.
    private static func lastUsedMovesOnlyForASessionOrAChange() {
        let (model, folder) = scratchModel()
        model.settings.defaultMode = .fixed
        let server = MCPServer(host: model, version: "test")
        guard let sample = model.summaries.first(where: { $0.title == SampleScript.title })?.url else { return check(false, "the sample script is there") }
        let past = Date(timeIntervalSince1970: 1_700_000_000)
        try? FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: sample.path)
        model.settings.lastUsed = [:]
        func lastUsed() -> JSONValue? {
            call(server, "list_scripts", [:])["structuredContent"]?["scripts"]?.array?.first { $0["title"]?.string == SampleScript.title }?["lastUsed"]
        }
        let before = lastUsed()
        let other = call(server, "create_script", ["title": "Other", "body": "# One\nHello.\n\n# Two\nAgain."])["structuredContent"]?["id"] ?? .null
        model.selection = model.summaries.first { $0.title == "Other" }?.url
        model.selection = sample
        _ = call(server, "read_script", ["title": .string(SampleScript.title)])
        _ = call(server, "update_section", ["id": other, "section": 2, "body": "Changed."])
        _ = call(server, "open_in_prompter", ["id": other])
        _ = call(server, "prompter_control", ["action": "close"])
        model.folderChanged()
        _ = call(server, "list_scripts", [:])
        check(before == .string(past.formatted(.iso8601)) && lastUsed() == before, "listing, reading, selecting it and work on other scripts leave its last used date alone (\(lastUsed() ?? .null))")

        model.selection = sample
        let session = Date()
        model.startPrompter()
        model.stopPrompter()
        check(lastUsed()?.string.flatMap { try? Date($0, strategy: .iso8601) }.map { $0 >= session.addingTimeInterval(-1) } == true, "a prompter session that shows it moves it")
        try? FileManager.default.removeItem(at: folder)
    }

    private static func externalEdits() {
        let (model, folder) = scratchModel()
        guard let url = model.draftURL, var script = model.draft else { return check(false, "the sample script is open") }
        script.body = "Written in another app."
        try? script.serialized().write(to: url, atomically: true, encoding: .utf8)
        model.folderChanged()
        check(model.draft?.body == "Written in another app.", "a change made in another app appears in the editor")

        model.draft?.body = "Typed in Eyeline, not saved yet."
        script.body = "Saved again in the other app."
        try? script.serialized().write(to: url, atomically: true, encoding: .utf8)
        model.folderChanged()
        check(model.draft?.body == "Typed in Eyeline, not saved yet.", "while the user is typing, their text is kept")
        check(model.versionHistory().contains { model.script(at: $0)?.body == "Saved again in the other app." }, "and the other app's text is kept as a version")
        check(model.editorNote?.text.hasPrefix("Another app changed this script") == true, "with a note saying so")

        let renamed = folder.appending(path: "Renamed elsewhere.md")
        try? FileManager.default.moveItem(at: url, to: renamed)
        model.folderChanged()
        check(model.draftURL?.lastPathComponent == "Renamed elsewhere.md" && model.draft?.title == "Renamed elsewhere", "a rename in Finder is followed (\(model.draftURL?.lastPathComponent ?? "-"))")
        check(!FileManager.default.fileExists(atPath: url.path), "and the old file does not come back")

        try? "# Dropped in\n\nPlain Markdown.".write(to: folder.appending(path: "Dropped.md"), atomically: true, encoding: .utf8)
        model.folderChanged()
        let dropped = model.summaries.first { $0.title == "Dropped" }
        let readAgain = (try? model.store.list())?.first { $0.title == "Dropped" }
        check(dropped != nil && readAgain?.id == dropped?.id, "a file added in Finder appears, with the same id each time it is read")
        try? FileManager.default.removeItem(at: folder)
    }

    private static func movingScripts() {
        let (model, folder) = scratchModel()
        model.newScript()
        model.draft?.body = "first"
        model.flushSave(keepingVersion: true)
        model.draft?.body = "second"
        model.flushSave(keepingVersion: true)
        let destination = FileManager.default.temporaryDirectory.appending(path: "self-test-dest-\(UUID().uuidString)", directoryHint: .isDirectory)
        var existing = ScriptStore(folder: destination)
        existing.versionInterval = 0
        _ = try? existing.save(Script(title: "Untitled script", body: "already there"), at: nil)
        let source = model.store
        let count = (try? source.list())?.count ?? 0
        model.useFolder(destination)
        let report = ScriptsFolder.moveScripts(from: source, to: model.store)
        model.loadLibrary()
        check(report.moved == count && report.failed.isEmpty, "moving takes every script (\(report.moved) of \(count))")
        check(report.renamed.map(\.to) == ["Untitled script 2"], "a title already used in the new folder gets a number")
        check(((try? source.list()) ?? []).isEmpty, "nothing is left behind")
        let moved = model.summaries.first { $0.title == "Untitled script 2" }
        check(moved.map { ((try? model.store.history(of: $0.id)) ?? []).count >= 1 } == true, "versions move with their script")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: destination)
    }

    /// One request over loopback from a background thread, while the main run loop serves it.
    private static func loopback(_ build: @escaping @Sendable () -> MCPStdioBridge.PostResult) -> MCPStdioBridge.PostResult? {
        nonisolated(unsafe) var result: MCPStdioBridge.PostResult?
        DispatchQueue.global().async { result = build() }
        let deadline = Date().addingTimeInterval(5)
        while result == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }

    private static func waitFor(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    private static func mcpOverLoopback() {
        let (model, folder) = scratchModel()
        model.settings.connectAIEnabled = true
        let service = MCPService(settings: model.settings, host: model)
        waitFor { if case .listening = service.state { true } else { false } }
        guard case .listening(let port) = service.state else { return check(false, "the MCP server listens (\(service.state))") }
        let token = service.token
        let body = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_scripts","arguments":{}}}"#.utf8)
        let answer = loopback { MCPStdioBridge.post(body, port: port, token: token, legacyVersion: "2025-11-25") }
        if case .response(let response)? = answer {
            let result = try? JSONValue(parsing: response.body)
            check(response.status == 200 && result?["result"]?["structuredContent"]?["scripts"]?.array?.count == model.summaries.count, "the MCP server answers over loopback with the library")
        } else {
            check(false, "the MCP server answers over loopback (\(String(describing: answer)))")
        }
        let refused = loopback { MCPStdioBridge.post(body, port: port, token: "wrong", legacyVersion: nil) }
        if case .response(let response)? = refused { check(response.status == 401, "a wrong token is refused") } else { check(false, "a wrong token is refused") }
        let old = token
        service.newToken()
        let stale = loopback { MCPStdioBridge.post(body, port: port, token: old, legacyVersion: nil) }
        if case .response(let response)? = stale { check(response.status == 401 && service.token != old, "New Token stops the old one") } else { check(false, "New Token stops the old one") }
        check(model.settings.mcpPort == Int(port), "the port is kept for next time")
        service.isOn = false
        check(service.state == .off, "turning it off stops listening")
        try? FileManager.default.removeItem(at: folder)
    }

    private static func remoteOverLoopback() {
        let (model, folder) = scratchModel()
        model.settings.remoteEnabled = true
        let remote = RemoteService(model: model)
        waitFor { if case .listening = remote.state { true } else { false } }
        guard case .listening(let port) = remote.state, let code = remote.pairing.pairingCode else { return check(false, "the phone remote listens (\(remote.state))") }
        func get(_ path: String, cookie: String? = nil) -> HTTPResponse? {
            let request = "GET \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\(cookie.map { "Cookie: eyeline_remote=\($0)\r\n" } ?? "")Connection: close\r\n\r\n"
            nonisolated(unsafe) var response: HTTPResponse?
            nonisolated(unsafe) var done = false
            DispatchQueue.global().async {
                response = rawRequest(Data(request.utf8), port: port)
                done = true
            }
            let deadline = Date().addingTimeInterval(5)
            while !done, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return response
        }
        check(get("/")?.status == 403, "the remote page refuses a phone that is not paired")
        let paired = get("/pair/\(code)")
        let cookie = paired?.headers["Set-Cookie"]?.split(separator: ";").first?.split(separator: "=", maxSplits: 1).last.map(String.init)
        check(paired?.status == 303 && cookie != nil && model.settings.remoteSession == cookie, "the QR link pairs the first phone and is remembered")
        check(get("/pair/\(code)")?.status == 403, "the code works once")
        check(get("/", cookie: cookie)?.bodyText.contains("Eyeline Remote") == true, "the paired phone gets the page from the app bundle")
        remote.disconnect()
        check(get("/", cookie: cookie)?.status == 403 && remote.pairing.pairingCode != nil && model.settings.remoteSession == nil, "Disconnect forgets the phone and makes a new code")
        remote.isOn = false
        try? FileManager.default.removeItem(at: folder)
    }

    nonisolated private static func rawRequest(_ request: Data, port: UInt16) -> HTTPResponse? {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard connected == 0 else { return nil }
        _ = request.withUnsafeBytes { send(socket, $0.baseAddress!, request.count, 0) }
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = recv(socket, &buffer, buffer.count, 0)
            if count > 0 { received.append(buffer, count: count) } else { break }
        }
        return HTTPResponseReader.parse(received)
    }

    private static func remoteCommands() {
        let (model, folder) = scratchModel()
        model.settings.defaultMode = .fixed
        _ = try? model.store.save(DemoScripts.call, at: nil)
        model.loadLibrary()
        model.selection = model.summaries.first { $0.title == DemoScripts.call.title }?.url
        check(model.prompterState == nil, "with the prompter closed there is no state to report")
        try? model.control(.show)
        check(model.prompterState?.title == DemoScripts.call.title, "Show opens the prompter with the open script")
        try? model.control(.next)
        try? model.control(.jump(4))
        check(model.prompterState?.currentSection == 4 && model.prompterState?.canGoBack == true, "next and jump move the prompter")
        try? model.control(.back)
        check(model.prompterState?.currentSection == 1, "back returns to where the speaker was")
        let speed = model.settings.wordsPerMinute
        try? model.control(.faster)
        check(model.settings.wordsPerMinute == speed + 10, "faster changes the speed")
        try? model.control(.togglePlaying)
        check(model.prompterState?.isPlaying == true && model.session?.voice == .off, "play in fixed speed does not open the microphone")
        let state = RemoteMessage.state(model.prompterState, scriptTitle: nil)
        check(state["sections"]?.array?.count == model.session?.cards.count && state["line"]?.string?.isEmpty == false, "the phone gets the sections and the line being read")
        try? model.control(.hide)
        check(model.prompterState == nil, "Hide closes the prompter")
        model.stopPrompter()
        try? FileManager.default.removeItem(at: folder)
    }

    private static func displayChoice() {
        let settings = scratchSettings()
        check(PrompterDisplay.choice(in: settings) == nil && PrompterDisplay.screen(in: settings).screen == NSScreen.prompterDefault, "Automatic is the built-in display")
        guard let last = PrompterDisplay.options.last else { return check(false, "there is a display") }
        PrompterDisplay.setChoice(last.id, in: settings)
        check(PrompterDisplay.screen(in: settings).chosen?.id == last.id, "a chosen display is used")
        check(settings.prompterDisplays[PrompterDisplay.arrangement] == last.id, "the choice is kept for this set of displays")
        settings.prompterDisplays = ["another-arrangement": last.id]
        check(PrompterDisplay.choice(in: settings) == nil, "another set of displays keeps its own choice")
        settings.prompterDisplays = [PrompterDisplay.arrangement: "a-display-that-is-gone"]
        check(PrompterDisplay.screen(in: settings).chosen == nil, "a display that is not connected falls back to Automatic")
    }

    private static func connectSettingsRoundTrip() {
        let suite = "app.eyeline.Eyeline.self-test"
        UserDefaults().removePersistentDomain(forName: suite)
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        check(!settings.connectAIEnabled && !settings.remoteEnabled, "AI tools and the phone remote are off by default")
        settings.connectAIEnabled = true
        settings.mcpPort = 51_234
        settings.mcpToken = "token"
        settings.remoteSession = "session"
        settings.prompterDisplays = ["a+b": "b"]
        let reloaded = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        check(reloaded.connectAIEnabled && reloaded.mcpPort == 51_234 && reloaded.mcpToken == "token" && reloaded.remoteSession == "session" && reloaded.prompterDisplays == ["a+b": "b"], "connection and display settings survive a relaunch")
        UserDefaults().removePersistentDomain(forName: suite)
    }
}
#endif
