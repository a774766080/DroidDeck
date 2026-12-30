import AppKit
import Testing
@testable import DroidDeckCore

@MainActor
struct NativeSyncTests {
    private func frame(width: Int = 2, height: Int = 4) throws -> EmulatorFrame {
        var image = ProtoWriter()
        image.field(1, message: EmulatorProto.ImageFormat(format: 1, width: Int32(width),
            height: Int32(height)).encoded)
        image.field(4, bytes: Data(repeating: 0, count: width * height * 4))
        return try EmulatorFrame(image.data)
    }

    private func mouse(_ type: NSEvent.EventType, _ canvas: NativePlayerCanvas, x: CGFloat, y: CGFloat) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(CGPoint(x: x, y: y), to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1))
    }

    @Test("同步画布排除黑边，越界抬键保持最后坐标，失焦和旋转立即取消")
    func pointerLifecycle() throws {
        _ = NSApplication.shared
        let canvas = NativePlayerCanvas(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
        try canvas.present(frame())
        var starts = [SyncPoint]()
        var moves = [SyncPoint]()
        var ends = [SyncPoint?]()
        var cancellations = 0
        canvas.syncBegin = { starts.append($0); return true }
        canvas.syncMove = { moves.append($0) }
        canvas.syncEnd = { ends.append($0) }
        canvas.syncCancel = { cancellations += 1 }
        let down = try mouse(.leftMouseDown, canvas, x: 150, y: 200)
        canvas.mouseDown(with: try mouse(.leftMouseDown, canvas, x: 50, y: 50))
        #expect(starts.isEmpty)
        canvas.mouseDown(with: down)
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, canvas, x: 250, y: 300))
        canvas.mouseUp(with: try mouse(.leftMouseUp, canvas, x: 325, y: 125))
        #expect(starts == [SyncPoint(x: 0.25, y: 0.5)])
        #expect(moves == [SyncPoint(x: 0.75, y: 0.75)])
        #expect(ends == [nil])
        canvas.mouseDown(with: down)
        _ = canvas.resignFirstResponder()
        canvas.mouseDown(with: down)
        try canvas.present(frame(width: 4, height: 2))
        canvas.mouseDown(with: down)
        canvas.clear()
        #expect(cancellations == 3)
    }

    @Test("只向勾选并连接的窗口同步，取消勾选时释放手势并停止广播")
    func selectionAndStop() async throws {
        _ = NSApplication.shared
        let players = NativePlayerCoordinator()
        defer { players.reconcile([]) }
        let ids = ["primary", "peer", "other"]
        let transports = ids.map { _ in SynchronizerTransport() }
        for (index, id) in ids.enumerated() {
            let port = 5554 + 2 * index
            let instance = EmulatorInstance(config: .init(avdId: id, displayName: id),
                profile: .init(avdId: id, preferredPort: port), avdDirPath: "/tmp")
            let endpoint = EmulatorEndpoint(pid: 1, avd: id, directory: "/tmp", console: port,
                                            port: port + 3000, started: 1)
            let controller = NativePlayerWindowController(instance: instance, endpoint: endpoint)
            players.attach(controller)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            try controller.canvas.present(frame(width: 100, height: 100))
            controller.canvas.input = PlayerInputQueue(transports[index])
        }
        var source: String?
        players.syncSourceChanged = { source = $0 }
        let canvas = try #require(players.windows["primary"]?.canvas)
        #expect(!players.startSynchronization(sourceID: "primary", focus: false))
        players.syncSelection = ["primary", "missing"]
        #expect(!players.startSynchronization(sourceID: "primary", focus: false))
        players.syncSelection = ["primary", "peer"]
        #expect(!players.startSynchronization(sourceID: "other", focus: false))
        try #require(players.startSynchronization(sourceID: "primary", focus: false))
        #expect(source == "primary")
        let down = try mouse(.leftMouseDown, canvas, x: canvas.bounds.midX, y: canvas.bounds.midY)
        let up = try mouse(.leftMouseUp, canvas, x: canvas.bounds.midX, y: canvas.bounds.midY)
        canvas.mouseDown(with: down)
        players.syncSelection = ["primary"]
        #expect(source == nil)
        canvas.mouseUp(with: up)
        canvas.mouseDown(with: down)
        canvas.mouseUp(with: up)
        for _ in 0..<100 {
            let first = await transports[0].inputCount()
            let second = await transports[1].inputCount()
            if first >= 4 && second >= 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let tap = [TouchPixel(50, 50).down, TouchPixel(50, 50).up]
        #expect(await transports[0].inputs == tap + tap)
        #expect(await transports[1].inputs == tap)
        #expect(await transports[2].inputs.isEmpty)
    }
}
