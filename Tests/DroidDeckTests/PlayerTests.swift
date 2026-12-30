import AppKit
import Testing
@testable import DroidDeckCore

private actor RecordingTransport: EmulatorTransport {
    private(set) var inputs: [PlayerInput] = []
    nonisolated func close() {}
    func status() async throws -> EmulatorStatus { throw TransportError.unavailable }
    func screenshot() async throws -> EmulatorFrame { throw TransportError.noFrame }
    func streamFrames(_ consume: @Sendable (EmulatorFrame) async throws -> Void) async throws {}
    func send(_ events: [PlayerInput]) async throws { inputs += events }
    func rotate(landscape: Bool) async throws {}
    func setClipboard(_ text: String) async throws {}
    func getClipboard() async throws -> String { "" }
}

private actor SlowRecordingTransport: EmulatorTransport {
    private(set) var inputs: [PlayerInput] = []
    nonisolated func close() {}
    func status() async throws -> EmulatorStatus { throw TransportError.unavailable }
    func screenshot() async throws -> EmulatorFrame { throw TransportError.noFrame }
    func streamFrames(_ consume: @Sendable (EmulatorFrame) async throws -> Void) async throws {}
    func send(_ events: [PlayerInput]) async throws {
        try await Task.sleep(for: .milliseconds(40))
        inputs += events
    }
    func rotate(landscape: Bool) async throws {}
    func setClipboard(_ text: String) async throws {}
    func getClipboard() async throws -> String { "" }
}

private actor FailingInputTransport: EmulatorTransport {
    nonisolated func close() {}
    func status() async throws -> EmulatorStatus { throw TransportError.unavailable }
    func screenshot() async throws -> EmulatorFrame { throw TransportError.unavailable }
    func streamFrames(_ consume: @Sendable (EmulatorFrame) async throws -> Void) async throws {}
    func send(_ events: [PlayerInput]) async throws { throw TransportError.unavailable }
    func rotate(landscape: Bool) async throws {}
    func setClipboard(_ text: String) async throws {}
    func getClipboard() async throws -> String { throw TransportError.unavailable }
}


private actor ClipboardRecordingTransport: EmulatorTransport {
    private(set) var inputs: [PlayerInput] = []
    private(set) var clipboardWrites: [String] = []
    nonisolated func close() {}
    func status() async throws -> EmulatorStatus { throw TransportError.unavailable }
    func screenshot() async throws -> EmulatorFrame { throw TransportError.noFrame }
    func streamFrames(_ consume: @Sendable (EmulatorFrame) async throws -> Void) async throws {}
    func send(_ events: [PlayerInput]) async throws { inputs += events }
    func rotate(landscape: Bool) async throws {}
    func setClipboard(_ text: String) async throws {
        clipboardWrites.append(text)
        try await Task.sleep(for: .milliseconds(5))
    }
    func getClipboard() async throws -> String { "" }
}

private func playerTestFrame(width: Int, height: Int, rotation: Int = 0) throws -> EmulatorFrame {
    var image = ProtoWriter()
    image.field(1, message: EmulatorProto.ImageFormat(format: 1, width: Int32(width),
        height: Int32(height), display: Int32(rotation)).encoded)
    image.field(4, bytes: Data(repeating: 0, count: width * height * 4))
    return try EmulatorFrame(image.data)
}

struct PlayerTests {
    @Test("Unicode 文本走剪贴板粘贴，不依赖模拟器屏幕键盘")
    @MainActor
    func unicodePasteUsesClipboardShortcut() async throws {
        let transport = RecordingTransport()
        let queue = PlayerInputQueue(transport)
        queue.paste("你好🙂")
        for _ in 0..<80 {
            if await transport.inputs.count >= 3 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = await queue.finish()
        #expect(await transport.inputs == [.keyDown("Control"), .key("v"), .keyUp("Control")])
    }

    @Test("有 ADB 粘贴回退时不再把 Ctrl+V 作为普通字符发送")
    @MainActor
    func pasteFallbackReplacesKeyboardShortcut() async throws {
        let transport = RecordingTransport()
        var fallbackCalls = 0
        let queue = PlayerInputQueue(transport) {
            fallbackCalls += 1
        }
        queue.paste("你好🙂")
        for _ in 0..<80 where fallbackCalls == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = await queue.finish()
        #expect(fallbackCalls == 1)
        #expect(await transport.inputs.isEmpty)
    }

    @Test("连续 Unicode 粘贴按调用顺序写入剪贴板，并完整释放 Control")
    @MainActor
    func pasteSequencePreservesOrder() async throws {
        let transport = ClipboardRecordingTransport()
        let queue = PlayerInputQueue(transport)
        queue.paste("第一段🙂")
        queue.paste("第二段中文")
        for _ in 0..<200 {
            let writes = await transport.clipboardWrites
            let inputs = await transport.inputs
            if writes.count == 2 && inputs.count >= 6 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = await queue.finish()
        #expect(await transport.clipboardWrites == ["第一段🙂", "第二段中文"])
        #expect(await transport.inputs == [
            .keyDown("Control"), .key("v"), .keyUp("Control"),
            .keyDown("Control"), .key("v"), .keyUp("Control")
        ])
    }

    @Test("零位移滚轮不注入伪触摸")
    @MainActor
    func zeroDistanceScrollIsIgnored() async throws {
        let transport = RecordingTransport()
        let queue = PlayerInputQueue(transport)
        let point = TouchPixel(40, 80)
        queue.scroll(from: point, to: point)
        try await Task.sleep(for: .milliseconds(20))
        _ = await queue.finish()
        #expect(await transport.inputs.isEmpty)
    }

    @Test("旋转时释放已发送的多触点，避免残留按下状态")
    @MainActor
    func rotationReleasesPinchContacts() async throws {
        _ = NSApplication.shared
        let transport = RecordingTransport()
        let queue = PlayerInputQueue(transport)
        let canvas = NativePlayerCanvas(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        canvas.input = queue
        try canvas.present(playerTestFrame(width: 4, height: 2))
        queue.pinchBegin(center: TouchPixel(2, 1), width: 4, height: 2)
        for _ in 0..<80 {
            if await transport.inputs.count >= 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try canvas.present(playerTestFrame(width: 2, height: 4, rotation: 1))
        for _ in 0..<80 {
            if await transport.inputs.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = await queue.finish()
        let inputs = await transport.inputs
        guard inputs.count >= 2 else {
            #expect(Bool(false), "旋转应发送多触点释放")
            return
        }
        guard case .touches(let release) = inputs[1] else {
            #expect(Bool(false), "旋转释放应使用多触点编码")
            return
        }
        #expect(release.count == 2 && release.allSatisfy { $0.pressure == 0 })
    }

    @Test("横竖屏共用显示区域，四角映射至有效自然像素")
    func geometry() {
        let area = CGRect(x: 10, y: 20, width: 400, height: 400)
        let corners = [TouchPixel(0, 0), TouchPixel(719, 0), TouchPixel(719, 1279), TouchPixel(0, 1279)]
        for angle in 0...3 {
            let portrait = angle.isMultiple(of: 2)
            let layout = PlayerGeometry(width: portrait ? 720 : 1280, height: portrait ? 1280 : 720, rotation: angle)
            let rect = layout.rect(in: area)
            #expect(rect.midX == area.midX && rect.midY == area.midY)
            #expect(layout.pixel(area.origin, in: area) == nil)
            #expect(layout.pixel(CGPoint(x: rect.maxX, y: rect.maxY), in: area) == nil)
            let points = [rect.origin, CGPoint(x: rect.maxX-0.01, y: rect.minY),
                          CGPoint(x: rect.maxX-0.01, y: rect.maxY-0.01), CGPoint(x: rect.minX, y: rect.maxY-0.01)]
            for (index, point) in points.enumerated() {
                #expect(layout.pixel(point, in: area) == corners[(angle + index) % 4])
            }
        }
    }

    @Test("黑边按下不注入，移动合并，抬起保序，关窗释放")
    @MainActor
    func gestures() async throws {
        let transport = RecordingTransport()
        let queue = PlayerInputQueue(transport)
        let a = TouchPixel(1, 2), b = TouchPixel(9, 10)
        queue.down(nil)
        queue.drag(a)
        queue.release(at: a)
        queue.down(a)
        for x in 0...100 { queue.drag(TouchPixel(x, 3)) }
        queue.drag(b)
        queue.release()
        queue.key("GoHome")
        queue.down(a)
        for _ in 0..<40 {
            if await transport.inputs.count >= 5 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let release = await queue.finish()
        #expect(release == nil)
        let inputs = await transport.inputs
        #expect(inputs == [a.down, b.down, b.up, .key("GoHome"), a.down, a.up])
    }

    @Test("滚轮生成有序短滑动，不覆盖已有触点")
    @MainActor
    func wheel() async throws {
        let transport = RecordingTransport()
        let queue = PlayerInputQueue(transport)
        queue.scroll(from: TouchPixel(40, 80), to: TouchPixel(40, 20))
        for _ in 0..<40 {
            if await transport.inputs.count >= 8 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = await queue.finish()
        let inputs = await transport.inputs
        #expect(inputs.first == .touch(x: 40, y: 80, pressure: 512))
        #expect(inputs.last == .touch(x: 40, y: 20, pressure: 0))
        #expect(inputs.count == 8)
    }

    @Test("捏合手势发送成对触点并在结束时释放")
    @MainActor
    func pinch() async throws {
        let transport = RecordingTransport()
        let queue = PlayerInputQueue(transport)
        queue.pinchBegin(center: TouchPixel(100, 200))
        queue.pinchMove(magnification: 0.5)
        queue.pinchEnd()
        for _ in 0..<40 {
            if await transport.inputs.count >= 3 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = await queue.finish()
        let inputs = await transport.inputs
        #expect(inputs.count == 3)
        guard inputs.count == 3 else { return }
        guard case .touches(let begin) = inputs[0], case .touches(let move) = inputs[1],
              case .touches(let end) = inputs[2] else {
            #expect(Bool(false), "捏合事件必须使用多触点编码")
            return
        }
        #expect(begin.count == 2 && move.count == 2 && end.count == 2)
        #expect(begin.allSatisfy { $0.pressure == 512 })
        #expect(move.allSatisfy { $0.pressure == 512 })
        #expect(end.allSatisfy { $0.pressure == 0 })
        #expect(begin[0].id == 0 && begin[1].id == 1)
    }

    @Test("端口并发预留，避开 ADB 和控制服务，耗尽后报错")
    func reservations() async throws {
        let pool = LaunchPorts()
        let blocked: Set<Int> = [5555, 8556]
        async let first = pool.reserve(avd: "a", preferred: 5554, native: true, busy: blocked, available: { _ in true })
        async let second = pool.reserve(avd: "b", preferred: 5554, native: true, busy: blocked, available: { _ in true })
        let (a, b) = try await (first, second)
        #expect(a.ports.isDisjoint(with: b.ports))
        #expect(Set([a.console, b.console]) == [5558, 5560])
        await #expect(throws: EmulatorControllerError.self) {
            try await pool.reserve(avd: "a", preferred: 5580, native: true, busy: [], available: { _ in true })
        }
        await pool.finish(avd: "a", lease: a, launched: false)
        let c = try await pool.reserve(avd: "c", preferred: a.console, native: true, busy: [], available: { _ in true })
        #expect(c.console == a.console)
        await #expect(throws: EmulatorControllerError.self) {
            try await pool.reserve(avd: "d", preferred: 5554, native: true, busy: [], available: { _ in false })
        }
    }

    @Test("验证冲突参数与实际进程的鉴权端口")
    func policy() throws {
        for value in ["-port 5554", "-ports 5554,5555", "--grpc=9090", "-grpc-use-jwt", "-no_window",
                      "-idle-grpc-timeout 1", "@other", "-qemu -port 5554"] {
            #expect(throws: EmulatorControllerError.self) { try EmulatorController.validateNativeArguments(value) }
        }
        try EmulatorController.validateNativeArguments("-no-metrics")
        let ps = "42 1 512 5 /bin/qemu-system-aarch64 -avd demo -no-window -port 5558 -grpc 9000"
        #expect(ProcessMonitor.parseQemuProcesses(from: ps).first?.grpcPort == nil)
        #expect(ProcessMonitor.parseQemuProcesses(from: ps + " -grpc-use-token").first?.grpcPort == 9000)
        #expect(ProcessMonitor.parseQemuProcesses(from: ps + " -grpc-use-token -grpc 9999").first?.grpcPort == nil)
    }

    @Test("SDK 环境检查能指出缺失组件而不启动模拟器")
    func sdkEnvironment() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var settings = GlobalSettings.makeDefault()
        settings.sdkRoot = root.path
        let item = EmulatorInstance(config: .init(avdId: "missing", displayName: "missing"),
                                    profile: .init(avdId: "missing", preferredPort: 5554),
                                    avdDirPath: root.appendingPathComponent("missing.avd").path)
        let report = SDKEnvironmentChecker.inspect(settings: settings, instance: item)
        #expect(!report.isReady)
        #expect(report.issues.contains { $0.contains("SDK") })
    }

    @Test("原生发布开关关闭时回到 Qt 参数路径")
    func nativeReleaseSwitch() {
        let controller = EmulatorController(avdStore: AVDStore(), processMonitor: ProcessMonitor())
        let item = EmulatorInstance(config: .init(avdId: "switch", displayName: "switch"),
                                    profile: .init(avdId: "switch", preferredPort: 5554, useNativeWindow: true),
                                    avdDirPath: "/tmp/switch.avd")
        let native = controller.buildLaunchArguments(instance: item, port: 5554, headless: false,
                                                     nativePlayerEnabled: true)
        #expect(native.contains("-grpc") && native.contains("-grpc-use-token") && native.contains("-no-window"))
        let qt = controller.buildLaunchArguments(instance: item, port: 5554, headless: false,
                                                 nativePlayerEnabled: false)
        #expect(!qt.contains("-grpc") && !qt.contains("-grpc-use-token") && !qt.contains("-no-window"))
        #expect(!EmulatorController.usesNativeWindow(item, enabled: false))
        #expect(EmulatorController.usesNativeWindow(item, enabled: true))
        let legacy = EmulatorInstance(config: .init(avdId: "legacy", displayName: "legacy"),
                                      profile: .init(avdId: "legacy", preferredPort: 5556),
                                      avdDirPath: "/tmp/legacy.avd")
        #expect(legacy.profile.useNativeWindow == nil)
        #expect(EmulatorController.usesNativeWindow(legacy, enabled: true))
        let legacyArgs = controller.buildLaunchArguments(instance: legacy, port: 5556, headless: false,
                                                          nativePlayerEnabled: true)
        #expect(legacyArgs.contains("-grpc") && legacyArgs.contains("-no-window"))
        let headless = controller.buildLaunchArguments(instance: item, port: 5554, headless: true,
                                                       nativePlayerEnabled: false)
        #expect(headless.contains("-no-window") && !headless.contains("-grpc"))
    }

    @Test("键鼠映射按键、技能连点和紧急释放保持触点成对")
    @MainActor
    func keyMappingRouter() async throws {
        let transport = RecordingTransport()
        let queue = PlayerInputQueue(transport)
        let mapping = KeyMapping.defaultMapping()
        let router = try MappingRouter(mapping: mapping, input: queue,
                                       layout: PlayerGeometry(width: 720, height: 1280, rotation: 0))
        #expect(router.down(13))
        #expect(router.down(13))
        #expect(router.up(13))
        #expect(router.down(38))
        #expect(router.up(38))
        try await Task.sleep(for: .milliseconds(30))
        router.stop()
        for _ in 0..<60 {
            if await transport.inputs.count >= 4 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let inputs = await transport.inputs
        #expect(inputs.contains { if case .touches(let points) = $0 { return points.contains { $0.pressure == 512 } }; return false })
        #expect(inputs.contains { if case .touches(let points) = $0 { return points.contains { $0.pressure == 0 } }; return false })
        _ = await queue.finish()
    }

    @Test("连点在输入发送线程忙碌时仍会持续，并在抬键时完整释放")
    @MainActor
    func keyMappingRepeatsWhileSending() async throws {
        let transport = SlowRecordingTransport()
        let queue = PlayerInputQueue(transport)
        var mapping = KeyMapping.defaultMapping()
        mapping.skills[0].tapsPerSecond = 15
        let router = try MappingRouter(mapping: mapping, input: queue,
                                       layout: PlayerGeometry(width: 720, height: 1280, rotation: 0))
        #expect(router.down(mapping.skills[0].key))
        // Other AppKit tests share the main actor. Wait for the actual repeated
        // down events before stopping, rather than sampling a fixed time slice.
        for _ in 0..<200 {
            if await transport.inputs.count >= 5 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(router.up(mapping.skills[0].key))
        router.stop()
        _ = await queue.finish()
        let inputs = await transport.inputs
        let skillEvents = inputs.filter {
            guard case .touches(let points) = $0 else { return false }
            return points.contains { $0.id == 3 }
        }
        #expect(skillEvents.count >= 6)
        guard case .touches(let points) = skillEvents.last else {
            Issue.record("连点结束时缺少触点事件")
            return
        }
        #expect(points.contains { $0.id == 3 && $0.pressure == 0 })
    }

    @Test("输入发送失败时保留释放事件供重连")
    @MainActor
    func failedSendRetainsRelease() async {
        let transport = FailingInputTransport()
        let queue = PlayerInputQueue(transport)
        queue.contact(2, at: TouchPixel(12, 34))
        try? await Task.sleep(for: .milliseconds(10))
        let release = await queue.finish()
        guard case .touches(let points) = release else {
            #expect(Bool(false), "发送失败后必须保留触点释放")
            return
        }
        #expect(points == [TouchPoint(x: 12, y: 34, id: 2, pressure: 0)])
    }

    @Test("键鼠映射文件按模拟器和应用隔离并拒绝路径穿越")
    func keyMappingStore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var store = KeyMappingStore(); store.root = root
        let mapping = KeyMapping.defaultMapping()
        try store.save(mapping, avd: "demo", package: "com.example.game")
        #expect(try store.load(avd: "demo", package: "com.example.game") == mapping)
        #expect(try store.load(avd: "demo", package: "other") == nil)
        #expect(throws: MappingError.self) { try store.url(avd: "../bad", package: "game") }
        try store.delete(avd: "demo", package: "com.example.game")
        #expect(try store.load(avd: "demo", package: "com.example.game") == nil)
    }

    @Test("前台窗口解析只接受合法 Android 包名")
    func focusedPackage() {
        let dump = "mCurrentFocus=Window{abc u0 com.example.game/.MainActivity}"
        #expect(KeyMappingStore.focusedPackage(dump) == "com.example.game")
        #expect(KeyMappingStore.focusedPackage("mCurrentFocus=Window{abc u0 bad-name/.Main}" ) == nil)
        #expect(KeyMappingStore.focusedPackage("mCurrentFocus=Window{abc u0 com.one/.A}\nmCurrentFocus=Window{def u0 com.two/.B}") == nil)
        #expect(KeyMappingStore.focusedPackage("mCurrentFocus=Window{abc u0 StatusBar/.StatusBar}\nmCurrentFocus=Window{def u0 com.example.game/.Main}") == "com.example.game")
        #expect(KeyMappingStore.focusedPackage("mCurrentFocus=Window{abc u0 NotificationShade/.Shade}") == nil)
    }

    @Test("按包名映射探测跳过 global.json")
    func perPackageMappingPresence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var store = KeyMappingStore(); store.root = root
        #expect(store.hasPerPackageMappings(avd: "demo") == false)
        try store.save(.defaultMapping(), avd: "demo", package: "global")
        #expect(store.hasPerPackageMappings(avd: "demo") == false)
        try store.save(.defaultMapping(), avd: "demo", package: "com.example.game")
        #expect(store.hasPerPackageMappings(avd: "demo") == true)
    }

    @Test("后台帧准入按 FPS 节流，聚焦和最小化状态即时生效")
    func frameAdmission() async throws {
        let admission = FrameAdmission(enabled: true, maxFPS: 10)
        admission.update(focused: true, miniaturized: false)
        #expect(admission.allow())
        #expect(admission.allow())
        admission.update(focused: false, miniaturized: false)
        #expect(admission.allow())
        #expect(!admission.allow())
        try await Task.sleep(for: .milliseconds(140))
        #expect(admission.allow())
        admission.update(focused: false, miniaturized: true)
        #expect(!admission.allow())
        admission.update(focused: true, miniaturized: false)
        #expect(admission.allow())
    }

    @Test("发现文件严格检查实例、目录、端口和重复键")
    func discovery() throws {
        let endpoint = EmulatorEndpoint(pid: 1, avd: "a", directory: "/tmp/one", console: 5554, port: 8554)
        let raw = "avd.id=a\navd.dir=/tmp/one\nport.serial=5554\nport.adb=5555\ngrpc.port=8554\ngrpc.token=abc=="
        #expect(try endpoint.token(from: raw) == "abc==")
        for invalid in [raw + "\ngrpc.port=8554", raw.replacingOccurrences(of: "one", with: "two"),
                        raw.replacingOccurrences(of: "5555", with: "5557"), raw.replacingOccurrences(of: "abc==", with: "")] {
            #expect(throws: TransportError.identity) { try endpoint.token(from: invalid) }
        }
    }

    @Test("HPACK Huffman 静态向量、动态索引、清空与非法填充")
    func hpack() throws {
        var decoder = HPACK.Decoder()
        let block = Data([0x41,0x8c,0xf1,0xe3,0xc2,0xe5,0xf2,0x3a,0x6b,0xa0,0xab,0x90,0xf4,0xff])
        #expect(try decoder.decode(block)[":authority"] == "www.example.com")
        #expect(try decoder.decode(Data([0xbe]))[":authority"] == "www.example.com")
        #expect(throws: TransportError.malformed) { try decoder.decode(Data([0x20,0xbe])) }
        #expect(throws: TransportError.malformed) { try decoder.decode(Data([0x01,0x81,0xff])) }
    }

    @Test("启动器仅传递单个合法 ID，名称含特殊字符时 plist 可读")
    func launcher() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for invalid in ["droiddeck://open/a?stop=1", "droiddeck://open/../a", "droiddeck://open/a%2Fb",
                        "droiddeck://open/", "droiddeck://kill/a", "other://open/a"] {
            #expect(ToolboxService.launcherID(URL(string: invalid)) == nil)
        }
        let item = EmulatorInstance(config: .init(avdId: "example", displayName: "A & B"),
                                    profile: .init(avdId: "example", preferredPort: 5554), avdDirPath: root.path)
        let url = try await ToolboxService().generateStandaloneLauncherApp(for: item, settings: .makeDefault(),
                                                                          destinationDir: root)
        _ = try await ToolboxService().generateStandaloneLauncherApp(for: item, settings: .makeDefault(),
                                                                     destinationDir: root)
        let plist = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        _ = try PropertyListSerialization.propertyList(from: plist, format: nil)
        let script = try String(contentsOf: url.appendingPathComponent("Contents/MacOS/Launch_example"), encoding: .utf8)
        #expect(script.contains("droiddeck://open/example"))
        #expect(!script.contains("kill") && !script.contains("adb") && !script.contains("nohup"))
    }
}
