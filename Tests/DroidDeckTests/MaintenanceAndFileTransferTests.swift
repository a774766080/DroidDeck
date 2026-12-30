import Foundation
import Testing
@testable import DroidDeckCore

struct MaintenanceAndFileTransferTests {

    @Test("parseQemuImgInfo and buildCompactConvertArguments preserve backing file chain")
    func qcow2BackingPreservation() {
        let json = """
        {
          "backing-filename-format": "raw",
          "virtual-size": 6442450944,
          "filename": "/tmp/userdata-qemu.img.qcow2",
          "format": "qcow2",
          "actual-size": 230293504,
          "backing-filename": "userdata-qemu.img"
        }
        """.data(using: .utf8)!

        let info = InstanceMaintenanceService.parseQemuImgInfo(json)
        #expect(info?.format == "qcow2")
        #expect(info?.backingFilename == "userdata-qemu.img")
        #expect(info?.backingFormat == "raw")

        let args = InstanceMaintenanceService.buildCompactConvertArguments(
            sourceName: "userdata-qemu.img.qcow2",
            destinationName: "userdata-qemu.img.qcow2.tmp",
            info: info!
        )
        #expect(args == [
            "convert", "-f", "qcow2", "-O", "qcow2",
            "-B", "userdata-qemu.img", "-o", "backing_fmt=raw",
            "userdata-qemu.img.qcow2", "userdata-qemu.img.qcow2.tmp"
        ])

        let standalone = InstanceMaintenanceService.Qcow2Info(
            format: "qcow2",
            virtualSize: 1024,
            actualSize: 512,
            backingFilename: nil,
            backingFormat: nil
        )
        let standaloneArgs = InstanceMaintenanceService.buildCompactConvertArguments(
            sourceName: "a.qcow2",
            destinationName: "a.tmp",
            info: standalone
        )
        #expect(standaloneArgs == ["convert", "-f", "qcow2", "-O", "qcow2", "a.qcow2", "a.tmp"])
    }

    @Test("validateTarListing rejects traversal, symlinks, and missing manifest/config")
    func backupArchiveListingValidation() throws {
        let valid = """
        -rw-r--r--  0 try staff  420 Dec 30 15:00 manifest.json
        drwxr-xr-x  0 try staff    0 Dec 30 15:00 avd/
        -rw-r--r--  0 try staff  312 Dec 30 15:00 avd/config.ini
        -rw-r--r--  0 try staff 1024 Dec 30 15:00 avd/userdata-qemu.img.qcow2
        """
        try InstanceMaintenanceService.validateTarListing(valid)

        let symlink = """
        -rw-r--r--  0 try staff  420 Dec 30 15:00 manifest.json
        lrwxr-xr-x  0 try staff    0 Dec 30 15:00 avd/evil -> /etc/passwd
        -rw-r--r--  0 try staff  312 Dec 30 15:00 avd/config.ini
        """
        #expect(throws: InstanceMaintenanceError.self) {
            try InstanceMaintenanceService.validateTarListing(symlink)
        }

        let traversal = """
        -rw-r--r--  0 try staff  420 Dec 30 15:00 manifest.json
        -rw-r--r--  0 try staff  312 Dec 30 15:00 avd/../../evil.txt
        -rw-r--r--  0 try staff  312 Dec 30 15:00 avd/config.ini
        """
        #expect(throws: InstanceMaintenanceError.self) {
            try InstanceMaintenanceService.validateTarListing(traversal)
        }

        let missingManifest = """
        -rw-r--r--  0 try staff  312 Dec 30 15:00 avd/config.ini
        """
        #expect(throws: InstanceMaintenanceError.self) {
            try InstanceMaintenanceService.validateTarListing(missingManifest)
        }
    }

    @Test("exportBackup and importBackup round-trip an AVD cleanly without transient locks")
    func backupExportAndImportRoundTrip() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("droiddeck-backup-test-\(UUID().uuidString)", isDirectory: true)
        let avdHome = tmp.appendingPathComponent("avd", isDirectory: true)
        let storeFile = tmp.appendingPathComponent("profiles.json")
        let srcAvdDir = avdHome.appendingPathComponent("TestAVD_1.avd", isDirectory: true)
        try fm.createDirectory(at: srcAvdDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let configText = """
        AvdId = TestAVD_1
        avd.ini.displayname = TestAVD-1
        abi.type = arm64-v8a
        hw.cpu.arch = arm64
        hw.cpu.ncore = 2
        hw.ramSize = 2048
        image.sysdir.1 = system-images/android-25/default/arm64-v8a/
        """
        try configText.write(to: srcAvdDir.appendingPathComponent("config.ini"), atomically: true, encoding: .utf8)
        try Data(repeating: 0xAB, count: 4096).write(to: srcAvdDir.appendingPathComponent("userdata-qemu.img"))
        try Data("lock".utf8).write(to: srcAvdDir.appendingPathComponent("multiinstance.lock"))
        try Data("hw".utf8).write(to: srcAvdDir.appendingPathComponent("hardware-qemu.ini"))

        let profile = InstanceProfile(avdId: "TestAVD_1", preferredPort: 5554, rootEnabled: true, note: "主力")
        let config = AVDConfig(avdId: "TestAVD_1", displayName: "TestAVD-1")
        let instance = EmulatorInstance(config: config, profile: profile, state: .stopped, avdDirPath: srcAvdDir.path)

        let service = InstanceMaintenanceService()
        let backupURL = tmp.appendingPathComponent("TestAVD.ddbackup")
        let exported = try await service.exportBackup(for: instance, to: backupURL)
        #expect(fm.fileExists(atPath: exported.archiveURL.path))
        #expect(exported.archiveBytes > 0)

        let avdStore = AVDStore(avdHomeURL: avdHome, storeFileURL: storeFile)
        var store = PersistedStore()
        store.profiles["TestAVD_1"] = profile
        try avdStore.savePersistedStore(store)

        let imported = try await service.importBackup(
            from: backupURL,
            avdStore: avdStore,
            existingIds: ["TestAVD_1"],
            existingDisplayNames: ["TestAVD-1"],
            nextPort: 5556,
            store: &store
        )

        #expect(imported.avdId != "TestAVD_1")
        #expect(imported.preferredPort == 5556)
        #expect(store.profiles[imported.avdId]?.rootEnabled == true)
        #expect(store.profiles[imported.avdId]?.note == "主力")

        let restoredDir = avdHome.appendingPathComponent("\(imported.avdId).avd", isDirectory: true)
        #expect(fm.fileExists(atPath: restoredDir.appendingPathComponent("userdata-qemu.img").path))
        // Transient files must not have been archived into the backup
        #expect(!fm.fileExists(atPath: restoredDir.appendingPathComponent("multiinstance.lock").path))
        #expect(!fm.fileExists(atPath: restoredDir.appendingPathComponent("hardware-qemu.ini").path))
    }

    @Test("GuestFileTransferService validates /sdcard paths and computes parent directories safely")
    func guestPathSanitization() {
        #expect(GuestFileTransferService.sanitizeRemotePath("/sdcard") == "/sdcard")
        #expect(GuestFileTransferService.sanitizeRemotePath("/sdcard/Download/") == "/sdcard/Download")
        #expect(GuestFileTransferService.sanitizeRemotePath("/sdcard/DroidDeckShared/图片/测试.png") == "/sdcard/DroidDeckShared/图片/测试.png")
        #expect(GuestFileTransferService.sanitizeRemotePath("/storage/emulated/0/DCIM") == "/storage/emulated/0/DCIM")

        #expect(GuestFileTransferService.sanitizeRemotePath("/data/adb") == nil)
        #expect(GuestFileTransferService.sanitizeRemotePath("/system/bin") == nil)
        #expect(GuestFileTransferService.sanitizeRemotePath("/sdcard/../etc/hosts") == nil)
        #expect(GuestFileTransferService.sanitizeRemotePath("") == nil)

        #expect(GuestFileTransferService.parentRemotePath(of: "/sdcard") == nil)
        #expect(GuestFileTransferService.parentRemotePath(of: "/sdcard/Download") == "/sdcard")
        #expect(GuestFileTransferService.parentRemotePath(of: "/sdcard/DCIM/Camera") == "/sdcard/DCIM")
        #expect(GuestFileTransferService.sanitizeRemotePath("sdcard/Download") == nil)
    }

    @Test("下载文件名冲突时自动改名，不覆盖已有中文或带空格文件")
    func nonConflictingDownloadURL() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("droiddeck-download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let existing = directory.appendingPathComponent("测试 截图.png")
        try Data("keep".utf8).write(to: existing)
        let destination = GuestFileTransferService.nonConflictingLocalURL(
            named: "测试 截图.png", in: directory
        )
        #expect(destination.lastPathComponent == "测试 截图 (1).png")
        #expect(try Data(contentsOf: existing) == Data("keep".utf8))
    }

    @Test("GuestFileTransferService parses Android toybox ls -la output with spaces and Chinese names")
    func guestLSOutputParsing() {
        let sample = """
        total 24
        drwxrwx--x 2 root sdcard_rw 4096 2026-12-30 15:20 .
        drwxrwx--x 8 root sdcard_rw 4096 2026-12-30 15:20 ..
        drwxrwx--x 2 root sdcard_rw 4096 2026-12-30 15:21 Camera Photos
        -rw-rw---- 1 root sdcard_rw 204800 2026-12-30 15:22 测试 截图.png
        -rw-rw---- 1 root sdcard_rw 1024 2026-12-30 15:19 alpha.txt
        lrwxrwxrwx 1 root sdcard_rw 12 2026-12-30 15:18 latest -> alpha.txt
        """
        let entries = GuestFileTransferService.parseLSOutput(sample, in: "/sdcard/DroidDeckShared")
        #expect(entries.count == 4)
        // Directories sorted first
        #expect(entries[0].name == "Camera Photos")
        #expect(entries[0].isDirectory == true)
        #expect(entries[0].remotePath == "/sdcard/DroidDeckShared/Camera Photos")

        let fileNames = entries.dropFirst().map(\.name)
        #expect(fileNames.contains("alpha.txt"))
        #expect(fileNames.contains("测试 截图.png"))
        #expect(fileNames.contains("latest"))

        let png = entries.first { $0.name == "测试 截图.png" }
        #expect(png?.sizeBytes == 204800)
        #expect(png?.modifiedText == "2026-12-30 15:22")
    }

    @Test("旧版 ls 格式和重复条目不会产生错误路径或崩溃")
    func legacyLSAndDuplicateEntries() {
        let sample = """
        drwxrwx--x root sdcard_rw 4096 2026-12-30 15:20 Camera Photos
        -rw-rw---- root sdcard_rw 12 2026-12-30 15:21 测试 文件.txt
        -rw-rw---- root sdcard_rw 18 2026-12-30 15:22 测试 文件.txt
        """
        let entries = GuestFileTransferService.parseLSOutput(sample, in: "/sdcard/DroidDeckShared/")
        #expect(entries.count == 2)
        #expect(entries.first?.name == "Camera Photos")
        #expect(entries.first?.sizeBytes == 4096)
        #expect(entries.last?.remotePath == "/sdcard/DroidDeckShared/测试 文件.txt")
    }
}
