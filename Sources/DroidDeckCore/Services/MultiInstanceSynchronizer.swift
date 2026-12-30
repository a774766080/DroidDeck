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
            target.input.down(pixel, owner: pointerOwner)
        }
    }

    func move(to point: SyncPoint) {
        guard !isPaused else { return }
        for id in activeTargetIDs {
            guard let target = targets[id], target.enabled,
                  let pixel = point.pixel(for: target.geometry) else { continue }
            target.input.drag(pixel, owner: pointerOwner)
        }
    }

    func end(at point: SyncPoint? = nil) {
        if let point { move(to: point) }
        releaseAll()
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
