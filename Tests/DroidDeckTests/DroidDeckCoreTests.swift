import DroidDeckCore
import Foundation
import Testing

@Suite("DroidDeckCore 单元测试")
struct DroidDeckCoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidDeckCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("config.ini 与 AVD.conf 解析修改并保留未知键")
    func configINIAndAVDConfRoundTrip() throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dir = tempRoot.appendingPathComponent("Test.avd", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let configURL = dir.appendingPathComponent("config.ini")
        let confURL = dir.appendingPathComponent("AVD.conf")
      
        let initialConfig = """
        AvdId = Sample_GUI
        avd.ini.displayname = Sample Android Device
        hw.cpu.ncore = 2
        hw.ramSize = 2048
        hw.lcd.width = 720
        hw.lcd.height = 1280
        hw.lcd.density = 320
        hw.gpu.mode = host
        custom.keepMe = preserved_value
        """
        try initialConfig.write(to: configURL, atomically: true, encoding: .utf8)

        let initialConf = """
        [perAvd]
        loc\\latitude=37.422
        set\\enforceKeycodeForwarding=false
        set\\pauseAvdWhenMinimized=true
        """
        try initialConf.write(to: confURL, atomically: true, encoding: .utf8)

        try AVDStore.updateKeyValueFile(at: configURL, updates: [
            "hw.ramSize": "4096",
            "hw.cpu.ncore": "4"
        ])
        try AVDStore.updateAVDConf(
            at: confURL,
            enforceKeycodeForwarding: true,
            pauseWhenMinimized: false
        )

        let parsed = AVDStore.parseAVDConfig(
            avdIdFallback: "fallback",
            target: "android-25",
            configURL: configURL,
            avdConfURL: confURL
        )
        #expect(parsed.avdId == "Sample_GUI")
        #expect(parsed.ramMB == 4096)
        #expect(parsed.cpuCores == 4)
        #expect(parsed.enforceKeycodeForwarding == true)
        #expect(parsed.pauseWhenMinimized == false)

        let rawMap = AVDStore.parseKeyValueFile(at: configURL)
        #expect(rawMap["custom.keepMe"] == "preserved_value")
        let confMap = AVDStore.parseKeyValueFile(at: confURL)
        #expect(confMap["loc\\latitude"] == "37.422")
    }

    @Test("覆盖安装移除旧可执行文件后，仍识别原内置引擎，拒绝无关进程和已退出的 PID")
    func detachedEngineAfterUpdate() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["qemu-system-aarch64-headless", "unrelated-helper"] {
            // Simulate replacing the bundle without starting a VM or touching a real AVD.
            let file = root.appendingPathComponent(name)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: file)
            let child = Process()
            child.executableURL = file
            child.arguments = ["15"]
            try child.run()
            defer {
                if child.isRunning { child.terminate() }
                child.waitUntilExit()
            }
            let row = RunningProcessInfo(pid: child.processIdentifier, ppid: getpid(), avdId: "fixture",
                                         port: 5554, isHeadless: true, rssMB: 0, cpuPercent: 0,
                                         commandLine: "qemu-system-aarch64-headless -avd fixture -port 5554")
            let expected = name == "qemu-system-aarch64-headless"
            #expect(ProcessMonitor.current(row) == expected)
            try FileManager.default.removeItem(at: file)
            #expect(ProcessMonitor.current(row) == expected)
            child.terminate()
            child.waitUntilExit()
            #expect(!ProcessMonitor.current(row))
        }
    }

    @Test("ps 进程解析精准区分有窗口与无窗口 headless 实例")
    func parseQemuProcessesDistinguishesGUIAndHeadless() {
        let samplePS = """
        63003 24778 194576 3.5 /Users/try/Library/Android/sdk/emulator/qemu/darwin-aarch64/qemu-system-aarch64-headless -avd Sample_Headless -port 5556 -no-window
        70001     1 512000 12.4 /Users/try/Library/Android/sdk/emulator/qemu/darwin-aarch64/qemu-system-aarch64 -avd Sample_GUI -port 5554 -gpu host -no-audio
        70002     1 120000 1.0 /usr/bin/some-other-process --port 5558
        70003     1 120000 1.0 /Users/try/Library/Android/sdk/emulator/qemu/darwin-aarch64/qemu-system-aarch64 -avd MissingPort
        """
        let procs = ProcessMonitor.parseQemuProcesses(from: samplePS)
        #expect(procs.count == 3)
        #expect(procs.first { $0.avdId == "MissingPort" }?.port == 0)

        let headless = procs.first { $0.avdId == "Sample_Headless" }
        #expect(headless?.pid == 63003)
        #expect(headless?.port == 5556)
        #expect(headless?.isHeadless == true)
        #expect(headless?.rssMB == 190)

        let gui = procs.first { $0.avdId == "Sample_GUI" }
        #expect(gui?.pid == 70001)
        #expect(gui?.port == 5554)
        #expect(gui?.isHeadless == false)
        #expect(gui?.rssMB == 500)
    }

    @Test("adb devices 状态解析")
    func parseADBDevices() {
        let output = """
        List of devices attached
        emulator-5554\tdevice
        emulator-5556\toffline
        * daemon started successfully
        """
        let map = ProcessMonitor.parseADBDevices(from: output)
        #expect(map["emulator-5554"] == "device")
        #expect(map["emulator-5556"] == "offline")
        #expect(map.count == 2)
    }

    @Test("偶数端口自动分配")
    func portAllocation() {
        #expect(AVDStore.nextAvailablePort(usedPorts: []) == 5554)
        #expect(AVDStore.nextAvailablePort(usedPorts: [5554, 5556]) == 5558)
        #expect(AVDStore.nextAvailablePort(usedPorts: [5554, 5558]) == 5556)
        #expect(AVDStore.nextAvailablePort(usedPorts: [], startingAt: 5555) == 5556)
    }

    @Test("新建与克隆默认递增命名规则")
    func instanceDefaultNaming() {
        let first = AVDStore.suggestNewInstanceNames(existingIds: [], existingDisplayNames: [])
        #expect(first.displayName == "DroidDeck-1")
        #expect(first.avdId == "DroidDeck_1")

        let second = AVDStore.suggestNewInstanceNames(
            existingIds: ["DroidDeck_1"],
            existingDisplayNames: ["DroidDeck-1"]
        )
        #expect(second.displayName == "DroidDeck-2")
        #expect(second.avdId == "DroidDeck_2")

        let cloneDefault = AVDStore.suggestClonedInstanceNames(
            sourceDisplayName: "DroidDeck-1",
            sourceAvdId: "DroidDeck_1",
            existingIds: ["DroidDeck_1", "DroidDeck_2"],
            existingDisplayNames: ["DroidDeck-1", "DroidDeck-2"]
        )
        #expect(cloneDefault.displayName == "DroidDeck-3")
        #expect(cloneDefault.avdId == "DroidDeck_3")

        let cloneCustom = AVDStore.suggestClonedInstanceNames(
            sourceDisplayName: "游戏主号",
            sourceAvdId: "GameMain",
            existingIds: ["GameMain", "GameMain_1"],
            existingDisplayNames: ["游戏主号", "游戏主号-1"]
        )
        #expect(cloneCustom.displayName == "游戏主号-2")
        #expect(cloneCustom.avdId == "GameMain_2")
    }

    @Test("AVD 新建、APFS 秒级克隆、锁清理与删除")
    func createCloneAndDeleteAVD() async throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let avdHome = tempRoot.appendingPathComponent("avd", isDirectory: true)
        let fakeSDK = tempRoot.appendingPathComponent("sdk", isDirectory: true)
        let sysImgDir = fakeSDK.appendingPathComponent("system-images/android-25/default/arm64-v8a", isDirectory: true)
        try FileManager.default.createDirectory(at: sysImgDir, withIntermediateDirectories: true)
        try Data("fake-img".utf8).write(to: sysImgDir.appendingPathComponent("system.img"))

        let storeFile = tempRoot.appendingPathComponent("profiles.json")
        let avdStore = AVDStore(avdHomeURL: avdHome, storeFileURL: storeFile)
        var persisted = PersistedStore()

        let cfg = AVDConfig(avdId: "Test_Base", displayName: "测试原机", cpuCores: 2, ramMB: 1024)
        let prof = InstanceProfile(avdId: "Test_Base", preferredPort: 5554, useCustomRamdisk: false)
        try avdStore.createNewAVD(config: cfg, profile: prof, sdkRoot: fakeSDK.path, store: &persisted)

        let baseDir = avdHome.appendingPathComponent("Test_Base.avd")
        try Data("userdata-bytes".utf8).write(to: baseDir.appendingPathComponent("userdata-qemu.img"))
        try Data("lock".utf8).write(to: baseDir.appendingPathComponent("hardware-qemu.ini.lock"))
        try Data("hw".utf8).write(to: baseDir.appendingPathComponent("hardware-qemu.ini"))
        try Data("lock2".utf8).write(to: baseDir.appendingPathComponent("multiinstance.lock"))

        // Refuses cloning while running
        var threwRunningError = false
        do {
            try await avdStore.cloneAVD(
                sourceAvdId: "Test_Base",
                newAvdId: "Test_Clone_Fail",
                newDisplayName: "Fail",
                newPort: 5556,
                sourceIsRunning: true,
                store: &persisted
            )
        } catch let error as AVDStoreError {
            if case .sourceIsRunning = error { threwRunningError = true }
        }
        #expect(threwRunningError == true)

        // APFS CoW clone when stopped
        try await avdStore.cloneAVD(
            sourceAvdId: "Test_Base",
            newAvdId: "Test_Clone",
            newDisplayName: "测试克隆体",
            newPort: 5556,
            sourceIsRunning: false,
            store: &persisted
        )

        let cloneDir = avdHome.appendingPathComponent("Test_Clone.avd")
        #expect(FileManager.default.fileExists(atPath: cloneDir.appendingPathComponent("userdata-qemu.img").path))
        #expect(!FileManager.default.fileExists(atPath: cloneDir.appendingPathComponent("hardware-qemu.ini").path))
        #expect(!FileManager.default.fileExists(atPath: cloneDir.appendingPathComponent("hardware-qemu.ini.lock").path))
        #expect(!FileManager.default.fileExists(atPath: cloneDir.appendingPathComponent("multiinstance.lock").path))

        let loaded = try avdStore.loadInstances(store: &persisted)
        #expect(loaded.count == 2)
        let clonedInst = try #require(loaded.first { $0.id == "Test_Clone" })
        #expect(clonedInst.config.displayName == "测试克隆体")
        #expect(clonedInst.profile.preferredPort == 5556)
        #expect(clonedInst.hasStaleLocks == false)

        #expect(avdStore.cleanStaleLocks(avdDirPath: baseDir.path) == 2)
        try avdStore.deleteAVD(avdId: "Test_Clone", avdDirPath: cloneDir.path, isRunning: false, store: &persisted)
        #expect(!FileManager.default.fileExists(atPath: cloneDir.path))
        #expect(try avdStore.loadInstances(store: &persisted).count == 1)
    }

    @Test("宫格窗口坐标计算")
    func computeGridFrames() {
        let items: [(avdId: String, pid: Int32?, lcdWidth: Int, lcdHeight: Int)] = [
            ("A", 1, 720, 1280),
            ("B", 2, 720, 1280),
            ("C", 3, 720, 1280),
            ("D", 4, 720, 1280)
        ]
        let frames = WindowArranger.computeGridFrames(
            items: items,
            screenOriginX: 0,
            screenTopY: 25,
            screenWidth: 1440,
            screenHeight: 875,
            columns: 3,
            preferredWidth: 360,
            gap: 16
        )
        #expect(frames.count == 4)
        #expect(frames[0].y == frames[1].y)
        #expect(frames[1].y == frames[2].y)
        #expect(frames[3].y > frames[0].y)
        #expect(frames[0].x < frames[1].x)
        #expect(frames[1].x < frames[2].x)
        for f in frames {
            #expect(f.x >= 0)
            #expect(f.y >= 25)
            #expect(f.x + f.width <= 1440)
            #expect(f.y + f.height <= 900)
        }

        let native = WindowArranger.computeGridFrames(
            items: [("native", 1, 720, 1280)], screenOriginX: 0, screenTopY: 0,
            screenWidth: 1440, screenHeight: 900, columns: 1, preferredWidth: 360,
            gap: 16, chromeHeight: 70, chromeWidth: 47
        )[0]
        #expect(abs(Double(native.width - 47) / Double(native.height - 70) - 720.0 / 1280.0) < 0.01)
    }

    @Test("额外启动参数带引号拆分")
    func shellExtraArgsSplitting() {
        let args = ShellRunner.splitExtraArguments("-show-kernel -prop 'persist.test=hello world' \"-dns-server\" 8.8.8.8")
        #expect(args == ["-show-kernel", "-prop", "persist.test=hello world", "-dns-server", "8.8.8.8"])
    }
}
