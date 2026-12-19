import ConnectKit
import Foundation
import ScriptKit

/// The library and the prompter, as AI tools and the phone remote reach them.
extension AppModel: EyelineHost {
    func checkAvailable() throws {}

    func library() -> ScriptStore {
        // What another app saved is taken in now rather than when the folder watcher gets to it, so the editor's
        // copy is never written over it and the tool reads the file as it is.
        folderChanged()
        flushSave()
        return store
    }

    func lastUsedDate(of summary: ScriptSummary) -> Date? {
        lastUsed(summary)
    }

    var pace: SpeakingPace {
        if settings.defaultMode == .fixed { return SpeakingPace(wordsPerMinute: settings.wordsPerMinute, source: .fixedSpeed) }
        if let measured = settings.measuredWordsPerMinute { return SpeakingPace(wordsPerMinute: measured, source: .measured) }
        return SpeakingPace(wordsPerMinute: settings.speakingRate, source: .standard)
    }

    func save(_ script: Script, at existing: URL?, change: ScriptChange) throws -> URL {
        try saveFromTool(script, at: existing, change: change)
    }

    /// Opens the script in the editor and the prompter, paused: playing a voice mode would turn on the microphone.
    /// Another script than the one showing starts afresh, at `section` if given and `wordsIntoSection` into it; in the
    /// same script that is a jump.
    func openInPrompter(_ url: URL, section: Int?, wordsIntoSection: Int) throws {
        selection = url
        guard draftURL == url else { throw ToolFailure("That script could not be opened.") }
        let sameScript = isPrompterVisible && session?.script.id == draft?.id
        startPrompter()
        session?.isPlaying = false
        guard let section else { return }
        if sameScript { session?.jump(toSection: section, words: wordsIntoSection) } else { session?.open(atSection: section, words: wordsIntoSection) }
    }

    func control(_ command: PrompterCommand) throws {
        if case .show = command {
            guard draft != nil else { throw ToolFailure("There is no script open to show.") }
            if !isPrompterVisible { startPrompter() }
            return
        }
        guard let session else { throw ToolFailure("The prompter is not open.") }
        switch command {
        case .play: if !session.isPlaying { session.togglePlaying() }
        case .pause: session.isPlaying = false
        case .togglePlaying: session.togglePlaying()
        case .next: perform(.nextSection)
        case .previous: perform(.previousSection)
        case .back: perform(.goBack)
        case .jump(let section):
            guard session.parsed.sections.indices.contains(section) else { throw ToolFailure("There is no section \(section + 1).") }
            session.jump(toSection: section)
        case .faster: perform(.faster)
        case .slower: perform(.slower)
        case .hide: stopPrompter()
        case .show: break
        }
    }

    var prompterState: PrompterSnapshot? {
        guard let session, isPrompterVisible else { return nil }
        let place = PrompterSnapshot.place(
            in: session.parsed, ownTokens: session.ownTokenCount, section: session.currentSection, position: session.position,
            ownPosition: session.isShowingPinned ? session.ownPosition : session.position, showsCard: session.showsCards)
        return PrompterSnapshot(
            scriptID: session.script.id,
            title: session.script.title,
            layout: session.script.layout,
            isPlaying: session.isPlaying,
            status: session.status.label,
            mode: session.mode.label,
            sections: session.cards.map { PrompterSnapshot.Section(title: $0.title, heading: session.parsed.sections[$0.section].title.flatMap { $0.isEmpty ? nil : $0 }, isPinned: $0.isPinned) },
            currentSection: session.currentSection,
            place: place,
            elapsed: session.elapsed,
            target: session.targetDuration,
            lead: session.lead,
            wordsPerMinute: Int(session.wordsPerMinute),
            fixedSpeed: fixedSpeed(of: session),
            canGoBack: session.canGoBack,
            isInLibrary: summaries.contains { $0.id == session.script.id }
        )
    }

    /// Why the prompter moves at the fixed speed now: chosen, or a voice mode whose voice is unavailable.
    private func fixedSpeed(of session: PrompterSession) -> PrompterSnapshot.FixedSpeed? {
        if session.mode == .fixed { return .chosen }
        guard session.mode.usesMicrophone, let problem = session.voiceProblem else { return nil }
        return .voiceUnavailable(problem.shortMessage)
    }
}
