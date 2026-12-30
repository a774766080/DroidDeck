import Foundation

/// A point in the emulator's displayed image, independent of its pixel size.
/// Values outside the image are clamped so a gesture can finish at a window edge.
struct SyncPoint: Equatable, Sendable {
    let x: Double
    let y: Double

    init(x: Double, y: Double) {
        self.x = x.isFinite ? min(1, max(0, x)) : 0
        self.y = y.isFinite ? min(1, max(0, y)) : 0
    }

    func pixel(for layout: PlayerGeometry) -> TouchPixel? {
        guard layout.width > 0, layout.height > 0 else { return nil }
        return MapPosition(x: x, y: y).pixel(in: layout)
    }
}

struct SynchronizerHumanization: Equatable, Sendable {
    var enabled = false
    var jitterPixels = 2
    var maxDelayMilliseconds = 0
    init(enabled: Bool = false, jitterPixels: Int = 2, maxDelayMilliseconds: Int = 0) {
        self.enabled = enabled
        self.jitterPixels = max(0, min(6, jitterPixels))
        self.maxDelayMilliseconds = max(0, min(80, maxDelayMilliseconds))
    }
}

/// Routes one normalized touch gesture to a selected set of emulator windows.
/// Each target keeps its own geometry, allowing portrait and landscape instances
/// to participate in the same gesture without sharing a pixel coordinate space.
@MainActor
final class MultiInstanceSynchronizer {
    private struct Target {
        let input: PlayerInputQueue
        var geometry: PlayerGeometry
        var enabled: Bool
    }

    private var targets: [String: Target] = [:]
    private let pointerOwner = UUID()

    private(set) var isPaused = false
    var humanization = SynchronizerHumanization()

    var targetIDs: [String] { targets.keys.sorted() }
    var activeTargetIDs: [String] { targetIDs.filter { targets[$0]?.input.ownsPointer(pointerOwner) == true } }

    @discardableResult
    func addTarget(id: String, input: PlayerInputQueue, geometry: PlayerGeometry,
                   enabled: Bool = true) -> Bool {
        guard isValidID(id), targets[id] == nil,
              !targets.values.contains(where: { $0.input === input }) else { return false }
        targets[id] = Target(input: input, geometry: geometry, enabled: enabled)
        return true
    }

    @discardableResult
    func removeTarget(id: String) -> Bool {
        guard let target = targets[id] else { return false }
        release(target)
        targets.removeValue(forKey: id)
        return true
    }

    @discardableResult
    func updateTarget(id: String, geometry: PlayerGeometry) -> Bool {
        guard var target = targets[id] else { return false }
        if target.geometry != geometry { release(target) }
        target.geometry = geometry
        targets[id] = target
        return true
    }

    /// Rebinds a target after its player reconnects. The old queue receives a
    /// release first when a gesture is still active. No previous coordinates
    /// are copied to the new queue.
    @discardableResult
    func rebindTarget(id: String, input: PlayerInputQueue,
                      geometry: PlayerGeometry? = nil) -> Bool {
        guard let target = targets[id],
              !targets.contains(where: { $0.key != id && $0.value.input === input }) else { return false }
        release(target)
        targets[id] = Target(input: input, geometry: geometry ?? target.geometry,
                             enabled: target.enabled)
        return true
    }

    @discardableResult
    func setEnabled(_ enabled: Bool, for id: String) -> Bool {
        guard var target = targets[id] else { return false }
        if !enabled { release(target) }
        target.enabled = enabled
        targets[id] = target
        return true
    }

    func pause() {
        guard !isPaused else { return }
        isPaused = true
        releaseAll()
    }

    func resume() { isPaused = false }

    /// Starts a new gesture. Starting while another gesture is active safely
    /// releases the previous gesture first and never replays old coordinates.
    func begin(at point: SyncPoint) {
        releaseAll()
        guard !isPaused else { return }
        for id in targetIDs {
            guard let target = targets[id], target.enabled,
                  let pixel = point.pixel(for: target.geometry) else { continue }
            dispatchTouch(pixel, target: target, down: true)
        }
    }

    func move(to point: SyncPoint) {
        guard !isPaused else { return }
        for id in activeTargetIDs {
            guard let target = targets[id], target.enabled,
                  let pixel = point.pixel(for: target.geometry) else { continue }
            dispatchTouch(pixel, target: target, down: false)
        }
    }

    func end(at point: SyncPoint? = nil) {
        if let point { move(to: point) }
        releaseAll()
    }

    /// Broadcasts a key event to all enabled targets. Navigation keys use the
    /// emulator key names (Back, Home, AppSwitch, etc.) and follow the same
    /// routing as regular keyboard input.
    func broadcastKey(_ key: String) {
        guard !isPaused, !key.isEmpty else { return }
        for target in enabledTargets { target.input.key(key) }
    }

    func broadcastText(_ text: String) {
        guard !isPaused, !text.isEmpty else { return }
        for target in enabledTargets { target.input.text(text) }
    }

    func broadcastPaste(_ text: String) {
        guard !isPaused, !text.isEmpty else { return }
        for target in enabledTargets { target.input.paste(text) }
    }

    func broadcastScroll(from start: SyncPoint, to end: SyncPoint) {
        guard !isPaused else { return }
        for target in enabledTargets {
            guard let a = start.pixel(for: target.geometry), let b = end.pixel(for: target.geometry) else { continue }
            target.input.scroll(from: a, to: b)
        }
    }

    private var enabledTargets: [Target] {
        targetIDs.compactMap { id in
            guard let target = targets[id], target.enabled else { return nil }
            return target
        }
    }

    private func dispatchTouch(_ pixel: TouchPixel, target: Target, down: Bool) {
        let adjusted = humanized(pixel, geometry: target.geometry)
        let send = { [pointerOwner] in
            if down { target.input.down(adjusted, owner: pointerOwner) }
            else { target.input.drag(adjusted, owner: pointerOwner) }
        }
        guard humanization.enabled, humanization.maxDelayMilliseconds > 0 else { send(); return }
        let delay = UInt64(Int.random(in: 0...humanization.maxDelayMilliseconds)) * 1_000_000
        Task { try? await Task.sleep(nanoseconds: delay); send() }
    }

    private func humanized(_ point: TouchPixel, geometry: PlayerGeometry) -> TouchPixel {
        guard humanization.enabled, humanization.jitterPixels > 0 else { return point }
        let amount = humanization.jitterPixels
        let x = min(geometry.width - 1, max(0, Int(point.x) + Int.random(in: -amount...amount)))
        let y = min(geometry.height - 1, max(0, Int(point.y) + Int.random(in: -amount...amount)))
        return TouchPixel(x, y)
    }

    /// Releases only the synchronizer's primary touch slot. Other mapped keys
    /// and contacts on the same input queue remain untouched.
    func releaseAll() {
        for target in targets.values { release(target) }
    }

    private func release(_ target: Target) {
        target.input.release(at: nil, owner: pointerOwner)
    }

    private func isValidID(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 128 else { return false }
        return id.unicodeScalars.allSatisfy {
            $0.value >= 0x20 && $0.value != 0x7f &&
            !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "/" && $0 != "\\"
        }
    }
}
