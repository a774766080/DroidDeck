import Foundation

public enum HTTP2FrameType: UInt8, Sendable {
    case data = 0, headers = 1, rstStream = 3, settings = 4
    case ping = 6, goAway = 7, windowUpdate = 8, continuation = 9
}

public enum HTTP2CodecError: Error, Equatable {
    case truncated, unknownFrameType(UInt8), invalidCompression(UInt8), messageTooLarge
}

public struct HTTP2Frame: Sendable, Equatable {
    public var type: HTTP2FrameType
    public var flags: UInt8
    public var streamID: UInt32
    public var payload: Data

    public init(type: HTTP2FrameType, flags: UInt8 = 0, streamID: UInt32 = 0, payload: Data = Data()) {
        self.type = type
        self.flags = flags
        self.streamID = streamID
        self.payload = payload
    }

    public var encoded: Data {
        get throws {
            guard payload.count <= 0xFFFFFF else { throw HTTP2CodecError.messageTooLarge }
            var data = Data()
            withUnsafeBytes(of: UInt32(payload.count).bigEndian) { data.append(contentsOf: $0.dropFirst()) }
            data.append(type.rawValue)
            data.append(flags)
            withUnsafeBytes(of: (streamID & 0x7fff_ffff).bigEndian) { data.append(contentsOf: $0) }
            data.append(payload)
            return data
        }
    }

    public static func decode(_ data: Data) throws -> (frame: HTTP2Frame, consumed: Int) {
        guard data.count >= 9 else { throw HTTP2CodecError.truncated }
        let i = data.startIndex
        let length = Int(data[i]) << 16 | Int(data[i + 1]) << 8 | Int(data[i + 2])
        guard data.count >= 9 + length else { throw HTTP2CodecError.truncated }
        guard let type = HTTP2FrameType(rawValue: data[i + 3]) else {
            throw HTTP2CodecError.unknownFrameType(data[i + 3])
        }
        let rawID = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 5, as: UInt32.self) }
        let frame = HTTP2Frame(
            type: type, flags: data[i + 4], streamID: UInt32(bigEndian: rawID) & 0x7fff_ffff,
            payload: data.subdata(in: (i + 9)..<(i + 9 + length))
        )
        return (frame, 9 + length)
    }
}

public enum HPACK {
    // Uncompressed literal strings have a 7-bit length prefix, followed by
    // base-128 continuation bytes when the prefix is saturated.
    private static func appendString(_ string: String, to data: inout Data) {
        let length = string.utf8.count
        data.append(UInt8(min(length, 127)))
        if length >= 127 {
            var rest = length - 127
            while rest >= 128 {
                data.append(UInt8(rest & 127) | 128)
                rest >>= 7
            }
            data.append(UInt8(rest))
        }
        data.append(contentsOf: string.utf8)
    }

    public static func literalHeader(name: String, value: String) -> Data {
        var data = Data([name == "authorization" ? 0x10 : 0x00])
        appendString(name, to: &data)
        appendString(value, to: &data)
        return data
    }

    public static func requestHeaders(path: String, authority: String = "127.0.0.1", token: String? = nil) -> Data {
        var data = Data([0x83, 0x86]) // POST, http
        data.append(literalHeader(name: ":path", value: path))
        data.append(literalHeader(name: ":authority", value: authority))
        data.append(literalHeader(name: "content-type", value: "application/grpc+proto"))
        data.append(literalHeader(name: "te", value: "trailers"))
        if let token {
            data.append(literalHeader(name: "authorization", value: "Bearer " + token))
        }
        return data
    }
}

public enum GRPCCodec {
    public static let preface = Data("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8)
    public static let maxMessageBytes = 32 * 1024 * 1024

    public static func envelope(_ message: Data) throws -> Data {
        guard message.count <= maxMessageBytes else { throw HTTP2CodecError.messageTooLarge }
        var data = Data([0])
        withUnsafeBytes(of: UInt32(message.count).bigEndian) { data.append(contentsOf: $0) }
        data.append(message)
        return data
    }

    public static func messages(from data: Data) throws -> [Data] {
        var decoder = Decoder()
        let messages = try decoder.append(data)
        try decoder.finish()
        return messages
    }

    /// Keep one decoder per stream. An HTTP/2 DATA frame can split a gRPC
    /// length prefix or carry several messages, including empty responses.
    public struct Decoder: Sendable {
        private var pending = Data()
        public init() {}

        public mutating func append(_ chunk: Data) throws -> [Data] {
            pending.append(chunk)
            var result = [Data]()
            while pending.count >= 5 {
                let i = pending.startIndex
                guard pending[i] == 0 else { throw HTTP2CodecError.invalidCompression(pending[i]) }
                let raw = pending.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 1, as: UInt32.self) }
                let length = Int(UInt32(bigEndian: raw))
                guard length <= maxMessageBytes else { throw HTTP2CodecError.messageTooLarge }
                guard pending.count >= 5 + length else { break }
                result.append(pending.subdata(in: (i + 5)..<(i + 5 + length)))
                pending.removeFirst(5 + length)
            }
            return result
        }

        public func finish() throws {
            guard pending.isEmpty else { throw HTTP2CodecError.truncated }
        }
    }
}
