import ConnectKit
import Foundation
import Network
import Observation
import QuartzCore

/// The MCP server for AI tools, on this Mac only. Off until "Connect AI tools" is turned on in Settings.
///
/// The port is chosen once and kept, so a tool's configuration keeps working. If it is taken by the time Eyeline
/// starts, another is chosen and Settings says the configuration changed. The token is kept in Eyeline's preferences
/// rather than the Keychain: it is meant to be copied into the AI tool's own configuration file, so the Keychain would
/// not keep it any safer, and the stdio bridge must read it without a Keychain prompt each time a build is re-signed.
@Observable
final class MCPService {
    enum State: Equatable {
        case off
        case starting
        case listening(port: UInt16)
        case failed(String)
    }

    private(set) var state: State = .off
    /// Said when the kept port was taken and another one was chosen, until the user has seen the new configuration.
    var portNotice: String?

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let endpoint: MCPEndpoint
    @ObservationIgnored private var listener: HTTPListener?

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"

    init(settings: AppSettings, host: EyelineHost) {
        self.settings = settings
        endpoint = MCPEndpoint(server: MCPServer(host: host, version: Self.version), port: 0, token: "")
        apply()
    }

    var isOn: Bool {
        get { settings.connectAIEnabled }
        set {
            settings.connectAIEnabled = newValue
            apply()
        }
    }

    /// The URL tools that take a URL connect to.
    var url: String? {
        guard case .listening(let port) = state else { return settings.mcpPort.map { "http://127.0.0.1:\($0)\(LoopbackGate.path)" } }
        return "http://127.0.0.1:\(port)\(LoopbackGate.path)"
    }

    var token: String { settings.mcpToken ?? "" }

    /// A new token. Every tool configured with the old one stops working until it is given this one.
    func newToken() {
        settings.mcpToken = Secret.token()
        endpoint.token = settings.mcpToken ?? ""
    }

    private func apply() {
        guard settings.connectAIEnabled else {
            listener?.stop()
            listener = nil
            state = .off
            return
        }
        guard listener == nil else { return }
        if settings.mcpToken == nil { settings.mcpToken = Secret.token() }
        endpoint.token = settings.mcpToken ?? ""
        start(port: settings.mcpPort.flatMap { UInt16(exactly: $0) })
    }

    /// Listens on `port`, or on one the system picks. `replacing` is the kept port that was taken.
    private func start(port: UInt16?, replacing taken: UInt16? = nil) {
        state = .starting
        let endpoint = self.endpoint
        if let port { endpoint.port = port }
        let listener = HTTPListener(scope: .thisMac) { request, connection in
            endpoint.respond(to: request, peerIsLoopback: connection.isLoopback, now: CACurrentMediaTime())
        }
        self.listener = listener
        listener.start(port: port) { [weak self] result in
            guard let self, self.listener === listener else { return }
            switch result {
            case .success(let actual):
                if let taken {
                    self.portNotice = "Port \(taken) was in use, so Eyeline now listens on port \(actual). Copy the new URL configuration into tools that use one. Tools that launch a command are not affected."
                }
                self.settings.mcpPort = Int(actual)
                endpoint.port = actual
                self.state = .listening(port: actual)
            case .failure(let error):
                if let port, taken == nil, case .posix(.EADDRINUSE) = error {
                    self.start(port: nil, replacing: port)
                } else {
                    self.listener = nil
                    self.state = .failed(error.localizedDescription)
                }
            }
        }
    }
}
