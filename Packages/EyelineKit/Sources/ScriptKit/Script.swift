import Foundation

public enum ScriptLayout: String, Sendable, Codable, CaseIterable {
    /// One continuous text read from top to bottom.
    case scroll
    /// One section at a time, for calls.
    case cards
}

public struct Script: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var title: String
    public var layout: ScriptLayout
    public var targetDuration: TimeInterval?
    /// The script whose sections can be brought up from any other script during a session.
    public var isPinnedCards: Bool
    public var body: String

    public init(id: UUID = UUID(), title: String, layout: ScriptLayout = .scroll, targetDuration: TimeInterval? = nil, isPinnedCards: Bool = false, body: String = "") {
        self.id = id
        self.title = title
        self.layout = layout
        self.targetDuration = targetDuration
        self.isPinnedCards = isPinnedCards
        self.body = body
    }

    /// File contents: front matter with the fields the Markdown body cannot carry, a blank line, then the body exactly
    /// as it is, so a file Eyeline wrote reads back and saves again byte for byte.
    public func serialized() -> String {
        var lines = ["---", "id: \(id.uuidString)", "layout: \(layout.rawValue)"]
        if let targetDuration { lines.append("target: \(Int(targetDuration))") }
        if isPinnedCards { lines.append("role: pinned-cards") }
        lines.append("---")
        return lines.joined(separator: "\n") + "\n\n" + body
    }

    /// Accepts files with no front matter, so any Markdown file dropped in the folder is a script. Such a file gets an
    /// id from its name, so it keeps the same id from one read to the next until Eyeline saves one into it.
    public init(fileContents: String, fallbackTitle: String) {
        var id = UUID(stableName: fallbackTitle)
        var layout = ScriptLayout.scroll
        var target: TimeInterval?
        var pinned = false
        var body = fileContents

        if fileContents.hasPrefix("---\n"), let end = fileContents.range(of: "\n---", range: fileContents.index(fileContents.startIndex, offsetBy: 4)..<fileContents.endIndex) {
            let header = fileContents[fileContents.index(fileContents.startIndex, offsetBy: 4)..<end.lowerBound]
            var recognised = false
            for line in header.split(separator: "\n") {
                let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2 else { continue }
                switch parts[0] {
                case "id": if let parsed = UUID(uuidString: parts[1]) { id = parsed; recognised = true }
                case "layout": if let parsed = ScriptLayout(rawValue: parts[1]) { layout = parsed; recognised = true }
                case "target": if let parsed = TimeInterval(parts[1]) { target = parsed; recognised = true }
                case "role": if parts[1] == "pinned-cards" { pinned = true; recognised = true }
                default: break
                }
            }
            if recognised {
                // The end of the closing `---` line, then the blank line `serialized()` puts before the body. Nothing
                // else is taken off, so a final newline, or a further blank line, stays part of the body.
                var rest = fileContents[end.upperBound...]
                for _ in 0..<2 where rest.hasPrefix("\n") { rest = rest.dropFirst() }
                body = String(rest)
            }
        }
        self.init(id: id, title: fallbackTitle, layout: layout, targetDuration: target, isPinnedCards: pinned, body: body)
    }
}
