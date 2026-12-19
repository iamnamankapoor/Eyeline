import ConnectKit
import Foundation
import Network

/// Where a listener accepts connections from.
nonisolated enum ListenScope: Sendable {
    /// 127.0.0.1 only: programs on this Mac.
    case thisMac
    /// Every interface, for devices on the local network.
    case localNetwork
}

/// A small HTTP/1.1 server on Network.framework. Each connection carries one request, except one that the handler
/// upgrades to a ConnectKit.WebSocket. Requests are handed to the main actor; sockets are read and written on a private queue.
nonisolated final class HTTPListener: @unchecked Sendable {
    typealias Handler = @MainActor @Sendable (HTTPRequest, HTTPConnection) -> HTTPResponse

    private let scope: ListenScope
    private let handler: Handler
    private let queue = DispatchQueue(label: "app.eyeline.listener")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: HTTPConnection] = [:]
    private static let maxConnections = 32

    init(scope: ListenScope, handler: @escaping Handler) {
        self.scope = scope
        self.handler = handler
    }

    /// Starts listening on `port`, or on a port the system picks when it is nil. Calls `completion` on the main actor
    /// once with the port, or with the error, such as EADDRINUSE when the port is taken.
    func start(port: UInt16?, completion: @escaping @MainActor @Sendable (Result<UInt16, NWError>) -> Void) {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let nwPort = port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any
        let listener: NWListener
        do {
            switch scope {
            case .thisMac:
                parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
                listener = try NWListener(using: parameters)
            case .localNetwork:
                listener = try NWListener(using: parameters, on: nwPort)
            }
        } catch {
            let failure = error as? NWError ?? .posix(.EINVAL)
            DispatchQueue.main.async { completion(.failure(failure)) }
            return
        }
        // State changes arrive one at a time on `queue`; the first ready or failed is the answer.
        let reported = Flag()
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready:
                guard !reported.isSet, let port = listener?.port?.rawValue else { return }
                reported.isSet = true
                DispatchQueue.main.async { completion(.success(port)) }
            case .failed(let error):
                listener?.cancel()
                guard !reported.isSet else { return }
                reported.isSet = true
                self?.listener = nil
                DispatchQueue.main.async { completion(.failure(error)) }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        self.listener = listener
        listener.start(queue: queue)
    }

    func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
            for connection in connections.values { connection.close() }
            connections = [:]
        }
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < Self.maxConnections else {
            connection.cancel()
            return
        }
        let http = HTTPConnection(connection: connection, queue: queue, handler: handler) { [weak self] closed in
            self?.connections[ObjectIdentifier(closed)] = nil
        }
        connections[ObjectIdentifier(http)] = http
        http.start()
    }
}

/// A flag touched only on one serial queue.
nonisolated final class Flag: @unchecked Sendable {
    var isSet = false
}

/// One TCP connection: an HTTP request and its response, or, once upgraded, a WebSocket.
nonisolated final class HTTPConnection: @unchecked Sendable {
    /// Whether the other end is a program on this Mac.
    let isLoopback: Bool
    /// The address the other end connected from, for display.
    let peerAddress: String

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let handler: HTTPListener.Handler
    private let onClosed: (HTTPConnection) -> Void
    private var parser = HTTPRequestParser()
    private var socket: (decoder: ConnectKit.WebSocket.Decoder, onText: @MainActor @Sendable (String) -> Void, onClose: @MainActor @Sendable () -> Void)?
    private var closed = false
    private var idleTimer: DispatchSourceTimer?

    init(connection: NWConnection, queue: DispatchQueue, handler: @escaping HTTPListener.Handler, onClosed: @escaping (HTTPConnection) -> Void) {
        self.connection = connection
        self.queue = queue
        self.handler = handler
        self.onClosed = onClosed
        switch connection.endpoint {
        case .hostPort(let host, _):
            switch host {
            case .ipv4(let address): isLoopback = address.isLoopback; peerAddress = "\(address)"
            case .ipv6(let address): isLoopback = address.isLoopback; peerAddress = "\(address)"
            default: isLoopback = false; peerAddress = "\(host)"
            }
        default:
            isLoopback = false
            peerAddress = "\(connection.endpoint)"
        }
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        connection.start(queue: queue)
        // A request must arrive whole within 15 seconds.
        scheduleIdle(after: 15)
        receive()
    }

    /// Switches this connection to WebSocket messages once the 101 response is sent. Call from the handler.
    func becomeWebSocket(onText: @escaping @MainActor @Sendable (String) -> Void, onClose: @escaping @MainActor @Sendable () -> Void) {
        queue.async { [self] in
            socket = (ConnectKit.WebSocket.Decoder(), onText, onClose)
        }
    }

    func send(text: String) {
        queue.async { [self] in
            guard socket != nil, !closed else { return }
            connection.send(content: ConnectKit.WebSocket.frame(.text(text)), completion: .contentProcessed { [weak self] error in
                if error != nil { self?.close() }
            })
        }
    }

    func close() {
        queue.async { [self] in
            if socket != nil, !closed {
                connection.send(content: ConnectKit.WebSocket.frame(.close(code: ConnectKit.WebSocket.CloseCode.goingAway.rawValue)), isComplete: true, completion: .idempotent)
            }
            connection.cancel()
            finish()
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.consume(data) }
            if isComplete || error != nil {
                self.connection.cancel()
                self.finish()
            } else if !self.closed {
                self.receive()
            }
        }
    }

    private func consume(_ data: Data) {
        if socket != nil {
            consumeFrames(data)
            return
        }
        switch parser.append(data) {
        case .incomplete:
            break
        case .invalid(let response):
            respond(response)
        case .request(let request):
            idleTimer?.cancel()
            let leftover = parser.takeRemainder()
            let handler = self.handler
            DispatchQueue.main.async { [self] in
                let response = MainActor.assumeIsolated { handler(request, self) }
                queue.async { [self] in
                    respond(response)
                    if response.status == 101, !leftover.isEmpty { consumeFrames(leftover) }
                }
            }
        }
    }

    private func respond(_ response: HTTPResponse) {
        let upgrading = response.status == 101 && socket != nil
        connection.send(content: response.serialized(), completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            if upgrading {
                self.queue.async { self.keepAlive() }
            } else {
                self.connection.cancel()
                self.finish()
            }
        })
    }

    private func consumeFrames(_ data: Data) {
        guard var current = socket else { return }
        do {
            let messages = try current.decoder.append(data)
            socket?.decoder = current.decoder
            for message in messages {
                switch message {
                case .text(let text):
                    let onText = current.onText
                    DispatchQueue.main.async { MainActor.assumeIsolated { onText(text) } }
                case .ping(let payload):
                    connection.send(content: ConnectKit.WebSocket.frame(.pong(payload)), completion: .idempotent)
                case .close:
                    close()
                case .binary, .pong:
                    break
                }
            }
        } catch {
            let code: ConnectKit.WebSocket.CloseCode = error == .tooBig ? .tooBig : .protocolError
            connection.send(content: ConnectKit.WebSocket.frame(.close(code: code.rawValue)), isComplete: true, completion: .idempotent)
            close()
        }
    }

    /// Pings an open socket every 20 seconds, so a phone that went away is noticed and the Wi-Fi link stays up.
    private func keepAlive() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 20, repeating: 20)
        timer.setEventHandler { [weak self] in
            guard let self, !self.closed else { return }
            self.connection.send(content: ConnectKit.WebSocket.frame(.ping(Data())), completion: .contentProcessed { [weak self] error in
                if error != nil { self?.close() }
            })
        }
        idleTimer?.cancel()
        idleTimer = timer
        timer.resume()
    }

    private func scheduleIdle(after seconds: Double) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + seconds)
        timer.setEventHandler { [weak self] in
            guard let self, self.socket == nil else { return }
            self.connection.cancel()
            self.finish()
        }
        idleTimer = timer
        timer.resume()
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        idleTimer?.cancel()
        idleTimer = nil
        if let onClose = socket?.onClose {
            DispatchQueue.main.async { MainActor.assumeIsolated { onClose() } }
        }
        onClosed(self)
    }
}
