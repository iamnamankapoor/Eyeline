import ConnectKit
import Foundation
import Testing

@MainActor
@Suite struct EndpointSecurityTests {
    let port: UInt16 = 52_731
    let token = "secret-token-for-tests"
    let host = FakeHost()

    private func endpoint() -> MCPEndpoint {
        MCPEndpoint(server: MCPServer(host: host, version: "1.0"), port: port, token: token)
    }

    private func request(host hostHeader: String? = nil, token: String?? = .none, origin: String? = nil, method: String = "POST",
                         path: String = "/mcp", contentType: String = "application/json", body: String = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}") -> HTTPRequest {
        var headers = HTTPHeaders([("Host", hostHeader ?? "127.0.0.1:\(port)"), ("Content-Type", contentType)])
        switch token {
        case .none: headers.add("Authorization", "Bearer \(self.token)")
        case .some(.some(let value)): headers.add("Authorization", "Bearer \(value)")
        case .some(.none): break
        }
        if let origin { headers.add("Origin", origin) }
        return HTTPRequest(method: method, target: path, headers: headers, body: Data(body.utf8))
    }

    @Test func aGoodRequestIsAnswered() {
        let response = endpoint().respond(to: request(), peerIsLoopback: true, now: 0)
        #expect(response.status == 200 && response.headers["Content-Type"] == "application/json")
        let notification = endpoint().respond(to: request(body: "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}"), peerIsLoopback: true, now: 0)
        #expect(notification.status == 202 && notification.body.isEmpty)
        #expect(endpoint().respond(to: request(host: "localhost:\(port)"), peerIsLoopback: true, now: 0).status == 200)
    }

    @Test func theTokenIsRequired() {
        let missing = endpoint().respond(to: request(token: .some(nil)), peerIsLoopback: true, now: 0)
        #expect(missing.status == 401 && missing.headers["WWW-Authenticate"]?.hasPrefix("Bearer") == true)
        let wrong = endpoint().respond(to: request(token: "guess"), peerIsLoopback: true, now: 0)
        #expect(wrong.status == 401 && wrong.bodyText.contains("not Eyeline's current token"))
        let unauthenticatedProbe = endpoint().respond(to: request(token: .some(nil), path: "/admin"), peerIsLoopback: true, now: 0)
        #expect(unauthenticatedProbe.status == 401, "paths are not revealed before the token is checked")
    }

    @Test func webPagesAreRefused() {
        let crossOrigin = endpoint().respond(to: request(origin: "https://evil.example"), peerIsLoopback: true, now: 0)
        #expect(crossOrigin.status == 403)
        let nullOrigin = endpoint().respond(to: request(origin: "null"), peerIsLoopback: true, now: 0)
        #expect(nullOrigin.status == 403)
        // DNS rebinding: a page at evil.example whose name now points at 127.0.0.1 sends its own name as Host.
        let rebound = endpoint().respond(to: request(host: "evil.example:\(port)", origin: "http://evil.example:\(port)"), peerIsLoopback: true, now: 0)
        #expect(rebound.status == 403)
        let reboundNoOrigin = endpoint().respond(to: request(host: "evil.example:\(port)"), peerIsLoopback: true, now: 0)
        #expect(reboundNoOrigin.status == 403, "the Host check holds even when a client sends no Origin")
        let form = endpoint().respond(to: request(contentType: "text/plain"), peerIsLoopback: true, now: 0)
        #expect(form.status == 415, "a body a form or a simple fetch could send is refused")
        let sameOrigin = endpoint().respond(to: request(origin: "http://127.0.0.1:\(port)"), peerIsLoopback: true, now: 0)
        #expect(sameOrigin.status == 200)
    }

    @Test func onlyThisMacOnlyPostOnlyOnePath() {
        #expect(endpoint().respond(to: request(), peerIsLoopback: false, now: 0).status == 403)
        let get = endpoint().respond(to: request(method: "GET"), peerIsLoopback: true, now: 0)
        #expect(get.status == 405 && get.headers["Allow"] == "POST")
        #expect(endpoint().respond(to: request(method: "DELETE"), peerIsLoopback: true, now: 0).status == 405)
        #expect(endpoint().respond(to: request(path: "/other"), peerIsLoopback: true, now: 0).status == 404)
        #expect(endpoint().respond(to: request(host: "127.0.0.1:1"), peerIsLoopback: true, now: 0).status == 403, "another port in Host is refused")
    }

    @Test func aFloodIsSlowedDown() {
        let endpoint = endpoint()
        let statuses = (0..<70).map { _ in endpoint.respond(to: request(), peerIsLoopback: true, now: 100).status }
        #expect(statuses.prefix(60).allSatisfy { $0 == 200 } && statuses.last == 429)
        #expect(endpoint.respond(to: request(), peerIsLoopback: true, now: 101).status == 200, "a second later there is room again")
    }
}

@Suite struct HTTPParsingTests {
    @Test func aRequestArrivingInPieces() {
        var parser = HTTPRequestParser()
        let raw = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:1\r\ncontent-length: 11\r\nX-Two: a: b\r\n\r\nhello world"
        let bytes = Data(raw.utf8)
        #expect(parser.append(bytes.prefix(20)) == .incomplete)
        #expect(parser.append(bytes.dropFirst(20).prefix(50)) == .incomplete)
        guard case .request(let request) = parser.append(bytes.dropFirst(70)) else { Issue.record("no request"); return }
        #expect(request.method == "POST" && request.path == "/mcp" && request.headers["Content-Length"] == "11" && request.headers["x-two"] == "a: b")
        #expect(String(decoding: request.body, as: UTF8.self) == "hello world")
    }

    @Test func requestsThisServerWillNotRead() {
        var big = HTTPRequestParser()
        big.maxBodyBytes = 10
        guard case .invalid(let tooLarge) = big.append(Data("POST / HTTP/1.1\r\nContent-Length: 11\r\n\r\n".utf8)) else { Issue.record("accepted"); return }
        #expect(tooLarge.status == 413)
        var chunked = HTTPRequestParser()
        guard case .invalid(let noLength) = chunked.append(Data("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)) else { Issue.record("accepted"); return }
        #expect(noLength.status == 411)
        var garbage = HTTPRequestParser()
        guard case .invalid(let bad) = garbage.append(Data("hello\r\n\r\n".utf8)) else { Issue.record("accepted"); return }
        #expect(bad.status == 400)
        var endless = HTTPRequestParser()
        guard case .invalid(let headers) = endless.append(Data(repeating: 65, count: 40_000)) else { Issue.record("accepted"); return }
        #expect(headers.status == 431)
    }

    @Test func responsesCloseTheConnectionAndAreNotCached() {
        let wire = String(decoding: HTTPResponse.text("Hi", status: 404).serialized(), as: UTF8.self)
        #expect(wire.hasPrefix("HTTP/1.1 404 Not Found\r\n") && wire.contains("Content-Length: 3\r\n") && wire.contains("Connection: close\r\n"))
        #expect(wire.contains("Cache-Control: no-store") && wire.hasSuffix("\r\n\r\nHi\n"))
        let parsed = HTTPResponseReader.parse(Data(wire.utf8))
        #expect(parsed?.status == 404 && parsed?.bodyText == "Hi\n")
    }
}

@Suite struct WebSocketTests {
    /// A frame as a browser sends it: masked.
    private func clientFrame(_ opcode: UInt8, _ payload: Data, fin: Bool = true) -> Data {
        let mask: [UInt8] = [0x12, 0x34, 0x56, 0x78]
        var frame = Data([(fin ? 0x80 : 0) | opcode])
        if payload.count < 126 { frame.append(0x80 | UInt8(payload.count)) } else { frame.append(contentsOf: [0x80 | 126, UInt8(payload.count >> 8), UInt8(payload.count & 0xff)]) }
        frame.append(contentsOf: mask)
        frame.append(contentsOf: payload.enumerated().map { $0.element ^ mask[$0.offset % 4] })
        return frame
    }

    @Test func theAcceptKeyFromRFC6455() {
        #expect(WebSocket.acceptKey(for: "dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
        let request = HTTPRequest(method: "GET", target: "/socket", headers: HTTPHeaders([
            ("Upgrade", "websocket"), ("Connection", "keep-alive, Upgrade"), ("Sec-WebSocket-Version", "13"), ("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ=="),
        ]))
        #expect(WebSocket.handshake(for: request)?.headers["Sec-WebSocket-Accept"] == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
        var plain = request
        plain.headers = HTTPHeaders([("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ==")])
        #expect(WebSocket.handshake(for: plain) == nil)
    }

    @Test func messagesFromAClient() throws {
        var decoder = WebSocket.Decoder()
        let hello = clientFrame(1, Data("{\"command\":\"play\"}".utf8))
        #expect(try decoder.append(hello.prefix(5)).isEmpty, "half a frame waits for the rest")
        #expect(try decoder.append(hello.dropFirst(5)) == [.text("{\"command\":\"play\"}")])
        let pieces = clientFrame(1, Data("Hel".utf8), fin: false) + clientFrame(9, Data("p".utf8)) + clientFrame(0, Data("lo".utf8))
        #expect(try decoder.append(pieces) == [.ping(Data("p".utf8)), .text("Hello")], "a ping may arrive between fragments")
        #expect(try decoder.append(clientFrame(8, Data([0x03, 0xe8]))) == [.close(code: 1000)])
        let long = String(repeating: "x", count: 300)
        #expect(try decoder.append(clientFrame(1, Data(long.utf8))) == [.text(long)])
    }

    @Test func brokenOrOversizedFramesAreRefused() {
        var unmasked = WebSocket.Decoder()
        #expect(throws: WebSocket.DecodeError.protocolError("Frames from a client must be masked.")) { try unmasked.append(Data([0x81, 0x01, 0x41])) }
        var small = WebSocket.Decoder()
        small.maxMessageBytes = 100
        #expect(throws: WebSocket.DecodeError.tooBig) { try small.append(clientFrame(1, Data(repeating: 65, count: 200))) }
        var orphan = WebSocket.Decoder()
        #expect(throws: WebSocket.DecodeError.self) { try orphan.append(clientFrame(0, Data("x".utf8))) }
    }

    @Test func framesToAClient() {
        #expect(WebSocket.frame(.text("Hi")) == Data([0x81, 0x02, 0x48, 0x69]))
        let medium = WebSocket.frame(.text(String(repeating: "a", count: 300)))
        #expect(medium.prefix(4) == Data([0x81, 126, 0x01, 0x2c]) && medium.count == 304)
        let large = WebSocket.frame(.binary(Data(count: 70_000)))
        #expect(large[1] == 127 && large.count == 70_010)
        #expect(WebSocket.frame(.close(code: 1001)) == Data([0x88, 0x02, 0x03, 0xe9]))
    }
}

@Suite struct RemoteTests {
    let port: UInt16 = 51_000
    let router = RemoteRouter(port: 51_000, page: Data("<html>remote</html>".utf8))

    private func get(_ path: String, host: String = "192.168.1.20:51000", cookie: String? = nil, origin: String? = nil, upgrade: Bool = false) -> HTTPRequest {
        var headers = HTTPHeaders([("Host", host)])
        if let cookie { headers.add("Cookie", "theme=dark; \(RemoteRouter.cookieName)=\(cookie)") }
        if let origin { headers.add("Origin", origin) }
        if upgrade {
            headers.add("Upgrade", "websocket")
            headers.add("Connection", "Upgrade")
            headers.add("Sec-WebSocket-Version", "13")
            headers.add("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ==")
        }
        return HTTPRequest(method: "GET", target: path, headers: headers)
    }

    @Test func theFirstPhoneToOpenTheCodeIsPairedAndTheCodeIsSpent() throws {
        var pairing = RemotePairing(sessionToken: nil)
        let code = try #require(pairing.pairingCode)
        guard case .paired(let token, let response) = router.route(get("/pair/\(code)"), pairing: pairing) else { Issue.record("not paired"); return }
        #expect(response.status == 303 && response.headers["Location"] == "/")
        #expect(response.headers["Set-Cookie"]?.contains("HttpOnly; SameSite=Strict") == true)
        pairing = RemotePairing(sessionToken: token)
        guard case .respond(let spent) = router.route(get("/pair/\(code)"), pairing: pairing) else { Issue.record("paired twice"); return }
        #expect(spent.status == 403, "a second phone with the same code is refused")
        guard case .respond(let page) = router.route(get("/", cookie: token), pairing: pairing) else { Issue.record("no page"); return }
        #expect(page.status == 200 && page.bodyText == "<html>remote</html>" && page.headers["Content-Security-Policy"] != nil)
    }

    @Test func pairingStateMachine() throws {
        var pairing = RemotePairing(sessionToken: nil)
        let code = try #require(pairing.pairingCode)
        #expect(pairing.pair(code: "wrong") == nil && pairing.pairingCode == code)
        let paired = pairing.pair(code: code)
        let token = try #require(paired)
        #expect(pairing.pairingCode == nil && pairing.admits(sessionToken: token))
        #expect(pairing.pair(code: code) == nil, "the code works once")
        pairing.disconnect()
        #expect(!pairing.admits(sessionToken: token) && pairing.pairingCode != nil && pairing.pairingCode != code)
    }

    @Test func strangersAreKeptOut() {
        let pairing = RemotePairing(sessionToken: "known")
        guard case .respond(let noCookie) = router.route(get("/"), pairing: pairing) else { Issue.record(); return }
        #expect(noCookie.status == 403)
        guard case .respond(let wrongCookie) = router.route(get("/", cookie: "guess"), pairing: pairing) else { Issue.record(); return }
        #expect(wrongCookie.status == 403)
        guard case .respond(let rebound) = router.route(get("/", host: "evil.example:51000", cookie: "known"), pairing: pairing) else { Issue.record(); return }
        #expect(rebound.status == 403, "a name other than an address or .local is refused")
        guard case .respond(let crossSite) = router.route(get("/socket", cookie: "known", origin: "http://evil.example", upgrade: true), pairing: pairing) else { Issue.record(); return }
        #expect(crossSite.status == 403)
        guard case .respond(let unpairedSocket) = router.route(get("/socket", origin: "http://192.168.1.20:51000", upgrade: true), pairing: pairing) else { Issue.record(); return }
        #expect(unpairedSocket.status == 403)
        guard case .upgrade(let accepted) = router.route(get("/socket", cookie: "known", origin: "http://192.168.1.20:51000", upgrade: true), pairing: pairing) else { Issue.record(); return }
        #expect(accepted.status == 101)
        guard case .upgrade = router.route(get("/socket", host: "Studio-Mac.local:51000", cookie: "known", origin: "http://studio-mac.local:51000", upgrade: true), pairing: pairing) else { Issue.record(); return }
    }

    @Test func commandsFromThePhone() {
        #expect(RemoteMessage.command(from: "{\"command\":\"toggle\"}") == .togglePlaying)
        #expect(RemoteMessage.command(from: "{\"command\":\"jump\",\"section\":3}") == .jump(3))
        #expect(RemoteMessage.command(from: "{\"command\":\"jump\",\"section\":-1}") == nil)
        #expect(RemoteMessage.command(from: "{\"command\":\"format-disk\"}") == nil)
        #expect(RemoteMessage.command(from: "not json") == nil)
        #expect(RemoteMessage.state(nil, scriptTitle: "Pitch") == ["type": "state", "open": false, "title": "Pitch"])
    }
}
