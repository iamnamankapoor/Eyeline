import AppKit
import ConnectKit
import ScriptKit

/// `Eyeline --mcp-stdio`: the MCP server for AI tools that launch a command instead of taking a URL.
///
/// It starts no interface. It reads one JSON-RPC message per line on stdin and writes each answer as one line on
/// stdout; logs go to stderr; it exits when stdin closes. Everything but tool calls is answered here, so a tool can
/// connect while Eyeline is closed. Tool calls go to the running app's MCP endpoint on 127.0.0.1, with the port and
/// token the app keeps in the preferences this process shares with it. If Eyeline is not running it is opened; if the
/// connection is off in Settings, each tool call says how to turn it on.
enum MCPStdioBridge {
    static func runAndExit() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let scratch = CommandLine.arguments.contains("--scratch")
        let offline = OfflineHost()
        let local = MCPServer(host: offline, version: MCPService.version)
        var legacyVersion: String?
        log("ready\(scratch ? " (scratch preferences)" : "")")

        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let body = Data(line.utf8)
            let message = try? JSONValue(parsing: body)
            if message?["method"]?.string == "tools/call" {
                switch forward(body, legacyVersion: legacyVersion, scratch: scratch) {
                case .answered(let data):
                    write(data)
                    continue
                case .unavailable(let reason):
                    offline.reason = reason
                    log(reason)
                }
            }
            switch local.handle(body, headers: nil) {
            case .reply(let reply, _):
                if message?["method"]?.string == "initialize" { legacyVersion = reply["result"]?["protocolVersion"]?.string }
                write(reply.encoded())
            case .accepted:
                break
            }
        }
        log("stdin closed")
        exit(0)
    }

    private enum Forwarded {
        case answered(Data)
        case unavailable(String)
    }

    private static let turnOn = "Eyeline's connection for AI tools is off. Turn on “Connect AI tools” in Eyeline, Settings, Connect, then try again."

    private static func forward(_ body: Data, legacyVersion: String?, scratch: Bool) -> Forwarded {
        var connection = readConnection(scratch: scratch)
        guard connection.enabled, connection.port != nil, connection.token != nil else { return .unavailable(turnOn) }
        var result = post(body, port: connection.port!, token: connection.token!, legacyVersion: legacyVersion)
        if case .refused = result {
            guard !isAppRunning() else {
                return .unavailable("Eyeline is open but not answering on port \(connection.port!). Check Eyeline, Settings, Connect.")
            }
            log("Eyeline is not running; opening it")
            openApp()
            // The app may choose a new port if the old one is taken, so read the preferences again while waiting.
            for _ in 0..<40 {
                Thread.sleep(forTimeInterval: 0.25)
                connection = readConnection(scratch: scratch)
                guard connection.enabled, let port = connection.port, let token = connection.token else { continue }
                result = post(body, port: port, token: token, legacyVersion: legacyVersion)
                if case .refused = result { continue }
                break
            }
        }
        switch result {
        case .response(let response) where response.status == 200:
            return .answered(response.body)
        case .response(let response) where response.headers["Content-Type"]?.hasPrefix("application/json") == true:
            // A JSON-RPC error from the server, such as a header mismatch, belongs to the client.
            return .answered(response.body)
        case .response(let response):
            return .unavailable("Eyeline refused the request (\(response.status)): \(response.bodyText.trimmingCharacters(in: .whitespacesAndNewlines))")
        case .refused:
            return .unavailable("Eyeline did not start in time. Open Eyeline, check that “Connect AI tools” is on in Settings, Connect, and try again.")
        case .failed(let reason):
            return .unavailable("Could not reach Eyeline: \(reason)")
        }
    }

    private static func readConnection(scratch: Bool) -> (enabled: Bool, port: UInt16?, token: String?) {
        let defaults = scratch ? UserDefaults(suiteName: AppModel.scratchSuite)! : UserDefaults.standard
        let settings = AppSettings(defaults: defaults)
        return (settings.connectAIEnabled, settings.mcpPort.flatMap { UInt16(exactly: $0) }, settings.mcpToken)
    }

    nonisolated enum PostResult: Sendable {
        case response(HTTPResponse)
        case refused
        case failed(String)
    }

    /// One request over a plain socket to 127.0.0.1. The server closes the connection after answering.
    nonisolated static func post(_ body: Data, port: UInt16, token: String, legacyVersion: String?) -> PostResult {
        var headers = MCPServer.headers(forBody: body)
        if let legacyVersion, !headers.contains(where: { $0.0 == "MCP-Protocol-Version" }) { headers.append(("MCP-Protocol-Version", legacyVersion)) }
        let head = (["POST /mcp HTTP/1.1", "Host: 127.0.0.1:\(port)", "Authorization: Bearer \(token)", "Content-Type: application/json",
                     "Accept: application/json, text/event-stream", "Content-Length: \(body.count)", "Connection: close"]
                    + headers.map { "\($0.0): \($0.1)" }).joined(separator: "\r\n") + "\r\n\r\n"
        let request = Data(head.utf8) + body

        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return .failed(String(cString: strerror(errno))) }
        defer { close(socket) }
        var timeout = timeval(tv_sec: 60, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { return errno == ECONNREFUSED ? .refused : .failed(String(cString: strerror(errno))) }

        var sent = 0
        while sent < request.count {
            let written = request.withUnsafeBytes { send(socket, $0.baseAddress! + sent, request.count - sent, 0) }
            guard written > 0 else { return .failed(String(cString: strerror(errno))) }
            sent += written
        }
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = recv(socket, &buffer, buffer.count, 0)
            if count > 0 { received.append(buffer, count: count) } else { break }
        }
        guard let response = HTTPResponseReader.parse(received) else { return .failed("The answer was not HTTP.") }
        return .response(response)
    }

    private static func isAppRunning() -> Bool {
        let own = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").contains { $0.processIdentifier != own }
    }

    private static func openApp() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        let done = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            if let error { log("could not open Eyeline: \(error.localizedDescription)") }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 10)
    }

    private static func write(_ data: Data) {
        do {
            try FileHandle.standardOutput.write(contentsOf: data + Data("\n".utf8))
        } catch {
            exit(0)
        }
    }

    nonisolated private static func log(_ text: String) {
        FileHandle.standardError.write(Data("eyeline-mcp: \(text)\n".utf8))
    }
}

/// Stands in for the app when it cannot be reached: every tool that needs the app reports why.
private final class OfflineHost: EyelineHost {
    var reason = "Eyeline cannot be reached."

    func checkAvailable() throws { throw HostUnavailable(reason) }
    func library() -> ScriptStore { ScriptStore(folder: FileManager.default.temporaryDirectory) }
    func lastUsedDate(of summary: ScriptSummary) -> Date? { nil }
    var pace: SpeakingPace { SpeakingPace(wordsPerMinute: 150, source: .standard) }
    func save(_ script: Script, at existing: URL?, change: ScriptChange) throws -> URL { throw HostUnavailable(reason) }
    func openInPrompter(_ url: URL, section: Int?, wordsIntoSection: Int) throws { throw HostUnavailable(reason) }
    func control(_ command: PrompterCommand) throws { throw HostUnavailable(reason) }
    var prompterState: PrompterSnapshot? { nil }
}
