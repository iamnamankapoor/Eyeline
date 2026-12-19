import Foundation
import ScriptKit

/// The Model Context Protocol over JSON-RPC, with no transport: a message in, at most one message out.
///
/// It serves both eras of the protocol. Clients of revision 2026-07-28 ("modern") send their protocol version and
/// capabilities in every request's `_meta` and may call `server/discover`. Clients of 2025-11-25 and earlier ("legacy")
/// open with `initialize`. Nothing is remembered between messages, so one instance serves any number of clients.
@MainActor
public final class MCPServer {
    public static let modernVersions = ["2026-07-28"]
    public static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]
    public static var supportedVersions: [String] { modernVersions + legacyVersions }

    /// What becomes of one message.
    public enum Outcome: Equatable {
        /// A JSON-RPC response, with the HTTP status the Streamable HTTP transport sends it with.
        case reply(JSONValue, status: Int)
        /// A notification, or a response from the client: nothing to send back. HTTP answers 202.
        case accepted
    }

    public let host: EyelineHost
    private let serverInfo: JSONValue

    public init(host: EyelineHost, version: String) {
        self.host = host
        serverInfo = ["name": "eyeline", "title": "Eyeline", "version": .string(version)]
    }

    /// Handles one message. `headers` are the HTTP request's, or nil on stdio, where there are none to check.
    public func handle(_ body: Data, headers: HTTPHeaders?) -> Outcome {
        guard let message = try? JSONValue(parsing: body) else {
            return .reply(Self.error(id: nil, code: -32700, message: "Parse error: the body is not JSON."), status: 400)
        }
        guard let object = message.object else {
            let batch = message.array != nil
            return .reply(Self.error(id: nil, code: -32600, message: batch ? "Batches are not supported. Send one message per request." : "Invalid request: expected a JSON-RPC object."), status: 400)
        }
        guard let method = object["method"]?.string else {
            // A response from the client: this server sends no requests, so there is nothing to match it to.
            if object["result"] != nil || object["error"] != nil { return .accepted }
            return .reply(Self.error(id: object["id"], code: -32600, message: "Invalid request: no method."), status: 400)
        }
        let id = object["id"]
        if let id {
            switch id {
            case .string, .integer: break
            default: return .reply(Self.error(id: nil, code: -32600, message: "Invalid request: the id must be a string or an integer."), status: 400)
            }
        }
        let params: [String: JSONValue]
        switch object["params"] {
        case nil: params = [:]
        case .object(let value)?: params = value
        default: return .reply(Self.error(id: id, code: -32602, message: "Invalid params: expected an object."), status: 400)
        }

        if method == "initialize" {
            guard let id else { return .accepted }
            return .reply(Self.result(id: id, initialize(params)), status: 200)
        }
        let meta = params["_meta"]?.object ?? [:]
        if let version = meta["io.modelcontextprotocol/protocolVersion"] {
            return handleModern(method: method, id: id, params: params, meta: meta, version: version, headers: headers)
        }
        return handleLegacy(method: method, id: id, params: params, headers: headers)
    }

    // MARK: Eras

    private func handleModern(method: String, id: JSONValue?, params: [String: JSONValue], meta: [String: JSONValue], version: JSONValue, headers: HTTPHeaders?) -> Outcome {
        guard let version = version.string, Self.modernVersions.contains(version) else {
            return .reply(Self.error(id: id, code: -32022, message: "Unsupported protocol version", data: [
                "supported": .array(Self.supportedVersions.map(JSONValue.string)),
                "requested": version.string.map(JSONValue.string) ?? version,
            ]), status: 400)
        }
        // A notification carries nothing this server acts on.
        guard let id else { return .accepted }
        if let headers, let mismatch = Self.headerMismatch(headers, method: method, params: params, version: version) {
            return .reply(Self.error(id: id, code: -32020, message: "Header mismatch: \(mismatch)"), status: 400)
        }
        guard meta["io.modelcontextprotocol/clientCapabilities"]?.object != nil else {
            return .reply(Self.error(id: id, code: -32602, message: "Invalid params: _meta must include io.modelcontextprotocol/clientCapabilities."), status: 400)
        }
        let result: Result<JSONValue, RPCError>
        switch method {
        case "server/discover":
            result = .success([
                "supportedVersions": .array(Self.supportedVersions.map(JSONValue.string)),
                "capabilities": capabilities,
                "instructions": .string(WritingGuide.instructions),
            ])
        case "ping": result = .success([:])
        default:
            guard let shared = shared(method: method, params: params) else {
                return .reply(Self.error(id: id, code: -32601, message: "Method not found: \(method)"), status: 404)
            }
            result = shared
        }
        switch result {
        case .success(var value):
            if case .object(var fields) = value {
                fields["resultType"] = "complete"
                if method.hasSuffix("/list") {
                    // The 2026-07-28 revision requires list results to say how long they may be cached and for whom.
                    // Claude Code rejects a tool list without these. The lists only change when Eyeline is updated.
                    fields["ttlMs"] = 300_000
                    fields["cacheScope"] = "private"
                }
                var resultMeta = fields["_meta"]?.object ?? [:]
                resultMeta["io.modelcontextprotocol/serverInfo"] = serverInfo
                fields["_meta"] = .object(resultMeta)
                value = .object(fields)
            }
            return .reply(Self.result(id: id, value), status: 200)
        case .failure(let error):
            return .reply(Self.error(id: id, code: error.code, message: error.message), status: 200)
        }
    }

    private func handleLegacy(method: String, id: JSONValue?, params: [String: JSONValue], headers: HTTPHeaders?) -> Outcome {
        if let requested = headers?["MCP-Protocol-Version"], !Self.legacyVersions.contains(requested) {
            if Self.modernVersions.contains(requested) {
                return .reply(Self.error(id: id, code: -32602, message: "Invalid params: a \(requested) request must carry io.modelcontextprotocol/protocolVersion and io.modelcontextprotocol/clientCapabilities in params._meta."), status: 400)
            }
            return .reply(Self.error(id: id, code: -32022, message: "Unsupported protocol version", data: [
                "supported": .array(Self.supportedVersions.map(JSONValue.string)),
                "requested": .string(requested),
            ]), status: 400)
        }
        // notifications/initialized, notifications/cancelled and the like need no answer.
        guard let id else { return .accepted }
        let result: Result<JSONValue, RPCError>
        switch method {
        case "ping": result = .success([:])
        case "server/discover":
            // A modern method without the modern metadata is malformed, which HTTP answers with 400.
            return .reply(Self.error(id: id, code: -32602, message: "Invalid params: server/discover needs io.modelcontextprotocol/protocolVersion and io.modelcontextprotocol/clientCapabilities in params._meta."), status: 400)
        default:
            guard let shared = shared(method: method, params: params) else {
                return .reply(Self.error(id: id, code: -32601, message: "Method not found: \(method)"), status: 200)
            }
            result = shared
        }
        switch result {
        case .success(let value): return .reply(Self.result(id: id, value), status: 200)
        case .failure(let error): return .reply(Self.error(id: id, code: error.code, message: error.message), status: 200)
        }
    }

    /// The legacy handshake. The client's version is accepted when it is one this server speaks; otherwise the
    /// newest legacy version is offered, and the client decides whether to go on.
    private func initialize(_ params: [String: JSONValue]) -> JSONValue {
        let requested = params["protocolVersion"]?.string ?? ""
        return [
            "protocolVersion": .string(Self.legacyVersions.contains(requested) ? requested : Self.legacyVersions[0]),
            "capabilities": capabilities,
            "serverInfo": serverInfo,
            "instructions": .string(WritingGuide.instructions),
        ]
    }

    private var capabilities: JSONValue { ["tools": [:], "prompts": [:]] }

    // MARK: Methods both eras share

    private struct RPCError: Error {
        var code: Int
        var message: String
    }

    private func shared(method: String, params: [String: JSONValue]) -> Result<JSONValue, RPCError>? {
        switch method {
        case "tools/list":
            return .success(["tools": .array(Tools.all.map(\.definition))])
        case "tools/call":
            return callTool(params)
        case "prompts/list":
            return .success(["prompts": [Self.writePrompt]])
        case "prompts/get":
            guard params["name"]?.string == "write_script" else {
                return .failure(RPCError(code: -32602, message: "Unknown prompt: \(params["name"]?.string ?? "none given"). The only prompt is write_script."))
            }
            let arguments = params["arguments"]?.object ?? [:]
            return .success([
                "description": "Write a script for Eyeline and save it",
                "messages": [[
                    "role": "user",
                    "content": ["type": "text", "text": .string(WritingGuide.prompt(material: arguments["material"]?.string, minutes: arguments["minutes"]?.string))],
                ]],
            ])
        default:
            return nil
        }
    }

    private static let writePrompt: JSONValue = [
        "name": "write_script",
        "title": "Write a script for Eyeline",
        "description": "Turns notes, a document or a topic into a script that reads well on Eyeline's teleprompter, and saves it in the library.",
        "arguments": [
            ["name": "material", "description": "What to turn into a script: notes, a draft, or a topic.", "required": false],
            ["name": "minutes", "description": "How long the speaker has, in minutes.", "required": false],
        ],
    ]

    private func callTool(_ params: [String: JSONValue]) -> Result<JSONValue, RPCError> {
        guard let name = params["name"]?.string else {
            return .failure(RPCError(code: -32602, message: "Invalid params: tools/call needs the tool's name."))
        }
        guard let tool = Tools.named(name) else {
            return .failure(RPCError(code: -32602, message: "Unknown tool: \(name)"))
        }
        let raw: [String: JSONValue]
        switch params["arguments"] {
        case nil, .null?: raw = [:]
        case .object(let value)?: raw = value
        default: return .failure(RPCError(code: -32602, message: "Invalid params: arguments must be an object."))
        }
        do {
            if tool.needsApp { try host.checkAvailable() }
            let output = try tool.run(try Arguments(raw, for: tool.parameters), host)
            return .success([
                "content": [["type": "text", "text": .string(output.text)]],
                "structuredContent": output.structured,
                "isError": false,
            ])
        } catch {
            let message = switch error {
            case let failure as ToolFailure: failure.message
            case let unavailable as HostUnavailable: unavailable.message
            case let store as ScriptStoreError: store.localizedDescription
            default: "Eyeline could not do that: \(error.localizedDescription)"
            }
            return .success(["content": [["type": "text", "text": .string(message)]], "isError": true])
        }
    }

    // MARK: Messages

    static func result(id: JSONValue, _ result: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func error(id: JSONValue?, code: Int, message: String, data: JSONValue? = nil) -> JSONValue {
        var error: [String: JSONValue] = ["code": .integer(code), "message": .string(message)]
        if let data { error["data"] = data }
        var response: [String: JSONValue] = ["jsonrpc": "2.0", "error": .object(error)]
        if let id { response["id"] = id }
        return .object(response)
    }

    /// The 2026-07-28 Streamable HTTP transport mirrors the version, method and name into headers, and a server that
    /// reads the body must refuse a request whose headers say something else.
    static func headerMismatch(_ headers: HTTPHeaders, method: String, params: [String: JSONValue], version: String) -> String? {
        guard let headerVersion = headers["MCP-Protocol-Version"] else { return "the MCP-Protocol-Version header is missing" }
        guard headerVersion == version else { return "MCP-Protocol-Version header \(headerVersion) does not match \(version) in _meta" }
        guard let headerMethod = headers["Mcp-Method"] else { return "the Mcp-Method header is missing" }
        guard headerMethod == method else { return "Mcp-Method header \(headerMethod) does not match the method \(method)" }
        if ["tools/call", "prompts/get", "resources/read"].contains(method) {
            let bodyName = (method == "resources/read" ? params["uri"] : params["name"])?.string ?? ""
            guard let raw = headers["Mcp-Name"] else { return "the Mcp-Name header is missing" }
            guard let name = decodeHeaderValue(raw), name == bodyName else { return "Mcp-Name header does not match \(bodyName)" }
        }
        return nil
    }

    /// Header values outside plain ASCII arrive as `=?base64?…?=`.
    static func decodeHeaderValue(_ value: String) -> String? {
        guard value.hasPrefix("=?base64?"), value.hasSuffix("?="), value.count >= 11 else { return value }
        let encoded = value.dropFirst(9).dropLast(2)
        return Data(base64Encoded: String(encoded)).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// The headers a modern request needs, made from its body. The stdio bridge sends them with what it forwards.
    nonisolated public static func headers(forBody body: Data) -> [(String, String)] {
        guard let message = try? JSONValue(parsing: body), let method = message["method"]?.string else { return [] }
        var headers: [(String, String)] = [("Mcp-Method", method)]
        if let version = message["params"]?["_meta"]?["io.modelcontextprotocol/protocolVersion"]?.string {
            headers.append(("MCP-Protocol-Version", version))
        }
        if ["tools/call", "prompts/get", "resources/read"].contains(method),
           let name = (method == "resources/read" ? message["params"]?["uri"] : message["params"]?["name"])?.string {
            let plain = name.allSatisfy { $0.isASCII && !$0.isNewline && $0 != "\t" } && name == name.trimmingCharacters(in: .whitespaces) && !name.hasPrefix("=?base64?")
            headers.append(("Mcp-Name", plain ? name : "=?base64?\(Data(name.utf8).base64EncodedString())?="))
        }
        return headers
    }
}
