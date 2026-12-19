import AppKit
import ScriptKit

/// Where scripts live: Eyeline's own folder in its container, or a folder the user chose, kept with a
/// security-scoped bookmark so the sandbox lets Eyeline back in after a relaunch.
enum ScriptsFolder {
    static var defaultFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appending(path: "Eyeline", directoryHint: .isDirectory)
    }

    /// The chosen folder, while Eyeline holds access to it.
    @MainActor private static var accessed: URL?

    /// The folder to use at launch. When the chosen one cannot be reached, Eyeline's own folder, and why. The choice
    /// itself is kept, so the folder comes back once it can be reached again; nothing in either folder is touched.
    @MainActor static func resolve(_ settings: AppSettings) -> (url: URL, problem: String?) {
        guard let bookmark = settings.scriptsFolderBookmark else { return (defaultFolder, nil) }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return (defaultFolder, "Eyeline could not find the scripts folder you chose, so it is using its own folder for now. If the folder is on a disk that is not connected, connect it and try again.")
        }
        var isFolder: ObjCBool = false
        guard url.startAccessingSecurityScopedResource(), FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else {
            url.stopAccessingSecurityScopedResource()
            return (defaultFolder, "The scripts folder “\(url.lastPathComponent)” is missing, so Eyeline is using its own folder for now. If it is on a disk that is not connected, connect it and try again.")
        }
        if stale, let fresh = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            settings.scriptsFolderBookmark = fresh
        }
        accessed = url
        return (url, nil)
    }

    /// Records `url` as the chosen folder and holds access to it, letting go of the one before.
    @MainActor static func remember(_ url: URL?, in settings: AppSettings) throws {
        if let url {
            _ = url.startAccessingSecurityScopedResource()
            settings.scriptsFolderBookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        } else {
            settings.scriptsFolderBookmark = nil
        }
        if let accessed, accessed != url { accessed.stopAccessingSecurityScopedResource() }
        accessed = url
    }

    /// What moving scripts did, for the note afterwards.
    struct MoveReport {
        var moved = 0
        var renamed: [(from: String, to: String)] = []
        var failed: [(name: String, reason: String)] = []
    }

    /// Moves each script, and its versions, from one folder to another. A title already used in the destination gets
    /// a number. Each file is moved whole or not at all; a failure leaves that script where it was.
    static func moveScripts(from source: ScriptStore, to destination: ScriptStore) -> MoveReport {
        var report = MoveReport()
        let manager = FileManager.default
        guard let summaries = try? source.list() else { return report }
        try? destination.prepare()
        for summary in summaries {
            let title = destination.uniqueTitle(startingWith: summary.title)
            let target = destination.url(forTitle: title)
            do {
                try manager.moveItem(at: summary.url, to: target)
                report.moved += 1
                if title != summary.title { report.renamed.append((summary.title, title)) }
            } catch {
                report.failed.append((summary.title, error.localizedDescription))
                continue
            }
            let versions = source.folder.appending(path: ".eyeline/versions/\(summary.id.uuidString)", directoryHint: .isDirectory)
            let targetVersions = destination.folder.appending(path: ".eyeline/versions/\(summary.id.uuidString)", directoryHint: .isDirectory)
            guard manager.fileExists(atPath: versions.path) else { continue }
            try? manager.createDirectory(at: targetVersions, withIntermediateDirectories: true)
            for version in (try? manager.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil)) ?? [] {
                try? manager.moveItem(at: version, to: targetVersions.appending(path: version.lastPathComponent))
            }
            try? manager.removeItem(at: versions)
        }
        return report
    }
}

extension AppModel {
    var usesChosenFolder: Bool { settings.scriptsFolderBookmark != nil && folderProblem == nil }

    /// Asks for a folder, then whether to move the scripts there or only switch to it.
    func chooseScriptsFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Scripts Folder"
        panel.message = "Eyeline keeps each script as a text file in this folder."
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = scriptsFolder.deletingLastPathComponent()
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        switchFolder(to: url)
    }

    /// Goes back to Eyeline's own folder, offering to bring the scripts along.
    func useDefaultFolder() {
        switchFolder(to: nil)
    }

    /// Tries the chosen folder again, such as after connecting the disk it is on.
    func retryChosenFolder() {
        let resolved = ScriptsFolder.resolve(settings)
        folderProblem = resolved.problem
        if resolved.problem == nil { useFolder(resolved.url) }
    }

    /// Switches to `folder`, or to Eyeline's own folder when nil. When the current folder has scripts, asks whether
    /// to move them along or leave them where they are.
    private func switchFolder(to folder: URL?) {
        let destination = folder ?? ScriptsFolder.defaultFolder
        guard destination.standardizedFileURL.path != scriptsFolder.standardizedFileURL.path else {
            if folder == nil { try? ScriptsFolder.remember(nil, in: settings); folderProblem = nil }
            return
        }
        flushSave()
        let count = ((try? store.list()) ?? []).count
        var move = false
        if count > 0 {
            let alert = NSAlert()
            alert.messageText = "Move your \(count == 1 ? "script" : "\(count) scripts") to “\(destination.lastPathComponent)”?"
            alert.informativeText = "Moving takes them, and their earlier versions, out of “\(scriptsFolder.lastPathComponent)”. If you only switch, they stay where they are, and you can switch back at any time."
            alert.addButton(withTitle: "Move Scripts")
            alert.addButton(withTitle: "Just Switch")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn: move = true
            case .alertSecondButtonReturn: move = false
            default: return
            }
        }
        do {
            try ScriptsFolder.remember(folder, in: settings)
        } catch {
            errorTitle = "Couldn’t use “\(destination.lastPathComponent)”"
            errorMessage = error.localizedDescription
            return
        }
        let source = store
        useFolder(destination)
        folderProblem = nil
        guard move else { return }
        let report = ScriptsFolder.moveScripts(from: source, to: store)
        loadLibrary()
        if !report.failed.isEmpty {
            errorTitle = report.moved == 0 ? "Couldn’t move your scripts" : "Moved \(report.moved) of \(count) scripts"
            errorMessage = (report.failed.map { "“\($0.name)”: \($0.reason)" } + ["The scripts that did not move are still in “\(source.folder.lastPathComponent)”."]).joined(separator: "\n\n")
        } else if !report.renamed.isEmpty {
            errorTitle = "Moved \(report.moved) scripts"
            errorMessage = "Some titles were already used in “\(destination.lastPathComponent)”, so these were renamed: " + report.renamed.map { "“\($0.from)” is now “\($0.to)”" }.joined(separator: ", ") + "."
        }
    }
}
