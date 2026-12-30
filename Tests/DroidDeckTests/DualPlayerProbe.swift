import AppKit
import Testing
@testable import DroidDeckCore

struct DualPlayerProbe {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DROIDDECK_DUAL"] != nil))
    @MainActor
    func twoWindows() async throws {
        let env = ProcessInfo.processInfo.environment
        let id = try #require(env["DROIDDECK_DUAL"])
        let home = URL(fileURLWithPath: try #require(env["ANDROID_AVD_HOME"]))
        let work = home.deletingLastPathComponent()
        try #require(work.lastPathComponent.contains("droiddeck-probe-client") && id.hasPrefix("DroidDeckProbe-"))
        let names = [id, id + "-B"]
        let store = AVDStore(avdHomeURL: home, storeFileURL: work.appendingPathComponent("profiles.json"))
        let monitor = ProcessMonitor()
        let controller = EmulatorController(avdStore: store, processMonitor: monitor, logs: work)
        var settings = GlobalSettings.makeDefault()
        settings.sdkRoot = try #require(env["ANDROID_SDK_ROOT"])
        let config = settings
        let items = names.map { name in
            let directory = home.appendingPathComponent(name + ".avd")
            let profile = AVDStore.parseAVDConfig(avdIdFallback: name, target: "android-\(env["DROIDDECK_PROBE_API"] ?? "25")",
                configURL: directory.appendingPathComponent("config.ini"), avdConfURL: directory.appendingPathComponent("AVD.conf"))
            return EmulatorInstance(config: profile,
                profile: InstanceProfile(avdId: name, preferredPort: 5554, useCustomRamdisk: false,
                    autoLaunchPackage: "", useNativeWindow: true, extraArgs: "-no-metrics"),
                avdDirPath: home.appendingPathComponent(name + ".avd").path)
        }
        async let first = controller.start(instance: items[0], headless: false, settings: config, activePorts: [])
        async let second = controller.start(instance: items[1], headless: true, settings: config, activePorts: [])
        let children = try await [first, second]
        try #require(children[0].port != children[1].port)
        print("Dual launch", children)
        var active = items
        for _ in 0..<180 {
            let snap = await monitor.poll(adbPath: config.adbPath)
            for i in items.indices {
                guard let proc = snap.runningByAvd[names[i]] else { continue }
                try #require(proc.pid == children[i].pid && proc.port == children[i].port)
                try #require(proc.grpcPort == proc.port + 3000)
                if snap.bootCompletedSerials.contains("emulator-\(proc.port)") {
                    active[i].process = proc
                    active[i].state = .runningHeadless(pid: proc.pid, port: proc.port, adbReady: true,
                        bootCompleted: true, cpuPercent: proc.cpuPercent, memoryMB: proc.rssMB)
                }
            }
            if active.allSatisfy({ $0.nativeEndpoint != nil }) {
                try #require(snap.hostStats.headlessCount >= 2)
                break
            }
            try await Task.sleep(for: .milliseconds(750))
        }
        try #require(active.allSatisfy { $0.nativeEndpoint != nil })
        func shell(_ i: Int, _ args: String...) async -> String {
            let result = await ShellRunner.run(executable: config.adbPath, arguments:
                ["-s", "emulator-\(children[i].port)", "shell"] + args, timeoutSeconds: 10)
            return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func activity(_ i: Int, _ package: String) async -> Bool {
            await shell(i, "dumpsys", "activity", "activities").split(separator: "\n")
                .contains { ($0.contains("ResumedActivity") || $0.contains("topResumedActivity")) && $0.lowercased().contains(package) }
        }
        for i in items.indices {
            let proc = try #require(active[i].process)
            try #require(await ProcessMonitor.matchesGuest(proc, adbPath: config.adbPath))
            _ = await shell(i, "input", "keyevent", "82")
            _ = await shell(i, "am", "start", "-W", "-a", "android.settings.SETTINGS")
            try #require(await activity(i, "com.android.settings/"))
        }
        let boot = await shell(0, "cat", "/proc/sys/kernel/random/boot_id")
        try #require(UUID(uuidString: boot) != nil)
        _ = NSApplication.shared
        let players = NativePlayerCoordinator()
        defer { players.reconcile([]) }
        players.open(active[0])
        players.open(active[0])
        try #require(players.windows.count == 1)
        players.open(active[1])
        func wait(_ ready: () async -> Bool) async throws {
            for _ in 0..<80 {
                if await ready() { return }
                try await Task.sleep(for: .milliseconds(200))
            }
            throw TransportError.timeout
        }
        try await wait { players.windows.count == 2 && players.windows.values.allSatisfy { $0.canvas.input != nil } }
        let outcome = await WindowArranger().arrangeWindows(instances: active, settings: config,
                                                             nativeWindows: players.visibleWindows)
        guard case .arrangedLive(2) = outcome else { throw TransportError.malformed }
        let a = try #require(players.windows[names[0]])
        let b = try #require(players.windows[names[1]])
        let rectA = try #require(a.window?.frame)
        let rectB = try #require(b.window?.frame)
        try #require(!rectA.intersects(rectB))
        for canvas in [a.canvas, b.canvas] {
            let image = try #require(canvas.image)
            let png = try NativePlayerWindowController.png(image)
            let decoded = try #require(NSBitmapImageRep(data: png))
            try #require(decoded.pixelsWide == image.width && decoded.pixelsHigh == image.height)
            try #require(canvas.window?.firstResponder === canvas)
        }
        let homeEvent = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: a.window?.windowNumber ?? 0, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: 115))
        a.canvas.keyDown(with: homeEvent)
        try await wait { await activity(0, "launcher") }
        try #require(await activity(1, "com.android.settings/"))
        players.close(id)
        try #require(players.windows.count == 1)
        b.canvas.input?.key("GoHome")
        try await wait { await activity(1, "launcher") }
        for _ in 0..<10 {
            players.open(active[0])
            try await wait { players.windows[id]?.canvas.input != nil }
            try #require(players.windows[id]?.canvas.image != nil)
            players.close(id)
            try #require(players.windows.count == 1)
        }
        players.open(active[0])
        try await wait { players.windows[id]?.canvas.input != nil }
        try #require(players.windows[id] !== a)
        try #require(await shell(0, "cat", "/proc/sys/kernel/random/boot_id") == boot)
        try #require(ProcessMonitor.current(try #require(active[0].process)))
        let package = "com.droiddeck.probe"
        let apk = work.appendingPathComponent("probe.apk")
        for i in items.indices {
            try #require(await shell(i, "pm", "list", "packages", package).isEmpty)
        }
        let install = await ToolboxService().installAPK(apkURL: apk, targets: [active[0]], adbPath: config.adbPath)
        try #require(install.first?.success == true, Comment(rawValue: install.first?.message ?? "missing result"))
        try #require(await shell(0, "pm", "path", package).hasPrefix("package:/data/"))
        try #require(await shell(1, "pm", "list", "packages", package).isEmpty)
        print("APK target isolation PASS")
        let split = work.appendingPathComponent("split.apk")
        let multiple = await ToolboxService().installAPK(apkURLs: [apk, split], targets: [active[0]], adbPath: config.adbPath)
        try #require(multiple.first?.success == true, Comment(rawValue: multiple.first?.details ?? multiple.first?.message ?? "missing result"))
        let paths = await shell(0, "pm", "path", package)
        try #require(paths.contains("base.apk") && paths.contains("split_config.test.apk"))
        try #require(await shell(1, "pm", "list", "packages", package).isEmpty)
        print("Split APK target isolation PASS")
        var mismatch = active[1]
        mismatch.process = active[0].process
        let refusal = await ToolboxService().installAPK(apkURL: work.appendingPathComponent("missing.apk"),
                                                        targets: [mismatch], adbPath: config.adbPath)
        try #require(refusal.first?.message.contains("核对") == true)
        players.reconcile([])
        try #require(players.windows.isEmpty)
        let rediscovered = await ProcessMonitor().poll(adbPath: config.adbPath)
        active[0].process = rediscovered.runningByAvd[id]
        let newManager = NativePlayerCoordinator()
        newManager.reconcile(active)
        try #require(newManager.windows.isEmpty)
        newManager.open(active[0])
        try await wait { newManager.windows[id]?.canvas.input != nil }
        newManager.reconcile([])
        try #require(await shell(0, "cat", "/proc/sys/kernel/random/boot_id") == boot)
        try await controller.stop(instance: active[0], adbPath: config.adbPath)
        try #require(await activity(1, "launcher"))
        try await controller.stop(instance: active[1], adbPath: config.adbPath)
        print("Dual windows, grid, independent input, close/reopen, stale target refusal and stop PASS")
    }
}
