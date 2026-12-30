import Foundation
import Testing
@testable import DroidDeckCore

struct SDKEnvironmentTests {
    private let files = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var sdk: URL { root.appendingPathComponent("Android SDK") }
    private var settings: GlobalSettings {
        var result = GlobalSettings.makeDefault()
        result.sdkRoot = sdk.path
        return result
    }
    private var instance: EmulatorInstance {
        EmulatorInstance(config: .init(avdId: "device", displayName: "device"),
            profile: .init(avdId: "device", preferredPort: 5554, useCustomRamdisk: false),
            avdDirPath: root.appendingPathComponent("device.avd").path)
    }

    private func write(_ file: URL, executable: Bool = false) throws {
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: file)
        if executable { try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path) }
    }

    private func makeSDK() throws {
        try write(URL(fileURLWithPath: settings.emulatorPath), executable: true)
        try write(URL(fileURLWithPath: settings.adbPath), executable: true)
        try write(sdk.appendingPathComponent(instance.config.systemImageRelPath).appendingPathComponent("system.img"))
    }

    @Test("拒绝无效 SDK 目录、目录冒充可执行文件及缺少执行权限")
    func sdkPaths() throws {
        defer { try? files.removeItem(at: root) }
        for invalid in ["", "sdk", "/tmp/invalid\npath"] {
            var candidate = settings
            candidate.sdkRoot = invalid
            #expect(!SDKEnvironmentChecker.inspect(settings: candidate).isReady)
        }
        try write(sdk)
        #expect(!SDKEnvironmentChecker.inspect(settings: settings).isReady)
        try files.removeItem(at: sdk)
        try files.createDirectory(atPath: settings.emulatorPath, withIntermediateDirectories: true)
        try write(URL(fileURLWithPath: settings.adbPath))
        let issues = SDKEnvironmentChecker.inspect(settings: settings).issues
        #expect(issues.contains { $0.contains(settings.emulatorPath) })
        #expect(issues.contains { $0.contains(settings.adbPath) })
    }

    @Test("系统镜像须为有效文件，拒绝绝对路径、目录穿越和越界符号链接")
    func systemImage() throws {
        defer { try? files.removeItem(at: root) }
        try makeSDK()
        var item = instance
        let runtime = EngineRuntimeResolver.resolve(settings: settings, bundledRoot: nil,
                                                    managedImagesRoot: root.appendingPathComponent("managed").path)
        let report = SDKEnvironmentChecker.inspect(settings: settings, instance: item, runtime: runtime)
        #expect(report.isReady)
        let outside = root.appendingPathComponent("outside/system.img")
        try write(outside)
        for invalid in ["", "  ", "../outside", "system-images/../../outside", outside.deletingLastPathComponent().path] {
            item.config.systemImageRelPath = invalid
            let invalidReport = SDKEnvironmentChecker.inspect(settings: settings, instance: item, runtime: runtime)
            #expect(!invalidReport.isReady)
            #expect(invalidReport.systemImagePath.isEmpty)
        }
        let file = URL(fileURLWithPath: report.systemImagePath).appendingPathComponent("system.img")
        try files.removeItem(at: file)
        try files.createSymbolicLink(at: file, withDestinationURL: outside)
        #expect(!SDKEnvironmentChecker.inspect(settings: settings, instance: instance, runtime: runtime).isReady)
        try files.removeItem(at: file)
        try files.createDirectory(at: file, withIntermediateDirectories: false)
        #expect(!SDKEnvironmentChecker.inspect(settings: settings, instance: instance, runtime: runtime).isReady)
        try files.removeItem(at: file)
        try Data().write(to: file)
        #expect(!SDKEnvironmentChecker.inspect(settings: settings, instance: instance, runtime: runtime).isReady)
        #expect(SDKEnvironmentChecker.inspect(settings: settings).isReady)
    }

    @Test("仅在启用自定义挂载后检查 Root Ramdisk，可选择 SDK 外部有效镜像")
    func customRamdisk() throws {
        defer { try? files.removeItem(at: root) }
        try makeSDK()
        #expect(!InstanceProfile(avdId: "device", preferredPort: 5554).useCustomRamdisk)
        var item = instance
        item.profile.useCustomRamdisk = true
        let file = root.appendingPathComponent("custom root.img")
        for invalid in ["", "root.img", sdk.path, file.path] {
            item.profile.customRamdiskPath = invalid
            let report = SDKEnvironmentChecker.inspect(settings: settings, instance: item)
            #expect(report.issues.count == 1)
            #expect(report.issues.first?.contains("Root Ramdisk") == true)
        }
        item.profile.useCustomRamdisk = false
        #expect(SDKEnvironmentChecker.inspect(settings: settings, instance: item).isReady)
        item.profile.useCustomRamdisk = true
        try write(file)
        #expect(SDKEnvironmentChecker.inspect(settings: settings, instance: item).isReady)
    }

    @Test("启动和重启检查实例所在磁盘，边界 5 GB 放行，未知容量留给引擎判断")
    func preflightSpace() throws {
        defer { try? files.removeItem(at: root) }
        try makeSDK()
        let runtime = EngineRuntimeResolver.resolve(settings: settings)
        func check(_ bytes: Int64?) throws {
            _ = try EmulatorController.preflight(instance, headless: false, settings: settings, runtime: runtime) {
                #expect($0 == instance.avdDirPath)
                return bytes
            }
        }
        do {
            try check(4_999_999_999)
            Issue.record("低于 5 GB 仍允许启动")
        } catch {
            #expect(error.localizedDescription.contains("5 GB"))
            #expect(error.localizedDescription.contains(instance.avdDirPath))
        }
        try check(5_000_000_000)
        try check(nil)
    }

    @Test("内置引擎不支持 Qt，重启在停止原进程前报告原因，后台仍可用")
    func preflightRestart() async throws {
        defer { try? files.removeItem(at: root) }
        try makeSDK()
        var item = instance
        item.profile.useNativeWindow = false
        let runtime = EngineRuntimeResolver.resolve(settings: settings, bundledRoot: sdk.path,
                                                    managedImagesRoot: root.appendingPathComponent("managed").path)
        #expect(throws: EmulatorControllerError.self) {
            try EmulatorController.preflight(item, headless: false, settings: settings, runtime: runtime)
        }
        _ = try EmulatorController.preflight(item, headless: true, settings: settings, runtime: runtime)
        item.profile.preferredPort = 5555
        let controller = EmulatorController(avdStore: AVDStore(), processMonitor: ProcessMonitor())
        do {
            _ = try await controller.switchDisplayMode(instance: item, toHeadless: true, settings: settings)
            Issue.record("未检查非法端口")
        } catch {
            #expect(error.localizedDescription.contains("偶数端口"))
        }
    }

    @Test("外部引擎也能启动下载到托管目录的镜像，空镜像不参与发现和创建")
    func managedFallback() throws {
        defer { try? files.removeItem(at: root) }
        try makeSDK()
        let managed = root.appendingPathComponent("managed")
        let relative = instance.config.systemImageRelPath
        let image = sdk.appendingPathComponent(relative).appendingPathComponent("system.img")
        try Data().write(to: image)
        let store = AVDStore(avdHomeURL: root.appendingPathComponent("avd"), storeFileURL: root.appendingPathComponent("profiles.json"))
        #expect(store.discoverSystemImages(sdkRoot: sdk.path).isEmpty)
        var persisted = PersistedStore()
        #expect(throws: AVDStoreError.self) {
            try store.createNewAVD(config: instance.config, profile: instance.profile, sdkRoot: sdk.path, store: &persisted)
        }
        try write(managed.appendingPathComponent(relative).appendingPathComponent("system.img"))
        let runtime = EngineRuntimeResolver.resolve(settings: settings, bundledRoot: nil, managedImagesRoot: managed.path)
        let report = SDKEnvironmentChecker.inspect(settings: settings, instance: instance, runtime: runtime)
        #expect(report.isReady && report.sdkRoot == managed.path)
        #expect(report.adbPath == settings.adbPath)
    }

    @Test("内置引擎拒绝不支持的架构，防止启动后才发现缺少 x86 内核")
    func bundledArchitecture() throws {
        defer { try? files.removeItem(at: root) }
        try makeSDK()
        var item = instance
        item.config.abiType = "x86_64"
        item.config.systemImageRelPath = "system-images/android-25/default/x86_64/"
        try write(sdk.appendingPathComponent(item.config.systemImageRelPath).appendingPathComponent("system.img"))
        let runtime = EngineRuntimeResolver.resolve(settings: settings, bundledRoot: sdk.path,
                                                    managedImagesRoot: root.appendingPathComponent("managed").path)
        do {
            _ = try EmulatorController.preflight(item, headless: false, settings: settings, runtime: runtime)
            Issue.record("错误放行 x86 镜像")
        } catch {
            #expect(error.localizedDescription.contains("ARM64"))
        }
    }

    @Test("精简引擎目录受限，审计拒绝残缺 Runtime、意外 SDK 和系统镜像")
    func auditChecks() async throws {
        defer { try? files.removeItem(at: root) }
        let audit = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/release-audit")
        let app = root.appendingPathComponent("Test App.app")
        let contents = app.appendingPathComponent("Contents")
        try write(contents.appendingPathComponent("Resources/Runtime/emulator/emulator"), executable: true)
        func check() async -> String {
            let result = await ShellRunner.run(executable: "/bin/zsh", arguments: [audit.path, "--app", app.path])
            return result.stdout
        }
        let partial = await check()
        #expect(partial.contains("[PASS] no full SDK"))
        #expect(partial.contains("[FAIL] trimmed Runtime"))
        for unexpected in ["Resources/SDK", "Resources/Runtime/system-images", "Resources/emulator", "Resources/platform-tools"] {
            let url = contents.appendingPathComponent(unexpected)
            try files.createDirectory(at: url, withIntermediateDirectories: true)
            #expect(await check().contains("[FAIL] no full SDK"))
            try files.removeItem(at: url)
        }
        try write(contents.appendingPathComponent("Resources/hidden/system.img"))
        #expect(await check().contains("[FAIL] no full SDK"))
    }

    @Test("静态探针拒绝异常退出的 emulator 和缺失的输入流接口")
    func probeFailures() async throws {
        defer { try? files.removeItem(at: root) }
        let probe = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/probe-emulator")
        let emulator = URL(fileURLWithPath: settings.emulatorPath)
        let proto = sdk.appendingPathComponent("emulator/lib/emulator_controller.proto")
        try write(emulator, executable: true)
        try write(proto)
        let script = """
        #!/bin/sh
        case "$1" in
          -version) echo "Android emulator version 37.0"; exit "$PROBE_TEST_EXIT" ;;
          -help) echo "-grpc-use-token" ;;
          *) exit 1 ;;
        esac
        """
        try Data(script.utf8).write(to: emulator)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: emulator.path)
        let contract = """
        rpc getScreenshot(ImageFormat) returns (Image) {}
        rpc streamScreenshot(ImageFormat) returns (stream Image) {}
        rpc sendTouch(TouchEvent) returns (google.protobuf.Empty) {}
        rpc sendKey(KeyboardEvent) returns (google.protobuf.Empty) {}
        // rpc streamInputEvent(stream InputEvent) returns (google.protobuf.Empty) {}
        """
        try Data(contract.utf8).write(to: proto)
        func inspect(exit: String) async -> CommandResult {
            await ShellRunner.run(executable: "/bin/zsh", arguments: [probe.path, "--static"],
                                  environment: ["ANDROID_SDK_ROOT": sdk.path, "PROBE_TEST_EXIT": exit])
        }
        let badVersion = await inspect(exit: "9")
        #expect(!badVersion.succeeded && badVersion.stderr.contains("emulator -version failed"))
        let missingInput = await inspect(exit: "0")
        #expect(!missingInput.succeeded && missingInput.stderr.contains("streamInputEvent"))
    }
}
