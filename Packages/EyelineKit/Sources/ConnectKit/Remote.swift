import Foundation
import ScriptKit

/// Which phone may drive the prompter. A one-time code in the QR code pairs the first device that opens it; that
/// device gets a session token in a cookie, and the code stops working. Disconnecting forgets the device and makes
/// a new code.
public struct RemotePairing: Sendable, Equatable {
    /// The code in the QR code, or nil once a device has used it.
    public private(set) var pairingCode: String?
    /// The paired device's token, kept across launches so the phone reconnects by itself.
    public private(set) var sessionToken: String?

    public init(sessionToken: String?) {
        self.sessionToken = sessionToken
        // 128 bits is beyond guessing, and keeps the QR code small enough to scan from across a desk.
        pairingCode = sessionToken == nil ? Secret.token(bytes: 16) : nil
    }

    public var isPaired: Bool { sessionToken != nil }

    /// A device opened the QR code's address. Returns the session token for its cookie, or nil when the code is wrong
    /// or already used.
    public mutating func pair(code: String) -> String? {
        guard let pairingCode, Secret.matches(code, pairingCode) else { return nil }
        self.pairingCode = nil
        let token = Secret.token()
        sessionToken = token
        return token
    }

    public func admits(sessionToken candidate: String?) -> Bool {
        guard let sessionToken else { return false }
        return Secret.matches(candidate, sessionToken)
    }

    public mutating func disconnect() {
        sessionToken = nil
        pairingCode = Secret.token(bytes: 16)
    }
}

/// The phone remote's HTTP surface: the pairing address, the page, and the WebSocket. Nothing else is served.
public struct RemoteRouter: Sendable {
    public enum Decision: Equatable, Sendable {
        case respond(HTTPResponse)
        /// Accept the WebSocket with this 101 response, then exchange messages.
        case upgrade(HTTPResponse)
        /// Pairing used up the code: save the new session token, then send the response.
        case paired(sessionToken: String, HTTPResponse)
    }

    public static let cookieName = "eyeline_remote"
    public let port: UInt16
    public let page: Data

    public init(port: UInt16, page: Data) {
        self.port = port
        self.page = page
    }

    public func route(_ request: HTTPRequest, pairing: RemotePairing) -> Decision {
        guard let host = request.headers["Host"], Self.isAllowedHost(host, port: port) else {
            return .respond(Self.message("This address does not belong to Eyeline.", status: 403))
        }
        guard request.method == "GET" else { return .respond(.text("Only GET is served here.", status: 405, headers: [("Allow", "GET")])) }
        let cookie = Self.cookie(in: request.headers)
        switch request.path {
        case let path where path.hasPrefix("/pair/"):
            var pairing = pairing
            guard let token = pairing.pair(code: String(path.dropFirst("/pair/".count))) else {
                if pairing.admits(sessionToken: cookie) { return .respond(Self.redirectHome()) }
                return .respond(Self.message("This code has already been used, or it is out of date. On your Mac, open Eyeline's Settings, Connect, and scan the code shown there.", status: 403))
            }
            var response = Self.redirectHome()
            response.headers.add("Set-Cookie", "\(Self.cookieName)=\(token); Path=/; Max-Age=31536000; HttpOnly; SameSite=Strict")
            return .paired(sessionToken: token, response)
        case "/":
            guard pairing.admits(sessionToken: cookie) else {
                return .respond(Self.message("This phone is not connected. On your Mac, open Eyeline's Settings, Connect, and scan the code with this phone's camera.", status: 403))
            }
            return .respond(HTTPResponse(status: 200, headers: HTTPHeaders([
                ("Content-Type", "text/html; charset=utf-8"),
                // Some browsers do not count ws: as 'self', so the socket's own address is named.
                ("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self' ws://\(host.lowercased()); img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"),
                ("Referrer-Policy", "no-referrer"),
                ("X-Content-Type-Options", "nosniff"),
            ]), body: page))
        case "/socket":
            // A page on another site must not be able to open this socket with the phone's cookie.
            guard let origin = request.headers["Origin"], origin.lowercased() == "http://\(host.lowercased())" else {
                return .respond(.text("Cross-site connections are not allowed.", status: 403))
            }
            guard pairing.admits(sessionToken: cookie) else { return .respond(.text("This phone is not connected.", status: 403)) }
            guard let accept = WebSocket.handshake(for: request) else { return .respond(.text("Expected a WebSocket.", status: 426, headers: [("Upgrade", "websocket")])) }
            return .upgrade(accept)
        default:
            return .respond(.text("Not found.", status: 404))
        }
    }

    /// An IPv4 address or a `.local` name, with this port. Other names are refused, which defeats DNS rebinding.
    static func isAllowedHost(_ host: String, port: UInt16) -> Bool {
        let lowered = host.lowercased()
        guard lowered.hasSuffix(":\(port)") else { return false }
        let name = lowered.dropLast(":\(port)".count)
        if name == "localhost" || name.hasSuffix(".local") { return !name.isEmpty }
        let octets = name.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.allSatisfy { UInt8($0) != nil }
    }

    static func cookie(in headers: HTTPHeaders) -> String? {
        for header in headers.values("Cookie") {
            for pair in header.split(separator: ";") {
                let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, parts[0] == cookieName { return parts[1] }
            }
        }
        return nil
    }

    private static func redirectHome() -> HTTPResponse {
        HTTPResponse(status: 303, headers: HTTPHeaders([("Location", "/")]))
    }

    /// A small dark page that explains, for a phone that cannot be let in.
    static func message(_ text: String, status: Int) -> HTTPResponse {
        let html = """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="dark"><title>Eyeline</title>\
        <style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#000;color:#f6f2ea;font:17px/1.45 -apple-system,system-ui,sans-serif}main{max-width:22rem;padding:2rem}h1{font-size:1.1rem;margin:0 0 .6rem}p{margin:0;color:rgba(246,242,234,.72)}</style></head>\
        <body><main><h1>Eyeline</h1><p>\(text)</p></main></body></html>
        """
        return HTTPResponse(status: status, headers: HTTPHeaders([("Content-Type", "text/html; charset=utf-8")]), body: Data(html.utf8))
    }
}

/// Messages between the phone and Eyeline, as JSON text over the WebSocket.
public enum RemoteMessage {
    /// A command from the phone, or nil for anything not understood.
    public static func command(from text: String) -> PrompterCommand? {
        guard let message = try? JSONValue(parsing: Data(text.utf8)), let name = message["command"]?.string else { return nil }
        switch name {
        case "play": return .play
        case "pause": return .pause
        case "toggle": return .togglePlaying
        case "next": return .next
        case "previous": return .previous
        case "back": return .back
        case "faster": return .faster
        case "slower": return .slower
        case "show": return .show
        case "hide": return .hide
        case "jump": return message["section"]?.int.flatMap { $0 >= 0 ? .jump($0) : nil }
        default: return nil
        }
    }

    /// What the phone shows. `scriptTitle` names the script that Show would open when the prompter is closed.
    public static func state(_ snapshot: PrompterSnapshot?, scriptTitle: String?) -> JSONValue {
        guard let state = snapshot else {
            return ["type": "state", "open": false, "title": JSONValue(scriptTitle)]
        }
        return [
            "type": "state",
            "open": true,
            "title": .string(state.title),
            "layout": .string(state.layout.rawValue),
            "playing": .bool(state.isPlaying),
            "status": .string(state.status),
            "mode": .string(state.mode),
            "sections": .array(state.sections.enumerated().map { index, section in
                ["index": .integer(index), "title": .string(section.title), "pinned": .bool(section.isPinned)]
            }),
            "current": .integer(state.currentSection),
            // Like the line along the bottom of the prompter: through the card on show, or through a scrolling script.
            "progress": .number(((state.cardProgress ?? state.scriptProgress) * 1000).rounded() / 1000),
            "elapsed": .integer(Int(state.elapsed)),
            "target": JSONValue(state.target.map { Int($0) }),
            "lead": JSONValue(state.lead),
            "wpm": .integer(state.wordsPerMinute),
            "canGoBack": .bool(state.canGoBack),
            "line": .string(state.readingLine),
        ]
    }
}
