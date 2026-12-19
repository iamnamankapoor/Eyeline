#if DEBUG
import AppKit
import Carbon.HIToolbox
import PDFKit
import ScriptKit
import UniformTypeIdentifiers

/// Checks the app-side logic that has no test target: settings, shortcuts, voice states and the introduction.
/// Run with `Eyeline.app/Contents/MacOS/Eyeline --self-test`; prints one line per check and exits 0 when all pass.
/// Speech is simulated through the real tracker with synthetic time, so no microphone is needed.
enum SelfTest {
    private static var failures = 0

    static func runAndExit() -> Never {
        contrast()
        shortcutRules()
        settingsRoundTrip()
        hotKeyConflict()
        voiceStates()
        introduction()
        library()
        milestonesFromSpeech()
        importThroughLibrary()
        exportFormats()
        cardsAndHistory()
        pinnedCardsInScroll()
        automaticCardSwitch()
        timing()
        paceFromSpeech()
        search()
        versionRestore()
        pinning()
        connectChecks()
        FileHandle.standardError.write(Data("\(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")\n".utf8))
        exit(failures == 0 ? 0 : 1)
    }

    static func check(_ condition: Bool, _ name: String) {
        if !condition { failures += 1 }
        FileHandle.standardError.write(Data("\(condition ? "PASS" : "FAIL") \(name)\n".utf8))
    }

    static func scratchSettings() -> AppSettings {
        let suite = "app.eyeline.Eyeline.self-test"
        UserDefaults().removePersistentDomain(forName: suite)
        return AppSettings(defaults: UserDefaults(suiteName: suite)!)
    }

    // MARK: Checks

    private static func contrast() {
        for color in PrompterTextColor.allCases {
            let standard = color.contrastOnBlack(alpha: Theme.Ink.Levels.standard.upcoming)
            check(standard >= 7, "\(color.label) upcoming text is \(String(format: "%.1f", standard)):1 on black, at least 7:1")
            let spokenStandard = color.contrastOnBlack(alpha: Theme.Ink.Levels.standard.spoken)
            let spokenIncreased = color.contrastOnBlack(alpha: Theme.Ink.Levels.increased.spoken)
            check(spokenIncreased > spokenStandard * 1.5, "\(color.label) spoken text gains contrast with Increase Contrast (\(String(format: "%.1f", spokenStandard)) to \(String(format: "%.1f", spokenIncreased)))")
        }
    }

    private static func shortcutRules() {
        let table = Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.map { ($0, $0.defaultCombo) })
        let f12 = UInt16(kVK_F12)
        check(ShortcutAction.faster.validate(KeyCombo(keyCode: f12, modifiers: [.shift]), against: table) == .failure(.needsModifier), "a shortcut without Control, Option or Command is refused")
        check(ShortcutAction.faster.validate(KeyCombo(keyCode: f12, modifiers: [.control, .shift]), against: table) == .success(KeyCombo(keyCode: f12, modifiers: [.control, .shift])), "Control Shift F12 is accepted")
        check(ShortcutAction.faster.validate(ShortcutAction.slower.defaultCombo, against: table) == .failure(.usedBy(.slower)), "a shortcut already used by another action is refused and names it")
        check(ShortcutAction.jumpToSection.validate(KeyCombo(keyCode: f12, modifiers: [.command, .option]), against: table) == .failure(.needsDigit), "section jumps need a number key")
        check(ShortcutAction.playPause.validate(KeyCombo(keyCode: UInt16(kVK_ANSI_3), modifiers: [.control, .option]), against: table) == .failure(.usedBy(.jumpToSection)), "a combination inside the 1 to 9 range is refused")
        check(ShortcutAction.jumpToSection.combos(for: KeyCombo(keyCode: UInt16(kVK_ANSI_1), modifiers: [.command, .option])).count == 9, "section jumps register nine keys")
        check(ShortcutAction.playPause.defaultCombo.display == "⌃⌥Space", "default play shortcut reads ⌃⌥Space")
    }

    private static func settingsRoundTrip() {
        let suite = "app.eyeline.Eyeline.self-test"
        UserDefaults().removePersistentDomain(forName: suite)
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        check(settings.hidesFromCapture, "hiding from capture is on by default")
        check(!settings.hidesLibraryFromCapture && settings.libraryWindowSharingType == .readOnly, "the library window is capturable by default, so it animates normally")
        let combo = KeyCombo(keyCode: UInt16(kVK_F12), modifiers: [.control, .shift])
        settings.shortcuts[.faster] = combo
        settings.appearance.fontDesign = .serif
        settings.appearance.letterSpacing = .wide
        settings.defaultMode = .paced
        settings.languageIdentifier = "fr-FR"
        let reloaded = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        check(reloaded.shortcut(for: .faster) == combo, "a changed shortcut survives a relaunch")
        check(reloaded.shortcut(for: .slower) == ShortcutAction.slower.defaultCombo, "unchanged shortcuts keep their defaults")
        check(reloaded.appearance.fontDesign == .serif && reloaded.appearance.letterSpacing == .wide, "appearance survives a relaunch")
        check(reloaded.defaultMode == .paced && reloaded.speechLocale.identifier.hasPrefix("fr"), "mode and language survive a relaunch")
        UserDefaults().removePersistentDomain(forName: suite)
    }

    private static func hotKeyConflict() {
        let center = HotKeyCenter.shared
        let combo = KeyCombo(keyCode: UInt16(kVK_F19), modifiers: [.control, .option, .command, .shift])
        let first = center.register(combo) {}
        let second = center.register(combo) {}
        check(first == noErr, "an unused combination registers")
        check(second == OSStatus(eventHotKeyExistsErr), "a combination already taken reports eventHotKeyExistsErr (\(second))")
        center.unregisterAll()
    }

    private static func voiceStates() {
        let session = PrompterSession(script: SampleScript.script, settings: scratchSettings())
        session.simulatesVoice = true
        session.mode = .tracking
        session.isPlaying = true
        check(session.voice == .listening && session.status == .listening, "playing in a voice mode listens")
        session.simulateVoice(.unavailable(.microphoneDenied))
        check(session.status == .voiceOff, "a denied microphone shows the voice-off status while playing")
        check(session.voiceMessage == "Microphone is off. Scrolling at a fixed speed.", "and says so in the status band")
        session.isPlaying = false
        check(session.status == .paused && session.voiceMessage == "Microphone is off.", "paused, the message stays without the fixed-speed part")
        session.isPlaying = true
        check(session.voice == .listening, "pressing play again retries the microphone")
        session.simulateVoice(.preparing)
        check(session.status == .preparing && session.voiceMessage == "Getting ready…", "starting the model shows getting ready")
        session.mode = .fixed
        check(session.voiceMessage == nil && session.status == .fixed, "fixed speed has no voice message")
    }

    private static func introduction() {
        let settings = scratchSettings()
        let intro = Introduction(settings: settings)
        check(intro.isShowing, "the introduction shows on a first launch")
        intro.record(.heldOffScript)
        check(intro.currentStep == .followAlong && intro.isDone(.goOffScript), "steps tick in any order; the first open one is current")
        intro.record(.followedVoice)
        intro.record(.foundPlace)
        check(intro.isComplete, "all three milestones complete it")
        intro.finish()
        check(!intro.isShowing && Introduction(settings: settings).isShowing == false, "once finished it does not come back on relaunch")
        intro.record(.followedVoice)
        intro.show()
        check(intro.isShowing && intro.reached.isEmpty, "the Help menu shows it again from the start")
    }

    private static func library() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "self-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        let model = AppModel(settings: scratchSettings(), scriptsFolder: folder)
        check(model.draft?.title == SampleScript.title, "an empty library starts with the sample script open")
        let sample = model.selection
        model.newScript()
        check(model.draft?.title == "Untitled script" && model.selection != sample, "New Script opens the new script")
        model.selection = sample
        check(model.draft?.title == SampleScript.title, "choosing another script in the list opens it")
        model.draft?.title = "Renamed sample"
        model.flushSave()
        check(model.draft?.title == "Renamed sample" && model.selection?.lastPathComponent == "Renamed sample.md", "renaming keeps the script open under its new file name")
        check(model.summaries.count == 2, "renaming does not leave a copy behind")
        try? FileManager.default.removeItem(at: folder)
    }

    static func scratchModel() -> (AppModel, URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "self-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        return (AppModel(settings: scratchSettings(), scriptsFolder: folder), folder)
    }

    /// Runs async work to completion from the synchronous self-test, by turning the main run loop until it is done.
    static func wait(_ work: @escaping () async -> Void) {
        var done = false
        Task { @MainActor in
            await work()
            done = true
        }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    /// Speaks words into a session through the real tracker, at 0.4 seconds a word, on a synthetic clock.
    private final class Speaker {
        let session: PrompterSession
        var time: TimeInterval = 1000

        init(_ session: PrompterSession) {
            self.session = session
            session.simulatesVoice = true
            session.mode = .tracking
            session.isPlaying = true
            session.tick(at: time)
        }

        func say(_ words: [String]) {
            session.simulate(.speaking(true), at: time)
            var utterance: [String] = []
            for word in words {
                for _ in 0..<8 { time += 0.05; session.tick(at: time) }
                utterance.append(word)
                let done = utterance.count == 6 || word == words.last
                session.simulate(.transcript(finalized: done ? utterance : [], volatile: done ? [] : utterance, lag: 0.4), at: time)
                if done { utterance = [] }
            }
            for _ in 0..<20 { time += 0.05; session.tick(at: time) }
            session.simulate(.speaking(false), at: time)
            for _ in 0..<10 { time += 0.05; session.tick(at: time) }
        }

        func words(ofSection section: Int, count: Int) -> [String] {
            let body = session.parsed.sections[section].body
            return Array(session.parsed.tokens[body].filter { $0.kind == .spoken }.prefix(count).map(\.text))
        }
    }

    private static func importThroughLibrary() {
        let (model, folder) = scratchModel()
        let documents = FileManager.default.temporaryDirectory.appending(path: "self-test-docs-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        func file(_ name: String, _ data: Data) -> URL {
            let url = documents.appending(path: name)
            try? data.write(to: url)
            return url
        }
        let markdown = file("talk.md", Data("---\ntitle: Keynote talk\n---\n# Opening\n\nHello there.".utf8))
        let rich = NSAttributedString(string: "Plans\nWe ship in March.\n", attributes: [.font: NSFont.systemFont(ofSize: 12)])
        let rtf = file("Notes.rtf", (try? rich.data(from: NSRange(location: 0, length: rich.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])) ?? Data())
        let pdf = file("Plan.pdf", ScriptExport.pdf(Script(title: "Plan", body: "# Goals\n\nShip the reader in March and learn from the first customers.")))
        let keynote = file("Deck.key", Data("not readable".utf8))
        let cards = file("Call.md", Data(Script(title: "Call", layout: .cards, body: "# One\nHi.").serialized().utf8))

        wait { await model.importDocuments([markdown, rtf, pdf, keynote, cards]) }
        let titles = Set(model.summaries.map(\.title))
        check(titles.isSuperset(of: ["Keynote talk", "Notes", "Plan", "Call"]), "markdown, RTF, PDF and an Eyeline file import as scripts (\(titles.sorted()))")
        check(model.draft?.title == "Call" && model.draft?.layout == .cards, "the last document imported opens in the editor, keeping its layout")
        check(model.errorTitle == "Couldn’t import “Deck.key”" && model.errorMessage?.contains("Export To > PowerPoint") == true, "a Keynote file explains how to export it instead")
        let pdfScript = model.summaries.first { $0.title == "Plan" }.flatMap { try? model.store.load($0.url) }
        check(pdfScript?.body.contains("Ship the reader in March") == true && pdfScript?.body.contains("# Goals") == true, "a PDF's text comes in reflowed, with its heading")

        model.errorMessage = nil
        wait { await model.importDocuments([markdown]) }
        check(model.draft?.title == "Keynote talk 2", "importing a title that exists numbers the new one")
        check(model.errorMessage == nil, "a clean import shows no alert")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: documents)
    }

    private static func exportFormats() {
        let script = Script(title: "Pitch", body: "# Opening\nHello *there* [smile]")
        check(String(decoding: AppModel.exported(script, as: .plainText), as: UTF8.self) == "Opening\n\nHello there [smile]\n", "plain text export drops Markdown marks and keeps cues")
        let markdown = UTType("net.daringfireball.markdown") ?? .plainText
        check(String(decoding: AppModel.exported(script, as: markdown), as: UTF8.self).hasPrefix("# Opening"), "Markdown export is the text as written")
        let pdf = PDFDocument(data: AppModel.exported(script, as: .pdf))
        check(pdf?.string?.contains("Hello there") == true && pdf?.string?.contains("*") == false, "PDF export is a reading copy")
    }

    private static func cardsAndHistory() {
        let session = PrompterSession(script: DemoScripts.call, pinned: DemoScripts.pinned, settings: scratchSettings())
        let own = session.cards.filter { !$0.isPinned }
        check(own.count == 6 && session.cards.filter(\.isPinned).map(\.title) == ["Pricing", "Security questions", "Case study: Contoso"], "the deck is the script's cards, then the pinned cards")
        check(own.map(\.number) == [1, 2, 3, 4, 5, 6], "the script's cards carry the numbers their shortcuts use")
        check(session.cardStrip?.count == "1 of 6" && session.cardStrip?.previous == nil && session.cardStrip?.next == "How they prepare today", "the strip shows neighbours and the count")

        session.nextSection()
        check(session.currentSection == 1 && session.backOffer == nil && session.canGoBack, "next card is a step: Back works but is not offered")
        session.jump(toSection: 4)
        check(session.backOffer == 1, "a jump offers Back to the card it left")
        session.goBack()
        check(session.currentSection == 1 && session.backOffer == nil, "Back returns and stops offering")

        let pricing = session.cards.first { $0.title == "Pricing" }!.section
        session.jump(toSection: pricing)
        check(session.isShowingPinned && session.visibleTokens == session.parsed.sections[pricing].tokens, "a pinned card shows on its own")
        check(session.cardStrip?.count == "Pinned 1 of 3" && session.backOffer == 1, "the strip counts pinned cards, and Back is offered")
        session.nextSection()
        check(session.isShowingPinned && session.currentSection == pricing + 1, "next stays among the pinned cards")
        session.goBack()
        session.goBack()
        check(session.currentSection == 1 && !session.isShowingPinned, "Back from pinned cards returns to the script")

        session.jump(toSection: 5)
        session.nextSection()
        check(session.currentSection == 5, "next at the script's last card goes nowhere, not into the pinned cards")

        for card in 0..<12 { session.jump(toSection: card % 6) }
        var steps = 0
        while session.canGoBack, steps < 30 { session.goBack(); steps += 1 }
        check(steps >= 10, "history holds at least ten steps (\(steps))")
    }

    private static func pinnedCardsInScroll() {
        var script = DemoScripts.call
        script.layout = .scroll
        let session = PrompterSession(script: script, pinned: DemoScripts.pinned, settings: scratchSettings())
        let ownTokens = session.visibleTokens
        check(!session.showsCards && session.cardStrip == nil, "a scroll script shows its whole text, without the card strip")
        session.jump(toSection: session.cards.first(where: \.isPinned)!.section)
        check(session.showsCards && session.cardStrip?.count == "Pinned 1 of 3", "a pinned card comes up as a card in a scroll script")
        session.goBack()
        check(!session.showsCards && session.visibleTokens == ownTokens, "Back returns to the scrolling script")
    }

    private static func automaticCardSwitch() {
        let session = PrompterSession(script: DemoScripts.call, pinned: DemoScripts.pinned, settings: scratchSettings())
        let speaker = Speaker(session)
        speaker.say(speaker.words(ofSection: 0, count: 14))
        check(session.currentSection == 0, "reading the first card keeps it up")
        speaker.say(speaker.words(ofSection: 3, count: 16))
        check(session.currentSection == 3, "reading from a later card brings it up by itself (card \(session.currentSection + 1))")
        check(session.backOffer == 0, "and Back is offered to where the speaker was")
        session.goBack()
        check(session.currentSection == 0, "Back works after an automatic switch")
    }

    private static func timing() {
        let settings = scratchSettings()
        check(settings.speakingRate == 150, "estimates use 150 words a minute before any measured pace")
        settings.recordPace(120)
        settings.recordPace(200)
        check(settings.measuredWordsPerMinute == 152 && settings.speakingRate == 152, "a new session moves the measured pace part of the way (\(settings.measuredWordsPerMinute ?? 0))")
        settings.defaultMode = .fixed
        check(settings.speakingRate == settings.wordsPerMinute, "with fixed speed, estimates use that speed")

        let body = "# Intro\n" + (1...60).map { "w\($0)" }.joined(separator: " ") + "\n# Next\n" + (61...120).map { "w\($0)" }.joined(separator: " ")
        let session = PrompterSession(script: Script(title: "Timed", targetDuration: 60, body: body), settings: scratchSettings())
        session.userScrolled(to: Double(session.parsed.tokens.firstIndex { $0.text == "w41" }!), at: 0)
        session.simulateElapsed(30)
        check(session.lead == -10, "40 of 120 words at 30 of 60 seconds is 10 seconds behind (\(session.lead ?? 0))")
        check(PrompterChrome.leadText(-10) == "0:10 behind" && PrompterChrome.leadText(65) == "1:05 ahead" && PrompterChrome.leadText(3) == "On time", "the timer says ahead or behind in words")
        check(session.expectedProgress.map { abs($0 - 0.5) < 0.05 } == true, "the progress line marks where the speaker should be (\(session.expectedProgress ?? -1))")
        let untimed = PrompterSession(script: Script(title: "Untimed", body: body), settings: scratchSettings())
        untimed.simulateElapsed(30)
        check(untimed.lead == nil && untimed.expectedProgress == nil, "without a target there is no ahead or behind")

        // The editor footer judges a target as the AI tools do. At 150 words a minute, 225 words fill 90 seconds.
        let label = { (words: Int, layout: ScriptLayout) in EditorFooter.targetLabel(TargetFit(words: words, targetSeconds: 90, wordsPerMinute: 150, layout: layout)) }
        check(label(217, .scroll) == "Target 1:30, on target", "a talk a little under its target is on target (\(label(217, .scroll)))")
        check(label(230, .scroll) == "Target 1:30, 0:02 over", "a talk 2 seconds over is over, as the tools say (\(label(230, .scroll)))")
        check(label(100, .scroll) == "Target 1:30, 0:50 short", "a talk well under is short (\(label(100, .scroll)))")
        check(label(100, .cards) == "Target 1:30, 0:50 to spare", "a short deck has time to spare, not a problem (\(label(100, .cards)))")
        check(label(240, .cards) == "Target 1:30, 0:06 over", "a deck over its ceiling is over (\(label(240, .cards)))")
    }

    private static func paceFromSpeech() {
        let words = (1...80).map { "word\($0)" }
        let session = PrompterSession(script: Script(title: "Pace", body: words.joined(separator: " ")), settings: scratchSettings())
        let speaker = Speaker(session)
        for chunk in stride(from: 0, to: 80, by: 20) { speaker.say(Array(words[chunk..<chunk + 20])) }
        let pace = session.measuredPace ?? 0
        // Words come every 0.4 seconds, with short pauses between sentences: about 130 to 150 a minute.
        check((110...170).contains(pace), "the measured pace follows the speaker (\(Int(pace)) wpm at 150 spoken)")
    }

    private static func search() {
        let (model, folder) = scratchModel()
        for script in [DemoScripts.call, DemoScripts.pinned] { _ = try? model.store.save(script, at: nil) }
        model.loadLibrary()
        model.searchText = "pricing"
        check(model.searchResults.first?.summary.title == "Pinned cards" || model.searchResults.contains { $0.summary.title == "Pinned cards" }, "search finds the pinned cards' heading")
        model.searchText = "eyes while"
        let result = model.searchResults.first
        check(result?.summary.title == DemoScripts.call.title && result?.matches.count == 1, "search finds a phrase in a script's text")
        if let result {
            model.open(SearchHit(url: result.id, match: 0))
            let body = model.draft?.body as NSString?
            check(model.selection == result.id && model.editorReveal.map { body?.substring(with: NSRange(location: $0.location, length: $0.length)) } == "eyes while", "choosing a match opens the script at that place")
        }
        model.searchText = "nothing like this"
        check(model.searchResults.isEmpty, "no matches, no results")
        try? FileManager.default.removeItem(at: folder)
    }

    private static func versionRestore() {
        let (model, folder) = scratchModel()
        model.newScript()
        model.draft?.body = "first draft"
        model.flushSave()
        model.draft?.body = "second draft"
        model.flushSave()
        model.draft?.body = "third draft"
        model.flushSave()
        let history = model.versionHistory()
        check(history.count == 1, "saves a moment apart keep one version, of the text before them (\(history.count))")
        if let start = history.first {
            model.restore(start)
            check(model.draft?.body == "", "restoring puts the earlier text back")
            check(model.versionHistory().contains { model.script(at: $0)?.body == "third draft" }, "and keeps what it replaced as a version, so a restore can be undone")
        }
        try? FileManager.default.removeItem(at: folder)
    }

    private static func pinning() {
        let (model, folder) = scratchModel()
        _ = try? model.store.save(DemoScripts.call, at: nil)
        model.loadLibrary()
        model.selection = model.summaries.first { $0.title == DemoScripts.call.title }?.url
        model.pinCard(3)
        check(model.pinnedSummary?.title == "Pinned cards" && model.pinnedTitles == ["Demo"], "pinning a card makes the pinned cards script with it")
        check(model.editorNote?.text.contains("Pinned cards are kept in the script") == true, "the first pin explains where pinned cards live")
        model.pinCard(4)
        check(model.pinnedTitles == ["Demo", "Trial and rollout"], "later pins are added to the end")
        let session = PrompterSession(script: model.draft!, pinned: model.loadPinned(), settings: model.settings)
        check(session.cards.filter(\.isPinned).map(\.title) == ["Demo", "Trial and rollout"], "a session offers the pinned cards")
        try? FileManager.default.removeItem(at: folder)
    }

    /// Reads the sample script into the real tracker, goes off script, then skips a paragraph.
    private static func milestonesFromSpeech() {
        let session = PrompterSession(script: SampleScript.script, settings: scratchSettings())
        var seen: [PrompterSession.Milestone] = []
        session.onMilestone = { if !seen.contains($0) { seen.append($0) } }
        session.simulatesVoice = true
        session.mode = .tracking
        session.isPlaying = true
        var time: TimeInterval = 1000
        session.tick(at: time)

        func say(_ words: [String]) {
            session.simulate(.speaking(true), at: time)
            var utterance: [String] = []
            for word in words {
                for _ in 0..<8 { time += 0.05; session.tick(at: time) }
                utterance.append(word)
                let done = utterance.count == 6 || word == words.last
                session.simulate(.transcript(finalized: done ? utterance : [], volatile: done ? [] : utterance, lag: 0.4), at: time)
                if done { utterance = [] }
            }
            for _ in 0..<20 { time += 0.05; session.tick(at: time) }
            session.simulate(.speaking(false), at: time)
            for _ in 0..<20 { time += 0.05; session.tick(at: time) }
        }
        func words(from start: String?, count: Int) -> [String] {
            let tokens = session.parsed.tokens
            let first = start.flatMap { word in tokens.firstIndex { $0.kind == .spoken && $0.text == word } } ?? 0
            return Array(tokens[first...].filter { $0.kind == .spoken }.prefix(count).map(\.text))
        }

        say(words(from: nil, count: 18))
        check(seen.first == .followedVoice, "reading the first lines ticks step one")
        say("so this morning I had toast and black coffee and then walked the dog round the park".split(separator: " ").map(String.init))
        check(seen.contains(.heldOffScript), "talking off script ticks step two")
        check(!seen.contains(.foundPlace), "going off script is not mistaken for a skip")
        say(words(from: "Welcome", count: 12))
        let before = session.position
        say(words(from: "Here", count: 16))
        check(seen.contains(.foundPlace), "skipping a paragraph ticks step three")
        check(session.position > before + 20, "the prompter moved past the skipped paragraph (\(Int(before)) to \(Int(session.position)))")
    }
}
#endif
