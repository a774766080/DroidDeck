import DroidDeckCore
import Foundation
import Testing

@Suite("内置引擎运行时与 Google 镜像解析测试")
struct EngineRuntimeAndInstallerTests {
    @Test("存在内置 Runtime 时优先选用内置引擎，且能在托管理镜像库找到系统镜像")
    func bundledRuntimeTakesPriorityAndResolvesManagedImages() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DDRuntimeTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let bundled = root.appendingPathComponent("Runtime", isDirectory: true)
        let emuDir = bundled.appendingPathComponent("emulator", isDirectory: true)
        let adbDir = bundled.appendingPathComponent("platform-tools", isDirectory: true)
        try FileManager.default.createDirectory(at: emuDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: adbDir, withIntermediateDirectories: true)

        let emuBin = emuDir.appendingPathComponent("emulator")
        let adbBin = adbDir.appendingPathComponent("adb")
        try Data("#!/bin/sh\n".utf8).write(to: emuBin)
        try Data("#!/bin/sh\n".utf8).write(to: adbBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: emuBin.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adbBin.path)

        let managedSDK = root.appendingPathComponent("ManagedSDK", isDirectory: true)
        let sysImgDir = managedSDK.appendingPathComponent("system-images/android-25/default/arm64-v8a", isDirectory: true)
        try FileManager.default.createDirectory(at: sysImgDir, withIntermediateDirectories: true)
        try Data("img-data".utf8).write(to: sysImgDir.appendingPathComponent("system.img"))

        var settings = GlobalSettings.makeDefault()
        settings.sdkRoot = root.appendingPathComponent("NonExistentExternalSDK").path

        let runtime = EngineRuntimeResolver.resolve(
            settings: settings,
            bundledRoot: bundled.path,
            managedImagesRoot: managedSDK.path
        )
        #expect(runtime.isBundled == true)
        #expect(runtime.emulatorPath == emuBin.path)
        #expect(runtime.adbPath == adbBin.path)

        let instance = EmulatorInstance(
            config: AVDConfig(avdId: "Test71", displayName: "Test 7.1"),
            profile: InstanceProfile(avdId: "Test71", preferredPort: 5554, useCustomRamdisk: false),
            avdDirPath: root.appendingPathComponent("Test71.avd").path
        )
        let report = SDKEnvironmentChecker.inspect(settings: settings, instance: instance, runtime: runtime)
        #expect(report.isReady == true)
        #expect(report.usesBundledEngine == true)
        #expect(report.sdkRoot == managedSDK.path)
        #expect(report.systemImagePath == sysImgDir.path)

        let avdStore = AVDStore(avdHomeURL: root.appendingPathComponent("avd"), storeFileURL: root.appendingPathComponent("profiles.json"))
        let found = avdStore.discoverSystemImages(in: EngineRuntimeResolver.imageSearchRoots(settings: settings, managedImagesRoot: managedSDK.path))
        #expect(found.count == 1)
        #expect(found.first?.apiLevel == 25)
    }

    @Test("解析 Google sys-img2-3.xml 正确筛选 ARM64 镜像并将 Android 7.1 标记推荐置顶")
    func parseGoogleSysImgManifest() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <sys-img:sdk-sys-img xmlns:sys-img="http://schemas.android.com/sdk/android/repo/sys-img2/03">
          <remotePackage path="system-images;android-33;default;arm64-v8a">
            <type-details><api-level>33</api-level><tag><id>default</id></tag><abi>arm64-v8a</abi></type-details>
            <revision><major>9</major></revision>
            <archives><archive><complete><size>1200000000</size><checksum>abcdef123456abcdef123456abcdef123456abcd</checksum><url>arm64-v8a-33_r09.zip</url></complete></archive></archives>
          </remotePackage>
          <remotePackage path="system-images;android-25;default;arm64-v8a">
            <type-details><api-level>25</api-level><tag><id>default</id></tag><abi>arm64-v8a</abi></type-details>
            <revision><major>2</major></revision>
            <archives><archive><complete><size>308387840</size><checksum>b39d359623323a1b4906c071dec396040016ea73</checksum><url>arm64-v8a-25_r02.zip</url></complete></archive></archives>
          </remotePackage>
          <remotePackage path="system-images;android-25;default;x86">
            <type-details><api-level>25</api-level><tag><id>default</id></tag><abi>x86</abi></type-details>
            <revision><major>2</major></revision>
            <archives><archive><complete><size>200000000</size><checksum>111111</checksum><url>x86-25_r02.zip</url></complete></archive></archives>
          </remotePackage>
        </sys-img:sdk-sys-img>
        """
        let list = try SystemImageInstaller.parseManifest(data: Data(xml.utf8))
        #expect(list.count == 2)
        #expect(list[0].apiLevel == 25)
        #expect(list[0].recommended == true)
        #expect(list[0].relativePath == "system-images/android-25/default/arm64-v8a/")
        #expect(list[0].downloadURL.absoluteString == "https://dl.google.com/android/repository/sys-img/android/arm64-v8a-25_r02.zip")
        #expect(list[1].apiLevel == 33)
        #expect(list[1].recommended == false)
    }

    @Test("SHA-1 文件校验输出准确小写十六进制")
    func sha1FileVerification() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sha1-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("hello".utf8).write(to: file)
        let digest = try SystemImageInstaller.sha1Hex(of: file)
        #expect(digest == "aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d")
    }
}
