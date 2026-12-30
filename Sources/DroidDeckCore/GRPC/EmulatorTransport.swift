import Foundation
import Darwin

public struct EmulatorStatus: Sendable {
    public let version: String
    public let uptime: UInt64
    public let booted: Bool

    init(_ data: Data) throws {
        var reader = ProtoReader(data)
        var version = "", uptime: UInt64 = 0, booted = false
        while !reader.isAtEnd {
            let f = try reader.next()
            switch (f.field, f.wireType) {
            case (1, 2): version = String(data: f.value, encoding: .utf8) ?? ""
            case (2, 0): uptime = try ProtoReader.decodeVarint(f.value)
            case (3, 0): booted = try ProtoReader.decodeVarint(f.value) != 0
            default: break
            }
        }
        guard !version.isEmpty else { throw TransportError.malformed }
        self.version = version
        self.uptime = uptime
        self.booted = booted
    }
}

public struct EmulatorFrame: Sendable {
    public let width: Int
    public let height: Int
    public let rotation: Int
    public let pixels: Data
    public let sequence: UInt64

    init(_ data: Data) throws { try self.init(data, sideChannel: nil) }

    init(_ data: Data, sideChannel: Data?) throws {
        var reader = ProtoReader(data)
        var w: UInt64 = 0, h: UInt64 = 0, angle: UInt64 = 0, seq: UInt64 = 0, format: UInt64 = 0
        var pixels = Data()
        while !reader.isAtEnd {
            let f = try reader.next()
            switch (f.field, f.wireType) {
            case (1, 2):
                var image = ProtoReader(f.value)
                while !image.isAtEnd {
                    let field = try image.next()
                    switch (field.field, field.wireType) {
                    case (1, 0): format = try ProtoReader.decodeVarint(field.value)
                    case (2, 2):
                        var rotation = ProtoReader(field.value)
                        while !rotation.isAtEnd {
                            let item = try rotation.next()
                            if item.field == 1 && item.wireType == 0 { angle = try ProtoReader.decodeVarint(item.value) }
                        }
                    case (3, 0): w = try ProtoReader.decodeVarint(field.value)
                    case (4, 0): h = try ProtoReader.decodeVarint(field.value)
                    default: break
                    }
                }
            case (4, 2): pixels = f.value
            case (5, 0): seq = try ProtoReader.decodeVarint(f.value)
            default: break
            }
        }
        guard w != 0, h != 0 else { throw TransportError.noFrame }
        guard w <= 16384, h <= 16384, angle <= 3, format == 1 else { throw TransportError.malformed }
        guard let pixelCount = Int(exactly: w), let imageHeight = Int(exactly: h) else {
            throw TransportError.malformed
        }
        let area = pixelCount.multipliedReportingOverflow(by: imageHeight)
        let bytes = area.partialValue.multipliedReportingOverflow(by: 4)
        guard !area.overflow, !bytes.overflow else { throw TransportError.malformed }
        let expected = bytes.partialValue
        if pixels.isEmpty { pixels = sideChannel ?? Data() }
        guard pixels.count == expected else { throw TransportError.malformed }
        width = pixelCount
        height = imageHeight
        rotation = Int(angle)
        sequence = seq
        self.pixels = pixels
    }
}

public enum PlayerInput: Sendable, Equatable {
    case key(String)
    case keyDown(String)
    case keyUp(String)
    case text(String)
    case touch(x: Int32, y: Int32, pressure: Int32)
    case touches([TouchPoint])

    var encoded: Data {
        var writer = ProtoWriter()
        switch self {
        case .key(let key), .keyDown(let key), .keyUp(let key):
            let type: Int32
            switch self {
            case .keyDown: type = 0
            case .keyUp: type = 1
            default: type = 2
            }
            // The controller drops the named Control key on some images,
            // turning Ctrl+V into a literal v. Use the left Ctrl scan code.
            let event = key == "Control"
                ? EmulatorProto.KeyboardEvent(eventType: type, codeType: 4, keyCode: 59)
                : EmulatorProto.KeyboardEvent(key: key, eventType: type)
            writer.field(1, message: event.encoded)
        case .text(let text):
            writer.field(1, message: EmulatorProto.KeyboardEvent(text: text).encoded)
        case let .touch(x, y, pressure):
            let touch = EmulatorProto.Touch(x: x, y: y, identifier: 0, pressure: pressure)
            writer.field(2, message: EmulatorProto.TouchEvent(touches: [touch]).encoded)
        case .touches(let points):
            let touches = points.map { EmulatorProto.Touch(x: $0.x, y: $0.y, identifier: $0.id, pressure: $0.pressure) }
            writer.field(2, message: EmulatorProto.TouchEvent(touches: touches).encoded)
        }
        return writer.data
    }
}

public struct TouchPoint: Sendable, Equatable {
    public let x: Int32
    public let y: Int32
    public let id: Int32
    public let pressure: Int32
    public init(x: Int32, y: Int32, id: Int32, pressure: Int32) {
        self.x = x; self.y = y; self.id = id; self.pressure = pressure
    }
}

public protocol EmulatorTransport: Sendable {
    func status() async throws -> EmulatorStatus
    func screenshot() async throws -> EmulatorFrame
    func streamFrames(_ consume: @Sendable (EmulatorFrame) async throws -> Void) async throws
    func send(_ events: [PlayerInput]) async throws
    func setClipboard(_ text: String) async throws
    func getClipboard() async throws -> String
    func rotate(landscape: Bool) async throws
    func setGps(latitude: Double, longitude: Double, altitude: Double) async throws
    func close()
}

public extension EmulatorTransport {
    func setGps(latitude: Double, longitude: Double, altitude: Double = 0) async throws {
        throw TransportError.unavailable
    }
}

final class FrameAdmission: @unchecked Sendable {
    private let lock = NSLock()
    private let enabled: Bool
    private let interval: TimeInterval
    private var focused = true
    private var miniaturized = false
    private var lastRead: TimeInterval?

    init(enabled: Bool = true, maxFPS: Int = 12) {
        self.enabled = enabled
        interval = 1.0 / Double(max(1, maxFPS))
    }

    func update(focused: Bool, miniaturized: Bool) {
        lock.lock(); defer { lock.unlock() }
        if focused || self.focused { lastRead = nil }
        self.focused = focused
        self.miniaturized = miniaturized
    }

    func allow() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard enabled, !focused else { lastRead = Date.timeIntervalSinceReferenceDate; return true }
        guard !miniaturized else { return false }
        let now = Date.timeIntervalSinceReferenceDate
        if let lastRead, now - lastRead < interval { return false }
        lastRead = now
        return true
    }
}

final class GRPCTransport: @unchecked Sendable, EmulatorTransport {
    private let connection: HTTP2Connection
    private let format = EmulatorProto.ImageFormat(format: 1).encoded
    var frameAdmission: FrameAdmission?

    init(port: UInt16, token: String) throws {
        connection = try HTTP2Connection(port: port, token: token)
    }

    private func unary(_ method: String, _ messages: [Data]) async throws -> Data {
        try Task.checkCancellation()
        var result: Data?
        for try await message in connection.request(method, messages: messages) { result = message }
        try Task.checkCancellation()
        guard let result else { throw TransportError.malformed }
        return result
    }

    func status() async throws -> EmulatorStatus {
        try await EmulatorStatus(unary("getStatus", [Data()]))
    }

    func screenshot() async throws -> EmulatorFrame {
        try await EmulatorFrame(unary("getScreenshot", [format]))
    }

    func streamFrames(_ consume: @Sendable (EmulatorFrame) async throws -> Void) async throws {
        // One inline frame gives the side channel its exact, validated capacity.
        // It also keeps startup behavior identical on emulators that reject MMAP.
        let initial = try await screenshot()
        try await consume(initial)
        let store = try? MMapFrameStore(byteCount: initial.pixels.count)
        guard let store else {
            try await streamFrames(format: format, sideChannel: nil, consume: consume)
            return
        }
        do {
            try await streamFrames(format: store.format, sideChannel: store, consume: consume)
        } catch {
            if Task.isCancelled || store.didDeliverFrame { throw error }
            // Older emulator builds can reject the side channel after the RPC
            // starts. Retry once with inline RGBA on the same authenticated TCP
            // connection before reporting a real stream failure.
            try await streamFrames(format: format, sideChannel: nil, consume: consume)
        }
    }

    private func streamFrames(format: Data, sideChannel: MMapFrameStore?, consume: @Sendable (EmulatorFrame) async throws -> Void) async throws {
        try Task.checkCancellation()
        for try await message in connection.request("streamScreenshot", messages: [format], streaming: true) {
            try Task.checkCancellation()
            // Reject a background frame before reading the MMAP. This keeps the
            // large pixel copy out of the throttled path entirely.
            if let frameAdmission, !frameAdmission.allow() { continue }
            let frame = try EmulatorFrame(message, sideChannel: sideChannel?.read())
            sideChannel?.didDeliverFrame = true
            try await consume(frame)
        }
        try Task.checkCancellation()
        throw TransportError.unavailable
    }

    func send(_ events: [PlayerInput]) async throws {
        guard !events.isEmpty else { return }
        guard events.count <= 128 else { throw HTTP2CodecError.messageTooLarge }
        _ = try await unary("streamInputEvent", events.map(\.encoded))
    }

    func setClipboard(_ text: String) async throws {
        _ = try await unary("setClipboard", [EmulatorProto.ClipData(text: text).encoded])
    }

    func getClipboard() async throws -> String {
        let data = try await unary("getClipboard", [Data()])
        var reader = ProtoReader(data)
        var text = ""
        while !reader.isAtEnd {
            let field = try reader.next()
            if field.field == 1 && field.wireType == 2 { text = String(decoding: field.value, as: UTF8.self) }
        }
        return text
    }

    func rotate(landscape: Bool) async throws {
        // PhysicalModelValue.ROTATION with a packed ParameterValue of x, y, z in degrees.
        let angles: [Float] = [0, 0, landscape ? 90 : 0]
        var value = ProtoWriter(), model = ProtoWriter()
        value.field(1, bytes: angles.withUnsafeBytes { Data($0) })
        model.field(1, int32: 1)
        model.field(3, message: value.data)
        model.field(4, int32: 1)
        _ = try await unary("setPhysicalModel", [model.data])
    }

    func setGps(latitude: Double, longitude: Double, altitude: Double = 0) async throws {
        guard latitude.isFinite, longitude.isFinite, altitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            throw TransportError.malformed
        }
        _ = try await unary("setGps", [EmulatorProto.GpsState(latitude: latitude, longitude: longitude, altitude: altitude).encoded])
    }

    func getGps() async throws -> EmulatorProto.GpsState {
        var state = EmulatorProto.GpsState(latitude: 0, longitude: 0)
        var reader = ProtoReader(try await unary("getGps", [Data()]))
        while !reader.isAtEnd {
            let item = try reader.next()
            guard item.wireType == 1 else { continue }
            let bits = item.value.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
            let value = Double(bitPattern: UInt64(littleEndian: bits))
            switch item.field {
            case 2: state.latitude = value
            case 3: state.longitude = value
            case 6: state.altitude = value
            default: continue
            }
        }
        return state
    }

    func close() { connection.close() }
}

/// Client-owned file side channel for ImageTransport.MMAP. The mapping stays
/// alive for one subscription and every frame is copied before it reaches the
/// AppKit canvas, so the emulator can overwrite the next frame safely.
private final class MMapFrameStore: @unchecked Sendable {
    let url: URL
    let format: Data
    private let byteCount: Int
    private let descriptor: Int32
    private let mapping: UnsafeMutableRawPointer
    var didDeliverFrame = false

    init(byteCount: Int) throws {
        guard byteCount > 0 else { throw TransportError.malformed }
        self.byteCount = byteCount
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidDeck", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("frame-\(getpid())-\(UUID().uuidString).rgba")
        guard FileManager.default.createFile(atPath: url.path, contents: Data(count: byteCount),
                                             attributes: [.posixPermissions: 0o600]) else {
            throw TransportError.unavailable
        }
        descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else {
            try? FileManager.default.removeItem(at: url)
            throw TransportError.unavailable
        }
        mapping = mmap(nil, byteCount, PROT_READ, MAP_SHARED, descriptor, 0)
        guard mapping != MAP_FAILED else {
            Darwin.close(descriptor)
            try? FileManager.default.removeItem(at: url)
            throw TransportError.unavailable
        }
        format = EmulatorProto.ImageFormat(format: 1, transport: .init(channel: 1, handle: url.absoluteString)).encoded
    }

    func read() throws -> Data {
        guard byteCount > 0 else { throw TransportError.malformed }
        return Data(bytes: mapping, count: byteCount)
    }

    deinit {
        munmap(mapping, byteCount)
        Darwin.close(descriptor)
        try? FileManager.default.removeItem(at: url)
    }
}

public struct EmulatorEndpoint: Sendable, Equatable {
    public let pid: Int32
    public let avd: String
    public let directory: String
    public let console: Int
    public let port: Int
    public let started: UInt64?

    public init(pid: Int32, avd: String, directory: String, console: Int, port: Int, started: UInt64? = nil) {
        self.started = started ?? RunningProcessInfo.startTime(pid)
        self.pid = pid
        self.avd = avd
        self.directory = directory
        self.console = console
        self.port = port
    }

    func token(from text: String) throws -> String {
        var fields = [String: String]()
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            guard fields.updateValue(String(parts[1]), forKey: String(parts[0])) == nil else {
                throw TransportError.identity
            }
        }
        func normalized(_ path: String) -> String {
            URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        }
        guard fields["avd.id"] == avd, let path = fields["avd.dir"], path.hasPrefix("/"),
              normalized(path) == normalized(directory), fields["port.serial"] == String(console),
              fields["port.adb"] == String(console + 1), fields["grpc.port"] == String(port),
              let token = fields["grpc.token"], !token.isEmpty else { throw TransportError.identity }
        return token
    }

    public func connect() async throws -> any EmulatorTransport {
        guard let started, RunningProcessInfo.startTime(pid) == started, let number = UInt16(exactly: port), number > 0, (1..<65535).contains(console)
        else { throw TransportError.identity }
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/TemporaryItems/avd/running")
        let paths = ["pid_\(pid).ini", "pid_\(pid)_info.ini"].map { base.appendingPathComponent($0) }
        // Both names can exist briefly during emulator startup. Select the file
        // whose identity matches this endpoint instead of trusting directory order.
        let resolved: (URL, String, String)? = paths.lazy.compactMap { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  let token = try? token(from: text) else { return nil }
            return (url, text, token)
        }.first
        guard let (url, text, credential) = resolved else { throw TransportError.unavailable }
        let check = await ShellRunner.run(executable: "/usr/sbin/lsof",
            arguments: ["-nP", "-a", "-p", "\(pid)", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fn"], timeoutSeconds: 3)
        let names = Set(check.stdout.components(separatedBy: .newlines).filter { $0.hasPrefix("n") })
        let host = "n127.0.0.1:\(port)"
        guard RunningProcessInfo.startTime(pid) == started, check.succeeded, names.contains(host), names.isSubset(of: [host, "n[::1]:\(port)"]),
              (try? String(contentsOf: url, encoding: .utf8)) == text else { throw TransportError.identity }
        try Task.checkCancellation()
        let client = try GRPCTransport(port: number, token: credential)
        do {
            _ = try await client.status()
            return client
        } catch {
            client.close()
            throw error
        }
    }
}
