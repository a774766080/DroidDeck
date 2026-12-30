import Foundation
import Testing
@testable import DroidDeckCore

private actor Frames {
    var count = 0
    var changed = false
    private var previousSample: Data?
    private var times = [Double]()
    private var sequences = [UInt64]()
    func accept(_ frame: EmulatorFrame) {
        // Keep the probe from becoming the bottleneck. Comparing an entire
        // 3.5 MiB frame on every callback would measure the assertion work,
        // rather than the transport throughput.
        let stride = max(1, frame.pixels.count / 3)
        var sample = Data()
        for offset in [0, stride, min(frame.pixels.count - 64, stride * 2)] {
            sample.append(frame.pixels[offset..<min(frame.pixels.count, offset + 64)])
        }
        if let previousSample, previousSample != sample { changed = true }
        previousSample = Data(sample)
        count += 1
        times.append(Date().timeIntervalSinceReferenceDate)
        sequences.append(frame.sequence)
    }
    func resetMetrics() {
        times.removeAll(keepingCapacity: true)
        sequences.removeAll(keepingCapacity: true)
    }
    func metrics() -> (fps: Double, p95Milliseconds: Double, dropped: UInt64) {
        guard times.count > 1, let first = times.first, let last = times.last, last > first else {
            return (0, 0, 0)
        }
        let intervals = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }.sorted()
        let index = min(intervals.count - 1, Int(Double(intervals.count - 1) * 0.95))
        var dropped: UInt64 = 0
        for pair in zip(sequences.dropFirst(), sequences) where pair.0 > pair.1 + 1 {
            dropped += pair.0 - pair.1 - 1
        }
        return (Double(times.count - 1) / (last - first), intervals[index], dropped)
    }
}

struct SwiftLiveProbe {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DROIDDECK_PROBE_PID"] != nil))
    func live() async throws {
        let env = ProcessInfo.processInfo.environment
        func value(_ key: String) throws -> String { try #require(env["DROIDDECK_PROBE_" + key]) }
        let adb = try value("ADB"), id = try value("ID"), directory = try value("DIR")
        let pid = try #require(Int32(try value("PID")))
        let console = try #require(Int(try value("PORT")))
        let port = try #require(UInt16(try value("GRPC")))
        try #require(id.hasPrefix("DroidDeckProbe-") && directory.contains("droiddeck-probe-client") &&
                     directory.hasSuffix("/avd/\(id).avd"))
        let endpoint = EmulatorEndpoint(pid: pid, avd: id, directory: directory, console: console, port: Int(port))
        func shell(_ args: String...) async -> String {
            let r = await ShellRunner.run(executable: adb, arguments: ["-s", "emulator-\(console)", "shell"] + args,
                                          timeoutSeconds: 10)
            return r.succeeded ? r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        }
        func wait(_ label: String, attempts: Int = 40, _ ready: () async throws -> Bool) async throws {
            for _ in 0..<attempts {
                if try await ready() { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            Issue.record("Timeout waiting for \(label)")
            throw TransportError.timeout
        }
        try await wait("boot", attempts: 480) { await shell("getprop", "sys.boot_completed") == "1" }
        try #require(await shell("getprop", "ro.kernel.qemu.avd_name") == id)
        let boot = await shell("cat", "/proc/sys/kernel/random/boot_id")
        try #require(UUID(uuidString: boot) != nil)
        let client = try await endpoint.connect()
        defer { client.close() }
        let wrongEndpoint = EmulatorEndpoint(pid: pid, avd: id, directory: directory, console: console,
                                             port: Int(port) + 1, started: endpoint.started)
        do {
            _ = try await wrongEndpoint.connect()
            Issue.record("端口归属校验未拒绝错误 gRPC 端口")
        } catch {
            // A discovery file or listener mismatch must never become a usable client.
        }
        let bad = try GRPCTransport(port: port, token: "invalid-probe-credential")
        defer { bad.close() }
        await #expect(throws: TransportError.authentication) { _ = try await bad.status() }
        print("Swift auth PASS", try await client.status().version)
        _ = await shell("input", "keyevent", "82")
        _ = await shell("am", "start", "-W", "-a", "android.settings.SETTINGS")
        func active(_ package: String) async -> Bool {
            await shell("dumpsys", "activity", "activities").split(separator: "\n")
                .contains { $0.contains("mResumedActivity:") && $0.lowercased().contains(package) }
        }
        try await wait("settings") { await active("com.android.settings/") }
        func ui() async -> String {
            _ = await shell("uiautomator", "dump", "/data/local/tmp/dd.xml")
            return await shell("cat", "/data/local/tmp/dd.xml")
        }
        func titles(_ xml: String) -> [String] {
            xml.matches(of: #/text="[^"]+"/#).map { String($0.output) }
        }
        let first = titles(await ui())
        try #require(!first.isEmpty)
        let image = try await client.screenshot()
        // Android 7 raw screencap starts with width, height and pixel format.
        // Compare rows on the static Settings page before choosing a draw direction.
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: adb)
        process.arguments = ["-s", "emulator-\(console)", "exec-out", "screencap"]
        process.standardOutput = pipe
        try process.run()
        let raw = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(raw.count == 12 + image.pixels.count)
        let stride = image.width * 4
        func score(_ reverse: Bool) -> Int {
            (0..<image.height).reduce(0) { total, row in
                let a = row * stride
                let b = 12 + (reverse ? image.height-1-row : row) * stride
                return total + (image.pixels[a..<a+stride] == raw[b..<b+stride] ? 1 : 0)
            }
        }
        print("Matching rows upright / reversed", score(false), score(true))
        try #require(score(false) > score(true))
        let w = Int32(image.width), h = Int32(image.height)
        print("Swift RGBA \(w)x\(h) bytes \(image.pixels.count)")
        let frames = Frames()
        func subscribe() -> Task<Void, Error> {
            Task { try await client.streamFrames { await frames.accept($0) } }
        }
        let task = subscribe()
        defer { task.cancel() }
        try await wait("first frame") { await frames.count > 0 }
        await frames.resetMetrics()
        try await Task.sleep(for: .seconds(3))
        let baselineMetrics = await frames.metrics()
        print(String(format: "Continuous frame metrics %.1f FPS, P95 %.1f ms, dropped %llu",
                     baselineMetrics.fps, baselineMetrics.p95Milliseconds, baselineMetrics.dropped))
        for i in 0...12 {
            try await client.send([.touch(x: w/2, y: h*3/4 - Int32(i)*h/24, pressure: 512)])
            try await Task.sleep(for: .milliseconds(25))
        }
        try await client.send([.touch(x: w/2, y: h/4, pressure: 0)])
        try await wait("gesture frames") { await frames.changed }
        let secondUI = await ui()
        try #require(!titles(secondUI).isEmpty && titles(secondUI) != first)
        let search = try #require(secondUI.firstMatch(of: #/resource-id="[^"]*search[^"]*"[^>]*clickable="true"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"/#))
        let x = try #require(Int32(search.1)) + (try #require(Int32(search.3)))
        let y = try #require(Int32(search.2)) + (try #require(Int32(search.4)))
        try await client.send([.touch(x: x/2, y: y/2, pressure: 512)])
        try await Task.sleep(for: .milliseconds(70))
        try await client.send([.touch(x: x/2, y: y/2, pressure: 0)])
        try #require(await ui().contains("android.widget.EditText"))
        print("Swipe and search tap PASS")
        let sample = "DroidDeck-clipboard 你好🙂"
        try await client.setClipboard(sample)
        try #require(try await client.getClipboard() == sample)
        _ = await shell("input", "keyevent", "279")
        try await wait("clipboard paste") { await ui().contains("DroidDeck-clipboard") }
        print("Clipboard set/get and paste PASS")
        _ = await shell("settings", "put", "system", "accelerometer_rotation", "1")
        _ = await shell("am", "force-stop", "com.android.settings")
        _ = await shell("am", "start", "-W", "-a", "android.settings.SETTINGS")
        try await client.rotate(landscape: true)
        try await wait("rotation") { try await client.screenshot().rotation == 1 }
        try await Task.sleep(for: .seconds(1))
        let rotated = try await client.screenshot()
        let landscape = await ui()
        let button = try #require(landscape.firstMatch(of: #/resource-id="[^"]*search[^"]*"[^>]*clickable="true"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"/#))
        let px = try #require(Int(button.1)) + (try #require(Int(button.3)))
        let py = try #require(Int(button.2)) + (try #require(Int(button.4)))
        let geometry = PlayerGeometry(width: rotated.width, height: rotated.height, rotation: rotated.rotation)
        let bounds = CGRect(x: 0, y: 0, width: rotated.width, height: rotated.height)
        let point = try #require(geometry.pixel(CGPoint(x: px/2, y: py/2), in: bounds))
        print("Rotated target", px/2, py/2, "natural", point.x, point.y)
        try await client.send([point.down])
        try await Task.sleep(for: .milliseconds(75))
        try await client.send([point.up])
        let focused = await ui().contains("android.widget.EditText")
        try #require(focused)
        try await client.rotate(landscape: false)
        try await wait("portrait") { try await client.screenshot().rotation == 0 }
        print("Landscape tap and portrait restore PASS")
        try await client.send([.key("GoHome")])
        try await wait("launcher") { await active("launcher") }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let count = await frames.count
        let mmapFrames = Frames()
        let mmapDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("DroidDeck")
        let mmapTask = Task {
            try await client.streamFrames { frame in await mmapFrames.accept(frame) }
        }
        defer { mmapTask.cancel() }
        try await wait("MMAP frame") {
            let files = (try? FileManager.default.contentsOfDirectory(at: mmapDirectory,
                                                                        includingPropertiesForKeys: nil)) ?? []
            return await mmapFrames.count > 1 && files.contains { $0.lastPathComponent.hasPrefix("frame-") }
        }
        let mmapFiles = (try? FileManager.default.contentsOfDirectory(at: mmapDirectory,
                                                                        includingPropertiesForKeys: nil)) ?? []
        let mmapFile = try #require(mmapFiles.first { $0.lastPathComponent.hasPrefix("frame-") })
        let attributes = try FileManager.default.attributesOfItem(atPath: mmapFile.path)
        try #require((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        mmapTask.cancel()
        await #expect(throws: CancellationError.self) { try await mmapTask.value }
        try await wait("MMAP cleanup", attempts: 20) {
            let files = (try? FileManager.default.contentsOfDirectory(at: mmapDirectory,
                                                                        includingPropertiesForKeys: nil)) ?? []
            return !files.contains { $0.lastPathComponent.hasPrefix("frame-") }
        }
        for _ in 0..<5 {
            let cycle = Task {
                try await client.streamFrames { _ in }
            }
            try await Task.sleep(for: .milliseconds(250))
            cycle.cancel()
            _ = try? await cycle.value
            try await wait("repeated MMAP cleanup", attempts: 20) {
                let files = (try? FileManager.default.contentsOfDirectory(at: mmapDirectory,
                                                                            includingPropertiesForKeys: nil)) ?? []
                return !files.contains { $0.lastPathComponent.hasPrefix("frame-") }
            }
        }
        print("MMAP stream, copied frame and cancellation PASS")
        let passiveClient = try await endpoint.connect()
        let passiveFrames = Frames()
        let passiveTask = Task {
            try await passiveClient.streamFrames { frame in await passiveFrames.accept(frame) }
        }
        try await wait("passive disconnect frame") { await passiveFrames.count > 0 }
        passiveClient.close()
        do {
            _ = try await passiveTask.value
            Issue.record("被动断流没有结束")
        } catch {
            print("Passive disconnect PASS")
        }
        let next = subscribe()
        defer { next.cancel() }
        try await wait("resubscribe") { await frames.count > count }
        next.cancel()
        await #expect(throws: CancellationError.self) { try await next.value }
        _ = try await client.status()
        client.close()
        let second = try await endpoint.connect()
        defer { second.close() }
        _ = try await second.screenshot()
        try #require(await shell("cat", "/proc/sys/kernel/random/boot_id") == boot)
        try #require(await active("launcher"))
        print("Swift stream, input, cancellation, resubscription, reconnect PASS (\(count) frames)")
    }
}
