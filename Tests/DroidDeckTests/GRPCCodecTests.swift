@testable import DroidDeckCore
import Foundation
import Testing

@Suite("gRPC wire codec")
struct GRPCCodecTests {
    @Test("Proto varint and length-delimited fields round trip")
    func protobufRoundTrip() throws {
        var writer = ProtoWriter()
        writer.field(1, varint: 300)
        writer.field(2, string: "你好")
        var reader = ProtoReader(writer.data)
        let first = try reader.next()
        #expect(first.field == 1)
        #expect(try ProtoReader.decodeVarint(first.value) == 300)
        let second = try reader.next()
        #expect(second.field == 2)
        #expect(String(data: second.value, encoding: .utf8) == "你好")
        #expect(reader.isAtEnd)
    }

    @Test("Emulator messages use the controller proto field numbers")
    func emulatorMessages() throws {
        let image = EmulatorProto.ImageFormat(
            format: 1, width: 720, height: 1280,
            transport: .init(channel: 1, handle: "file:///tmp/frame.rgba")
        )
        var reader = ProtoReader(image.encoded)
        for expected in [1, 3, 4, 6] {
            #expect(try reader.next().field == expected)
        }
        let touch = EmulatorProto.TouchEvent(touches: [.init(x: 12, y: 34, identifier: 0, pressure: 1)])
        #expect(!touch.encoded.isEmpty)
        let multi = PlayerInput.touches([
            .init(x: 12, y: 34, id: 0, pressure: 512),
            .init(x: 56, y: 78, id: 1, pressure: 0)
        ]).encoded
        var outer = ProtoReader(multi)
        let touchField = try outer.next()
        #expect(touchField.field == 2)
        var touchEvent = ProtoReader(touchField.value)
        #expect(try touchEvent.next().field == 1)
        #expect(try touchEvent.next().field == 1)
        let key = EmulatorProto.KeyboardEvent(key: "GoHome", eventType: 2)
        #expect(!key.encoded.isEmpty)
        let control = PlayerInput.keyDown("Control").encoded
        var controlReader = ProtoReader(control)
        let controlEnvelope = try controlReader.next()
        var controlEvent = ProtoReader(controlEnvelope.value)
        var controlFields: [Int: Data] = [:]
        while !controlEvent.isAtEnd {
            let field = try controlEvent.next()
            controlFields[field.field] = field.value
        }
        #expect(try ProtoReader.decodeVarint(controlFields[1] ?? Data()) == 4)
        #expect(try ProtoReader.decodeVarint(controlFields[3] ?? Data()) == 59)
        // Event type 0 is the protobuf default and is intentionally omitted.
        #expect(controlFields[2] == nil)
    }

    @Test("MMAP 空 image 从已校验的侧通道读取并拒绝错误容量")
    func mmapFrame() throws {
        var image = ProtoWriter()
        image.field(1, message: EmulatorProto.ImageFormat(format: 1, width: 2, height: 1,
                                                          transport: .init(channel: 1, handle: "file:///tmp/frame")).encoded)
        image.field(5, varint: 7)
        let pixels = Data([1, 2, 3, 4, 5, 6, 7, 8])
        let frame = try EmulatorFrame(image.data, sideChannel: pixels)
        #expect(frame.width == 2 && frame.height == 1 && frame.sequence == 7)
        #expect(frame.pixels == pixels)
        #expect(throws: TransportError.self) {
            _ = try EmulatorFrame(image.data, sideChannel: Data([1, 2, 3]))
        }
        var inline = image
        inline.field(4, bytes: pixels)
        #expect(try EmulatorFrame(inline.data).pixels == pixels)
    }

    @Test("HTTP/2 frame supports partial decode and stream id masking")
    func http2Frame() throws {
        let frame = HTTP2Frame(type: .data, flags: 1, streamID: 0x8000_0003, payload: Data([1, 2, 3]))
        let encoded = try frame.encoded
        #expect(encoded.count == 12)
        #expect(throws: HTTP2CodecError.self) { try HTTP2Frame.decode(Data(encoded.prefix(5))) }
        let decoded = try HTTP2Frame.decode(encoded)
        #expect(decoded.frame == HTTP2Frame(type: .data, flags: 1, streamID: 3, payload: Data([1, 2, 3])))
    }

    @Test("gRPC envelopes handle multiple messages and TCP chunk boundaries")
    func grpcEnvelope() throws {
        let first = try GRPCCodec.envelope(Data([1, 2, 3]))
        let second = try GRPCCodec.envelope(Data([4]))
        let combined = first + second
        #expect(try GRPCCodec.messages(from: combined) == [Data([1, 2, 3]), Data([4])])
        #expect(throws: HTTP2CodecError.self) { try GRPCCodec.messages(from: Data(first.dropLast())) }
    }

    @Test("HTTP/2 preface and gRPC request headers are deterministic")
    func requestHeaders() {
        #expect(GRPCCodec.preface.count == 24)
        let headers = HPACK.requestHeaders(path: "/android.emulation.control.EmulatorController/getStatus")
        #expect(headers.starts(with: Data([0x83, 0x86])))
        #expect(headers.dropFirst(2).starts(with: [0x00, 5] + Array(":path".utf8)))
        let credential = HPACK.literalHeader(name: "authorization", value: "Bearer abc==")
        #expect(credential.first == 0x10)
        #expect(credential.suffix(12) == Data("Bearer abc==".utf8))
        let longHeader = HPACK.literalHeader(name: "x", value: String(repeating: "a", count: 300))
        #expect(longHeader.starts(with: [0, 1, 120, 127, 173, 1]))
    }

    @Test("Every split of a multi-message response preserves empty messages")
    func incrementalResponse() throws {
        let messages = [Data(), Data([0, 1, 2, 3]), Data()]
        let bytes = try messages.map { try GRPCCodec.envelope($0) }.reduce(Data(), +)
        for cut in 0...bytes.count {
            var decoder = GRPCCodec.Decoder()
            let first = try decoder.append(bytes.prefix(cut))
            let second = try decoder.append(bytes.dropFirst(cut))
            try decoder.finish()
            #expect(first + second == messages)
        }
    }

    @Test("Malformed prefixes fail without allocating the advertised length")
    func malformedMessages() {
        #expect(throws: HTTP2CodecError.messageTooLarge) {
            try GRPCCodec.messages(from: Data([0, 255, 255, 255, 255]))
        }
        #expect(throws: HTTP2CodecError.invalidCompression(1)) {
            try GRPCCodec.messages(from: Data([1, 0, 0, 0, 0]))
        }
        for bytes: [UInt8] in [[0], [8, 128], [15], [10, 2, 1], [8] + Array(repeating: 255, count: 10)] {
            var reader = ProtoReader(Data(bytes))
            #expect(throws: ProtobufWireError.self) { try reader.next() }
        }
    }

    @Test("Nonzero Data indices work for Protobuf, HTTP/2 and gRPC")
    func slices() throws {
        let payload = Data([9, 8, 0xac, 2]).dropFirst()
        var reader = ProtoReader(payload)
        #expect(try ProtoReader.decodeVarint(reader.next().value) == 300)
        let envelope = try GRPCCodec.envelope(payload)
        let frame = HTTP2Frame(type: .data, streamID: 1, payload: envelope)
        let bytes = try Data([9]) + frame.encoded
        #expect(try HTTP2Frame.decode(bytes.dropFirst()).frame == frame)
        #expect(try GRPCCodec.messages(from: (Data([0]) + envelope).dropFirst()) == [payload])
    }

    @Test("GPS 坐标按内置协议的字段 2、3、6 编码，拒绝错位和非有限输入")
    func gpsEncoding() throws {
        let gps = try #require(EmulatorProto.GpsState(coordinates: "1.25, -2.5, 30"))
        #expect(EmulatorProto.GpsState(coordinates: "90,180")?.altitude == 0)
        for bad in ["91,0", "0,181", "1,,3", "1,a,3", "1,2,nan", "1,2,3,4", "1,2,"] {
            #expect(EmulatorProto.GpsState(coordinates: bad) == nil)
        }
        var reader = ProtoReader(gps.encoded)
        for (number, value) in [(2, 1.25), (3, -2.5), (6, 30.0)] {
            let item = try reader.next()
            #expect(item.field == number)
            #expect(item.wireType == 1)
            #expect(item.value == withUnsafeBytes(of: value.bitPattern.littleEndian) { Data($0) })
        }
        #expect(reader.isAtEnd)
    }
}
