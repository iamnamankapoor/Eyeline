import Foundation

/// HTTP/1.1 header fields. Names compare without regard to case; values as sent.
public struct HTTPHeaders: Sendable, Equatable {
    public private(set) var fields: [(name: String, value: String)]

    public init(_ fields: [(String, String)] = []) {
        self.fields = fields.map { (name: $0.0, value: $0.1) }
    }

    public subscript(name: String) -> String? {
        fields.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// Every value of a field that may repeat, such as `Cookie`.
    public func values(_ name: String) -> [String] {
        fields.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
    }

    public mutating func add(_ name: String, _ value: String) {
        fields.append((name, value))
    }

    public static func == (lhs: HTTPHeaders, rhs: HTTPHeaders) -> Bool {
        lhs.fields.map { "\($0.name.lowercased()):\($0.value)" } == rhs.fields.map { "\($0.name.lowercased()):\($0.value)" }
    }
}

public struct HTTPRequest: Sendable, Equatable {
    public var method: String
    /// The request target as sent: a path with an optional query.
    public var target: String
    public var headers: HTTPHeaders
    public var body: Data

    public init(method: String, target: String, headers: HTTPHeaders = HTTPHeaders(), body: Data = Data()) {
        self.method = method
        self.target = target
        self.headers = headers
        self.body = body
    }

    public var path: String { String(target.prefix { $0 != "?" }) }

    /// Query items, percent-decoded.
    public var query: [String: String] {
        guard let components = URLComponents(string: "http://host" + target) else { return [:] }
        return Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }
}

public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    public var headers: HTTPHeaders
    public var body: Data

    public init(status: Int, headers: HTTPHeaders = HTTPHeaders(), body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func json(_ value: JSONValue, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: HTTPHeaders([("Content-Type", "application/json")]), body: value.encoded())
    }

    /// A short explanation for a person reading a client's error output.
    public static func text(_ message: String, status: Int, headers extra: [(String, String)] = []) -> HTTPResponse {
        HTTPResponse(status: status, headers: HTTPHeaders([("Content-Type", "text/plain; charset=utf-8")] + extra), body: Data((message + "\n").utf8))
    }

    public var bodyText: String { String(decoding: body, as: UTF8.self) }

    /// The bytes on the wire. Each connection carries one request, so every response closes it, and nothing is cached.
    public func serialized(closing: Bool = true) -> Data {
        var lines = ["HTTP/1.1 \(status) \(Self.reason(status))"]
        for field in headers.fields { lines.append("\(field.name): \(field.value)") }
        if headers["Content-Length"] == nil, status != 101 { lines.append("Content-Length: \(body.count)") }
        if headers["Cache-Control"] == nil, status != 101 { lines.append("Cache-Control: no-store") }
        if closing, status != 101 { lines.append("Connection: close") }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 101: "Switching Protocols"
        case 200: "OK"
        case 202: "Accepted"
        case 204: "No Content"
        case 303: "See Other"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 411: "Length Required"
        case 413: "Content Too Large"
        case 415: "Unsupported Media Type"
        case 426: "Upgrade Required"
        case 429: "Too Many Requests"
        case 431: "Request Header Fields Too Large"
        case 500: "Internal Server Error"
        case 501: "Not Implemented"
        case 503: "Service Unavailable"
        default: "Status \(status)"
        }
    }
}

/// Reads one HTTP/1.1 request from bytes as they arrive. Bodies need a Content-Length; chunked bodies are refused.
public struct HTTPRequestParser: Sendable {
    public enum Result: Equatable, Sendable {
        case incomplete
        case request(HTTPRequest)
        /// The bytes cannot be a request this server accepts. Answer with this and close.
        case invalid(HTTPResponse)
    }

    public var maxHeaderBytes = 32 * 1024
    public var maxBodyBytes = 2 * 1024 * 1024
    private var buffer = Data()

    public init() {}

    public mutating func append(_ data: Data) -> Result {
        buffer.append(data)
        guard let end = buffer.firstRange(of: Data("\r\n\r\n".utf8)) else {
            return buffer.count > maxHeaderBytes ? .invalid(.text("The request headers are too large.", status: 431)) : .incomplete
        }
        guard end.lowerBound <= maxHeaderBytes else { return .invalid(.text("The request headers are too large.", status: 431)) }
        let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1."), requestLine[1].hasPrefix("/") else {
            return .invalid(.text("That is not an HTTP/1.1 request.", status: 400))
        }
        var headers = HTTPHeaders()
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex, !line.hasPrefix(" "), !line.hasPrefix("\t") else {
                return .invalid(.text("A header line is malformed.", status: 400))
            }
            let name = String(line[..<colon])
            guard name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "!#$%&'*+-.^_`|~".contains($0)) }) else {
                return .invalid(.text("A header name is malformed.", status: 400))
            }
            headers.add(name, line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        if let encoding = headers["Transfer-Encoding"], encoding.lowercased() != "identity" {
            return .invalid(.text("Send the body with a Content-Length instead of chunked encoding.", status: 411))
        }
        var length = 0
        if let value = headers["Content-Length"] {
            guard let parsed = Int(value), parsed >= 0 else { return .invalid(.text("Content-Length is not a number.", status: 400)) }
            length = parsed
        }
        guard length <= maxBodyBytes else { return .invalid(.text("The request body is too large. The limit is \(maxBodyBytes / 1024 / 1024) MB.", status: 413)) }
        let bodyStart = end.upperBound
        guard buffer.count - (bodyStart - buffer.startIndex) >= length else { return .incomplete }
        let body = buffer[bodyStart..<(bodyStart + length)]
        let request = HTTPRequest(method: String(requestLine[0]), target: String(requestLine[1]), headers: headers, body: Data(body))
        buffer.removeSubrange(buffer.startIndex..<(bodyStart + length))
        return .request(request)
    }

    /// Bytes after the request, such as the first WebSocket frame sent straight after an upgrade request.
    public mutating func takeRemainder() -> Data {
        defer { buffer = Data() }
        return buffer
    }
}

/// Reads the status and body of a response, for the stdio bridge's own requests to the app.
public enum HTTPResponseReader {
    public static func parse(_ data: Data) -> HTTPResponse? {
        guard let end = data.firstRange(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let statusLine = lines.removeFirst().split(separator: " ")
        guard statusLine.count >= 2, let status = Int(statusLine[1]) else { return nil }
        var headers = HTTPHeaders()
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers.add(String(line[..<colon]), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        var body = Data(data[end.upperBound...])
        if let length = headers["Content-Length"].flatMap(Int.init), body.count > length { body = body.prefix(length) }
        return HTTPResponse(status: status, headers: headers, body: body)
    }
}
