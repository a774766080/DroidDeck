import Foundation
import Testing
@testable import DroidDeckCore

struct MagiskRootTests {

    @Test("InstanceProfile decodes legacy JSON without rootEnabled and round-trips rootEnabled")
    func profileRootSerialization() throws {
        let legacyJSON = """
        {
          "avdId": "DroidDeck_1",
          "preferredPort": 5554,
          "useCustomRamdisk": false,
          "customRamdiskPath": "",
          "autoLaunchPackage": "",
          "defaultHeadless": false,
          "noAudio": true,
          "noBootAnim": true,
          "noSnapshot": true,
          "useKeycodeForwarding": true,
          "extraArgs": "",
          "note": "",
          "sortOrder": 0
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(InstanceProfile.self, from: legacyJSON)
        #expect(decoded.rootEnabled == false)
        #expect(decoded.hasRootAccess == false)

        var updated = decoded
        updated.rootEnabled = true
        #expect(updated.hasRootAccess == true)

        let reencoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(InstanceProfile.self, from: reencoded)
        #expect(roundTripped.rootEnabled == true)
        #expect(roundTripped.hasRootAccess == true)
    }

    @Test("imageCacheKey isolates different Android API levels and tags")
    func imageCacheKeyIsolation() {
        let k25 = MagiskRootService.imageCacheKey(for: "system-images/android-25/default/arm64-v8a/")
        let k31 = MagiskRootService.imageCacheKey(for: "system-images/android-31/default/arm64-v8a/")
        let k34 = MagiskRootService.imageCacheKey(for: "system-images/android-34/google_apis/arm64-v8a/")

        #expect(k25 == "android-25_default_arm64-v8a")
        #expect(k31 == "android-31_default_arm64-v8a")
        #expect(k34 == "android-34_google_apis_arm64-v8a")
        #expect(k25 != k31)
        #expect(k31 != k34)
    }

    @Test("parseStableChannelManifest validates HTTPS official hosts and rejects untrusted links")
    func stableChannelManifestValidation() {
        let validJSON = """
        {
          "magisk": {
            "version": "30.6",
            "versionCode": "30600",
            "link": "https://github.com/topjohnwu/Magisk/releases/download/v30.6/Magisk-v30.6.apk"
          }
        }
        """.data(using: .utf8)!
        let release = MagiskRootService.parseStableChannelManifest(validJSON)
        #expect(release?.version == "30.6")
        #expect(release?.versionCode == 30600)

        let badHostJSON = """
        {
          "magisk": {
            "version": "30.6",
            "versionCode": "30600",
            "link": "https://evil.example.com/Magisk.apk"
          }
        }
        """.data(using: .utf8)!
        #expect(MagiskRootService.parseStableChannelManifest(badHostJSON) == nil)

        let httpJSON = """
        {
          "magisk": {
            "version": "30.6",
            "versionCode": "30600",
            "link": "http://github.com/topjohnwu/Magisk/releases/download/v30.6/Magisk-v30.6.apk"
          }
        }
        """.data(using: .utf8)!
        #expect(MagiskRootService.parseStableChannelManifest(httpJSON) == nil)
    }

    @Test("cachedPatchedRamdiskPath validates stock SHA-256 and invalidates when stock or Magisk version changes")
    func cachedRamdiskValidationAndInvalidation() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("droiddeck-magisk-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let service = MagiskRootService(rootDirectory: tmp.appendingPathComponent("Root", isDirectory: true))
        let stockURL = tmp.appendingPathComponent("stock-ramdisk.img")
        try Data(repeating: 0x1A, count: 128 * 1024).write(to: stockURL)

        let relPath = "system-images/android-25/default/arm64-v8a/"
        #expect(service.cachedPatchedRamdiskPath(for: relPath, stockRamdiskPath: stockURL.path) == nil)

        // Write valid patched image and metadata
        let patchedDir = service.patchedRamdiskDirectory(for: relPath)
        try fm.createDirectory(at: patchedDir, withIntermediateDirectories: true)
        let patchedImg = service.patchedRamdiskURL(for: relPath)
        try Data(repeating: 0x2B, count: 128 * 1024).write(to: patchedImg)

        let release = MagiskReleaseInfo(
            version: "30.6",
            versionCode: 30600,
            downloadURL: MagiskRootService.fallbackRelease.downloadURL
        )
        try fm.createDirectory(at: service.rootDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(release).write(to: service.releaseMetadataURL)

        let stockHash = try MagiskRootService.sha256Hex(of: stockURL)
        let metadata = PatchedRamdiskMetadata(
            systemImageRelPath: relPath,
            stockRamdiskSHA256: stockHash,
            magiskVersion: release.version,
            magiskVersionCode: release.versionCode,
            abi: "arm64-v8a"
        )
        try JSONEncoder().encode(metadata).write(to: service.patchedRamdiskMetadataURL(for: relPath))

        #expect(service.cachedPatchedRamdiskPath(for: relPath, stockRamdiskPath: stockURL.path) == patchedImg.path)
        #expect(service.cacheSummary().cachedImageCount == 1)

        // Mutating stock ramdisk invalidates cache
        try Data(repeating: 0x3C, count: 128 * 1024).write(to: stockURL)
        #expect(service.cachedPatchedRamdiskPath(for: relPath, stockRamdiskPath: stockURL.path) == nil)

        // Restoring stock ramdisk but bumping Magisk release version also invalidates cache
        try Data(repeating: 0x1A, count: 128 * 1024).write(to: stockURL)
        let newer = MagiskReleaseInfo(
            version: "31.0",
            versionCode: 31000,
            downloadURL: MagiskRootService.fallbackRelease.downloadURL
        )
        try JSONEncoder().encode(newer).write(to: service.releaseMetadataURL)
        #expect(service.cachedPatchedRamdiskPath(for: relPath, stockRamdiskPath: stockURL.path) == nil)
    }

    @Test("EmulatorController mounts managed Magisk ramdisk, respects custom override, and avoids stale snapshots")
    func launchArgumentsManagedRoot() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("droiddeck-emu-root-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let managedRamdisk = tmp.appendingPathComponent("ramdisk-magisk.img")
        let customRamdisk = tmp.appendingPathComponent("ramdisk-custom.img")
        try Data(repeating: 0x42, count: 1024).write(to: managedRamdisk)
        try Data(repeating: 0x43, count: 1024).write(to: customRamdisk)

        let controller = EmulatorController(avdStore: AVDStore(), processMonitor: ProcessMonitor())
        let config = AVDConfig(avdId: "DroidDeck_1", displayName: "DroidDeck-1")

        // 1. Built-in Magisk root enabled with snapshot allowed -> adds -ramdisk and -no-snapshot-load
        let rootedProfile = InstanceProfile(avdId: "DroidDeck_1", preferredPort: 5554, rootEnabled: true, noSnapshot: false)
        let rootedInstance = EmulatorInstance(config: config, profile: rootedProfile, avdDirPath: tmp.path)
        let rootedArgs = controller.buildLaunchArguments(
            instance: rootedInstance,
            port: 5554,
            headless: false,
            managedRootRamdiskPath: managedRamdisk.path
        )
        if let idx = rootedArgs.firstIndex(of: "-ramdisk") {
            #expect(rootedArgs[idx + 1] == managedRamdisk.path)
        } else {
            Issue.record("Expected -ramdisk argument when rootEnabled is true")
        }
        #expect(rootedArgs.contains("-no-snapshot-load"))

        // 2. Custom ramdisk overrides built-in Magisk ramdisk
        let customProfile = InstanceProfile(
            avdId: "DroidDeck_1",
            preferredPort: 5554,
            rootEnabled: true,
            useCustomRamdisk: true,
            customRamdiskPath: customRamdisk.path
        )
        let customInstance = EmulatorInstance(config: config, profile: customProfile, avdDirPath: tmp.path)
        let customArgs = controller.buildLaunchArguments(
            instance: customInstance,
            port: 5554,
            headless: false,
            managedRootRamdiskPath: managedRamdisk.path
        )
        if let idx = customArgs.firstIndex(of: "-ramdisk") {
            #expect(customArgs[idx + 1] == customRamdisk.path)
        } else {
            Issue.record("Expected custom -ramdisk argument to override managed Magisk")
        }

        // 3. Root disabled -> omits -ramdisk
        let stockProfile = InstanceProfile(avdId: "DroidDeck_1", preferredPort: 5554, rootEnabled: false)
        let stockInstance = EmulatorInstance(config: config, profile: stockProfile, avdDirPath: tmp.path)
        let stockArgs = controller.buildLaunchArguments(
            instance: stockInstance,
            port: 5554,
            headless: false,
            managedRootRamdiskPath: managedRamdisk.path
        )
        #expect(!stockArgs.contains("-ramdisk"))
    }

    @Test("AVD patch script sets required Magisk flags and API 28 compatibility")
    func avdPatchScriptContents() {
        let script = MagiskRootService.renderAVDPatchScript()
        #expect(script.contains("export KEEPVERITY=true"))
        #expect(script.contains("export KEEPFORCEENCRYPT=true"))
        #expect(script.contains("PREINITDEVICE="))
        #expect(script.contains("RECOVERYMODE=true"))
        #expect(script.contains("overlay.d/sbin/magisk.xz"))
        #expect(script.contains("overlay.d/sbin/stub.xz"))
        #expect(script.contains("compress=gzip"))
    }

    @Test(
        "Live end-to-end Magisk Root patching, boot, and manager provisioning",
        .enabled(if: ProcessInfo.processInfo.environment["DROIDDECK_LIVE_ROOT_TEST"] == "1")
    )
    func liveMagiskRootVerification() async throws {
        let env = ProcessInfo.processInfo.environment
        let avdId = env["DROIDDECK_LIVE_ROOT_AVD"] ?? "DroidDeck_1"
        let runtimeRoot = env["DROIDDECK_LIVE_RUNTIME"] ?? "/Applications/DroidDeck.app/Contents/Resources/Runtime"

        let avdStore = AVDStore()
        var store = try avdStore.loadPersistedStore()
        let instances = try avdStore.loadInstances(store: &store)
        guard var instance = instances.first(where: { $0.id == avdId }) else {
            Issue.record("AVD \(avdId) not found")
            return
        }

        var settings = store.settings
        settings.sdkRoot = runtimeRoot
        let runtime = EngineRuntimeResolver.resolve(settings: settings, bundledRoot: runtimeRoot)
        let rootService = MagiskRootService()
        let monitor = ProcessMonitor()
        let controller = EmulatorController(avdStore: avdStore, processMonitor: monitor, magiskRoot: rootService)

        guard let stockRamdisk = MagiskRootService.resolveStockRamdiskPath(
            for: instance.config.systemImageRelPath,
            settings: settings,
            runtime: runtime
        ) else {
            Issue.record("Stock ramdisk missing for \(instance.config.systemImageRelPath)")
            return
        }

        let (apkURL, release) = try await rootService.ensureMagiskAPK(abi: instance.config.abiType)
        #expect(FileManager.default.fileExists(atPath: apkURL.path))

        // Step 1: Patch ramdisk if not cached yet by booting stock image once
        if rootService.cachedPatchedRamdiskPath(
            for: instance.config.systemImageRelPath,
            stockRamdiskPath: stockRamdisk
        ) == nil {
            let boot = try await controller.start(
                instance: instance,
                headless: true,
                settings: settings,
                activePorts: [],
                skipManagedRoot: true
            )
            let proc = RunningProcessInfo(
                pid: boot.pid, ppid: 0, avdId: instance.id, port: boot.port,
                isHeadless: true, rssMB: 0, cpuPercent: 0,
                commandLine: "-avd \(instance.id) -port \(boot.port) -no-window"
            )
            var bootInst = instance
            bootInst.process = proc
            bootInst.state = .runningHeadless(
                pid: boot.pid, port: boot.port, adbReady: true, bootCompleted: true, cpuPercent: 0, memoryMB: 0
            )
            defer {
                Task { try? await controller.stop(instance: bootInst, adbPath: runtime.adbPath, force: false) }
            }
            let booted = await EmulatorController.waitForBootCompleted(adbPath: runtime.adbPath, process: proc, maxAttempts: 90)
            #expect(booted)
            let patchedPath = try await rootService.patchRamdisk(
                adbPath: runtime.adbPath,
                serial: "emulator-\(boot.port)",
                imageRelativePath: instance.config.systemImageRelPath,
                abi: instance.config.abiType,
                stockRamdiskPath: stockRamdisk,
                apkURL: apkURL,
                release: release
            )
            #expect(FileManager.default.fileExists(atPath: patchedPath))
            try await controller.stop(instance: bootInst, adbPath: runtime.adbPath, force: false)
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }

        // Step 2: Boot with rootEnabled = true and verify Magisk daemon + su + Manager
        instance.profile.rootEnabled = true
        let rootedBoot = try await controller.start(
            instance: instance,
            headless: true,
            settings: settings,
            activePorts: [],
            skipManagedRoot: false
        )
        let rootedProc = RunningProcessInfo(
            pid: rootedBoot.pid, ppid: 0, avdId: instance.id, port: rootedBoot.port,
            isHeadless: true, rssMB: 0, cpuPercent: 0,
            commandLine: "-avd \(instance.id) -port \(rootedBoot.port) -no-window"
        )
        var rootedInst = instance
        rootedInst.process = rootedProc
        rootedInst.state = .runningHeadless(
            pid: rootedBoot.pid, port: rootedBoot.port, adbReady: true, bootCompleted: true, cpuPercent: 0, memoryMB: 0
        )

        do {
            let booted = await EmulatorController.waitForBootCompleted(adbPath: runtime.adbPath, process: rootedProc, maxAttempts: 90)
            #expect(booted)
            let serial = "emulator-\(rootedBoot.port)"

            try await rootService.provisionMagiskEnvironment(
                adbPath: runtime.adbPath,
                serial: serial,
                abi: instance.config.abiType,
                apkURL: apkURL,
                release: release
            )

            let magiskVer = await ShellRunner.run(
                executable: runtime.adbPath,
                arguments: ["-s", serial, "shell", "magisk -v"],
                timeoutSeconds: 10
            )
            #expect(magiskVer.succeeded)
            #expect(magiskVer.stdout.contains("MAGISK"))

            let suPath = await ShellRunner.run(
                executable: runtime.adbPath,
                arguments: ["-s", serial, "shell", "which su; ls -la $(which su)"],
                timeoutSeconds: 10
            )
            #expect(suPath.succeeded)
            #expect(suPath.stdout.contains("magisk"))

            let pkg = await ShellRunner.run(
                executable: runtime.adbPath,
                arguments: ["-s", serial, "shell", "pm path \(MagiskRootService.magiskPackageName)"],
                timeoutSeconds: 10
            )
            #expect(pkg.succeeded)
            #expect(pkg.stdout.contains("package:"))

            try await controller.stop(instance: rootedInst, adbPath: runtime.adbPath, force: false)
        } catch {
            try? await controller.stop(instance: rootedInst, adbPath: runtime.adbPath, force: true)
            throw error
        }
    }
}
