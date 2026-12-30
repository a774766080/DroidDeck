import Testing
@testable import DroidDeckCore

actor SynchronizerTransport: EmulatorTransport {
    private(set) var inputs: [PlayerInput] = []

    nonisolated func close() {}
    func status() async throws -> EmulatorStatus { throw TransportError.unavailable }
    func screenshot() async throws -> EmulatorFrame { throw TransportError.noFrame }
    func streamFrames(_ consume: @Sendable (EmulatorFrame) async throws -> Void) async throws {}
    func send(_ events: [PlayerInput]) async throws { inputs += events }
    func inputCount() -> Int { inputs.count }
    func setClipboard(_ text: String) async throws {}
    func getClipboard() async throws -> String { "" }
    func rotate(landscape: Bool) async throws {}
}

private actor FailingSynchronizerTransport: EmulatorTransport {
    nonisolated func close() {}
    func status() async throws -> EmulatorStatus { throw TransportError.unavailable }
    func screenshot() async throws -> EmulatorFrame { throw TransportError.unavailable }
    func streamFrames(_ consume: @Sendable (EmulatorFrame) async throws -> Void) async throws {}
    func send(_ events: [PlayerInput]) async throws { throw TransportError.unavailable }
    func setClipboard(_ text: String) async throws {}
    func getClipboard() async throws -> String { throw TransportError.unavailable }
    func rotate(landscape: Bool) async throws {}
}

@MainActor
struct MultiInstanceSynchronizerTests {
    @Test("同步手势不会抢占或释放本地触点，被取消后也不能干扰后续本地触摸")
    func pointerOwnership() async throws {
        let transport = SynchronizerTransport()
        let queue = PlayerInputQueue(transport)
        let synchronizer = MultiInstanceSynchronizer()
        let geometry = PlayerGeometry(width: 100, height: 100, rotation: 0)
        #expect(synchronizer.addTarget(id: "a", input: queue, geometry: geometry))
        #expect(!synchronizer.addTarget(id: "alias", input: queue, geometry: geometry))
        let local = TouchPixel(3, 9)
        let start = SyncPoint(x: 0.2, y: 0.4)
        let end = SyncPoint(x: 0.8, y: 0.7)
        #expect(queue.down(local))
        synchronizer.begin(at: start)
        #expect(synchronizer.activeTargetIDs.isEmpty)
        synchronizer.end(at: end)
        #expect(!queue.down(local))
        queue.release()

        synchronizer.begin(at: start)
        queue.drag(local)
        queue.release(at: local)
        #expect(synchronizer.activeTargetIDs == ["a"])
        queue.release() // rotation cancels the old gesture
        #expect(synchronizer.activeTargetIDs.isEmpty)
        #expect(queue.down(local))
        synchronizer.end(at: end)
        #expect(!queue.down(local))
        queue.release()

        for _ in 0..<60 {
            if await transport.inputCount() >= 6 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await transport.inputs == [local.down, local.up, TouchPixel(20, 40).down,
                                           TouchPixel(20, 40).up, local.down, local.up])
        _ = await queue.finish()
    }

    @Test("手势中途重连只释放旧队列，旋转后等待下一次按下")
    func midGestureRebind() async throws {
        let previous = SynchronizerTransport()
        let replacement = SynchronizerTransport()
        let oldQueue = PlayerInputQueue(previous)
        let newQueue = PlayerInputQueue(replacement)
        let synchronizer = MultiInstanceSynchronizer()
        let layout = PlayerGeometry(width: 100, height: 100, rotation: 0)
        #expect(synchronizer.addTarget(id: "a", input: oldQueue, geometry: layout))
        let start = SyncPoint(x: 0.1, y: 0.6)
        let end = SyncPoint(x: 0.9, y: 0.2)
        synchronizer.begin(at: start)
        #expect(synchronizer.rebindTarget(id: "a", input: newQueue))
        synchronizer.end(at: end)
        #expect(synchronizer.activeTargetIDs.isEmpty)
        synchronizer.begin(at: start)
        #expect(synchronizer.updateTarget(id: "a", geometry: .init(width: 100, height: 100, rotation: 1)))
        #expect(synchronizer.activeTargetIDs.isEmpty)
        synchronizer.end(at: end)
        for _ in 0..<60 {
            let counts = await (previous.inputCount(), replacement.inputCount())
            if counts.0 >= 2 && counts.1 >= 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let tap = [TouchPixel(10, 60).down, TouchPixel(10, 60).up]
        #expect(await previous.inputs == tap)
        #expect(await replacement.inputs == tap)
        _ = await oldQueue.finish()
        _ = await newQueue.finish()
    }

    @Test("同步器按各实例旋转分别换算坐标，并保持手势顺序")
    func routesNormalizedGesture() async throws {
        let portraitTransport = SynchronizerTransport()
        let landscapeTransport = SynchronizerTransport()
        let portrait = PlayerInputQueue(portraitTransport)
        let landscape = PlayerInputQueue(landscapeTransport)
        let synchronizer = MultiInstanceSynchronizer()
        #expect(synchronizer.addTarget(id: "portrait", input: portrait,
                                       geometry: PlayerGeometry(width: 720, height: 1280, rotation: 0)))
        #expect(synchronizer.addTarget(id: "landscape", input: landscape,
                                       geometry: PlayerGeometry(width: 1280, height: 720, rotation: 1)))

        synchronizer.begin(at: SyncPoint(x: 0.25, y: 0.5))
        synchronizer.move(to: SyncPoint(x: 0.75, y: 0.5))
        synchronizer.end()
        for _ in 0..<60 {
            let portraitCount = await portraitTransport.inputCount()
            let landscapeCount = await landscapeTransport.inputCount()
            if portraitCount >= 3 && landscapeCount >= 3 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let portraitInputs = await portraitTransport.inputs
        let landscapeInputs = await landscapeTransport.inputs
        #expect(portraitInputs == [TouchPixel(180, 640).down, TouchPixel(540, 640).down,
                                   TouchPixel(540, 640).up])
        #expect(landscapeInputs == [TouchPixel(359, 320).down, TouchPixel(359, 960).down,
                                    TouchPixel(359, 960).up])
        _ = await portrait.finish()
        _ = await landscape.finish()
    }

    @Test("暂停、禁用和移除只释放同步触点，不影响其他触点")
    func lifecycleAndIsolation() async throws {
        let firstTransport = SynchronizerTransport()
        let secondTransport = SynchronizerTransport()
        let first = PlayerInputQueue(firstTransport)
        let second = PlayerInputQueue(secondTransport)
        let synchronizer = MultiInstanceSynchronizer()
        #expect(synchronizer.addTarget(id: "a", input: first,
                                       geometry: PlayerGeometry(width: 100, height: 100, rotation: 0)))
        #expect(synchronizer.addTarget(id: "b", input: second,
                                       geometry: PlayerGeometry(width: 100, height: 100, rotation: 0), enabled: false))
        #expect(!synchronizer.addTarget(id: "a", input: second,
                                        geometry: PlayerGeometry(width: 100, height: 100, rotation: 0)))
        #expect(!synchronizer.addTarget(id: "bad id", input: second,
                                        geometry: PlayerGeometry(width: 100, height: 100, rotation: 0)))
        #expect(!synchronizer.addTarget(id: "bad/path", input: second,
                                        geometry: PlayerGeometry(width: 100, height: 100, rotation: 0)))

        first.contact(2, at: TouchPixel(1, 1))
        synchronizer.begin(at: SyncPoint(x: 0.5, y: 0.5))
        #expect(synchronizer.activeTargetIDs == ["a"])
        synchronizer.pause()
        #expect(synchronizer.activeTargetIDs.isEmpty)
        synchronizer.resume()
        synchronizer.begin(at: SyncPoint(x: 0.2, y: 0.2))
        #expect(synchronizer.setEnabled(false, for: "a"))
        #expect(synchronizer.activeTargetIDs.isEmpty)
        #expect(synchronizer.removeTarget(id: "a"))
        #expect(synchronizer.targetIDs == ["b"])
        #expect(!synchronizer.removeTarget(id: "missing"))

        for _ in 0..<60 {
            if await firstTransport.inputCount() >= 3 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let inputs = await firstTransport.inputs
        #expect(inputs.contains { if case .touches(let points) = $0 {
            return points.contains { $0.id == 2 && $0.pressure == 512 }
        }; return false })
        #expect(inputs.contains { if case .touch(x: _, y: _, pressure: 0) = $0 { return true }; return false })
        _ = await first.finish()
        _ = await second.finish()
    }

    @Test("单台离线不阻塞其他实例，重连不追发历史手势")
    func offlineTargetIsolationAndRebind() async throws {
        let failedTransport = FailingSynchronizerTransport()
        let healthyTransport = SynchronizerTransport()
        let replacementTransport = SynchronizerTransport()
        let failed = PlayerInputQueue(failedTransport)
        let healthy = PlayerInputQueue(healthyTransport)
        let replacement = PlayerInputQueue(replacementTransport)
        let synchronizer = MultiInstanceSynchronizer()
        #expect(synchronizer.addTarget(id: "failed", input: failed,
                                       geometry: PlayerGeometry(width: 100, height: 100, rotation: 0)))
        #expect(synchronizer.addTarget(id: "healthy", input: healthy,
                                       geometry: PlayerGeometry(width: 200, height: 200, rotation: 0)))

        synchronizer.begin(at: SyncPoint(x: 0.1, y: 0.2))
        synchronizer.move(to: SyncPoint(x: 0.8, y: 0.9))
        synchronizer.end()
        for _ in 0..<60 {
            if await healthyTransport.inputCount() >= 3 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let healthyInputs = await healthyTransport.inputs
        #expect(healthyInputs == [TouchPixel(20, 40).down, TouchPixel(160, 180).down,
                                  TouchPixel(160, 180).up])

        #expect(synchronizer.rebindTarget(id: "failed", input: replacement))
        #expect(await replacementTransport.inputCount() == 0)
        synchronizer.begin(at: SyncPoint(x: 0.5, y: 0.5))
        synchronizer.end()
        for _ in 0..<60 {
            if await replacementTransport.inputCount() >= 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await replacementTransport.inputs == [TouchPixel(50, 50).down,
                                                       TouchPixel(50, 50).up])
        _ = await failed.finish()
        _ = await healthy.finish()
        _ = await replacement.finish()
    }
}
