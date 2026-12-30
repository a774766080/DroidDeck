import Foundation
import Network

public enum TransportError: LocalizedError, Equatable {
    case unavailable, malformed, timeout, identity, authentication, noFrame, status(Int)

    public var errorDescription: String? {
        switch self {
        case .unavailable: return "模拟器连接已断开"
        case .malformed: return "收到无效的模拟器响应"
        case .timeout: return "模拟器响应超时"
        case .identity: return "无法确认实例与控制端口的对应关系"
        case .authentication: return "模拟器鉴权失败"
        case .noFrame: return "等待模拟器画面"
        case .status(12): return "此模拟器不支持该操作"
        case .status(let code): return "模拟器请求失败（gRPC \(code)）"
        }
    }
}

private extension Data {
    func uint32(at offset: Int = 0) -> UInt32 {
        UInt32(bigEndian: withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })
    }

    static func word(_ value: UInt32) -> Data {
        Swift.withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
}

/// A single, authenticated loopback connection. All mutable state and NW callbacks
/// are confined to queue. A stream is never replayed after a transport error.
final class HTTP2Connection: @unchecked Sendable {
    typealias Responses = AsyncThrowingStream<Data, Error>

    private final class Call {
        let output: Responses.Continuation
        var decoder = GRPCCodec.Decoder()
        var request: Data
        var window: Int
        var receivedHeaders = false
        var receivedMessage = false
        let streaming: Bool

        init(_ output: Responses.Continuation, request: Data, window: Int, streaming: Bool) {
            self.output = output
            self.request = request
            self.window = window
            self.streaming = streaming
        }
    }

    private let queue = DispatchQueue(label: "DroidDeck.grpc", qos: .userInitiated)
    private let socket: NWConnection
    private let authority: String
    private let token: String
    private var nextID: UInt32 = 1
    private var calls = [UInt32: Call]()
    private var remaining = 65535
    private var initialWindow = 65535
    private var headers = HPACK.Decoder()
    private var partial: HTTP2Frame?
    private var closed = false
    private var incoming = Data()
    /// Read cursor into `incoming`. Avoid `removeFirst`, which copies the
    /// entire remaining buffer for every HTTP/2 frame in large image streams.
    private var incomingOffset = 0
    private var consumed = 0

    init(port: UInt16, token: String) throws {
        guard port > 0, let endpoint = NWEndpoint.Port(rawValue: port), !token.isEmpty,
              token.utf8.count < 8192 else { throw TransportError.identity }
        self.token = token
        authority = "127.0.0.1:\(port)"
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        socket = NWConnection(host: "127.0.0.1", port: endpoint, using: NWParameters(tls: nil, tcp: tcp))
        socket.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled, .waiting: self?.fail(TransportError.unavailable)
            default: break
            }
        }
        socket.start(queue: queue)
        queue.async { [self] in
            // Disable push. Allow one full-size inline response in flight.
            var settings = Data([0, 2, 0, 0, 0, 0, 0, 4])
            settings.append(.word(8 * 1024 * 1024))
            send(GRPCCodec.preface)
            emit(.settings, payload: settings)
            emit(.windowUpdate, payload: .word(8 * 1024 * 1024 - 65535))
            receive()
        }
    }

    deinit { socket.cancel() }

    func close() {
        queue.async { [self] in fail(CancellationError()) }
    }

    private func fail(_ error: Error) {
        guard !closed else { return }
        closed = true
        socket.cancel()
        for call in calls.values { call.output.finish(throwing: error) }
        calls.removeAll()
    }

    private func send(_ data: Data) {
        socket.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.fail(TransportError.unavailable) }
        })
    }

    private func emit(_ type: HTTP2FrameType, id: UInt32 = 0, flags: UInt8 = 0, payload: Data = Data()) {
        do {
            try send(HTTP2Frame(type: type, flags: flags, streamID: id, payload: payload).encoded)
        } catch { fail(error) }
    }

    private func cancel(_ id: UInt32, _ error: Error) {
        guard let call = calls.removeValue(forKey: id) else { return }
        emit(.rstStream, id: id, payload: .word(8))
        call.output.finish(throwing: error)
    }

    func request(_ method: String, messages: [Data], streaming: Bool = false) -> Responses {
        Responses(bufferingPolicy: .bufferingNewest(streaming ? 1 : 2)) { output in
            queue.async { [self] in
                guard !closed, nextID < 0x7fff_ffff, calls.count < 32 else {
                    output.finish(throwing: TransportError.unavailable)
                    return
                }
                let id = nextID
                nextID += 2
                var body = Data()
                do {
                    for message in messages { body.append(try GRPCCodec.envelope(message)) }
                } catch {
                    output.finish(throwing: error)
                    return
                }
                let call = Call(output, request: body, window: initialWindow, streaming: streaming)
                calls[id] = call
                output.onTermination = { [weak self] _ in
                    self?.queue.async { [weak self] in self?.cancel(id, CancellationError()) }
                }
                let path = "/android.emulation.control.EmulatorController/" + method
                let block = HPACK.requestHeaders(path: path, authority: authority, token: token)
                emit(.headers, id: id, flags: 4, payload: block)
                flush(id)
                queue.asyncAfter(deadline: .now() + (streaming ? 15 : 5)) { [weak self] in
                    guard let call = self?.calls[id], !(call.streaming && call.receivedMessage) else { return }
                    self?.cancel(id, TransportError.timeout)
                }
            }
        }
    }

    private func flush(_ id: UInt32) {
        guard let call = calls[id] else { return }
        while !call.request.isEmpty {
            let size = min(remaining, call.window, 16384, call.request.count)
            guard size > 0 else { break }
            let bytes = call.request.prefix(size)
            call.request.removeFirst(size)
            remaining -= size
            call.window -= size
            emit(.data, id: id, flags: call.request.isEmpty ? 1 : 0, payload: bytes)
        }
    }

    private func receive() {
        guard !closed else { return }
        socket.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, eof, error in
            guard let self, !closed else { return }
            do {
                if let data {
                    incoming.append(data)
                    while incoming.count - incomingOffset >= 9 {
                        let rawLength = incoming.withUnsafeBytes {
                            $0.loadUnaligned(fromByteOffset: self.incomingOffset, as: UInt32.self)
                        }
                        let length = Int(UInt32(bigEndian: rawLength) >> 8)
                        guard length <= 16384 else { throw TransportError.malformed }
                        let frameSize = length + 9
                        guard incoming.count - incomingOffset >= frameSize else { break }
                        let end = incomingOffset + frameSize
                        let bytes = Data(incoming[incomingOffset..<end])
                        incomingOffset = end
                        try process(HTTP2Frame.decode(bytes).frame)
                    }
                    // Compact occasionally to retain capacity without paying a
                    // full-buffer move for each small frame.
                    if incomingOffset == incoming.count {
                        incoming.removeAll(keepingCapacity: true)
                        incomingOffset = 0
                    } else if incomingOffset >= 65_536 && incomingOffset * 2 >= incoming.count {
                        incoming = Data(incoming[incomingOffset...])
                        incomingOffset = 0
                    }
                }
                if eof || error != nil { throw TransportError.unavailable }
                receive()
            } catch { fail(error) }
        }
    }

    private func process(_ frame: HTTP2Frame) throws {
        let id = frame.streamID
        let bytes = frame.payload
        let flags = frame.flags
        guard partial == nil || frame.type == .continuation else { throw TransportError.malformed }
        switch frame.type {
        case .settings:
            guard id == 0, bytes.count % 6 == 0 else { throw TransportError.malformed }
            if flags & 1 != 0 { return }
            for offset in stride(from: 0, to: bytes.count, by: 6) {
                let key = Int(bytes[offset]) * 256 + Int(bytes[offset + 1])
                let value = Int(bytes.uint32(at: offset + 2))
                if key == 4 {
                    guard value <= Int(Int32.max) else { throw TransportError.malformed }
                    for call in calls.values { call.window += value - initialWindow }
                    initialWindow = value
                }
            }
            emit(.settings, flags: 1)
            for key in calls.keys { flush(key) }
        case .windowUpdate:
            guard bytes.count == 4 else { throw TransportError.malformed }
            let credit = Int(bytes.uint32() & 0x7fff_ffff)
            guard credit > 0 else { throw TransportError.malformed }
            if id == 0 {
                remaining += credit
                guard remaining <= Int(Int32.max) else { throw TransportError.malformed }
                for key in calls.keys { flush(key) }
            } else if let call = calls[id] {
                call.window += credit
                guard call.window <= Int(Int32.max) else { throw TransportError.malformed }
                flush(id)
            }
        case .ping:
            guard bytes.count == 8, id == 0 else { throw TransportError.malformed }
            if flags & 1 == 0 { emit(.ping, flags: 1, payload: bytes) }
        case .goAway:
            throw TransportError.unavailable
        case .rstStream:
            calls.removeValue(forKey: id)?.output.finish(throwing: TransportError.unavailable)
        case .headers, .continuation:
            var block: HTTP2Frame
            if frame.type == .headers {
                block = frame
                block.payload = try unpad(frame)
            } else {
                guard var previous = partial, previous.streamID == id else { throw TransportError.malformed }
                previous.payload.append(bytes)
                block = previous
            }
            guard block.payload.count <= 65536 else { throw TransportError.malformed }
            if flags & 4 == 0 {
                partial = block
                return
            }
            partial = nil
            let fields = try headers.decode(block.payload)
            guard let call = calls[id] else { return }
            if !call.receivedHeaders {
                guard fields[":status"] == "200", fields["content-type"]?.hasPrefix("application/grpc") == true
                else { throw TransportError.malformed }
                call.receivedHeaders = true
            }
            if block.flags & 1 != 0 {
                guard let value = fields["grpc-status"], let status = Int(value) else { throw TransportError.malformed }
                try call.decoder.finish()
                calls.removeValue(forKey: id)
                switch status {
                case 0: call.output.finish()
                case 7, 16: call.output.finish(throwing: TransportError.authentication)
                case 9: call.output.finish(throwing: TransportError.noFrame)
                default: call.output.finish(throwing: TransportError.status(status))
                }
            }
        case .data:
            consumed += bytes.count
            if consumed >= 512 * 1024 {
                emit(.windowUpdate, payload: .word(UInt32(consumed)))
                consumed = 0
            }
            guard let call = calls[id] else { return }
            guard call.receivedHeaders, flags & 1 == 0 else { throw TransportError.malformed }
            if !bytes.isEmpty { emit(.windowUpdate, id: id, payload: .word(UInt32(bytes.count))) }
            for message in try call.decoder.append(unpad(frame)) {
                guard call.streaming || !call.receivedMessage else { throw TransportError.malformed }
                call.receivedMessage = true
                call.output.yield(message)
            }
        }
    }

    private func unpad(_ frame: HTTP2Frame) throws -> Data {
        let padded = frame.flags & 8 != 0
        let prefix = (padded ? 1 : 0) + (frame.type == .headers && frame.flags & 32 != 0 ? 5 : 0)
        let suffix = padded ? Int(frame.payload.first ?? 0) : 0
        guard prefix + suffix <= frame.payload.count else { throw TransportError.malformed }
        return frame.payload.dropFirst(prefix).dropLast(suffix)
    }
}
