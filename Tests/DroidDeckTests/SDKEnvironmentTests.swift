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
        let report = SDKEnvironmentChecker.inspect(settings: settings, instance: item)
        #expect(report.isReady)
        let outside = root.appendingPathComponent("outside/system.img")
        try write(outside)
        for invalid in ["", "  ", "../outside", "system-images/../../outside", outside.deletingLastPathComponent().path] {
            item.config.systemImageRelPath = invalid
            let invalidReport = SDKEnvironmentChecker.inspect(settings: settings, instance: item)
            #expect(!invalidReport.isReady)
            #expect(invalidReport.systemImagePath.isEmpty)
        }
        let file = URL(fileURLWithPath: report.systemImagePath).appendingPathComponent("system.img")
        try files.removeItem(at: file)
        try files.createSymbolicLink(at: file, withDestinationURL: outside)
        #expect(!SDKEnvironmentChecker.inspect(settings: settings, instance: instance).isReady)
        try files.removeItem(at: file)
        try files.createDirectory(at: file, withIntermediateDirectories: false)
        #expect(!SDKEnvironmentChecker.inspect(settings: settings, instance: instance).isReady)
        try files.removeItem(at: file)
        try Data().write(to: file)
        #expect(!SDKEnvironmentChecker.inspect(settings: settings, instance: instance).isReady)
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
