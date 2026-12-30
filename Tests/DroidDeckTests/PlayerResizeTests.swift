import AppKit
import Testing
@testable import DroidDeckCore

@MainActor
struct PlayerResizeTests {
    private func player(width: Int, height: Int) throws -> NativePlayerWindowController {
        _ = NSApplication.shared
        let instance = EmulatorInstance(config: .init(avdId: "resize", displayName: "Resize"),
            profile: .init(avdId: "resize", preferredPort: 5554), avdDirPath: "/tmp")
        let endpoint = EmulatorEndpoint(pid: 1, avd: "resize", directory: "/tmp", console: 5554,
                                        port: 8554, started: 1)
        let player = NativePlayerWindowController(instance: instance, endpoint: endpoint)
        var image = ProtoWriter()
        image.field(1, message: EmulatorProto.ImageFormat(format: 1, width: Int32(width),
            height: Int32(height)).encoded)
        image.field(4, bytes: Data(repeating: 0, count: width * height * 4))
        try player.canvas.present(EmulatorFrame(image.data))
        return player
    }

    @Test("缩小到最小尺寸时，安装提示和侧栏不能撑大窗口")
    func smallWindow() throws {
        let controller = try player(width: 9, height: 16)
        let window = try #require(controller.window)
        defer { window.close() }
        let root = try #require(window.contentView)
        for message in ["正在安装 APK…", String(repeating: "安装出错", count: 12)] {
            controller.showOperationStatus(message)
            window.setContentSize(window.contentMinSize)
            root.layoutSubtreeIfNeeded()
            #expect(root.frame.size == window.contentMinSize)
            #expect(controller.canvas.frame.width == 220)
            let rail = try #require(root.subviews.flatMap(\.subviews).compactMap { $0 as? NSScrollView }.first)
            let tools = try #require(rail.documentView)
            #expect(tools.frame.height > rail.frame.height)
            #expect(tools.visibleRect.minY == 0)
        }
    }

    @Test("连续缩放时左、右边缘固定对侧，上下边缘固定中心，结束后可自由移动")
    func stableAnchor() throws {
        let controller = try player(width: 9, height: 16)
        let window = try #require(controller.window)
        defer { window.close() }
        window.setContentSize(NSSize(width: 407, height: 640))
        let start = window.frame
        for anchor: CGFloat in [0, 0.5, 1] {
            let x = start.maxX - anchor * start.width
            let y = anchor == 0.5 ? start.minY : start.midY
            controller.beginLiveResize(at: NSPoint(x: x, y: y))
            for height: CGFloat in [608, 480, 400, 320, 400, 480, 640] {
                let proposed = window.frameRect(forContentRect: NSRect(
                    x: 0, y: 0, width: height * 9 / 16 + 47, height: height))
                let size = controller.windowWillResize(window, to: proposed.size)
                // Simulate AppKit moving the origin while it applies a constrained size.
                window.setFrame(NSRect(x: window.frame.minX + 3, y: start.maxY - size.height,
                                       width: size.width, height: size.height), display: false)
                let actual = window.frame
                #expect(abs(actual.minX + anchor * actual.width - (start.minX + anchor * start.width)) <= 0.5)
                let content = window.contentRect(forFrameRect: actual)
                #expect(abs(content.width - 47 - content.height * 9 / 16) < 1)
                #expect(content.width >= window.contentMinSize.width)
            }
            controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
            #expect(window.frame == start)
        }
        window.setFrameOrigin(NSPoint(x: start.minX + 10, y: start.minY))
        #expect(window.frame.minX == start.minX + 10)
    }

    @Test("横屏四角缩放保持固定方向，按 Option 以窗口中心缩放")
    func corners() {
        let frame = CGRect(x: -950, y: 100, width: 847, height: 478)
        for x in [frame.minX, frame.maxX] {
            for y in [frame.minY, frame.maxY] {
                let drag = PlayerWindowResize(frame: frame, pointer: CGPoint(x: x, y: y))
                let height = drag.canvasHeight(proposed: CGSize(width: 640, height: 360), aspect: 16.0 / 9)
                #expect(abs(height - 360) < 0.001)
                let origin = drag.originX(width: 687, centered: false)
                #expect(origin == (x == frame.minX ? frame.maxX - 687 : frame.minX))
                #expect(drag.originX(width: 687, centered: true) + 687.0 / 2 == frame.midX)
            }
        }
    }
}
