import DroidDeckCore
import Foundation
import Testing

@Suite("profiles.json 持久化")
struct ProfileStoreTests {
    private let fixture = Data("""
    {
      "settings": {
        "sdkRoot": "/synthetic/sdk", "defaultRamdiskPath": "",
        "defaultAutoLaunchPackage": "example.app", "batchLaunchIntervalSeconds": 9,
        "gridColumns": 4, "gridWindowWidth": 410, "gridGap": 12
      },
      "profiles": {
        "alpha": {
          "avdId": "alpha", "preferredPort": 5562, "defaultHeadless": true,
          "useCustomRamdisk": false, "customRamdiskPath": "",
          "autoLaunchPackage": "example.game", "noAudio": true, "noBootAnim": false,
          "noSnapshot": true, "useKeycodeForwarding": true, "extraArgs": "-verbose",
          "note": "主机 🧪", "sortOrder": 7
        },
        "beta": {
          "avdId": "beta", "preferredPort": 5564, "defaultHeadless": false,
          "useCustomRamdisk": false, "customRamdiskPath": "",
          "autoLaunchPackage": "", "noAudio": false, "noBootAnim": true,
          "noSnapshot": false, "useKeycodeForwarding": false, "extraArgs": "",
          "note": "副机", "sortOrder": 2
        }
      }
    }
    """.utf8)

    private func isolated(_ test: (AVDStore, URL) throws -> Void) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let current = root.appendingPathComponent("DroidDeck/profiles.json")
        let avd = root.appendingPathComponent("avd")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: avd, withIntermediateDirectories: true)
        try test(AVDStore(avdHomeURL: avd, storeFileURL: current), current)
    }

    @Test("首次运行不创建空文件")
    func firstLaunch() throws {
        try isolated { store, current in
            let loaded = try store.loadPersistedStore()
            #expect(loaded.profiles.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: current.path))
        }
    }

    @Test("无版本配置会迁移并备份")
    func migrateUnversioned() throws {
        try isolated { store, current in
            try fixture.write(to: current)
            let original = try JSONDecoder().decode(PersistedStore.self, from: fixture)
            let loaded = try store.loadPersistedStore()
            #expect(loaded.profiles == original.profiles)
            #expect(loaded.settings == original.settings)
            #expect(loaded.profiles.count == 2)
            #expect(loaded.settings.nativePlayerEnabled == true)
            let files = try FileManager.default.contentsOfDirectory(at: current.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            let backup = try #require(files.first { $0.pathExtension == "bak" })
            let backupData = try Data(contentsOf: backup)
            #expect(backupData == fixture)
            let migrated = try JSONDecoder().decode(PersistedStore.self, from: Data(contentsOf: current))
            #expect(migrated.schemaVersion == PersistedStore.currentSchemaVersion)
        }
    }

    @Test("当前配置优先且可读写")
    func currentStore() throws {
        try isolated { store, current in
            try fixture.write(to: current)
            var loaded = try store.loadPersistedStore()
            loaded.profiles["alpha"]?.useNativeWindow = true
            loaded.profiles["beta"]?.useNativeWindow = false
            try store.savePersistedStore(loaded)
            let reopened = try store.loadPersistedStore()
            #expect(reopened == loaded)
            #expect(reopened.profiles["alpha"]?.useNativeWindow == true)
            #expect(reopened.profiles["beta"]?.useNativeWindow == false)
        }
    }

    @Test("配置损坏时拒绝加载和写回")
    func corrupt() throws {
        try isolated { store, current in
            let bad = Data("{broken".utf8)
            try bad.write(to: current)
            #expect(throws: ProfileStoreError.self) { try store.loadPersistedStore() }
            #expect(throws: ProfileStoreError.self) { try store.savePersistedStore(PersistedStore()) }
            #expect(try Data(contentsOf: current) == bad)
        }
    }

    @Test("未知版本先于字段解析被拒绝")
    func futureVersion() throws {
        try isolated { store, current in
            let data = Data(#"{"schemaVersion":999,"nextFormat":[]}"#.utf8)
            try data.write(to: current)
            #expect(throws: ProfileStoreError.unsupportedVersion(current, 999)) { try store.loadPersistedStore() }
            #expect(throws: ProfileStoreError.self) { try store.savePersistedStore(PersistedStore()) }
            #expect(try Data(contentsOf: current) == data)
        }
    }

    @Test("目标目录只读时保留旧文件")
    func readOnlyDestination() throws {
        try isolated { store, current in
            try fixture.write(to: current)
            let dir = current.deletingLastPathComponent().path
            let fm = FileManager.default
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir)
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir) }
            #expect(throws: ProfileStoreError.self) { try store.loadPersistedStore() }
            #expect(try Data(contentsOf: current) == fixture)
        }
    }
}
