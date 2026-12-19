import Foundation

/// The MCP server as an HTTP endpoint on this Mac only: `POST /mcp` with a bearer token.
///
/// A web page in any browser on this Mac can send requests to 127.0.0.1. These checks keep it out, each on its own:
/// the Host header must name this Mac and port, which defeats DNS rebinding; any Origin header must be this server's
/// own, which refuses cross-site requests; the token must match, which a page cannot know or add without a CORS
/// preflight this server never grants; and the body must be declared JSON, which a form cannot send.
@MainActor
public final class MCPEndpoint {
    public var port: UInt16
    public var token: String
    public let server: MCPServer
    private var limiter = RateLimiter(rate: 20, burst: 60)

    public init(server: MCPServer, port: UInt16, token: String) {
        self.server = server
        self.port = port
        self.token = token
    }

    public func respond(to request: HTTPRequest, peerIsLoopback: Bool, now: TimeInterval) -> HTTPResponse {
        if let refusal = LoopbackGate.refusal(for: request, peerIsLoopback: peerIsLoopback, port: port, token: token) {
            return refusal
        }
        guard limiter.allow(at: now) else {
            return .text("Too many requests. Wait a moment and try again.", status: 429, headers: [("Retry-After", "1")])
        }
        switch server.handle(request.body, headers: request.headers) {
        case .reply(let message, let status): return .json(message, status: status)
        case .accepted: return HTTPResponse(status: 202)
        }
    }
}

/// Who may talk to the MCP endpoint, as a pure function of the request.
public enum LoopbackGate {
    public static let path = "/mcp"

    /// The response that refuses `request`, or nil when it may go on to the MCP server.
    public static func refusal(for request: HTTPRequest, peerIsLoopback: Bool, port: UInt16, token: String) -> HTTPResponse? {
        guard peerIsLoopback else { return .text("Eyeline answers only programs on this Mac.", status: 403) }
        guard let host = request.headers["Host"], allowedHosts(port: port).contains(host.lowercased()) else {
            return .text("This server answers only to 127.0.0.1:\(port) or localhost:\(port).", status: 403)
        }
        if let origin = request.headers["Origin"], !allowedOrigins(port: port).contains(origin.lowercased()) {
            return .text("Requests from web pages are not allowed.", status: 403)
        }
        let authorization = request.headers["Authorization"] ?? ""
        let presented = authorization.lowercased().hasPrefix("bearer ") ? String(authorization.dropFirst(7)).trimmingCharacters(in: .whitespaces) : nil
        guard Secret.matches(presented, token) else {
            return .text(presented == nil
                ? "Eyeline needs the token from its Settings, Connect, sent as Authorization: Bearer <token>."
                : "That token is not Eyeline's current token. Copy the configuration again from Eyeline's Settings, Connect.",
                status: 401, headers: [("WWW-Authenticate", "Bearer realm=\"Eyeline\"")])
        }
        guard request.path == path else { return .text("Not found. The MCP endpoint is \(path).", status: 404) }
        guard request.method == "POST" else {
            return .text("This endpoint takes POST only; there is no event stream to open.", status: 405, headers: [("Allow", "POST")])
        }
        guard let type = request.headers["Content-Type"]?.lowercased(), type.hasPrefix("application/json") else {
            return .text("Send the message as Content-Type: application/json.", status: 415)
        }
        return nil
    }

    static func allowedHosts(port: UInt16) -> Set<String> {
        ["127.0.0.1:\(port)", "localhost:\(port)", "[::1]:\(port)"]
    }

    static func allowedOrigins(port: UInt16) -> Set<String> {
        Set(allowedHosts(port: port).map { "http://\($0)" })
    }
}

/// A token bucket: `burst` requests at once, refilled at `rate` a second.
struct RateLimiter {
    let rate: Double
    let burst: Double
    private var tokens: Double
    private var last: TimeInterval?

    init(rate: Double, burst: Double) {
        self.rate = rate
        self.burst = burst
        tokens = burst
    }

    mutating func allow(at now: TimeInterval) -> Bool {
        if let last { tokens = min(burst, tokens + max(now - last, 0) * rate) }
        last = now
        guard tokens >= 1 else { return false }
        tokens -= 1
        return true
    }
}
