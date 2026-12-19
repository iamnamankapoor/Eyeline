import AppKit
import Carbon.HIToolbox
import ConnectKit
import Observation
import ScriptKit
import UniformTypeIdentifiers

/// The library, the script being edited, and the running prompter.
@Observable
final class AppModel {
    private(set) var summaries: [ScriptSummary] = []
    /// The script chosen in the list. Choosing one saves the open script and opens the chosen one.
    var selection: URL? { didSet { if selection != oldValue, selection != draftURL { openSelection() } } }
    /// The script in the editor. Edits are saved shortly after typing stops.
    var draft: Script? { didSet { if draft != oldValue { scheduleSave() } } }
    var errorMessage: String? { didSet { if errorMessage == nil { errorTitle = nil } } }
    /// A heading for `errorMessage` when there is something more specific to say than that something went wrong.
    var errorTitle: String?
    var settingsTab: SettingsTab = .general
    let settings: AppSettings
    let introduction: Introduction
    /// Opens the Settings window. SwiftUI only hands this action to views, so a view sets it.
    @ObservationIgnored var presentSettings: (() -> Void)?
    /// Opens or brings forward the library window. Set by a view, for the same reason.
    @ObservationIgnored var showLibrary: (() -> Void)?
    /// Shortcuts that could not be registered, with the reason. Shown next to the shortcut in Settings.
    private(set) var shortcutProblems: [ShortcutAction: String] = [:]
    /// Text in the library's search field. Non-empty, the sidebar lists matches across every script.
    var searchText = "" { didSet { if searchText != oldValue { updateSearch() } } }
    var searchResults: [SearchResult] = []
    /// A place for the editor to select and scroll to, set by search results and the card outline.
    var editorReveal: EditorReveal?
    /// The caret in the editor, in UTF-16 units. The preview and the outline follow it.
    var editorCaret = 0
    /// What happened to the script just imported or pinned to, shown above the editor until dismissed.
    var editorNote: EditorNote?
    /// The versions sheet, open on a script, with one version chosen.
    var versionBrowser: VersionBrowserRequest?
    /// Shown while files are dragged over the library.
    var isDropTargeted = false
    /// Bumped by Search All Scripts, to put the keyboard in the library's search field.
    var searchFocusRequest = 0
    /// The open script's latest versions, for the Revert To menu. Refreshed when it is opened or saved.
    private(set) var recentVersions: [ScriptVersion] = []

    /// Scripts an AI tool added or changed that the user has not opened since, marked in the list.
    private(set) var toolChanges: [UUID: ScriptChange] = [:]
    /// Why the chosen scripts folder is not in use, such as a disk that is not connected. Nil when all is well.
    var folderProblem: String?

    private(set) var session: PrompterSession?
    private var prompter: PrompterController?
    private(set) var draftURL: URL?
    private var saveTask: Task<Void, Never>?
    /// The open script's file as Eyeline last read or wrote it, to tell another app's change from Eyeline's own.
    private var draftOnDisk: String?
    private(set) var store: ScriptStore
    @ObservationIgnored private var watcher: FolderWatcher?
    /// The MCP server for AI tools and the phone remote. Started by `connect()`, so tests and checks run without them.
    @ObservationIgnored private(set) var mcp: MCPService?
    @ObservationIgnored private(set) var remote: RemoteService?

    init(settings: AppSettings = AppSettings(), scriptsFolder: URL? = nil) {
        self.settings = settings
        introduction = Introduction(settings: settings, forceShow: LaunchOptions.current.showsIntroduction)
        if let scriptsFolder {
            store = Self.store(in: scriptsFolder)
        } else {
            let resolved = ScriptsFolder.resolve(settings)
            store = Self.store(in: resolved.url)
            folderProblem = resolved.problem
        }
        loadLibrary(seedIfEmpty: true)
        registerShortcuts()
    }

    static let scratchSuite = "app.eyeline.Eyeline.first-run"

    /// The model for this launch. `--first-run` swaps in throwaway preferences and an empty scripts folder.
    static func launch() -> AppModel {
        let options = LaunchOptions.current
        guard options.firstRun || options.scratch else { return AppModel() }
        UserDefaults().removePersistentDomain(forName: scratchSuite)
        let folder = FileManager.default.temporaryDirectory.appending(path: "first-run-\(UUID().uuidString)", directoryHint: .isDirectory)
        let settings = AppSettings(defaults: UserDefaults(suiteName: scratchSuite)!)
        if options.scratch { settings.introductionFinished = true }
        return AppModel(settings: settings, scriptsFolder: folder)
    }

    private static func store(in folder: URL) -> ScriptStore {
        var store = ScriptStore(folder: folder)
        // One version per stretch of editing rather than one per pause in typing.
        store.versionInterval = 5 * 60
        return store
    }

    /// Starts what reaches Eyeline from outside: the folder watcher, and the AI tool and phone connections if they are on.
    func connect() {
        watchFolder()
        mcp = MCPService(settings: settings, host: self)
        remote = RemoteService(model: self)
    }

    /// Uses another scripts folder from now on. The open script is saved first; nothing is moved.
    func useFolder(_ folder: URL) {
        flushSave()
        store = Self.store(in: folder)
        draft = nil
        draftURL = nil
        draftOnDisk = nil
        selection = nil
        toolChanges = [:]
        loadLibrary(seedIfEmpty: false)
        if watcher != nil { watchFolder() }
    }

    private func watchFolder() {
        watcher = FolderWatcher(folder: store.folder) { [weak self] in self?.folderChanged() }
    }

    var scriptsFolder: URL { store.folder }
    var isPrompterVisible: Bool { prompter?.isVisible ?? false }
    var visiblePrompter: PrompterController? { isPrompterVisible ? prompter : nil }

    // MARK: Library

    /// The script whose cards can be brought up from any other script. The first by title if there are several.
    var pinnedSummary: ScriptSummary? {
        summaries.filter(\.isPinnedCards).min { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Every other script, the most recently used first.
    var scriptSummaries: [ScriptSummary] {
        summaries.filter { $0.url != pinnedSummary?.url }.sorted {
            let (a, b) = (lastUsed($0), lastUsed($1))
            return a == b ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : a > b
        }
    }

    /// The later of when the script last ran in the prompter and when it was last changed.
    func lastUsed(_ summary: ScriptSummary) -> Date {
        max(settings.lastUsed[summary.id] ?? .distantPast, summary.modified)
    }

    func loadLibrary(seedIfEmpty: Bool = false) {
        do {
            try store.prepare()
            summaries = try store.list()
            if summaries.isEmpty && seedIfEmpty {
                try store.save(SampleScript.script, at: nil)
                summaries = try store.list()
            }
            if selection == nil || !summaries.contains(where: { $0.url == selection }) {
                selection = scriptSummaries.first?.url ?? summaries.first?.url
            }
        } catch {
            errorMessage = "Could not read your scripts folder. \(error.localizedDescription)"
        }
    }

    private func openSelection() {
        flushSave()
        guard let selection else {
            draft = nil
            draftURL = nil
            return
        }
        do {
            let script = try store.load(selection)
            draftURL = selection
            draftOnDisk = try? String(contentsOf: selection, encoding: .utf8)
            draft = script
            saveTask?.cancel()
            saveTask = nil
            editorCaret = 0
            if editorNote?.scriptID != script.id { editorNote = nil }
            if let change = toolChanges.removeValue(forKey: script.id) {
                editorNote = EditorNote(scriptID: script.id, text: change == .created
                    ? "Added by an AI tool."
                    : "Changed by an AI tool. The text before the change is in Versions.")
            }
            refreshRecentVersions()
        } catch {
            errorMessage = "Could not open that script. \(error.localizedDescription)"
        }
    }

    func refreshRecentVersions() {
        let latest = Array(versionHistory().prefix(5))
        if latest != recentVersions { recentVersions = latest }
    }

    func newScript() {
        flushSave()
        do {
            let script = Script(title: store.uniqueTitle(startingWith: "Untitled script"))
            let url = try store.save(script, at: nil)
            summaries = try store.list()
            selection = url
        } catch {
            errorMessage = "Could not create a script. \(error.localizedDescription)"
        }
    }

    func delete(_ url: URL) {
        do {
            if url == draftURL {
                saveTask?.cancel()
                draft = nil
                draftURL = nil
            }
            try store.delete(url)
            loadLibrary()
        } catch {
            errorMessage = "Could not move that script to the Trash. \(error.localizedDescription)"
        }
    }

    private func scheduleSave() {
        guard draft != nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flushSave()
        }
        if let draft, let session {
            if session.script.id == draft.id {
                session.update(script: draft)
            } else if draft.isPinnedCards {
                session.update(pinned: draft)
            }
        }
        updateSearch()
    }

    /// Saves the open script now, if it differs from its file. `keepingVersion` keeps what the file held as a version
    /// even if one was kept moments ago. A script nobody changed is never written: rewriting it would move its
    /// modification date, which sync services and "last edited" sorting take for an edit.
    func flushSave(keepingVersion: Bool = false) {
        saveTask?.cancel()
        saveTask = nil
        guard var script = draft, let url = draftURL else { return }
        if let disk = draftOnDisk, Script(fileContents: disk, fallbackTitle: url.deletingPathExtension().lastPathComponent) == script { return }
        if script.title.trimmingCharacters(in: .whitespaces).isEmpty { script.title = url.deletingPathExtension().lastPathComponent }
        do {
            let saved = try store.save(script, at: url, keepingVersion: keepingVersion)
            draftURL = saved
            draftOnDisk = script.serialized()
            summaries = try store.list()
            refreshRecentVersions()
            // A new title renames the file. Follow the rename only if this script is the one selected;
            // saving the previous script while another is being opened must not pull the selection back.
            if selection == url, saved != url {
                selection = saved
            }
        } catch ScriptStoreError.titleTaken {
            // Keep the old file name until the title is unique; the text itself is still saved.
            script.title = url.deletingPathExtension().lastPathComponent
            _ = try? store.save(script, at: url)
        } catch {
            errorMessage = "Could not save. \(error.localizedDescription)"
        }
    }

    // MARK: Changes from outside

    /// Writes a script that an AI tool made or changed, keeping what it replaces as a version, and shows the change:
    /// the open script takes the new text with a note above it; any other script is marked in the list.
    func saveFromTool(_ script: Script, at existing: URL?, change: ScriptChange) throws -> URL {
        // The user's own edits are saved first, so they end up in Versions rather than lost.
        flushSave()
        let url = try store.save(script, at: existing, keepingVersion: true)
        if existing != nil, draft?.id == script.id {
            draftURL = url
            draftOnDisk = script.serialized()
            draft = script
            saveTask?.cancel()
            saveTask = nil
            editorNote = EditorNote(scriptID: script.id, text: "Changed by an AI tool just now. The text before the change is in Versions.")
            refreshRecentVersions()
        } else if draft == nil {
            draftURL = nil
            selection = url
            editorNote = EditorNote(scriptID: script.id, text: change == .created ? "Added by an AI tool just now." : "Changed by an AI tool just now.")
        } else {
            toolChanges[script.id] = change
        }
        loadLibrary()
        if let session, session.script.id == script.id { session.update(script: script) }
        if script.isPinnedCards { session?.update(pinned: loadPinned()) }
        return url
    }

    /// Something in the scripts folder changed: another app saved a script, or files were added, renamed or removed.
    /// Eyeline's own saves arrive here too, and change nothing.
    func folderChanged() {
        if let url = draftURL, !FileManager.default.fileExists(atPath: url.path), let id = draft?.id {
            // The open script's file was renamed or removed in another app. Follow a rename; after a removal, keep
            // unsaved typing (saving it puts the file back), otherwise let the script go.
            if let renamed = try? store.list().first(where: { $0.id == id }) {
                draftURL = renamed.url
                draftOnDisk = try? String(contentsOf: renamed.url, encoding: .utf8)
                draft?.title = renamed.title
                saveTask?.cancel()
                saveTask = nil
                selection = renamed.url
            } else if saveTask == nil {
                draft = nil
                draftURL = nil
                draftOnDisk = nil
                selection = nil
            }
        }
        if let url = draftURL, FileManager.default.fileExists(atPath: url.path), let disk = try? String(contentsOf: url, encoding: .utf8), disk != draftOnDisk {
            let theirs = Script(fileContents: disk, fallbackTitle: url.deletingPathExtension().lastPathComponent)
            if saveTask != nil {
                // The user is typing in this script. Keep their text; what the other app saved becomes a version.
                flushSave(keepingVersion: true)
                if let id = draft?.id {
                    editorNote = EditorNote(scriptID: id, text: "Another app changed this script while you were editing it. Your text is kept, and the other app's version is in Versions.")
                }
            } else if theirs != draft {
                draftOnDisk = disk
                draft = theirs
                saveTask?.cancel()
                saveTask = nil
                refreshRecentVersions()
            } else {
                draftOnDisk = disk
            }
        }
        let before = summaries
        loadLibrary()
        if summaries != before, let pinned = loadPinned(), session?.pinned?.body != pinned.body { session?.update(pinned: pinned) }
    }

    // MARK: Prompter

    func startPrompter() {
        guard let draft else { return }
        flushSave()
        settings.lastUsed[draft.id] = Date()
        if let session {
            // A different script starts a new session; keep the pace measured in this one.
            if session.script.id != draft.id, let pace = session.measuredPace { settings.recordPace(pace) }
            session.update(pinned: loadPinned())
            session.update(script: draft)
        } else {
            let session = PrompterSession(script: draft, pinned: loadPinned(), settings: settings)
            session.onMilestone = { [weak self] in self?.introduction.record($0) }
            let controller = PrompterController(session: session)
            controller.onClose = { [weak self] in self?.stopPrompter() }
            controller.onOpenVoiceSettings = { [weak self] in self?.openSettings(.voice) }
            controller.onOpenSettings = { [weak self] in self?.openSettings(.appearance) }
            self.session = session
            prompter = controller
        }
        prompter?.show()
    }

    /// The pinned cards as saved, or as they are in the editor when that is where they are open.
    func loadPinned() -> Script? {
        guard let pinned = pinnedSummary else { return nil }
        if let draft, draft.id == pinned.id { return draft }
        return try? store.load(pinned.url)
    }

    func stopPrompter() {
        if let pace = session?.measuredPace { settings.recordPace(pace) }
        session?.isPlaying = false
        prompter?.hide()
        prompter = nil
        session = nil
    }

    func togglePrompter() {
        isPrompterVisible ? stopPrompter() : startPrompter()
    }

    /// The introduction's first step: show the prompter if needed and start it moving.
    func startReading() {
        if !isPrompterVisible { startPrompter() }
        session?.isPlaying = true
    }

    func openSettings(_ tab: SettingsTab) {
        settingsTab = tab
        presentSettings?()
        NSApp.activate()
    }

    // MARK: Shortcuts

    func perform(_ action: ShortcutAction, section: Int = 0) {
        switch action {
        case .togglePrompter: togglePrompter()
        case .playPause: session?.togglePlaying()
        case .faster: session?.changeSpeed(by: 10)
        case .slower: session?.changeSpeed(by: -10)
        case .nextSection: session?.nextSection()
        case .previousSection: session?.previousSection()
        case .goBack: session?.goBack()
        case .jumpToSection: session?.jump(toSection: section)
        case .quickJump: showQuickJump()
        }
    }

    /// Opens the field that finds a card. Shows the prompter first if it is not up.
    func showQuickJump(query: String = "") {
        if !isPrompterVisible { startPrompter() }
        prompter?.showQuickJump(query: query)
    }

    /// Registers every global shortcut from the settings, replacing what was registered before.
    func registerShortcuts() {
        let center = HotKeyCenter.shared
        center.unregisterAll()
        var problems: [ShortcutAction: String] = [:]
        for action in ShortcutAction.allCases {
            for (index, combo) in action.combos(for: settings.shortcut(for: action)).enumerated() {
                let status = center.register(combo) { [weak self] in self?.perform(action, section: index) }
                if status != noErr, problems[action] == nil {
                    problems[action] = status == OSStatus(eventHotKeyExistsErr)
                        ? "Another app is using this shortcut. Choose a different one."
                        : "macOS did not accept this shortcut (error \(status)). Choose a different one."
                }
            }
        }
        shortcutProblems = problems
    }

    #if DEBUG
    /// For screenshots of the message shown when macOS refuses a shortcut.
    func simulateShortcutTaken(_ action: ShortcutAction) {
        shortcutProblems[action] = "Another app is using this shortcut. Choose a different one."
    }
    #endif

    /// While a new shortcut is being typed in Settings, the old ones must not fire.
    func suspendShortcuts() {
        HotKeyCenter.shared.unregisterAll()
    }

    func setShortcut(_ combo: KeyCombo, for action: ShortcutAction) {
        settings.shortcuts[action] = combo
        registerShortcuts()
    }

    func restoreDefaultShortcuts() {
        settings.shortcuts = Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.map { ($0, $0.defaultCombo) })
        registerShortcuts()
    }
}
