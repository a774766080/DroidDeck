import Foundation
import Testing
@testable import DroidDeckCore

struct ImageRecoveryTests {
    let fm = FileManager.default
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var archive: URL { root.appendingPathComponent("test.zip") }
    var target: URL { root.appendingPathComponent("system-images/android-25/default/arm64-v8a") }

    private func fixture(valid: Bool = true, sizeDelta: Int64 = 0, digest: String? = nil) throws -> RemoteSystemImage {
        let source = root.appendingPathComponent("arm64-v8a")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: source.appendingPathComponent("system.img"))
        if valid { try Data("ramdisk".utf8).write(to: source.appendingPathComponent("ramdisk.img")) }
        let zip = ShellRunner.runSync(executable: "/usr/bin/ditto", arguments: ["-ck", "--keepParent", source.path, archive.path])
        try #require(zip.succeeded)
        let bytes = try Data(contentsOf: archive).count
        let sha1 = try digest ?? SystemImageInstaller.sha1Hex(of: archive)
        return RemoteSystemImage(packagePath: "system-images;android-25;default;arm64-v8a",
            relativePath: "system-images/android-25/default/arm64-v8a/", apiLevel: 25, tag: "default", abi: "arm64-v8a",
            displayName: "Android", revision: "2", downloadURL: archive, sizeBytes: Int64(bytes) + sizeDelta,
            sha1Hex: sha1, recommended: true)
    }

    private func seed() throws {
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: target.appendingPathComponent("system.img"))
    }

    private func checkOriginal() throws {
        #expect(try String(contentsOf: target.appendingPathComponent("system.img"), encoding: .utf8) == "original")
        #expect(try fm.contentsOfDirectory(atPath: target.deletingLastPathComponent().path) == ["arm64-v8a"])
    }

    @Test("真实 ZIP 首次安装及同卷替换成功，不遗留临时目录")
    func installAndReplace() async throws {
        defer { try? fm.removeItem(at: root) }
        let image = try fixture()
        for _ in 0..<2 {
            _ = try await SystemImageInstaller().installArchive(archive, image: image, sdkRoot: root.path) { _ in }
            #expect(try String(contentsOf: target.appendingPathComponent("system.img"), encoding: .utf8) == "new")
            #expect(try fm.contentsOfDirectory(atPath: target.deletingLastPathComponent().path) == ["arm64-v8a"])
            try seed()
        }
    }

    @Test("长度、摘要、解压内容异常时均保留原镜像", arguments: ["size", "checksum", "payload"])
    func invalid(_ reason: String) async throws {
        defer { try? fm.removeItem(at: root) }
        try seed()
        let image = try fixture(valid: reason != "payload", sizeDelta: reason == "size" ? 1 : 0,
                                digest: reason == "checksum" ? "invalid" : nil)
        do {
            _ = try await SystemImageInstaller().installArchive(archive, image: image, sdkRoot: root.path) { _ in }
            Issue.record("损坏的镜像被接受")
        } catch let error as SystemImageInstallerError {
            switch (reason, error) {
            case ("size", .downloadFailed), ("checksum", .checksumMismatch), ("payload", .invalidArchiveLayout): break
            default: Issue.record("错误阶段不匹配 \(error)")
            }
        }
        try checkOriginal()
    }

    @Test("解压期间取消后禁止提交")
    func cancelled() async throws {
        defer { try? fm.removeItem(at: root) }
        try seed()
        let image = try fixture()
        let task = Task {
            try await SystemImageInstaller().installArchive(archive, image: image, sdkRoot: root.path) { progress in
                if progress.fraction == 0.93 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        try checkOriginal()
    }

    @Test("目录交换失败时保留旧镜像，拒绝覆盖符号链接")
    func failedCommit() throws {
        defer { try? fm.removeItem(at: root) }
        try seed()
        #expect(throws: SystemImageInstallerError.self) {
            try SystemImageInstaller.commit(root.appendingPathComponent("missing"), to: target)
        }
        let link = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        let directory = root.appendingPathComponent("new")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        #expect(throws: SystemImageInstallerError.self) { try SystemImageInstaller.commit(directory, to: link) }
        try checkOriginal()
    }

    @Test("拒绝无有效摘要、路径不匹配或非官方仓库的记录")
    func invalidCatalog() throws {
        let sha = String(repeating: "a", count: 40)
        for (path, checksum, url) in [("25", "", "test.zip"), ("25", "xyz", "test.zip"),
                                     ("30", sha, "test.zip"), ("25", sha, "https://example.com/test.zip")] {
            let xml = """
            <remotePackage path="system-images;android-\(path);default;arm64-v8a">
            <api-level>25</api-level><tag><id>default</id></tag><abi>arm64-v8a</abi>
            <complete><size>100</size><checksum>\(checksum)</checksum><url>\(url)</url></complete></remotePackage>
            """
            #expect(try SystemImageInstaller.parseManifest(data: Data(xml.utf8)).isEmpty)
        }
    }
}
