import Foundation

public enum ProtobufWireError: Error, Equatable {
    case truncated
    case invalidTag
    case invalidLength
    case unsupportedWireType(UInt8)
    case integerOverflow
}

public struct ProtoWriter: Sendable {
    public private(set) var data = Data()
    public init() {}

    public mutating func field(_ number: Int, varint value: UInt64) {
        appendVarint(UInt64(number << 3))
        appendVarint(value)
    }

    public mutating func field(_ number: Int, int32 value: Int32) {
        field(number, varint: UInt64(bitPattern: Int64(value)))
    }

    public mutating func field(_ number: Int, string value: String) {
        field(number, bytes: Data(value.utf8))
    }

    public mutating func field(_ number: Int, bytes value: Data) {
        appendVarint(UInt64((number << 3) | 2))
        appendVarint(UInt64(value.count))
        data.append(value)
    }

    /// Encodes a protobuf fixed64 field. Used by the emulator controller's
    /// GPS state, whose latitude/longitude/altitude values are doubles.
    public mutating func field(_ number: Int, double value: Double) {
        appendVarint(UInt64((number << 3) | 1))
        var bits = value.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
    }

    public mutating func field(_ number: Int, message value: Data) {
        field(number, bytes: value)
    }

    public mutating func appendVarint(_ value: UInt64) {
        var value = value
        while value >= 0x80 {
            data.append(UInt8(value & 0x7f) | 0x80)
            value >>= 7
        }
        data.append(UInt8(value & 0x7f))
    }
}

public struct ProtoReader: Sendable {
    private let data: Data
    private var offset: Int

    public init(_ data: Data) {
        self.data = data
        offset = data.startIndex
    }

    public var isAtEnd: Bool { offset >= data.endIndex }

    public mutating func next() throws -> (field: Int, wireType: UInt8, value: Data) {
        guard !isAtEnd else { throw ProtobufWireError.truncated }
        let tag = try readVarint()
        let field = Int(tag >> 3)
        let wire = UInt8(tag & 7)
        guard (1...0x1fff_ffff).contains(field) else { throw ProtobufWireError.invalidTag }
        switch wire {
        case 0:
            let start = offset
            _ = try readVarint()
            return (field, wire, data.subdata(in: start..<offset))
        case 1:
            return (field, wire, try readBytes(count: 8))
        case 2:
            let length = try readVarint()
            guard length <= UInt64(data.endIndex - offset) else { throw ProtobufWireError.invalidLength }
            return (field, wire, try readBytes(count: Int(length)))
        case 5:
            return (field, wire, try readBytes(count: 4))
        default:
            throw ProtobufWireError.unsupportedWireType(wire)
        }
    }

    public static func decodeVarint(_ value: Data) throws -> UInt64 {
        var reader = ProtoReader(value)
        let result = try reader.readVarint()
        guard reader.isAtEnd else { throw ProtobufWireError.invalidLength }
        return result
    }

    private mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard offset < data.endIndex else { throw ProtobufWireError.truncated }
            let byte = data[offset]
            offset += 1
            if shift == 63 && byte > 1 { throw ProtobufWireError.integerOverflow }
            result |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return result }
        }
        throw ProtobufWireError.integerOverflow
    }

    private mutating func readBytes(count: Int) throws -> Data {
        guard count >= 0, count <= data.endIndex - offset else { throw ProtobufWireError.truncated }
        defer { offset += count }
        return data.subdata(in: offset..<(offset + count))
    }
}

public enum EmulatorProto {
    public struct Empty: Sendable {
        public init() {}
        public var encoded: Data { Data() }
    }

    public struct ImageTransport: Sendable, Equatable {
        public var channel: Int32 = 0
        public var handle = ""
        public init(channel: Int32 = 0, handle: String = "") { self.channel = channel; self.handle = handle }
        public var encoded: Data {
            var w = ProtoWriter(); if channel != 0 { w.field(1, int32: channel) }; if !handle.isEmpty { w.field(2, string: handle) }; return w.data
        }
    }

    public struct ImageFormat: Sendable, Equatable {
        public var format: Int32 = 0
        public var width: Int32 = 0
        public var height: Int32 = 0
        public var display: Int32 = 0
        public var transport = ImageTransport()
        public init(format: Int32 = 0, width: Int32 = 0, height: Int32 = 0, display: Int32 = 0, transport: ImageTransport = .init()) { self.format = format; self.width = width; self.height = height; self.display = display; self.transport = transport }
        public var encoded: Data {
            var w = ProtoWriter(); if format != 0 { w.field(1, int32: format) }; if width != 0 { w.field(3, int32: width) }; if height != 0 { w.field(4, int32: height) }; if display != 0 { w.field(5, int32: display) }; if transport.channel != 0 || !transport.handle.isEmpty { w.field(6, message: transport.encoded) }; return w.data
        }
    }

    public struct Touch: Sendable, Equatable {
        public var x: Int32; public var y: Int32; public var identifier: Int32; public var pressure: Int32
        public init(x: Int32, y: Int32, identifier: Int32, pressure: Int32) { self.x=x; self.y=y; self.identifier=identifier; self.pressure=pressure }
        public var encoded: Data { var w=ProtoWriter(); w.field(1,int32:x); w.field(2,int32:y); w.field(3,int32:identifier); w.field(4,int32:pressure); return w.data }
    }

    public struct TouchEvent: Sendable, Equatable {
        public var touches: [Touch]; public init(touches: [Touch]) { self.touches=touches }
        public var encoded: Data { var w=ProtoWriter(); for t in touches { w.field(1,message:t.encoded) }; return w.data }
    }

    public struct KeyboardEvent: Sendable, Equatable {
        public var codeType: Int32 = 0; public var eventType: Int32 = 2; public var keyCode: Int32 = 0; public var key = ""; public var text = ""
        public init(key: String = "", eventType: Int32 = 2, codeType: Int32 = 0, keyCode: Int32 = 0, text: String = "") { self.key=key; self.eventType=eventType; self.codeType=codeType; self.keyCode=keyCode; self.text=text }
        public var encoded: Data { var w=ProtoWriter(); if codeType != 0 { w.field(1,int32:codeType) }; if eventType != 0 { w.field(2,int32:eventType) }; if keyCode != 0 { w.field(3,int32:keyCode) }; if !key.isEmpty { w.field(4,string: key) }; if !text.isEmpty { w.field(5,string: text) }; return w.data }
    }

    public struct ClipData: Sendable, Equatable { public var text: String; public init(text: String) { self.text=text }; public var encoded: Data { var w=ProtoWriter(); if !text.isEmpty { w.field(1,string: text) }; return w.data } }

    public struct GpsState: Sendable, Equatable {
        public var latitude: Double
        public var longitude: Double
        public var altitude: Double
        public init(latitude: Double, longitude: Double, altitude: Double = 0) {
            self.latitude = latitude; self.longitude = longitude; self.altitude = altitude
        }
        init?(coordinates: String) {
            let parts = coordinates.split(separator: ",", omittingEmptySubsequences: false)
                .map { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            guard (2...3).contains(parts.count), let lat = parts[0], let lon = parts[1],
                  (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
            let alt: Double? = parts.count == 3 ? parts[2] : 0
            guard let alt, alt.isFinite else { return nil }
            self.init(latitude: lat, longitude: lon, altitude: alt)
        }

        public var encoded: Data {
            var w = ProtoWriter()
            // emulator_controller.proto: 1 is passiveUpdate, 4 and 5 are speed and bearing.
            w.field(2, double: latitude)
            w.field(3, double: longitude)
            w.field(6, double: altitude)
            return w.data
        }
    }
}
