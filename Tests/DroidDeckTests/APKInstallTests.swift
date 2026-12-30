import Foundation
import Testing
@testable import DroidDeckCore

struct APKInstallTests {
    let target = EmulatorInstance(config: .init(avdId: "api25", displayName: "测试"),
                                  profile: .init(avdId: "api25", preferredPort: 5554), avdDirPath: "/tmp/test.avd")

    @Test("单文件和分包始终显式指定目标，空列表、重复文件、非 APK 均拒绝")
    func arguments() {
        let base = URL(fileURLWithPath: "/tmp/a b/base.apk")
        let split = URL(fileURLWithPath: "/tmp/a b/config.arm64.APK")
        func arguments(_ files: [URL]) -> [String]? { ToolboxService.installArguments(serial: "emulator-5556", files: files) }
        #expect(arguments([base]) == ["-s", "emulator-5556", "install", "-r", base.path])
        #expect(arguments([base, split]) == ["-s", "emulator-5556", "install-multiple", "-r", base.path, split.path])
        #expect(arguments([]) == nil)
        #expect(arguments([base, base]) == nil)
        #expect(arguments([base, split.appendingPathExtension("zip")]) == nil)
    }

    @Test("常见安装错误保留 ADB 原文并给出面向该实例的建议")
    func diagnostics() {
        let examples = [
            "INSTALL_FAILED_NO_MATCHING_ABIS": "arm64-v8a",
            "INSTALL_FAILED_CPU_ABI_INCOMPATIBLE": "arm64-v8a",
            "INSTALL_FAILED_OLDER_SDK": "android-25",
            "INSTALL_FAILED_INSUFFICIENT_STORAGE": "实例内",
            "INSTALL_FAILED_UPDATE_INCOMPATIBLE": "签名",
            "INSTALL_PARSE_FAILED_INCONSISTENT_CERTIFICATES": "签名",
            "INSTALL_FAILED_VERSION_DOWNGRADE": "较新",
            "INSTALL_FAILED_MISSING_SPLIT": "分包",
            "INSTALL_FAILED_INVALID_APK": "无效",
            "INSTALL_PARSE_FAILED_NOT_APK": "无效",
            "INSTALL_PARSE_FAILED_NO_CERTIFICATES": "签名",
            "device offline": "离线"
        ]
        for (code, keyword) in examples {
            let error = "adb: Failure [\(code): detail]"
            let result = ToolboxService.apkResult(.init(exitCode: 1, stdout: "", stderr: error), target: target)
            #expect(!result.success && result.message.contains(keyword))
            #expect(result.details == error)
        }
    }

    @Test("成功要求退出码为零且有独立 Success 行，未知错误保留原文")
    func result() {
        func result(_ code: Int32, _ output: String) -> APKInstallResult {
            ToolboxService.apkResult(.init(exitCode: code, stdout: output, stderr: ""), target: target)
        }
        #expect(result(0, "Performing Streamed Install\nSuccess\r\n").success)
        #expect(!result(1, "Success").success)
        #expect(!result(0, "Not Successful").success)
        #expect(result(1, "Failure [UNKNOWN]").message == "Failure [UNKNOWN]")
        #expect(result(9, "").message.contains("9"))
    }

    @Test("未开机时不调用安装")
    func offline() async {
        let results = await ToolboxService().installAPK(apkURL: URL(fileURLWithPath: "/tmp/missing.apk"),
                                                        targets: [target], adbPath: "/missing")
        #expect(results.first?.message.contains("开机") == true)
    }

    @Test("XAPK/APKS 清单拒绝路径穿越并按名称排序 APK")
    func archivePlan() throws {
        let archive = URL(fileURLWithPath: "/tmp/sample.apks")
        let plan = try ToolboxService.archiveInstallPlan(
            archiveURL: archive,
            entries: ["splits/config.arm64_v8a.apk", "base.apk", "Android/obb/game/main.obb"]
        )
        #expect(plan.apkEntries == ["base.apk", "splits/config.arm64_v8a.apk"])
        #expect(plan.obbEntries == ["Android/obb/game/main.obb"])
        #expect(throws: ToolboxArchiveError.self) {
            try ToolboxService.archiveInstallPlan(archiveURL: archive, entries: ["../escape.apk"])
        }
        #expect(throws: ToolboxArchiveError.self) {
            try ToolboxService.archiveInstallPlan(archiveURL: URL(fileURLWithPath: "/tmp/sample.zip"), entries: ["base.apk"])
        }
    }

    @Test("归档必须是普通文件，文件推送目录只允许位于 /sdcard")
    func archiveAndRemotePathValidation() async throws {
        #expect(ToolboxService.sanitizeRemoteDirectory("/sdcard") == "/sdcard")
        #expect(ToolboxService.sanitizeRemoteDirectory("/sdcard/Download/") == "/sdcard/Download")
        #expect(ToolboxService.sanitizeRemoteDirectory("/sdcard/../data") == nil)
        #expect(ToolboxService.sanitizeRemoteDirectory("/data/local/tmp") == nil)
        #expect(ToolboxService.sanitizeRemoteDirectory("/sdcard/Download/\n") == nil)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".apks", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let results = await ToolboxService().installArchive(
            archiveURL: directory, targets: [target], adbPath: "/missing")
        #expect(results.first?.message == ToolboxArchiveError.invalidFile.localizedDescription)
    }
}
