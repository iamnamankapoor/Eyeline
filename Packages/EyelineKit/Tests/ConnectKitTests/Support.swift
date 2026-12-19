import ConnectKit
import Foundation
import ScriptKit

/// A host over a real script store in a temporary folder, with a prompter that records what it is told and moves the
/// way Eyeline's does: a section opens at its first spoken word, and back returns to where the reading line was.
@MainActor
final class FakeHost: EyelineHost {
    var store: ScriptStore
    var unavailable: String?
    var saves: [(title: String, change: ScriptChange)] = []
    var commands: [PrompterCommand] = []
    var pace = SpeakingPace(wordsPerMinute: 150, source: .measured)
    var isPlaying = false
    var fixedSpeed: PrompterSnapshot.FixedSpeed?
    private var open: (script: Script, deck: ParsedScript)?
    private var section = 0
    private var position = 0.0
    private var history: [(section: Int, position: Double)] = []

    init() {
        store = ScriptStore(folder: FileManager.default.temporaryDirectory.appending(path: "connect-tests-\(UUID().uuidString)", directoryHint: .isDirectory))
        try? store.prepare()
    }

    func checkAvailable() throws {
        if let unavailable { throw HostUnavailable(unavailable) }
    }

    func library() -> ScriptStore { store }

    func lastUsedDate(of summary: ScriptSummary) -> Date? { summary.modified }

    func save(_ script: Script, at existing: URL?, change: ScriptChange) throws -> URL {
        saves.append((script.title, change))
        return try store.save(script, at: existing, keepingVersion: true)
    }

    func openInPrompter(_ url: URL, section: Int?, wordsIntoSection: Int) throws {
        let script = try store.load(url)
        let deck = ScriptParser.parse(script.body)
        let same = open?.script.id == script.id
        open = (script, deck)
        isPlaying = false
        if !same { history = [] }
        if let section { same ? go(to: section) : show(section) } else if !same { show(0) }
        if let section, wordsIntoSection > 0 { position = Double(deck.token(atWord: wordsIntoSection, inSection: section)) }
    }

    private func show(_ index: Int) {
        guard let deck = open?.deck else { return }
        section = index
        let range = deck.sections[index]
        position = Double(range.body.isEmpty ? range.tokens.lowerBound : range.body.lowerBound)
    }

    private func go(to index: Int) {
        guard let deck = open?.deck, deck.sections.indices.contains(index) else { return }
        history.append((section, position))
        show(index)
    }

    /// Moves the reading line as if the speaker had read `words` tokens further.
    func read(_ words: Int) {
        position += Double(words)
    }

    func control(_ command: PrompterCommand) throws {
        commands.append(command)
        switch command {
        case .play: isPlaying = true
        case .pause: isPlaying = false
        case .next: go(to: section + 1)
        case .previous: go(to: section - 1)
        case .jump(let index): go(to: index)
        case .back:
            if let last = history.popLast() { (section, position) = last }
        case .hide: open = nil
        default: break
        }
    }

    var prompterState: PrompterSnapshot? {
        guard let (script, deck) = open else { return nil }
        let showsCard = script.layout == .cards
        let place = PrompterSnapshot.place(in: deck, ownTokens: deck.tokens.count, section: section, position: position, ownPosition: position, showsCard: showsCard)
        let inLibrary = (try? store.list())?.contains { $0.id == script.id } ?? false
        return PrompterSnapshot(
            scriptID: script.id, title: script.title, layout: script.layout, isPlaying: isPlaying, status: isPlaying ? "Following you" : "Paused", mode: "Follow my words",
            sections: deck.sections.indices.map { .init(title: deck.title(of: $0), heading: deck.sections[$0].title.flatMap { $0.isEmpty ? nil : $0 }, isPinned: false) }, currentSection: section, place: place,
            elapsed: 0, target: script.targetDuration, lead: nil, wordsPerMinute: 150, fixedSpeed: fixedSpeed, canGoBack: !history.isEmpty, isInLibrary: inLibrary)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: store.folder)
    }
}

/// Talks to an `MCPServer` the way a client would, one JSON message at a time.
@MainActor
struct Client {
    let server: MCPServer
    var modern = true
    private static var nextID = 1

    /// A request in the chosen era. Modern requests carry `_meta` and, over HTTP, the matching headers.
    func request(_ method: String, _ params: [String: JSONValue] = [:], http: Bool = true) -> (response: JSONValue, status: Int) {
        var params = params
        if modern {
            params["_meta"] = [
                "io.modelcontextprotocol/protocolVersion": "2026-07-28",
                "io.modelcontextprotocol/clientCapabilities": [:],
                "io.modelcontextprotocol/clientInfo": ["name": "tests", "version": "1"],
            ]
        }
        Client.nextID += 1
        let body = JSONValue.object(["jsonrpc": "2.0", "id": .integer(Client.nextID), "method": .string(method), "params": .object(params)]).encoded()
        let headers = http ? HTTPHeaders(MCPServer.headers(forBody: body)) : nil
        return send(body, headers: headers)
    }

    func send(_ body: Data, headers: HTTPHeaders?) -> (response: JSONValue, status: Int) {
        switch server.handle(body, headers: headers) {
        case .reply(let message, let status): return (message, status)
        case .accepted: return (.null, 202)
        }
    }

    /// Calls a tool and returns its result object.
    func call(_ tool: String, _ arguments: [String: JSONValue] = [:]) -> JSONValue {
        request("tools/call", ["name": .string(tool), "arguments": .object(arguments)]).response["result"] ?? .null
    }
}

extension JSONValue {
    var text: String { self["content"]?.array?.first?["text"]?.string ?? "" }
    var isError: Bool { self["isError"]?.bool ?? false }
    var structured: JSONValue { self["structuredContent"] ?? .null }
}
