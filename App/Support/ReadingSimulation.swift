#if DEBUG
import AppKit
import ScriptKit
import TrackingKit

/// Plays speech into a running session without a microphone, through the real tracker, so voice states and
/// the introduction can be seen and checked on any machine. Started with `--simulate <steps>`; steps are
/// comma-separated and run in order. See AGENTS.md for the list.
enum ReadingSimulation {
    static func run(_ steps: String, model: AppModel) {
        Task {
            let list = steps.split(separator: ",").map(String.init)
            // Library-only steps run without a prompter.
            let libraryOnly = list.allSatisfy { step in Double(step) != nil || Self.libraryOnly.contains { step.hasPrefix($0) } }
            if model.session == nil, !libraryOnly { model.startPrompter() }
            for step in list {
                if let session = model.session { session.simulatesVoice = true }
                await perform(step, session: model.session, model: model)
            }
        }
    }

    private static let libraryOnly = ["call-script-library", "search:", "versions", "preview", "drop-highlight", "import:", "caret:", "layout:", "target:", "pin:", "snapshot:", "dump-draft", "dump-library", "quit", "size:",
                                      "ai-tools:", "remote:", "remote-paired", "dump-connect", "mode:", "port-notice", "folder-missing", "settings:"]

    private static func perform(_ step: String, session: PrompterSession?, model: AppModel) async {
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        let argument = parts.count > 1 ? parts[1] : ""
        if await performLibraryStep(parts[0], argument: argument, model: model) { return }
        // A pause works with or without a prompter.
        if let seconds = Double(step) {
            try? await Task.sleep(for: .seconds(seconds))
            return
        }
        guard let session else { return }
        switch step {
        case "play":
            session.mode = .tracking
            session.isPlaying = true
        case "preparing":
            session.mode = .tracking
            session.isPlaying = true
            session.simulateVoice(.preparing)
        case "mic-off":
            session.mode = .tracking
            session.isPlaying = true
            session.simulateVoice(.unavailable(.microphoneDenied))
        case "no-input":
            session.mode = .tracking
            session.isPlaying = true
            session.simulateVoice(.unavailable(.noInput))
        case "pause":
            session.isPlaying = false
        case "hover":
            session.isHovering = true
        case "close-library":
            // Closes the library as the close button would, to check Eyeline keeps running without a Dock icon.
            NSApp.windows.first { $0.identifier?.rawValue.contains("library") == true }?.performClose(nil)
        case "minimize", "unminimize", "full-screen":
            // Drives the library window through the system transitions, to look at how they animate.
            if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("library") == true }) {
                switch step {
                case "minimize": window.miniaturize(nil)
                case "unminimize": window.deminiaturize(nil)
                default: window.toggleFullScreen(nil)
                }
            }
        case "dump-windows":
            // Lists Eyeline's windows to stdout, to check the menu bar item and window rules without a screenshot.
            var lines = NSApp.windows.map { "window \($0.windowNumber) \(type(of: $0)) \($0.identifier?.rawValue ?? "-") visible=\($0.isVisible) \(NSStringFromRect($0.frame)) sharing=\($0.sharingType.rawValue)" }
            lines.append("policy \(NSApp.activationPolicy().rawValue)")
            FileHandle.standardError.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        case "long-title":
            // A title long enough to truncate everywhere it is shown.
            model.newScript()
            model.draft?.title = "Quarterly results for the board, with the questions we expect and how to answer them"
            model.draft?.body = "# Opening\n\nGood morning, everyone.\n\n# Numbers\n\nRevenue grew in every region."
            model.flushSave()
        case "min-size", "default-size":
            // The library at its smallest, to check truncation, or back at the size it opens at.
            if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("library") == true }) {
                window.setContentSize(step == "min-size" ? NSSize(width: 760, height: 480) : NSSize(width: 980, height: 640))
                window.center()
            }
        case "missing-mic":
            model.settings.microphone = MicrophoneChoice(uid: "eyeline-simulated-missing-device", name: "Studio USB Microphone")
        case "french":
            model.settings.languageIdentifier = "fr-FR"
        case "shortcut-taken":
            model.simulateShortcutTaken(.faster)
        case "restyle":
            // Proves a settings change reaches a prompter that is already running.
            model.settings.appearance.fontDesign = .serif
            model.settings.appearance.textColor = .amber
        case "read-start":
            await speak(spokenWords(in: session, from: 0, count: 18), into: session)
        case "off-script":
            await speak("so this morning I had toast and black coffee and then walked the dog round the park".split(separator: " ").map(String.init), into: session)
        case "come-back":
            await speak(spokenWords(in: session, startingAt: "Welcome", count: 12), into: session)
        case "skip-ahead":
            await speak(spokenWords(in: session, startingAt: "Here", count: 16), into: session)
        case "reading":
            for part in ["play", "read-start", "off-script", "come-back", "skip-ahead"] {
                await perform(part, session: session, model: model)
            }
        default:
            switch parts[0] {
            case "card": session.jump(toSection: (Int(argument) ?? 1) - 1)
            case "next": session.nextSection()
            case "previous": session.previousSection()
            case "back": session.goBack()
            case "pinned": session.jump(toSection: (session.cards.firstIndex(where: \.isPinned) ?? 0) + (Int(argument) ?? 1) - 1)
            case "quick-jump": model.showQuickJump(query: argument)
            case "elapsed": session.simulateElapsed(TimeInterval(argument) ?? 0)
            case "display-gone": session.showNotice("“DELL U2723QE” was disconnected, so the prompter moved here.")
            case "read-card":
                // Reads the opening words of a card aloud, so voice following brings that card up by itself.
                session.mode = .tracking
                session.isPlaying = true
                let card = (Int(argument) ?? 1) - 1
                guard session.parsed.sections.indices.contains(card) else { return }
                let body = session.parsed.sections[card].body
                await speak(spokenWords(in: session, from: body.lowerBound, count: 16), into: session)
            default:
                break
            }
        }
    }

    /// Steps that set up the library. Returns false for steps that drive the prompter.
    private static func performLibraryStep(_ name: String, argument: String, model: AppModel) async -> Bool {
        switch name {
        case "call-script", "call-script-library":
            // A cards script for a sales call, and pinned cards, opened in the editor and, unless library-only, the prompter.
            for script in [DemoScripts.pinned, DemoScripts.call] where !model.summaries.contains(where: { $0.id == script.id }) {
                _ = try? model.store.save(script, at: nil)
            }
            model.loadLibrary()
            model.selection = model.summaries.first { $0.title == DemoScripts.call.title }?.url
            if name == "call-script" {
                model.stopPrompter()
                model.startPrompter()
            }
        case "layout":
            model.draft?.layout = ScriptLayout(rawValue: argument) ?? .cards
            model.flushSave()
        case "target":
            model.draft?.targetDuration = TimeInterval(argument)
            model.flushSave()
            if let draft = model.draft { model.session?.update(script: draft) }
        case "search":
            model.searchText = argument
        case "size":
            // The prompter's text area, as dragging its edges would set it: `size:520x200`.
            let numbers = argument.split(separator: "x").compactMap { Double($0) }
            if numbers.count == 2 { model.settings.prompterSize = CGSize(width: numbers[0], height: numbers[1]) }
        case "preview":
            model.settings.showsEditorPreview = true
        case "drop-highlight":
            model.isDropTargeted = true
        case "caret":
            // Puts the editor's caret on the first place `argument` appears, as a click would.
            if let draft = model.draft {
                let location = (draft.body as NSString).range(of: argument).location
                if location != NSNotFound { model.editorReveal = EditorReveal(location: location, length: 0) }
            }
        case "import":
            await model.importDocuments([URL(filePath: argument)])
        case "snapshot":
            snapshot(named: argument)
        case "dump-draft":
            // Prints the open script and any note above it, to check an import without a screenshot.
            let text = "title: \(model.draft?.title ?? "-")\nlayout: \(model.draft?.layout.rawValue ?? "-")\nnote: \(model.editorNote?.text ?? "-")\nerror: \(model.errorTitle ?? "-") \(model.errorMessage ?? "")\n---\n\(model.draft?.body ?? "")\n===\n"
            FileHandle.standardError.write(Data(text.utf8))
        case "dump-library":
            // The sidebar rows as text: the list cannot be drawn offscreen while the display sleeps.
            let rows = model.summaries.map { summary in
                "\(summary.title) | \(summary.isPinnedCards ? "pinned" : summary.layout.rawValue) | \(summary.wordCount) words | last used \(model.lastUsed(summary))\(model.toolChanges[summary.id].map { " | AI tool: \($0)" } ?? "")"
            }
            let order = (model.pinnedSummary.map { ["pinned: \($0.title)"] } ?? []) + model.scriptSummaries.map(\.title)
            FileHandle.standardError.write(Data((["rows:"] + rows + ["order:"] + order + ["search: \(model.searchResults.map { "\($0.summary.title) [\($0.matches.map(\.excerpt).joined(separator: " / "))]" })"]).joined(separator: "\n").utf8 + Data("\n".utf8)))
        case "quit":
            NSApp.terminate(nil)
        case "ai-tools":
            // Turns the MCP server on or off, as the switch in Settings, Connect does.
            model.mcp?.isOn = argument != "off"
        case "remote":
            model.remote?.isOn = argument != "off"
        case "dump-connect":
            // The MCP endpoint and token, and the phone remote's pairing link, for driving them from a script.
            let lines = ["mcp: \(model.mcp.map { "\($0.state)" } ?? "-") url=\(model.mcp?.url ?? "-") token=\(model.mcp?.token ?? "-")",
                         "remote: \(model.remote.map { "\($0.state)" } ?? "-") pair=\(model.remote?.pairingURL ?? "-")"]
            FileHandle.standardError.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        case "mode":
            // How a new prompter moves, and how the open one moves: `mode:fixed` keeps the microphone off.
            let mode = PrompterSession.Mode(rawValue: argument) ?? .fixed
            model.settings.defaultMode = mode
            model.session?.mode = mode
        case "remote-paired":
            model.remote?.simulatePairedPhone()
        case "port-notice":
            model.mcp?.portNotice = "Port 52731 was in use, so Eyeline now listens on port \(model.mcp?.url.flatMap { URL(string: $0)?.port } ?? 0). Copy the new URL configuration into tools that use one. Tools that launch a command are not affected."
        case "folder-missing":
            model.folderProblem = "The scripts folder “Talks” is missing, so Eyeline is using its own folder for now. If it is on a disk that is not connected, connect it and try again."
        case "settings":
            // Opens Settings on a tab partway through a run, after the steps that set it up.
            model.openSettings(SettingsTab(rawValue: argument) ?? .general)
        case "pin":
            model.pinCard((Int(argument) ?? 1) - 1)
        case "versions":
            // Earlier saves at believable times, then the browser on the one before last.
            guard var script = model.draft, let url = model.summaries.first(where: { $0.id == script.id })?.url else { return true }
            let original = script.body
            let drafts = [
                (-3 * 86_400.0, original.replacingOccurrences(of: "thirty minutes", with: "an hour")),
                (-86_400.0 - 3_600, original.components(separatedBy: "\n\n# Demo").first ?? original),
                (-2 * 3_600.0, original.replacingOccurrences(of: "Thanks for making the time today.", with: "Thanks for joining.")),
                (-20 * 60.0, original),
            ]
            for (offset, body) in drafts {
                var store = ScriptStore(folder: model.scriptsFolder)
                store.now = { Date().addingTimeInterval(offset) }
                script.body = body
                _ = try? store.save(script, at: url, keepingVersion: true)
            }
            script.body = original + "\n\n# Thanks\n\nThank you, this was useful."
            _ = try? model.store.save(script, at: url, keepingVersion: true)
            model.selection = nil
            model.selection = url
            model.showVersions(selecting: model.versionHistory().dropFirst(2).first?.url)
        default:
            return false
        }
        return true
    }

    /// Draws each of Eyeline's visible windows into a PNG in the app's temporary folder, for checking the UI when the
    /// screen cannot be captured (a locked screen, or no Screen Recording permission). Only Eyeline's own windows.
    private static func snapshot(named name: String) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "snapshots", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var index = 0
        // The voice glow is a Metal panel with nothing to read, and drawing it by hand can stall; leave it out.
        let windows = NSApp.windows.filter { window in
            window.isVisible && window.frame.width > 60 && window.frame.height > 30 && !window.ignoresMouseEvents
        }
        for window in windows {
            guard let view = window.contentView?.superview ?? window.contentView else { continue }
            view.wantsLayer = true
            guard let layer = view.layer else { continue }
            view.layoutSubtreeIfNeeded()
            let scale = window.backingScaleFactor
            let size = view.bounds.size
            guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            context.scaleBy(x: scale, y: scale)
            if window.isOpaque, let background = window.backgroundColor.usingColorSpace(.sRGB) {
                context.setFillColor(background.cgColor)
                context.fill(CGRect(origin: .zero, size: size))
            }
            layer.render(in: context)
            index += 1
            let kind = window is PrompterPanel ? "prompter" : window is QuickJumpPanel ? "quickjump" : window.identifier?.rawValue.contains("library") == true ? "library" : "window"
            // Layers draw the stage faithfully; AppKit's own drawing does better with sidebars and toolbars.
            var images: [(String, CGImage)] = context.makeImage().map { [("layer", $0)] } ?? []
            if !(window is PrompterPanel || window is QuickJumpPanel), let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                if let image = rep.cgImage { images.append(("cache", image)) }
            }
            // Materials cannot be drawn offscreen and cover what sits on them, so draw once more without them.
            let materials = effectViews(in: view).filter { !$0.isHidden }
            if !(window is PrompterPanel || window is QuickJumpPanel), !materials.isEmpty, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                materials.forEach { $0.isHidden = true }
                view.cacheDisplay(in: view.bounds, to: rep)
                if let image = rep.cgImage { images.append(("flat", image)) }
                if let flat = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                   let background = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) {
                    flat.scaleBy(x: scale, y: scale)
                    flat.setFillColor(background.cgColor)
                    flat.fill(CGRect(origin: .zero, size: size))
                    layer.render(in: flat)
                    if let image = flat.makeImage() { images.append(("flat-layer", image)) }
                }
                materials.forEach { $0.isHidden = false }
            }
            for (method, image) in images {
                let url = folder.appending(path: "\(name)-\(index)-\(kind)\(method == "layer" ? "" : "-\(method)").png")
                if let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
                    CGImageDestinationAddImage(destination, image, nil)
                    CGImageDestinationFinalize(destination)
                    FileHandle.standardError.write(Data("snapshot \(url.path) \(Int(size.width))x\(Int(size.height))\n".utf8))
                }
            }
        }
    }

    private static func effectViews(in view: NSView) -> [NSVisualEffectView] {
        (view as? NSVisualEffectView).map { [$0] } ?? [] + view.subviews.flatMap(effectViews)
    }

    private static func spokenWords(in session: PrompterSession, from start: Int, count: Int) -> [String] {
        Array(session.parsed.tokens[start...].filter { $0.kind == .spoken }.prefix(count).map(\.text))
    }

    private static func spokenWords(in session: PrompterSession, startingAt word: String, count: Int) -> [String] {
        guard let start = session.parsed.tokens.firstIndex(where: { $0.kind == .spoken && $0.text == word }) else { return [] }
        return spokenWords(in: session, from: start, count: count)
    }

    /// Words at a steady speaking pace, reported the way the recogniser does: a growing guess that is finalised in chunks.
    private static func speak(_ words: [String], into session: PrompterSession) async {
        session.simulate(.speaking(true), at: CACurrentMediaTime())
        var utterance: [String] = []
        for (index, word) in words.enumerated() {
            try? await Task.sleep(for: .milliseconds(380))
            utterance.append(word)
            session.simulate(.level(0.3), at: CACurrentMediaTime())
            if utterance.count == 6 || index == words.count - 1 {
                session.simulate(.transcript(finalized: utterance, volatile: [], lag: 0.4), at: CACurrentMediaTime())
                utterance = []
            } else {
                session.simulate(.transcript(finalized: [], volatile: utterance, lag: 0.4), at: CACurrentMediaTime())
            }
        }
        try? await Task.sleep(for: .milliseconds(900))
        session.simulate(.speaking(false), at: CACurrentMediaTime())
        session.simulate(.level(0), at: CACurrentMediaTime())
        try? await Task.sleep(for: .milliseconds(800))
    }
}
#endif
