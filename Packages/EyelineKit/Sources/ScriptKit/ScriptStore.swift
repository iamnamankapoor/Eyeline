import Foundation

public struct ScriptSummary: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var title: String
    public var layout: ScriptLayout
    public var wordCount: Int
    public var modified: Date
    public var url: URL
    public var isPinnedCards: Bool = false
    public var targetDuration: TimeInterval?
    /// Kept for searching across scripts without reading every file again.
    public var body: String = ""
}

/// An earlier save of a script.
public struct ScriptVersion: Sendable, Equatable, Identifiable {
    public var date: Date
    public var url: URL
    public var id: URL { url }
}

public enum ScriptStoreError: Error, LocalizedError {
    case titleTaken(String)

    public var errorDescription: String? {
        switch self {
        case .titleTaken(let title): "A script called “\(title)” already exists."
        }
    }
}

/// Scripts are Markdown files in one folder. The file name is the title.
public struct ScriptStore: Sendable {
    public let folder: URL
    /// How many earlier saves of each script are kept.
    public var versionLimit = 20
    /// Saves closer together than this keep one version between them, so a burst of typing does not push out
    /// the whole history. Zero keeps every save.
    public var versionInterval: TimeInterval = 0
    public var now: @Sendable () -> Date = { Date() }

    public init(folder: URL) {
        self.folder = folder
    }

    private var versionsFolder: URL { folder.appending(path: ".eyeline/versions", directoryHint: .isDirectory) }

    public func prepare() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    public func list() throws -> [ScriptSummary] {
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
        return try urls
            .filter { ["md", "markdown", "txt"].contains($0.pathExtension.lowercased()) }
            .map { url in
                let script = try load(url)
                let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast
                return ScriptSummary(
                    id: script.id, title: script.title, layout: script.layout, wordCount: ScriptParser.parse(script.body).spokenWordCount,
                    modified: modified, url: url, isPinnedCards: script.isPinnedCards, targetDuration: script.targetDuration, body: script.body
                )
            }
            .sorted { $0.modified > $1.modified }
    }

    public func load(_ url: URL) throws -> Script {
        let contents = try String(contentsOf: url, encoding: .utf8)
        return Script(fileContents: contents, fallbackTitle: url.deletingPathExtension().lastPathComponent)
    }

    public func url(forTitle title: String) -> URL {
        folder.appending(path: Self.fileName(for: title)).appendingPathExtension("md")
    }

    /// Writes the script, keeping the previous contents as a version. Returns the file URL.
    /// `keepingVersion` keeps one even inside the version interval, as before restoring an earlier version.
    /// A file that already holds these exact contents is not written again, so its modification date stays, and sync
    /// services and "last edited" sorting see no change.
    @discardableResult
    public func save(_ script: Script, at existing: URL?, keepingVersion: Bool = false) throws -> URL {
        try prepare()
        let destination = url(forTitle: script.title)
        if let existing, existing.standardizedFileURL.path != destination.standardizedFileURL.path {
            // The same file under another spelling of its path, or a title that changes only in case, is not taken.
            guard !FileManager.default.fileExists(atPath: destination.path) || Self.isSameFile(existing, destination) else {
                throw ScriptStoreError.titleTaken(script.title)
            }
            if Self.isSameFile(existing, destination) {
                // Only the case changed. On a case-insensitive disk a direct move does nothing, so go through a spare name.
                if existing.lastPathComponent != destination.lastPathComponent {
                    let spare = folder.appending(path: ".rename-\(UUID().uuidString)")
                    try FileManager.default.moveItem(at: existing, to: spare)
                    try FileManager.default.moveItem(at: spare, to: destination)
                }
            } else {
                try FileManager.default.moveItem(at: existing, to: destination)
            }
        } else if existing == nil, FileManager.default.fileExists(atPath: destination.path) {
            throw ScriptStoreError.titleTaken(script.title)
        }
        let contents = script.serialized()
        let previous = try? String(contentsOf: destination, encoding: .utf8)
        if previous == contents { return destination }
        if let previous {
            let latest = try history(of: script.id).first?.date
            if keepingVersion || latest.map({ now().timeIntervalSince($0) >= versionInterval }) ?? true {
                try keepVersion(previous, of: script.id)
            }
        }
        try contents.write(to: destination, atomically: true, encoding: .utf8)
        return destination
    }

    public func delete(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    public func uniqueTitle(startingWith base: String) -> String {
        var title = base
        var counter = 2
        while FileManager.default.fileExists(atPath: url(forTitle: title).path) {
            title = "\(base) \(counter)"
            counter += 1
        }
        return title
    }

    public func versions(of id: UUID) throws -> [URL] {
        let directory = versionsFolder.appending(path: id.uuidString, directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Earlier saves, newest first, dated from their file names.
    public func history(of id: UUID) throws -> [ScriptVersion] {
        try versions(of: id).compactMap { url in
            Double(url.deletingPathExtension().lastPathComponent).map { ScriptVersion(date: Date(timeIntervalSince1970: $0 / 1000), url: url) }
        }
    }

    private func keepVersion(_ contents: String, of id: UUID) throws {
        let directory = versionsFolder.appending(path: id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = String(format: "%.0f", now().timeIntervalSince1970 * 1000)
        try contents.write(to: directory.appending(path: "\(stamp).md"), atomically: true, encoding: .utf8)
        for stale in try versions(of: id).dropFirst(versionLimit) {
            try FileManager.default.removeItem(at: stale)
        }
    }

    private static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        guard let first = try? a.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
              let second = try? b.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier else { return false }
        return first.isEqual(second)
    }

    static func fileName(for title: String) -> String {
        let cleaned = title.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Untitled" : cleaned
    }
}
