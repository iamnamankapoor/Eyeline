import ConnectKit
import Foundation
import Network
import Observation

/// The phone remote: a page on the local network that plays, pauses and moves the prompter, paired by QR code.
/// It serves only the remote page and its socket, never the MCP endpoint, which stays on this Mac.
@Observable
final class RemoteService {
    enum State: Equatable {
        case off
        case starting
        case listening(port: UInt16)
        case failed(String)
    }

    private(set) var state: State = .off
    private(set) var pairing: RemotePairing
    /// Phones connected right now, by address.
    private(set) var connectedPhones: [String] = []
    /// This Mac's address on the local network, for the QR code. Nil without a network.
    private(set) var address: String?

    @ObservationIgnored private unowned let model: AppModel
    @ObservationIgnored private var listener: HTTPListener?
    @ObservationIgnored private var sockets: [ObjectIdentifier: HTTPConnection] = [:]
    @ObservationIgnored private var lastSent: String?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private let page = Bundle.main.url(forResource: "remote", withExtension: "html").flatMap { try? Data(contentsOf: $0) } ?? Data()

    init(model: AppModel) {
        self.model = model
        pairing = RemotePairing(sessionToken: model.settings.remoteSession)
        address = Self.localAddress()
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.address = Self.localAddress() }
        }
        pathMonitor.start(queue: DispatchQueue(label: "app.eyeline.remote.path"))
        apply()
    }

    var isOn: Bool {
        get { model.settings.remoteEnabled }
        set {
            model.settings.remoteEnabled = newValue
            apply()
        }
    }

    /// The address the QR code holds while no phone is paired.
    var pairingURL: String? {
        guard case .listening(let port) = state, let address, let code = pairing.pairingCode else { return nil }
        return "http://\(address):\(port)/pair/\(code)"
    }

    /// Forgets the paired phone and closes its connection. A new code is shown for the next one.
    func disconnect() {
        pairing.disconnect()
        model.settings.remoteSession = nil
        for socket in sockets.values { socket.close() }
        sockets = [:]
        connectedPhones = []
    }

    private func apply() {
        guard model.settings.remoteEnabled else {
            listener?.stop()
            listener = nil
            timer?.invalidate()
            timer = nil
            sockets = [:]
            connectedPhones = []
            state = .off
            return
        }
        guard listener == nil else { return }
        start(port: model.settings.remotePort.flatMap { UInt16(exactly: $0) })
    }

    private func start(port: UInt16?) {
        state = .starting
        let listener = HTTPListener(scope: .localNetwork) { [weak self] request, connection in
            self?.handle(request, on: connection) ?? .text("Eyeline is not ready.", status: 503)
        }
        self.listener = listener
        listener.start(port: port) { [weak self] result in
            guard let self, self.listener === listener else { return }
            switch result {
            case .success(let actual):
                self.model.settings.remotePort = Int(actual)
                self.state = .listening(port: actual)
                self.startBroadcasting()
            case .failure(let error):
                if port != nil, case .posix(.EADDRINUSE) = error {
                    self.start(port: nil)
                } else {
                    self.listener = nil
                    self.state = .failed(error.localizedDescription)
                }
            }
        }
    }

    private func handle(_ request: HTTPRequest, on connection: HTTPConnection) -> HTTPResponse {
        guard case .listening(let port) = state else { return .text("Phone Remote is off.", status: 503) }
        switch RemoteRouter(port: port, page: page).route(request, pairing: pairing) {
        case .respond(let response):
            return response
        case .paired(let token, let response):
            pairing = RemotePairing(sessionToken: token)
            model.settings.remoteSession = token
            return response
        case .upgrade(let response):
            let id = ObjectIdentifier(connection)
            sockets[id] = connection
            updateConnected()
            connection.becomeWebSocket { [weak self] text in
                self?.receive(text)
            } onClose: { [weak self] in
                self?.sockets[id] = nil
                self?.updateConnected()
            }
            lastSent = nil
            return response
        }
    }

    private func receive(_ text: String) {
        guard let command = RemoteMessage.command(from: text) else { return }
        try? model.control(command)
        broadcast()
    }

    private func updateConnected() {
        connectedPhones = sockets.values.map(\.peerAddress).sorted()
    }

    /// Sends the prompter's state to connected phones whenever it changes, checked a few times a second.
    private func startBroadcasting() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.broadcast() }
        }
    }

    private func broadcast() {
        guard !sockets.isEmpty else { return }
        let state = RemoteMessage.state(model.prompterState, scriptTitle: model.draft?.title).encodedString
        guard state != lastSent else { return }
        lastSent = state
        for socket in sockets.values { socket.send(text: state) }
    }

    #if DEBUG
    /// For screenshots of Settings with a phone paired, without a phone.
    func simulatePairedPhone() {
        let token = Secret.token()
        pairing = RemotePairing(sessionToken: token)
        model.settings.remoteSession = token
        connectedPhones = ["192.168.1.23"]
    }
    #endif

    /// The Mac's IPv4 address on Wi-Fi or Ethernet: a private address on an interface that is up, preferring en0.
    nonisolated static func localAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var candidates: [(name: String, address: String)] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard let socketAddress = interface.ifa_addr, socketAddress.pointee.sa_family == UInt8(AF_INET),
                  interface.ifa_flags & UInt32(IFF_UP) != 0, interface.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(socketAddress, socklen_t(socketAddress.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let address = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let name = String(cString: interface.ifa_name)
            guard name.hasPrefix("en"), !address.hasPrefix("169.254.") else { continue }
            candidates.append((name, address))
        }
        return candidates.sorted { $0.name < $1.name }.first?.address
    }
}
