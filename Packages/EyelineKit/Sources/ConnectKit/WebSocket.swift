import CryptoKit
import Foundation

/// The server side of RFC 6455: the opening handshake, and frames in and out.
public enum WebSocket {
    public enum Message: Equatable, Sendable {
        case text(String)
        case binary(Data)
        case ping(Data)
        case pong(Data)
        case close(code: UInt16?)
    }

    public enum Opcode: UInt8, Sendable {
        case continuation = 0, text = 1, binary = 2, close = 8, ping = 9, pong = 10
    }

    /// Close codes this server sends.
    public enum CloseCode: UInt16, Sendable {
        case normal = 1000
        case goingAway = 1001
        case protocolError = 1002
        case tooBig = 1009
        case policyViolation = 1008
    }

    public static func acceptKey(for key: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
        return Data(digest).base64EncodedString()
    }

    /// The 101 response that accepts `request` as a WebSocket, or nil when it is not a valid opening handshake.
    public static func handshake(for request: HTTPRequest) -> HTTPResponse? {
        guard request.method == "GET",
              request.headers["Upgrade"]?.lowercased() == "websocket",
              request.headers["Connection"]?.lowercased().split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces) == "upgrade" }) == true,
              request.headers["Sec-WebSocket-Version"] == "13",
              let key = request.headers["Sec-WebSocket-Key"], Data(base64Encoded: key)?.count == 16 else { return nil }
        return HTTPResponse(status: 101, headers: HTTPHeaders([
            ("Upgrade", "websocket"),
            ("Connection", "Upgrade"),
            ("Sec-WebSocket-Accept", acceptKey(for: key)),
        ]))
    }

    /// A frame from this server: never masked, never fragmented.
    public static func frame(_ message: Message) -> Data {
        let (opcode, payload): (Opcode, Data) = switch message {
        case .text(let text): (.text, Data(text.utf8))
        case .binary(let data): (.binary, data)
        case .ping(let data): (.ping, data)
        case .pong(let data): (.pong, data)
        case .close(let code): (.close, code.map { Data([UInt8($0 >> 8), UInt8($0 & 0xff)]) } ?? Data())
        }
        var frame = Data([0x80 | opcode.rawValue])
        switch payload.count {
        case ..<126: frame.append(UInt8(payload.count))
        case ..<65_536: frame.append(contentsOf: [126, UInt8(payload.count >> 8), UInt8(payload.count & 0xff)])
        default:
            frame.append(127)
            frame.append(contentsOf: (0..<8).map { UInt8(truncatingIfNeeded: UInt64(payload.count) >> (56 - $0 * 8)) })
        }
        return frame + payload
    }

    public enum DecodeError: Error, Equatable {
        /// The client broke the protocol, such as an unmasked frame. Close with 1002.
        case protocolError(String)
        /// A message larger than the limit. Close with 1009.
        case tooBig
    }

    /// Reads a client's frames as bytes arrive, joining fragments into whole messages.
    public struct Decoder: Sendable {
        public var maxMessageBytes = 64 * 1024
        private var buffer = Data()
        private var fragments: (opcode: Opcode, data: Data)?

        public init() {}

        public mutating func append(_ data: Data) throws(DecodeError) -> [Message] {
            buffer.append(data)
            var messages: [Message] = []
            while let message = try nextFrame() {
                if let message { messages.append(message) }
            }
            return messages
        }

        /// Nil when more bytes are needed; `.some(nil)` for a fragment that completed no message yet.
        private mutating func nextFrame() throws(DecodeError) -> Message?? {
            let bytes = [UInt8](buffer.prefix(14))
            guard bytes.count >= 2 else { return nil }
            let fin = bytes[0] & 0x80 != 0
            guard bytes[0] & 0x70 == 0 else { throw .protocolError("Reserved bits are set.") }
            guard let opcode = Opcode(rawValue: bytes[0] & 0x0f) else { throw .protocolError("Unknown opcode.") }
            guard bytes[1] & 0x80 != 0 else { throw .protocolError("Frames from a client must be masked.") }
            var length = UInt64(bytes[1] & 0x7f)
            var offset = 2
            if length == 126 {
                guard bytes.count >= 4 else { return nil }
                length = UInt64(bytes[2]) << 8 | UInt64(bytes[3])
                offset = 4
            } else if length == 127 {
                guard bytes.count >= 10 else { return nil }
                length = (2..<10).reduce(0) { $0 << 8 | UInt64(bytes[$1]) }
                offset = 10
            }
            guard length <= UInt64(maxMessageBytes) else { throw .tooBig }
            let isControl = opcode.rawValue >= 8
            if isControl, !fin || length > 125 { throw .protocolError("Control frames must be whole and short.") }
            guard buffer.count >= offset + 4 + Int(length) else { return nil }
            let start = buffer.startIndex
            let mask = [UInt8](buffer[(start + offset)..<(start + offset + 4)])
            var payload = [UInt8](buffer[(start + offset + 4)..<(start + offset + 4 + Int(length))])
            for index in payload.indices { payload[index] ^= mask[index % 4] }
            buffer.removeSubrange(start..<(start + offset + 4 + Int(length)))
            let data = Data(payload)

            switch opcode {
            case .ping: return .some(.ping(data))
            case .pong: return .some(.pong(data))
            case .close: return .some(.close(code: data.count >= 2 ? UInt16(data[data.startIndex]) << 8 | UInt16(data[data.startIndex + 1]) : nil))
            case .continuation:
                guard var pending = fragments else { throw .protocolError("A continuation frame with nothing to continue.") }
                pending.data.append(data)
                guard pending.data.count <= maxMessageBytes else { throw .tooBig }
                if !fin {
                    fragments = pending
                    return .some(nil)
                }
                fragments = nil
                return .some(try Self.message(pending.opcode, pending.data))
            case .text, .binary:
                guard fragments == nil else { throw .protocolError("A new message began before the last one ended.") }
                if !fin {
                    fragments = (opcode, data)
                    return .some(nil)
                }
                return .some(try Self.message(opcode, data))
            }
        }

        private static func message(_ opcode: Opcode, _ data: Data) throws(DecodeError) -> Message {
            if opcode == .text {
                guard let text = String(data: data, encoding: .utf8) else { throw .protocolError("Text is not UTF-8.") }
                return .text(text)
            }
            return .binary(data)
        }
    }
}
