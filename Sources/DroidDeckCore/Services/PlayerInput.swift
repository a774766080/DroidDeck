import Foundation

/// The canvas uses macOS points, with the origin at the top left. Image
/// dimensions already include display rotation. Touch uses natural pixels.
struct PlayerGeometry: Equatable {
    let width: Int
    let height: Int
    let rotation: Int

    func rect(in bounds: CGRect) -> CGRect {
        guard width > 0, height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / CGFloat(width), bounds.height / CGFloat(height))
        let w = CGFloat(width) * scale, h = CGFloat(height) * scale
        return CGRect(x: bounds.midX - w/2, y: bounds.midY - h/2, width: w, height: h)
    }

    func pixel(_ point: CGPoint, in bounds: CGRect) -> TouchPixel? {
        let area = rect(in: bounds)
        guard !area.isEmpty, area.contains(point) else { return nil }
        let x = min(width - 1, Int((point.x - area.minX) * CGFloat(width) / area.width))
        let y = min(height - 1, Int((point.y - area.minY) * CGFloat(height) / area.height))
        switch rotation {
        case 0: return TouchPixel(x, y)
        case 1: return TouchPixel(height - 1 - y, x)
        case 2: return TouchPixel(width - 1 - x, height - 1 - y)
        case 3: return TouchPixel(y, width - 1 - x)
        default: return nil
        }
    }
}

struct TouchPixel: Equatable {
    let x: Int32
    let y: Int32
    init(_ x: Int, _ y: Int) {
        self.x = Int32(x)
        self.y = Int32(y)
    }
    var down: PlayerInput { .touch(x: x, y: y, pressure: 512) }
    var up: PlayerInput { .touch(x: x, y: y, pressure: 0) }
    func point(id: Int32, pressure: Int32) -> TouchPoint { TouchPoint(x: x, y: y, id: id, pressure: pressure) }
}

@MainActor
final class PlayerInputQueue {
    private let transport: any EmulatorTransport
    private let pasteFallback: (() async throws -> Void)?
    private var queue: [PlayerInput] = []
    private var lastWasMove = false
    // A local pointer and a synchronized pointer share Android slot 0.
    // Only the owner of an accepted down can move or end that touch.
    private var finger: (point: TouchPixel, owner: UUID?)?
    private var worker: Task<Void, Never>?
    private var closing = false
    private var sent = [Int32: TouchPoint]()
    private var contacts = [Int32: TouchPixel]()

    // Repeated taps are allowed while the sender drains the queue.  Requiring
    // an idle worker here drops almost every repeat on a real gRPC connection,
    // because the worker normally remains active for the whole gesture.
    var canRepeat: Bool { !closing }
    func hasContact(_ id: Int32) -> Bool { contacts[id] != nil }

    func contact(_ id: Int32, at pixel: TouchPixel) {
        guard !closing, (2...9).contains(id), queue.count < 62, contacts[id] != pixel else { return }
        contacts[id] = pixel
        enqueue(.touches([pixel.point(id: id, pressure: 512)]))
    }

    func lift(_ id: Int32) {
        guard !closing, let pixel = contacts.removeValue(forKey: id) else { return }
        enqueue(.touches([pixel.point(id: id, pressure: 0)]))
    }

    /// Cancel unsent gestures and release all slots that may have reached the guest.
    func releaseAll() {
        finger = nil
        pinchPoints = nil
        pinchBounds = nil
        contacts.removeAll()
        guard !closing else { return }
        queue.removeAll { event in
            switch event {
            case .touch, .touches: return true
            default: return false
            }
        }
        lastWasMove = false
        if let outstanding { enqueue(outstanding) }
    }

    var failed: (() -> Void)?
    var rotationFailed: (() -> Void)?
    private var rotationTask: Task<Void, Never>?
    private var pasteTask: Task<Void, Never>?
    private var pinchPoints: (TouchPixel, TouchPixel)?
    private var pinchBounds: (width: Int, height: Int)?

    func rotate(landscape: Bool) {
        guard !closing, rotationTask == nil else { return }
        rotationTask = Task {
            defer { rotationTask = nil }
            await worker?.value
            guard !closing else { return }
            do { try await transport.rotate(landscape: landscape) }
            catch { if !closing { rotationFailed?() } }
        }
    }

    init(_ transport: any EmulatorTransport,
         pasteFallback: (() async throws -> Void)? = nil) {
        self.transport = transport
        self.pasteFallback = pasteFallback
    }

    @discardableResult
    func down(_ point: TouchPixel?, owner: UUID? = nil) -> Bool {
        guard !closing, pinchPoints == nil, finger == nil, let point, queue.count < 62 else { return false }
        finger = (point, owner)
        enqueue(point.down)
        return true
    }

    func ownsPointer(_ owner: UUID) -> Bool { finger?.owner == owner }

    func drag(_ point: TouchPixel?, owner: UUID? = nil) {
        guard !closing, let finger, finger.owner == owner, let point, queue.count < 63 else { return }
        guard finger.point != point else { return }
        self.finger = (point, owner)
        if lastWasMove { queue.removeLast() }
        enqueue(point.down, move: true)
    }

    func scroll(from start: TouchPixel, to end: TouchPixel) {
        guard !closing, pinchPoints == nil, finger == nil, start != end, queue.count < 58 else { return }
        enqueue(start.down)
        let steps = 6
        for index in 1...steps {
            let x = Int(start.x) + (Int(end.x) - Int(start.x)) * index / steps
            let y = Int(start.y) + (Int(end.y) - Int(start.y)) * index / steps
            enqueue(TouchPixel(x, y).down, move: true)
        }
        enqueue(end.up)
    }

    func pinchBegin(center: TouchPixel, width: Int? = nil, height: Int? = nil) {
        guard !closing, finger == nil, pinchPoints == nil, queue.count < 58 else { return }
        pinchBounds = width.flatMap { value in height.map { (max(1, value), max(1, $0)) } }
        let offset = 80
        let middle = clamped(center)
        let a = clamped(TouchPixel(Int(middle.x) - offset, Int(middle.y)))
        let b = clamped(TouchPixel(Int(middle.x) + offset, Int(middle.y)))
        pinchPoints = (a, b)
        enqueue(.touches([a.point(id: 0, pressure: 512), b.point(id: 1, pressure: 512)]))
    }

    func pinchMove(magnification: CGFloat) {
        guard !closing, queue.count < 62, let current = pinchPoints else { return }
        let distance = max(20, min(400, Int(80 * (1 + magnification))))
        let centerX = (Int(current.0.x) + Int(current.1.x)) / 2
        let centerY = (Int(current.0.y) + Int(current.1.y)) / 2
        let a = clamped(TouchPixel(centerX - distance, centerY))
        let b = clamped(TouchPixel(centerX + distance, centerY))
        pinchPoints = (a, b)
        if lastWasMove { queue.removeLast() }
        enqueue(.touches([a.point(id: 0, pressure: 512), b.point(id: 1, pressure: 512)]), move: true)
    }

    func pinchEnd() {
        guard let points = pinchPoints else { return }
        pinchPoints = nil
        pinchBounds = nil
        enqueue(.touches([points.0.point(id: 0, pressure: 0), points.1.point(id: 1, pressure: 0)]))
    }

    private func clamped(_ point: TouchPixel) -> TouchPixel {
        guard let bounds = pinchBounds else { return point }
        return TouchPixel(min(bounds.width - 1, max(0, Int(point.x))),
                          min(bounds.height - 1, max(0, Int(point.y))))
    }

    // Rotation invalidates the current pointer, regardless of its origin.
    func release() { release(at: nil, owner: finger?.owner) }

    func release(at point: TouchPixel?, owner: UUID? = nil) {
        guard let finger, finger.owner == owner else { return }
        self.finger = nil
        enqueue((point ?? finger.point).up)
    }

    func key(_ name: String) {
        guard !closing, queue.count < 62 else { return }
        enqueue(.key(name))
    }

    func text(_ value: String) {
        guard !closing, !value.isEmpty, queue.count < 62 else { return }
        enqueue(.text(value))
    }

    func paste(_ value: String) {
        guard !closing, !value.isEmpty else { return }
        let previous = pasteTask
        let task = Task { @MainActor [weak self, transport] in
            await previous?.value
            guard !Task.isCancelled, let self, !self.closing else { return }
            do {
                try await transport.setClipboard(value)
                if let pasteFallback {
                    try await pasteFallback()
                } else {
                    // Keep the transport-only path useful for tests and
                    // non-ADB clients. The full shortcut is one batch so a
                    // modifier cannot race the following key event.
                    enqueue([.keyDown("Control"), .key("v"), .keyUp("Control")])
                }
                await self.worker?.value
            } catch { failed?() }
        }
        pasteTask = task
    }

    func setGps(_ gps: EmulatorProto.GpsState) async throws {
        guard !closing else { throw TransportError.unavailable }
        try await transport.setGps(latitude: gps.latitude, longitude: gps.longitude, altitude: gps.altitude)
    }

    func copy() async throws -> String {
        await worker?.value
        try await transport.send([.key("Copy")])
        try await Task.sleep(for: .milliseconds(150))
        return try await transport.getClipboard()
    }

    private func enqueue(_ input: PlayerInput, move: Bool = false) {
        enqueue([input], move: move)
    }

    private func enqueue(_ inputs: [PlayerInput], move: Bool = false) {
        guard !closing else { return }
        guard !inputs.isEmpty else { return }
        queue.append(contentsOf: inputs)
        lastWasMove = move
        guard worker == nil else { return }
        worker = Task {
            defer { worker = nil }
            while !queue.isEmpty {
                let events = queue
                queue.removeAll(keepingCapacity: true)
                lastWasMove = false
                // While sending, keep the union of every possibly pressed slot.
                // Only an acknowledged batch can retire a release.
                let changes = events.flatMap(Self.points)
                for point in changes where point.pressure > 0 { sent[point.id] = point }
                do {
                    try await transport.send(events)
                    for point in changes {
                        sent[point.id] = point.pressure > 0 ? point : nil
                    }
                } catch {
                    queue.removeAll()
                    finger = nil
                    closing = true
                    failed?()
                    return
                }
            }
        }
    }

    private static func points(_ event: PlayerInput) -> [TouchPoint] {
        switch event {
        case let .touch(x, y, pressure): return [TouchPoint(x: x, y: y, id: 0, pressure: pressure)]
        case let .touches(points): return points
        default: return []
        }
    }

    private var outstanding: PlayerInput? {
        guard !sent.isEmpty else { return nil }
        if sent.count == 1, let point = sent[0] {
            return .touch(x: point.x, y: point.y, pressure: 0)
        }
        return .touches(sent.values.sorted { $0.id < $1.id }.map {
            TouchPoint(x: $0.x, y: $0.y, id: $0.id, pressure: 0)
        })
    }

    /// Discard pending actions on disconnect. Only a release is safe to
    /// carry across a reconnect to the very same process.
    func finish() async -> PlayerInput? {
        if !closing {
            queue.removeAll()
            lastWasMove = false
            releaseAll()
            closing = true
        }
        rotationTask?.cancel()
        pasteTask?.cancel()
        pasteTask = nil
        await worker?.value
        let pendingRelease = outstanding
        if let pendingRelease {
            do {
                try await Task { [transport] in try await transport.send([pendingRelease]) }.value
                sent.removeAll()
            } catch {
                // The guest may still have a pressed slot.  Return this exact
                // release so the next authenticated connection can retry it.
                transport.close()
                return pendingRelease
            }
        }
        transport.close()
        return nil
    }
}
