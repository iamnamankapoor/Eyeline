import AppKit
import ScriptKit
import UniformTypeIdentifiers

/// A script with what matched the search: its title, and up to three lines of its text.
struct SearchResult: Identifiable, Equatable {
    var summary: ScriptSummary
    var titleMatches: Bool
    var matches: [SearchMatch]
    var id: URL { summary.url }
}

/// A row in the search results: a script, and which of its matches, if any.
struct SearchHit: Hashable {
    var url: URL
    var match: Int?
}

/// A place for the editor to select and scroll to. Each request is new, even for the same place.
struct EditorReveal: Equatable {
    var location: Int
    var length: Int
    /// False only moves the keyboard focus into the text, as Return in the title does.
    var scrolls = true
    let id = UUID()
}

/// A line above the editor about something that just happened to this script.
struct EditorNote: Equatable {
    var scriptID: UUID
    var text: String
}

struct VersionBrowserRequest: Identifiable {
    var scriptID: UUID
    var selected: URL?
    let id = UUID()
}

extension AppModel {
    // MARK: Search

    func updateSearch() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            if !searchResults.isEmpty { searchResults = [] }
            return
        }
        let all = (pinnedSummary.map { [$0] } ?? []) + scriptSummaries
        let results = all.compactMap { summary -> SearchResult? in
            // The open script may have edits that are not saved yet.
            let current = summary.url == draftURL ? draft : nil
            let title = current?.title ?? summary.title
            let matches = ScriptSearch.matches(of: query, in: current?.body ?? summary.body)
            let titleMatches = ScriptSearch.titleMatches(query, title: title)
            guard titleMatches || !matches.isEmpty else { return nil }
            var summary = summary
            summary.title = title
            return SearchResult(summary: summary, titleMatches: titleMatches, matches: matches)
        }
        // Scripts named for what was typed come first; otherwise the most recently used.
        searchResults = results.filter(\.titleMatches) + results.filter { !$0.titleMatches }
    }

    func open(_ hit: SearchHit) {
        selection = hit.url
        guard let index = hit.match, let result = searchResults.first(where: { $0.id == hit.url }), result.matches.indices.contains(index) else { return }
        let match = result.matches[index]
        editorReveal = EditorReveal(location: match.location, length: match.length)
    }

    /// Scrolls the editor to a section, for the card outline.
    func reveal(section: Int) {
        guard let draft else { return }
        let parsed = ScriptParser.parse(draft.body)
        guard parsed.sections.indices.contains(section) else { return }
        editorReveal = EditorReveal(location: parsed.sections[section].sourceOffset, length: 0)
    }

    // MARK: Import

    func presentImportPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import"
        panel.message = DocumentImporter.panelMessage
        panel.prompt = "Import"
        panel.allowedContentTypes = DocumentImporter.contentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        NSApp.activate()
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { await self?.importDocuments(urls) }
        }
    }

    /// Each document becomes a new script, read in the background and saved only once it has been read whole,
    /// so a failure leaves nothing behind. The last one imported opens in the editor.
    func importDocuments(_ urls: [URL]) async {
        flushSave()
        let results = await Task.detached(priority: .userInitiated) {
            urls.map { url -> (URL, Result<ImportedDocument, DocumentImportError>) in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do throws(DocumentImportError) { return (url, .success(try DocumentImporter.importDocument(at: url))) } catch { return (url, .failure(error)) }
            }
        }.value

        var opened: (url: URL, id: UUID, note: String?)?
        var failures: [(name: String, reason: String)] = []
        for (url, result) in results {
            switch result {
            case .success(let document):
                let title = document.title.split(whereSeparator: { $0.isNewline }).joined(separator: " ").prefix(80)
                let script = Script(title: store.uniqueTitle(startingWith: String(title)), layout: document.layout, body: document.body)
                do {
                    let saved = try store.save(script, at: nil)
                    let note = document.notes.isEmpty ? nil : (["Imported from “\(url.lastPathComponent)”."] + document.notes).joined(separator: " ")
                    opened = (saved, script.id, note)
                } catch {
                    failures.append((url.lastPathComponent, error.localizedDescription))
                }
            case .failure(let error):
                failures.append((url.lastPathComponent, error.localizedDescription))
            }
        }
        loadLibrary()
        if let opened {
            searchText = ""
            selection = opened.url
            editorNote = opened.note.map { EditorNote(scriptID: opened.id, text: $0) }
        }
        if let first = failures.first {
            errorTitle = failures.count == 1 ? "Couldn’t import “\(first.name)”" : "Couldn’t import \(failures.count) files"
            errorMessage = failures.count == 1 ? first.reason : failures.map { "“\($0.name)”: \($0.reason)" }.joined(separator: "\n\n")
        }
    }

    // MARK: Export

    private static let markdownType = UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText

    func presentExportPanel() {
        guard let script = draft else { return }
        flushSave()
        let types: [UTType] = [.pdf, Self.markdownType, .plainText]
        let panel = NSSavePanel()
        panel.title = "Export"
        panel.prompt = "Export"
        panel.allowedContentTypes = types
        panel.showsContentTypes = true
        panel.currentContentType = types.first { $0.identifier == settings.exportFormat } ?? .pdf
        panel.nameFieldStringValue = script.title
        panel.canCreateDirectories = true
        NSApp.activate()
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            let type = panel.currentContentType ?? .pdf
            do {
                try Self.exported(script, as: type).write(to: url, options: .atomic)
                self.settings.exportFormat = type.identifier
            } catch {
                self.errorTitle = "Couldn’t export “\(script.title)”"
                self.errorMessage = error.localizedDescription
            }
        }
    }

    static func exported(_ script: Script, as type: UTType) -> Data {
        if type.conforms(to: .pdf) { return ScriptExport.pdf(script, pageSize: NSPrintInfo.shared.paperSize) }
        if type == markdownType { return Data(ScriptExport.markdown(script).utf8) }
        return Data(ScriptExport.plainText(script).utf8)
    }

    // MARK: Versions

    func versionHistory() -> [ScriptVersion] {
        guard let draft else { return [] }
        return (try? store.history(of: draft.id)) ?? []
    }

    func script(at version: ScriptVersion) -> Script? {
        try? store.load(version.url)
    }

    func showVersions(selecting version: URL? = nil) {
        guard let draft else { return }
        flushSave()
        versionBrowser = VersionBrowserRequest(scriptID: draft.id, selected: version ?? versionHistory().first?.url)
    }


    /// Puts an earlier version's text back. What it replaces is kept as a version, so this can be undone the same way.
    func restore(_ version: ScriptVersion) {
        guard var current = draft, let url = draftURL, let earlier = script(at: version) else { return }
        flushSave()
        current.body = earlier.body
        current.layout = earlier.layout
        current.targetDuration = earlier.targetDuration
        do {
            try store.save(current, at: url, keepingVersion: true)
            draft = current
            loadLibrary()
            editorNote = EditorNote(scriptID: current.id, text: "Restored the version from \(version.date.formatted(date: .abbreviated, time: .shortened)). The text it replaced is in Versions.")
        } catch {
            errorMessage = "Could not restore that version. \(error.localizedDescription)"
        }
    }

    // MARK: Pinned cards

    /// Titles of the pinned cards, to mark cards that are already pinned.
    var pinnedTitles: Set<String> {
        guard let pinned = pinnedSummary else { return [] }
        let body = draft?.id == pinned.id ? draft?.body ?? pinned.body : pinned.body
        let parsed = ScriptParser.parse(body)
        return Set(parsed.sections.indices.map { parsed.title(of: $0) })
    }

    /// Copies a card of the open script to the end of the pinned cards, making that script the first time.
    func pinCard(_ section: Int) {
        guard let draft, !draft.isPinnedCards else { return }
        let parsed = ScriptParser.parse(draft.body)
        guard parsed.sections.indices.contains(section) else { return }
        let text = draft.body as NSString
        let start = parsed.sections[section].sourceOffset
        let end = section + 1 < parsed.sections.count ? parsed.sections[section + 1].sourceOffset : text.length
        var card = text.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: .whitespacesAndNewlines)
        if card.hasPrefix("---") { card = card.drop { $0 == "-" }.trimmingCharacters(in: .whitespacesAndNewlines) }
        let title = parsed.title(of: section)
        // A pinned card always has a heading, so it can be found by name.
        if !card.hasPrefix("#") { card = "# \(title)\n\n" + card }

        flushSave()
        do {
            let isFirst = pinnedSummary == nil
            if let summary = pinnedSummary {
                var pinned = try store.load(summary.url)
                pinned.body = pinned.body.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + card
                try store.save(pinned, at: summary.url)
            } else {
                try store.save(Script(title: store.uniqueTitle(startingWith: "Pinned cards"), layout: .cards, isPinnedCards: true, body: card), at: nil)
            }
            loadLibrary()
            session?.update(pinned: loadPinned())
            let shortcut = ShortcutAction.quickJump.display(settings.shortcut(for: .quickJump))
            editorNote = EditorNote(scriptID: draft.id, text: isFirst
                ? "Pinned “\(title)”. Pinned cards are kept in the script “\(pinnedSummary?.title ?? "Pinned cards")”, and you can bring one up during any script with \(shortcut)."
                : "Pinned “\(title)”. Bring it up during any script with \(shortcut).")
        } catch {
            errorMessage = "Could not pin that card. \(error.localizedDescription)"
        }
    }
}
