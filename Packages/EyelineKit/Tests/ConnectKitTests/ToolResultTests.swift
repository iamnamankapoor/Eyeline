import ConnectKit
import Foundation
import ScriptKit
import Testing

/// What a model reads back from the tools. Each test answers a rough edge a model reported after using all ten tools
/// in a live session on 2026-12-19.
@MainActor
@Suite struct ToolResultTests {
    let host = FakeHost()
    var client: Client { Client(server: MCPServer(host: host, version: "1.0")) }

    /// Four cards of 8, 11, 19 and 25 spoken words: 19 of the 63 come before card 3.
    static let deck = """
    # Opening
    Thanks for making time today. [smile] How are you?

    # Pricing
    It is thirty-nine dollars once, per person. No subscription at all.

    # Objection: we already use notes
    Notes pull your eyes away from people you see. This sits under the camera, so you keep eye contact.

    # Close
    Shall we set up a trial for your team this week? I can send the link now, and we can talk again on Friday afternoon.
    """

    func create(_ body: String = deck, layout: String = "cards", title: String = "Call") throws -> JSONValue {
        let created = client.call("create_script", ["title": .string(title), "body": .string(body), "layout": .string(layout)])
        return try #require(created.structured["id"])
    }

    func tool(_ name: String) -> JSONValue? {
        client.request("tools/list").response["result"]?["tools"]?.array?.first { $0["name"]?.string == name }
    }

    // 1. "currentText is cut off mid-sentence."
    @Test func whatIsOnScreenIsTheWholeCardOrWholeSentences() throws {
        defer { host.cleanUp() }
        let id = try create()
        _ = client.call("open_in_prompter", ["id": id])
        let card = client.call("prompter_control", ["action": "jump", "section": 3])
        #expect(card.structured["onScreen"]?["kind"] == "card")
        #expect(card.structured["onScreen"]?["text"] == "# Objection: we already use notes\nNotes pull your eyes away from people you see. This sits under the camera, so you keep eye contact.")
        #expect(card.text.contains("On screen, the whole card") && card.text.contains("keep eye contact."))
        let first = client.call("get_prompter_state")
        #expect(first.structured["onScreen"]?["text"]?.string?.contains("[smile]") == false, "card 3 is still up")

        let talk = try create("# Intro\nOne sentence here. Two is short! Three asks? Four is not shown.\n\n# Next\nMore.", layout: "scroll", title: "Talk")
        let scroll = client.call("open_in_prompter", ["id": talk])
        #expect(scroll.structured["onScreen"]?["kind"] == "sentences")
        #expect(scroll.structured["onScreen"]?["text"] == "One sentence here. Two is short! Three asks?", "the sentence at the reading line and the next two, whole")
        #expect(scroll.text.contains("this sentence and the next 2 spoken ones, with any cues and headings between them; the prompter shows more around them"))
        #expect(tool("get_prompter_state")?["description"]?.string?.contains("with kind \"card\", text is the whole card") == true)
    }

    // 2. "'Your pace' is not the user's pace, and only one tool says so."
    @Test func everyDurationSaysWhichPaceItUses() throws {
        defer { host.cleanUp() }
        host.pace = SpeakingPace(wordsPerMinute: 150, source: .standard)
        let created = client.call("create_script", ["title": "Talk", "body": "# A\nOne two three.\n\n# B\nFour five."])
        let id = try #require(created.structured["id"])
        let results = [
            created,
            client.call("list_scripts"),
            client.call("read_script", ["id": id]),
            client.call("update_section", ["id": id, "section": 2, "body": "Four five six."]),
            client.call("update_script", ["id": id, "targetSeconds": 60]),
            client.call("estimate_duration", ["id": id]),
        ]
        for result in results {
            #expect(result.structured["pace"] == ["wordsPerMinute": 150, "source": "standard"], "\(result.text)")
            #expect(result.text.contains("at a standard 150 words a minute, because Eyeline has not measured the user's pace yet"), "\(result.text)")
            #expect(!result.text.contains("measured pace of"), "\(result.text)")
        }
        host.pace = SpeakingPace(wordsPerMinute: 132, source: .measured)
        let measured = client.call("list_scripts")
        #expect(measured.structured["pace"] == ["wordsPerMinute": 132, "source": "measured"] && measured.text.contains("at the user's measured pace of 132 words a minute"))
        for name in ["list_scripts", "read_script", "create_script", "update_script", "update_section", "estimate_duration"] {
            #expect(tool(name)?["description"]?.string?.contains("at the user's measured speaking pace once Eyeline has one, otherwise at a standard 150 words a minute") == true, "\(name)")
        }
    }

    // 3. "progress looks wrong for cards."
    @Test func progressCountsSpokenWordsThroughTheScriptAndTheCard() throws {
        defer { host.cleanUp() }
        let id = try create()
        let opened = client.call("open_in_prompter", ["id": id])
        #expect(opened.structured["scriptProgress"] == 0.0 && opened.structured["cardProgress"] == 0.0)
        let third = client.call("prompter_control", ["action": "jump", "section": 3])
        #expect(third.structured["scriptProgress"] == 0.3 && third.structured["cardProgress"] == 0.0, "19 of 63 words come before card 3")
        #expect(third.text.contains("30% of the script's spoken words are before the reading line, 0% of this card's"))
        host.read(10)
        let read = client.call("get_prompter_state")
        #expect(read.structured["scriptProgress"] == 0.46 && read.structured["cardProgress"] == 0.53, "29 of 63, and 10 of the card's 19")
        let back = client.call("prompter_control", ["action": "back"])
        #expect(back.structured["section"]?["number"] == 1 && back.structured["scriptProgress"] == 0.0 && back.structured["cardProgress"] == 0.0)
        let talk = try create("# Intro\nOne two three four.", layout: "scroll", title: "Talk")
        #expect(client.call("open_in_prompter", ["id": talk]).structured["cardProgress"] == .null, "a scroll script has no card")
    }

    // 4. "There is no tool to close the prompter", and it kept reporting a script whose file was gone.
    @Test func closeClosesThePrompterAndAMissingFileIsReported() throws {
        defer { host.cleanUp() }
        let id = try create()
        _ = client.call("open_in_prompter", ["id": id])
        #expect(client.call("get_prompter_state").structured["inLibrary"] == true)
        let url = try #require(try host.store.list().first?.url)
        try FileManager.default.removeItem(at: url)
        let gone = client.call("get_prompter_state")
        #expect(gone.structured["inLibrary"] == false && gone.structured["open"] == true)
        #expect(gone.text.contains("no longer in the scripts folder") && gone.text.contains("saves nothing back"))

        let closed = client.call("prompter_control", ["action": "close"])
        #expect(!closed.isError && closed.structured == ["open": false, "moved": false] && host.commands.last == .hide)
        #expect(closed.text.contains("The microphone is off"))
        let again = client.call("prompter_control", ["action": "close"])
        #expect(!again.isError && again.text == "The prompter is already closed.")
        #expect(client.call("prompter_control", ["action": "play"]).isError)
    }

    // 6. "wordsToChange has no sign or direction."
    @Test func theWordDifferenceSaysWhichWay() {
        defer { host.cleanUp() }
        let words = { (count: Int) in JSONValue.string((1...count).map { "w\($0)" }.joined(separator: " ")) }
        let short = client.call("estimate_duration", ["text": words(100), "targetSeconds": 60])
        #expect(short.structured["wordsToAdd"] == 50 && short.structured["wordsToCut"] == nil && short.structured["fitsTarget"] == false)
        #expect(short.text.contains("Add about 50 words, to about 150."))
        let long = client.call("estimate_duration", ["text": words(167), "targetSeconds": 60])
        #expect(long.structured["wordsToCut"] == 17 && long.structured["wordsToAdd"] == nil && long.text.contains("Cut about 17 words"))
        let fits = client.call("estimate_duration", ["text": words(148), "targetSeconds": 60])
        #expect(fits.structured["fitsTarget"] == true && fits.text.contains("That fits 1:00"))
        #expect(short.structured["wordsToChange"] == nil)
    }

    // 7. "Every write returns the whole script body." 8. "heading and title are identical in every section entry."
    @Test func writesReturnACompactSummaryWithOneNameForEachHeading() throws {
        defer { host.cleanUp() }
        let marker = "A sentence only the body has."
        let created = client.call("create_script", ["title": "Talk", "body": .string("Before any heading. \(marker)\n\n# Opening\nHello.")])
        let id = try #require(created.structured["id"])
        let writes = [
            created,
            client.call("update_section", ["id": id, "heading": "Opening", "body": "Hello again."]),
            client.call("update_script", ["id": id, "layout": "cards"]),
        ]
        for result in writes {
            #expect(result.structured["body"] == nil && !result.text.contains(marker) && !result.text.contains("Hello again."), "\(result.text)")
            #expect(result.structured["sections"]?.array?.count == 2 && result.structured["words"] != nil && result.structured["layout"] != nil)
        }
        #expect(writes[1].structured["updatedSection"] == ["number": 2, "heading": "Opening", "wordsBefore": 1, "wordsAfter": 2])
        #expect(writes[1].text.contains("Updated section 2 (Opening) of “Talk”: 2 words now, 1 before."))
        let read = client.call("read_script", ["id": id])
        #expect(read.structured["body"]?.string?.contains(marker) == true, "read_script is the way to get the text")
        let sections = read.structured["sections"]?.array ?? []
        #expect(sections.allSatisfy { $0["title"] == nil })
        #expect(sections.first?["heading"] == .null && sections.first?["opensWith"] == "Before any heading. A sentence")
        #expect(sections.last?["heading"] == "Opening" && sections.last?["opensWith"] == nil)
    }

    // 9. "update_section on the last section added a trailing newline to the body."
    @Test func replacingASectionWithItsOwnTextWritesNothing() throws {
        defer { host.cleanUp() }
        let created = client.call("create_script", ["title": "Talk", "body": "# One\nFirst.\n\n# Two\n\nSecond.\n\n# Three\nThird."])
        let id = try #require(created.structured["id"])
        let url = try #require(try host.store.list().first?.url)
        let bytes = try Data(contentsOf: url)
        for (section, text) in [(1, "First."), (2, "Second."), (3, "Third.")] {
            let same = client.call("update_section", ["id": id, "section": .integer(section), "body": .string(text)])
            #expect(same.text.hasPrefix("Nothing changed") && same.structured["changed"] == [], "section \(section)")
        }
        #expect(try Data(contentsOf: url) == bytes && host.saves.count == 1, "nothing was written")
        _ = client.call("update_section", ["id": id, "section": 3, "body": "Third, changed."])
        #expect(try String(contentsOf: url, encoding: .utf8).hasSuffix("# Three\nThird, changed."), "the last section gets no newline the others do not")
    }

    // Second pass, 1. "after I appended `\n` to the file from outside, the next last-section edit removed it."
    @Test func aSectionEditKeepsEveryByteOutsideTheSection() throws {
        defer { host.cleanUp() }
        let id = try create("# One\n\nHello there.\n\n# Two\n\nAny questions?", layout: "scroll", title: "Talk")
        let url = try #require(try host.store.list().first?.url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n".utf8))
        try handle.close()
        let before = try String(contentsOf: url, encoding: .utf8)
        let edited = client.call("update_section", ["id": id, "section": 2, "body": "Any questions now?"])
        #expect(edited.structured["changed"] == ["body"])
        #expect(try String(contentsOf: url, encoding: .utf8) == before.replacingOccurrences(of: "Any questions?", with: "Any questions now?"), "only the section's text changed; the final newline stays")
        let uuid = try #require(UUID(uuidString: id.string ?? ""))
        let version = try #require(try host.store.history(of: uuid).first)
        #expect(try String(contentsOf: version.url, encoding: .utf8) == before, "the version kept is the file as it was on disk")
    }

    // Second pass, 3. "`fitsTarget` has no stated tolerance: 87 s against 90 s returns `fitsTarget: false`."
    @Test func aScriptFitsWhenItIsAtOrALittleUnderItsTarget() {
        defer { host.cleanUp() }
        let words = { (count: Int) in JSONValue.string((1...count).map { "w\($0)" }.joined(separator: " ")) }
        // 150 words a minute: 225 words fill 90 seconds, 217 take 87.
        let under = client.call("estimate_duration", ["text": words(217), "targetSeconds": 90])
        #expect(under.structured["fitsTarget"] == true && under.structured["toleranceSeconds"] == 5 && under.structured["secondsUnderTarget"] == 3)
        #expect(under.structured["wordsToAdd"] == nil && under.structured["wordsToCut"] == nil, "nothing to add when it fits")
        #expect(under.structured["advice"] == "That fits 1:30: about 1:27, 3 seconds under, within the 5-second tolerance.")
        let short = client.call("estimate_duration", ["text": words(210), "targetSeconds": 90])
        #expect(short.structured["fitsTarget"] == false && short.structured["wordsToAdd"] == 15 && short.structured["secondsUnderTarget"] == 6)
        #expect(short.structured["advice"] == "Too short for 1:30: about 1:24, 6 seconds under, more than the 5-second tolerance. Add about 15 words, to about 225.")
        let over = client.call("estimate_duration", ["text": words(230), "targetSeconds": 90])
        #expect(over.structured["fitsTarget"] == false && over.structured["wordsToCut"] == 5 && over.structured["secondsOverTarget"] == 2, "speakers run long, so over the target does not fit")
        let long = client.call("estimate_duration", ["text": words(1_450), "targetSeconds": 600])
        #expect(long.structured["toleranceSeconds"] == 30 && long.structured["fitsTarget"] == true, "the tolerance is 5% of a longer target")
        let description = tool("estimate_duration")?["description"]?.string ?? ""
        #expect(description.contains("It fits when it is at most the target and no more than 5% of the target, or 5 seconds if that is more, under it"))
    }

    // Second pass, 4. "`create_script` and the update tools omit the fit fields even when the script has a target."
    @Test func everyResultForAScriptWithATargetSaysWhetherItFits() throws {
        defer { host.cleanUp() }
        let body = JSONValue.string((1...217).map { "w\($0)" }.joined(separator: " "))
        let created = client.call("create_script", ["title": "Talk", "body": body, "targetSeconds": 90])
        let id = try #require(created.structured["id"])
        let results = [
            created,
            client.call("read_script", ["id": id]),
            client.call("update_section", ["id": id, "section": 1, "body": body]),
            client.call("update_script", ["id": id, "layout": "cards"]),
            client.call("estimate_duration", ["id": id]),
        ]
        for result in results {
            let cards = result.structured["layout"] == "cards" || result.text.contains("Cards are talking points")
            #expect(result.structured["fitsTarget"] == true && result.structured["targetSeconds"] == 90, "\(result.text)")
            #expect(result.structured["toleranceSeconds"] == (cards ? nil : 5) && result.structured["targetRule"] == (cards ? "ceiling" : "length"), "a ceiling has no tolerance: \(result.text)")
            #expect(result.text.contains("That fits 1:30: about 1:27, 3 seconds under"), "\(result.text)")
        }
        let listed = client.call("list_scripts").structured["scripts"]?.array?.first
        #expect(listed?["fitsTarget"] == true && listed?["targetSeconds"] == 90 && listed?["secondsUnderTarget"] == 3)
        let untargeted = client.call("create_script", ["title": "Loose", "body": "Hello."])
        #expect(untargeted.structured["fitsTarget"] == nil && untargeted.structured["targetSeconds"] == .null, "no target, no fit")
    }

    // Second pass, 5. "Scroll 'sentences' returns two sentences, not three: a cue such as `[pause]` seems to take one of the slots."
    @Test func cuesAndHeadingsDoNotTakeASentenceSlot() throws {
        defer { host.cleanUp() }
        let talk = try create("One comes first.\n\n[pause]\n\nTwo follows. [smile.]\n\n# Next\nThree ends it. Four is not shown.", layout: "scroll", title: "Talk")
        let opened = client.call("open_in_prompter", ["id": talk])
        #expect(opened.structured["onScreen"]?["text"] == "One comes first.\n\n[pause]\n\nTwo follows. [smile.]\n\n# Next\nThree ends it.", "three spoken sentences, with the cues and heading between them in place")
        let description = tool("get_prompter_state")?["description"]?.string ?? ""
        #expect(description.contains("the sentence at the reading line and the next two spoken sentences; cues and headings between them stay in place and are not counted as sentences"))
    }

    // Second pass, 6. "Section seconds do not sum to the total: 3 + 6 + 14 + 6 = 29 against `estimatedSeconds: 28`."
    @Test func sectionSecondsAddUpToTheTotal() throws {
        defer { host.cleanUp() }
        // Three sections of 4 words at 150 words a minute: 1.6 seconds each, 4.8 in all.
        let body = JSONValue.string("# A\none two three four.\n\n# B\nfive six seven eight.\n\n# C\nnine ten eleven twelve.")
        let created = client.call("create_script", ["title": "Talk", "body": body])
        let id = try #require(created.structured["id"])
        for result in [created, client.call("read_script", ["id": id]), client.call("estimate_duration", ["id": id])] {
            let seconds = result.structured["sections"]?.array?.compactMap { $0["estimatedSeconds"]?.int } ?? []
            #expect(result.structured["estimatedSeconds"] == 5 && seconds == [2, 2, 1], "\(seconds)")
        }
        #expect(client.call("estimate_duration", ["id": id]).text.contains("1. A: 4 words, about 0:02\n2. B: 4 words, about 0:02\n3. C: 4 words, about 0:01"))
    }

    // Second pass, 7. "`update_script` ignores a body that differs only by a final newline."
    @Test func aBodyIsStoredAsSentAndAnyDifferenceIsAChange() throws {
        defer { host.cleanUp() }
        let id = try create("# One\nHello.", layout: "scroll", title: "Talk")
        let url = try #require(try host.store.list().first?.url)
        let newline = client.call("update_script", ["id": id, "body": "# One\nHello.\n"])
        let afterNewline = try String(contentsOf: url, encoding: .utf8)
        #expect(newline.structured["changed"] == ["body"] && afterNewline.hasSuffix("# One\nHello.\n"))
        let same = client.call("update_script", ["id": id, "body": "# One\r\nHello.\r\n"])
        #expect(same.structured["changed"] == [], "Windows line endings become \\n, and that is the only change made to a body")
        let spaced = client.call("create_script", ["title": "Spaced", "body": "  Indented first line.\n\n"])
        let spacedURL = try #require(try host.store.list().first { $0.title == "Spaced" }?.url)
        let spacedFile = try String(contentsOf: spacedURL, encoding: .utf8)
        #expect(spaced.structured["id"] != nil && spacedFile.hasSuffix("\n\n  Indented first line.\n\n"))
        for name in ["create_script", "update_script"] {
            #expect(tool(name)?["description"]?.string?.contains("The text is saved exactly as sent, except that Windows line endings (\\r\\n) become \\n") == true, "\(name)")
        }
    }

    // Second pass, minor: "the prompter state's `section` uses `title` while script section entries use `heading`."
    @Test func thePrompterNamesASectionAsScriptsDo() throws {
        defer { host.cleanUp() }
        let id = try create("Before any heading.\n\n# Opening\nHello.", layout: "cards", title: "Talk")
        let first = client.call("open_in_prompter", ["id": id])
        #expect(first.structured["section"] == ["number": 1, "heading": .null, "opensWith": "Before any heading."])
        #expect(client.call("prompter_control", ["action": "next"]).structured["section"] == ["number": 2, "heading": "Opening"])
    }

    // 10. "back is under-described." 11. "The guide does not say whether cues and headings count as spoken words."
    @Test func backAndWordCountingAreDescribed() {
        let control = tool("prompter_control")?["description"]?.string ?? ""
        #expect(control.contains("back undoes the most recent move between sections") && control.contains("where the reading line was just before that move"))
        #expect(control.contains("close closes the prompter and turns off the microphone"))
        let estimate = tool("estimate_duration")?["description"]?.string ?? ""
        #expect(estimate.contains("headings and [cues in brackets] are shown to the speaker but not said, so they add no words and no time"))
        #expect(WritingGuide.text.contains("Headings are shown, not said: they are not counted as spoken words"))
        #expect(WritingGuide.text.contains("so it is not counted as spoken words and adds no time"))
    }

    // Third pass, 1. "After 'make the pricing card shorter', the result said `fitsTarget:false`, 'Add about 56 words'."
    @Test func aCardsTargetIsACeilingAndAShortDeckIsNeverToldToGrow() throws {
        defer { host.cleanUp() }
        let words = { (count: Int) in JSONValue.string((1...count).map { "w\($0)" }.joined(separator: " ")) }
        // 150 words a minute: 100 words take 40 seconds of a 90-second target.
        let created = client.call("create_script", ["title": "Call", "body": words(100), "layout": "cards", "targetSeconds": 90])
        let id = try #require(created.structured["id"])
        let results = [created, client.call("read_script", ["id": id]), client.call("estimate_duration", ["id": id]),
                       client.call("estimate_duration", ["text": words(100), "targetSeconds": 90, "layout": "cards"])]
        for result in results {
            #expect(result.structured["fitsTarget"] == true && result.structured["targetRule"] == "ceiling" && result.structured["secondsUnderTarget"] == 50, "\(result.text)")
            #expect(result.structured["wordsToAdd"] == nil && result.structured["toleranceSeconds"] == nil && !result.text.contains("Add about"), "\(result.text)")
            #expect(result.text.contains("That fits 1:30: about 0:40, 50 seconds under. Cards are talking points for a conversation, so the target is the most time they should take."), "\(result.text)")
        }
        let listed = client.call("list_scripts").structured["scripts"]?.array?.first
        #expect(listed?["fitsTarget"] == true && listed?["targetRule"] == "ceiling")

        let over = client.call("update_script", ["id": id, "body": words(240)])
        #expect(over.structured["fitsTarget"] == false && over.structured["wordsToCut"] == 15 && over.structured["secondsOverTarget"] == 6)
        #expect(over.text.contains("Too long for 1:30: about 1:36, 6 seconds over. Cut about 15 words, to about 225. Cards are talking points"))

        let scroll = client.call("estimate_duration", ["text": words(100), "targetSeconds": 90])
        #expect(scroll.structured["targetRule"] == "length" && scroll.structured["fitsTarget"] == false && scroll.structured["wordsToAdd"] == 125, "a scroll script keeps its rule")
        let description = tool("estimate_duration")?["description"]?.string ?? ""
        #expect(description.contains("For cards the target is a ceiling"))
    }

    // Third pass, 2. "`leadSeconds` is inconsistent at rest ... A model could report '22 seconds ahead' before the user has said a word."
    @Test func theLeadIsDescribedAsAbsentUntilThePrompterHasRun() {
        let description = tool("get_prompter_state")?["description"]?.string ?? ""
        #expect(description.contains("leadSeconds (ahead of the target pace when positive, behind when negative; null without a target and until the prompter has played for 5 seconds)"))
    }

    // Third pass, 3. "`back` does not cross scripts ... 'go back to where I was' needs a fresh `open_in_prompter`, which restarts at the top."
    @Test func aScriptOpensAtASectionAndTheResultSaysWhatItReplaced() throws {
        defer { host.cleanUp() }
        let call = try create()
        _ = client.call("open_in_prompter", ["id": call])
        _ = client.call("prompter_control", ["action": "jump", "section": 3])
        let talk = try create("# Intro\nHello.\n\n# Middle\nMore.", layout: "scroll", title: "Talk")
        let opened = client.call("open_in_prompter", ["id": talk])
        #expect(opened.structured["canGoBack"] == false)
        #expect(opened.structured["previouslyShowing"]?["section"] == ["number": 3, "heading": "Objection: we already use notes"])
        #expect(opened.text.contains("Before this, “Call” was showing at section 3 (Objection: we already use notes), 0 words in, at “Notes pull your eyes away from people you see.” To return there, call open_in_prompter with id \(call.string ?? ""), section 3, wordsIntoSection 0."), "\(opened.text)")

        let returned = client.call("open_in_prompter", ["id": call, "section": "objection: WE already use notes"])
        #expect(!returned.isError, "\(returned.text)")
        #expect(returned.structured["section"]?["number"] == 3 && returned.structured["canGoBack"] == false, "opening at a section starts a new history")
        #expect(returned.structured["previouslyShowing"]?["title"] == "Talk")
        #expect(client.call("open_in_prompter", ["id": call, "section": 2]).structured["previouslyShowing"] == nil, "the same script is not replaced")
        let missing = client.call("open_in_prompter", ["id": call, "section": 9])
        #expect(missing.isError && missing.text.contains("has 4 sections"))
        let unknown = client.call("open_in_prompter", ["id": call, "section": "Nowhere"])
        #expect(unknown.isError && unknown.text.contains("Its headings are"))

        for name in ["open_in_prompter", "prompter_control"] {
            #expect(tool(name)?["description"]?.string?.contains("back works within the script that is open; opening another script starts a new history") == true, "\(name)")
        }
    }

    // Fourth pass, 1. "`open_in_prompter` with `heading: "objection"` returned 'No single section … is headed "objection"…'."
    @Test func aSectionCanBeNamedByPartOfItsHeadingButATieIsNotGuessed() throws {
        defer { host.cleanUp() }
        let id = try create()
        let opened = client.call("open_in_prompter", ["id": id, "heading": "objection"])
        #expect(!opened.isError && opened.structured["section"]?["number"] == 3, "\(opened.text)")
        let jumped = client.call("prompter_control", ["action": "jump", "section": "close"])
        #expect(!jumped.isError && jumped.structured["section"]?["number"] == 4, "\(jumped.text)")
        #expect(client.call("prompter_control", ["action": "jump", "heading": "notes already"]).structured["section"]?["number"] == 3, "all the words, in any order")
        let edited = client.call("update_section", ["id": id, "heading": "notes", "body": "Notes pull your eyes away."])
        #expect(edited.structured["updatedSection"]?["number"] == 3 && edited.text.contains("Updated section 3 (Objection: we already use notes)"), "the result names the section it matched: \(edited.text)")

        let two = try create("# Objection: price\nToo dear.\n\n# Objection: notes\nWe use notes.", title: "Two")
        for result in [client.call("open_in_prompter", ["id": two, "section": "objection"]),
                       client.call("update_section", ["id": two, "heading": "objection", "body": "x"])] {
            #expect(result.isError && result.text.contains("“objection” matches more than one section of “Two”: 1. “Objection: price”, 2. “Objection: notes”."), "\(result.text)")
        }
        _ = client.call("open_in_prompter", ["id": two])
        let tie = client.call("prompter_control", ["action": "jump", "heading": "objection"])
        #expect(tie.isError && tie.text.contains("1. “Objection: price”, 2. “Objection: notes”"), "\(tie.text)")
        for name in ["open_in_prompter", "prompter_control", "update_section"] {
            #expect(tool(name)?["description"]?.string?.contains("Part of a heading works: an exact heading wins, then the one heading that starts with the words, then the one that contains them all; when several match, nothing happens and the result lists them.") == true, "\(name)")
        }
    }

    // Fourth pass, 2. "`next` on the last card does nothing, silently."
    @Test func stepsPastEitherEndSayTheyDidNotMove() throws {
        defer { host.cleanUp() }
        let id = try create()
        let opened = client.call("open_in_prompter", ["id": id])
        let first = client.call("prompter_control", ["action": "previous"])
        #expect(!first.isError && first.structured["moved"] == false && first.text.hasPrefix("Already on the first card, 1 of 4."), "\(first.text)")
        let next = client.call("prompter_control", ["action": "next"])
        #expect(next.structured["moved"] == true && !next.text.contains("Already"))
        _ = client.call("prompter_control", ["action": "jump", "section": 4])
        let last = client.call("prompter_control", ["action": "next"])
        #expect(!last.isError && last.structured["moved"] == false && last.text.hasPrefix("Already on the last card, 4 of 4."), "\(last.text)")
        #expect(client.call("prompter_control", ["action": "pause"]).structured["moved"] == false, "every result carries moved")
        #expect(opened.structured["moved"] == nil)
        let talk = try create("# A\nOne.\n\n# B\nTwo.", layout: "scroll", title: "Talk")
        _ = client.call("open_in_prompter", ["id": talk])
        #expect(client.call("prompter_control", ["action": "previous"]).text.hasPrefix("Already on the first section, 1 of 2."))
    }

    // Fourth pass, 3. "`wordsForTarget: 150` at 91 words ... reads like a length to reach."
    @Test func aCardsCeilingIsNamedAsAMostNotATarget() throws {
        defer { host.cleanUp() }
        let created = client.call("create_script", ["title": "Call", "body": .string((1...91).map { "w\($0)" }.joined(separator: " ")), "layout": "cards", "targetSeconds": 60])
        #expect(created.structured["wordsForTarget"] == nil && created.structured["maxWordsForTarget"] == 150, "\(created.structured)")
        let scroll = client.call("estimate_duration", ["text": "one two", "targetSeconds": 60])
        #expect(scroll.structured["wordsForTarget"] == 150 && scroll.structured["maxWordsForTarget"] == nil)
        #expect(tool("estimate_duration")?["description"]?.string?.contains("maxWordsForTarget, the most spoken words that fit it") == true)
    }

    // Fourth pass, 4. "`previouslyShowing` gives a section but not the place within it."
    @Test func thePlaceWithinASectionIsReportedAndCanBeRestored() throws {
        defer { host.cleanUp() }
        let call = try create()
        _ = client.call("open_in_prompter", ["id": call, "section": 3])
        host.read(5)
        let state = client.call("get_prompter_state")
        #expect(state.structured["wordsIntoSection"] == 5 && state.structured["sentenceAtReadingLine"] == "Notes pull your eyes away from people you see.", "\(state.structured)")
        let talk = try create("# Intro\nHello.", layout: "scroll", title: "Talk")
        let opened = client.call("open_in_prompter", ["id": talk])
        let callID = call.string ?? ""
        #expect(opened.structured["previouslyShowing"] == ["scriptId": call, "title": "Call", "section": ["number": 3, "heading": "Objection: we already use notes"],
                                                            "wordsIntoSection": 5, "sentenceAtReadingLine": "Notes pull your eyes away from people you see."])
        #expect(opened.text.contains("Before this, “Call” was showing at section 3 (Objection: we already use notes), 5 words in, at “Notes pull your eyes away from people you see.” To return there, call open_in_prompter with id \(callID), section 3, wordsIntoSection 5."), "\(opened.text)")

        let back = client.call("open_in_prompter", ["id": call, "section": 3, "wordsIntoSection": 5])
        #expect(!back.isError && back.structured["section"]?["number"] == 3 && back.structured["wordsIntoSection"] == 5, "\(back.text)")
        #expect(back.structured["onScreen"]?["kind"] == "card")
        let same = client.call("open_in_prompter", ["id": call, "section": 2, "wordsIntoSection": 3])
        #expect(same.structured["section"]?["number"] == 2 && same.structured["wordsIntoSection"] == 3, "within the open script too")
        #expect(client.call("open_in_prompter", ["id": call, "wordsIntoSection": 3]).text.contains("`wordsIntoSection` needs `section`"))
        #expect(client.call("open_in_prompter", ["id": call, "section": 1, "wordsIntoSection": 9]).text.contains("Section 1 of “Call” has 8 spoken words"))
    }

    // Fourth pass, 5. "`update_script` reports no before-and-after word count, unlike `update_section`."
    @Test func aNewBodyReportsItsWordsAndTimeBeforeAndAfter() throws {
        defer { host.cleanUp() }
        let words = { (count: Int) in JSONValue.string((1...count).map { "w\($0)" }.joined(separator: " ")) }
        let created = client.call("create_script", ["title": "Talk", "body": words(100)])
        let id = try #require(created.structured["id"])
        let longer = client.call("update_script", ["id": id, "body": words(150)])
        #expect(longer.structured["wordsBefore"] == 100 && longer.structured["wordsAfter"] == 150)
        #expect(longer.structured["estimatedSecondsBefore"] == 40 && longer.structured["estimatedSecondsAfter"] == 60)
        #expect(longer.text.contains("150 words now (about 1:00), 100 before (about 0:40)."), "\(longer.text)")
        let renamed = client.call("update_script", ["id": id, "title": "Talk two"])
        #expect(renamed.structured["wordsBefore"] == nil, "only when the body changed")
    }

    // Third pass, 4. "`fixedSpeedWordsPerMinute:150` appears while `mode` is 'Follow my words'."
    @Test func theFixedSpeedIsReportedOnlyWhileThePrompterMovesAtIt() throws {
        defer { host.cleanUp() }
        let id = try create()
        let voice = client.call("open_in_prompter", ["id": id])
        #expect(voice.structured["fixedSpeedWordsPerMinute"] == nil && voice.structured["voiceUnavailable"] == nil && !voice.text.contains("fixed speed"))
        host.fixedSpeed = .chosen
        let fixed = client.call("get_prompter_state")
        #expect(fixed.structured["fixedSpeedWordsPerMinute"] == 150 && fixed.structured["voiceUnavailable"] == nil)
        #expect(fixed.text.contains("It scrolls at a fixed 150 words a minute."))
        host.fixedSpeed = .voiceUnavailable("Microphone is off.")
        let fallback = client.call("get_prompter_state")
        #expect(fallback.structured["fixedSpeedWordsPerMinute"] == 150 && fallback.structured["voiceUnavailable"] == "Microphone is off.")
        #expect(fallback.text.contains("Voice is unavailable (Microphone is off.), so it scrolls at the fixed speed of 150 words a minute instead."))
    }
}
