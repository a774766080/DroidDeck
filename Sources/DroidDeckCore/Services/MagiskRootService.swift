import CryptoKit
import Foundation

public struct MagiskReleaseInfo: Codable, Equatable, Sendable {
    public let version: String
    public let versionCode: Int
    public let downloadURL: URL

    public init(version: String, versionCode: Int, downloadURL: URL) {
        self.version = version
        self.versionCode = versionCode
        self.downloadURL = downloadURL
    }
}

public struct PatchedRamdiskMetadata: Codable, Equatable, Sendable {
    public let systemImageRelPath: String
    public let stockRamdiskSHA256: String
    public let magiskVersion: String
    public let magiskVersionCode: Int
    public let abi: String
    public let patchedAt: Date

    public init(
        systemImageRelPath: String,
        stockRamdiskSHA256: String,
        magiskVersion: String,
        magiskVersionCode: Int,
        abi: String,
        patchedAt: Date = Date()
    ) {
        self.systemImageRelPath = systemImageRelPath
        self.stockRamdiskSHA256 = stockRamdiskSHA256
        self.magiskVersion = magiskVersion
        self.magiskVersionCode = magiskVersionCode
        self.abi = abi
        self.patchedAt = patchedAt
    }
}

public struct MagiskCacheSummary: Equatable, Sendable {
    public let magiskVersion: String?
    public let apkExists: Bool
    public let cachedImageCount: Int

    public init(magiskVersion: String?, apkExists: Bool, cachedImageCount: Int) {
        self.magiskVersion = magiskVersion
        self.apkExists = apkExists
        self.cachedImageCount = cachedImageCount
    }
}

public enum MagiskRootError: LocalizedError {
    case stockRamdiskMissing(String)
    case downloadFailed(String)
    case invalidAPK(String)
    case extractFailed(String)
    case adbTransferFailed(String)
    case patchFailed(String)
    case provisionFailed(String)
    case bootTimeout(String)

    public var errorDescription: String? {
        switch self {
        case .stockRamdiskMissing(let path):
            return "未找到该系统镜像的原始 ramdisk.img（\(path)），请先确认系统镜像完整。"
        case .downloadFailed(let detail):
            return "下载官方 Magisk 失败：\(detail)"
        case .invalidAPK(let detail):
            return "Magisk 安装包校验失败：\(detail)"
        case .extractFailed(let detail):
            return "解包 Magisk 组件失败：\(detail)"
        case .adbTransferFailed(let detail):
            return "通过 ADB 传输 Magisk 文件失败：\(detail)"
        case .patchFailed(let detail):
            return "修补系统镜像 ramdisk.img 失败：\(detail)"
        case .provisionFailed(let detail):
            return "配置模拟器内 Magisk 管理器失败：\(detail)"
        case .bootTimeout(let avdId):
            return "等待模拟器 \(avdId) 启动就绪超时，无法完成 Root 镜像生成。"
        }
    }
}

/// Manages official Magisk APK caching, per-system-image `ramdisk.img` patching,
/// and guest-side Magisk Manager + `/data/adb/magisk` provisioning so Android apps
/// can interactively request Root permission via the Magisk Superuser dialog.
public final class MagiskRootService: Sendable {
    public static let stableChannelURL = URL(string: "https://topjohnwu.github.io/magisk-files/stable.json")!
    public static let fallbackRelease = MagiskReleaseInfo(
        version: "30.6",
        versionCode: 30600,
        downloadURL: URL(string: "https://github.com/topjohnwu/Magisk/releases/download/v30.6/Magisk-v30.6.apk")!
    )
    public static let magiskPackageName = "com.topjohnwu.magisk"

    public let rootDirectory: URL

    public static func defaultRootDirectory(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/DroidDeck/Root", isDirectory: true)
    }

    public init(rootDirectory: URL = MagiskRootService.defaultRootDirectory()) {
        self.rootDirectory = rootDirectory
    }

    public var apkURL: URL {
        rootDirectory.appendingPathComponent("Magisk.apk")
    }

    public var releaseMetadataURL: URL {
        rootDirectory.appendingPathComponent("magisk-release.json")
    }

    public var ramdisksDirectory: URL {
        rootDirectory.appendingPathComponent("ramdisks", isDirectory: true)
    }

    // MARK: - Cache Paths & Lookup

    public static func imageCacheKey(for relativePath: String) -> String {
        var trimmed = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/ \t\n\r"))
        if trimmed.hasPrefix("system-images/") {
            trimmed = String(trimmed.dropFirst("system-images/".count))
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        let sanitized = trimmed.unicodeScalars.map { scalar -> String in
            allowed.contains(scalar) ? String(scalar) : "_"
        }.joined()
        return sanitized.isEmpty ? "default" : sanitized
    }

    public func patchedRamdiskDirectory(for relativePath: String) -> URL {
        ramdisksDirectory.appendingPathComponent(Self.imageCacheKey(for: relativePath), isDirectory: true)
    }

    public func patchedRamdiskURL(for relativePath: String) -> URL {
        patchedRamdiskDirectory(for: relativePath).appendingPathComponent("ramdisk-magisk.img")
    }

    public func patchedRamdiskMetadataURL(for relativePath: String) -> URL {
        patchedRamdiskDirectory(for: relativePath).appendingPathComponent("metadata.json")
    }

    public func cachedMagiskRelease() -> MagiskReleaseInfo? {
        guard let data = try? Data(contentsOf: releaseMetadataURL),
              let info = try? JSONDecoder().decode(MagiskReleaseInfo.self, from: data) else {
            return nil
        }
        return info
    }

    public func cachedMagiskAPKURL() -> URL? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: apkURL.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? NSNumber,
              size.int64Value > 100_000 else {
            return nil
        }
        return apkURL
    }

    public func cacheSummary() -> MagiskCacheSummary {
        let fm = FileManager.default
        let hasAPK = cachedMagiskAPKURL() != nil
        let version = hasAPK ? (cachedMagiskRelease()?.version ?? Self.fallbackRelease.version) : nil
        var count = 0
        if let dirs = try? fm.contentsOfDirectory(at: ramdisksDirectory, includingPropertiesForKeys: nil) {
            for dir in dirs {
                let img = dir.appendingPathComponent("ramdisk-magisk.img")
                if fm.fileExists(atPath: img.path) {
                    count += 1
                }
            }
        }
        return MagiskCacheSummary(magiskVersion: version, apkExists: hasAPK, cachedImageCount: count)
    }

    public func clearCache() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: rootDirectory.path) {
            try fm.removeItem(at: rootDirectory)
        }
    }

    /// Resolves the stock `ramdisk.img` for an instance's system image across managed and external SDK roots.
    public static func resolveStockRamdiskPath(
        for systemImageRelPath: String,
        settings: GlobalSettings,
        runtime: ResolvedEngineRuntime,
        fileManager: FileManager = .default
    ) -> String? {
        guard let sdkRoot = EngineRuntimeResolver.findImageRoot(
            for: systemImageRelPath,
            settings: settings,
            managedImagesRoot: runtime.managedImagesRoot,
            fileManager: fileManager
        ) else {
            return nil
        }
        let rootURL = URL(fileURLWithPath: sdkRoot, isDirectory: true)
        guard let imageDir = EngineRuntimeResolver.safeSystemImageDirectory(systemImageRelPath, in: rootURL) else {
            return nil
        }
        let ramdiskPath = imageDir.appendingPathComponent("ramdisk.img").path
        return EngineRuntimeResolver.isReadableRegularFile(ramdiskPath, fileManager) ? ramdiskPath : nil
    }

    /// Returns a validated cached Magisk-patched `ramdisk.img` path if it matches the current stock
    /// `ramdisk.img` SHA-256 and cached Magisk version; otherwise returns `nil`.
    public func cachedPatchedRamdiskPath(
        for relativePath: String,
        stockRamdiskPath: String
    ) -> String? {
        let imgURL = patchedRamdiskURL(for: relativePath)
        let metaURL = patchedRamdiskMetadataURL(for: relativePath)
        let fm = FileManager.default

        guard let attrs = try? fm.attributesOfItem(atPath: imgURL.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? NSNumber,
              size.int64Value >= 65_536,
              let metaData = try? Data(contentsOf: metaURL),
              let metadata = try? JSONDecoder().decode(PatchedRamdiskMetadata.self, from: metaData) else {
            return nil
        }

        guard let stockHash = try? Self.sha256Hex(of: URL(fileURLWithPath: stockRamdiskPath)),
              metadata.stockRamdiskSHA256 == stockHash else {
            return nil
        }

        if let cachedRelease = cachedMagiskRelease(),
           metadata.magiskVersionCode != cachedRelease.versionCode {
            return nil
        }

        return imgURL.path
    }

    /// Convenience check for UI badges/sheets using the current runtime settings.
    public func hasCachedPatchedRamdisk(
        for systemImageRelPath: String,
        settings: GlobalSettings,
        runtime: ResolvedEngineRuntime
    ) -> Bool {
        guard let stock = Self.resolveStockRamdiskPath(
            for: systemImageRelPath,
            settings: settings,
            runtime: runtime
        ) else {
            return false
        }
        return cachedPatchedRamdiskPath(for: systemImageRelPath, stockRamdiskPath: stock) != nil
    }

    public static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Official Magisk APK Download

    struct StableChannelManifest: Decodable {
        struct MagiskEntry: Decodable {
            let version: String
            let versionCode: String
            let link: String
        }
        let magisk: MagiskEntry
    }

    public static func parseStableChannelManifest(_ data: Data) -> MagiskReleaseInfo? {
        guard let manifest = try? JSONDecoder().decode(StableChannelManifest.self, from: data),
              let code = Int(manifest.magisk.versionCode),
              code >= 27000,
              let url = URL(string: manifest.magisk.link),
              isAllowedDownloadURL(url) else {
            return nil
        }
        return MagiskReleaseInfo(
            version: manifest.magisk.version,
            versionCode: code,
            downloadURL: url
        )
    }

    public static func isAllowedDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "github.com"
            || host.hasSuffix(".githubusercontent.com")
            || host == "topjohnwu.github.io"
    }

    public func fetchLatestReleaseInfo() async -> MagiskReleaseInfo {
        var req = URLRequest(url: Self.stableChannelURL)
        req.timeoutInterval = 12
        req.setValue("DroidDeck/1.0", forHTTPHeaderField: "User-Agent")
        if let (data, response) = try? await URLSession.shared.data(for: req),
           let http = response as? HTTPURLResponse,
           (200..<300).contains(http.statusCode),
           let parsed = Self.parseStableChannelManifest(data) {
            return parsed
        }
        return Self.fallbackRelease
    }

    /// Ensures the official Magisk APK is present and structurally valid in local cache.
    public func ensureMagiskAPK(
        abi: String = "arm64-v8a",
        onStage: (@Sendable (String) -> Void)? = nil
    ) async throws -> (apkURL: URL, release: MagiskReleaseInfo) {
        if let existing = cachedMagiskAPKURL(),
           await validateMagiskAPK(at: existing, abi: abi) {
            let release = cachedMagiskRelease() ?? Self.fallbackRelease
            return (existing, release)
        }

        onStage?("正在获取官方 Magisk 版本信息...")
        let release = await fetchLatestReleaseInfo()

        onStage?("正在下载 Magisk v\(release.version)...")
        let fm = FileManager.default
        try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)

        var req = URLRequest(url: release.downloadURL)
        req.timeoutInterval = 120
        req.setValue("DroidDeck/1.0", forHTTPHeaderField: "User-Agent")

        let downloadedTempURL: URL
        let response: URLResponse
        do {
            (downloadedTempURL, response) = try await URLSession.shared.download(for: req)
        } catch {
            throw MagiskRootError.downloadFailed(error.localizedDescription)
        }
        defer { try? fm.removeItem(at: downloadedTempURL) }

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw MagiskRootError.downloadFailed("HTTP \(http.statusCode)")
        }

        guard await validateMagiskAPK(at: downloadedTempURL, abi: abi) else {
            throw MagiskRootError.invalidAPK("安装包缺少 \(abi) 所需的 Magisk 二进制组件")
        }

        let stagingURL = rootDirectory.appendingPathComponent("Magisk.apk.tmp-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: stagingURL) }
        try fm.copyItem(at: downloadedTempURL, to: stagingURL)

        if fm.fileExists(atPath: apkURL.path) {
            _ = try fm.replaceItemAt(apkURL, withItemAt: stagingURL)
        } else {
            try fm.moveItem(at: stagingURL, to: apkURL)
        }

        let metaData = try JSONEncoder().encode(release)
        try metaData.write(to: releaseMetadataURL, options: .atomic)
        return (apkURL, release)
    }

    public func validateMagiskAPK(at url: URL, abi: String = "arm64-v8a") async -> Bool {
        let list = await ShellRunner.run(
            executable: "/usr/bin/unzip",
            arguments: ["-Z1", url.path],
            timeoutSeconds: 15
        )
        guard list.succeeded else { return false }
        let entries = Set(list.stdout.split(whereSeparator: \.isNewline).map(String.init))
        let required = [
            "lib/\(abi)/libmagiskboot.so",
            "lib/\(abi)/libmagiskinit.so",
            "lib/\(abi)/libmagisk.so",
            "lib/\(abi)/libbusybox.so"
        ]
        return required.allSatisfy { entries.contains($0) }
    }

    // MARK: - Ramdisk Patching (Official Magisk AVD Method)

    /// Generates and caches a Magisk-patched `ramdisk.img` for the target system image by running
    /// Magisk's `magiskboot` + `--preinit-device` inside a running emulator of that system image.
    /// Never modifies the original stock `ramdisk.img`.
    public func patchRamdisk(
        adbPath: String,
        serial: String,
        imageRelativePath: String,
        abi: String,
        stockRamdiskPath: String,
        apkURL: URL,
        release: MagiskReleaseInfo,
        onStage: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: stockRamdiskPath) else {
            throw MagiskRootError.stockRamdiskMissing(stockRamdiskPath)
        }

        let stockHash = try Self.sha256Hex(of: URL(fileURLWithPath: stockRamdiskPath))

        onStage?("正在解包 Magisk 工具组件...")
        let localTemp = fm.temporaryDirectory.appendingPathComponent("droiddeck-magisk-patch-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: localTemp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: localTemp) }

        try await extractMagiskBinaries(from: apkURL, abi: abi, includeScripts: false, into: localTemp)

        let stagedRamdisk = localTemp.appendingPathComponent("ramdisk.img")
        try fm.copyItem(atPath: stockRamdiskPath, toPath: stagedRamdisk.path)

        let patchScriptURL = localTemp.appendingPathComponent("patch.sh")
        try Self.renderAVDPatchScript().write(to: patchScriptURL, atomically: true, encoding: .utf8)

        let remoteDir = "/data/local/tmp/droiddeck_magisk_patch"
        _ = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "rm -rf \(remoteDir) && mkdir -p \(remoteDir)"],
            timeoutSeconds: 15
        )
        defer {
            let adb = adbPath
            let target = serial
            Task.detached(priority: .utility) {
                _ = await ShellRunner.run(
                    executable: adb,
                    arguments: ["-s", target, "shell", "rm -rf \(remoteDir)"],
                    timeoutSeconds: 10
                )
            }
        }

        onStage?("正在向模拟器推送修补组件...")
        let pushFiles = try fm.contentsOfDirectory(at: localTemp, includingPropertiesForKeys: nil).map(\.path)
        let pushResult = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "push"] + pushFiles + [remoteDir + "/"],
            timeoutSeconds: 60
        )
        guard pushResult.succeeded else {
            throw MagiskRootError.adbTransferFailed(pushResult.combinedOutput)
        }

        onStage?("正在生成 Magisk Root 引导镜像...")
        let runResult = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "sh \(remoteDir)/patch.sh"],
            timeoutSeconds: 90
        )
        guard runResult.succeeded else {
            throw MagiskRootError.patchFailed(runResult.combinedOutput)
        }

        onStage?("正在拉取并缓存 Root 引导镜像...")
        let pulledURL = localTemp.appendingPathComponent("ramdisk-magisk.img")
        let pullResult = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "pull", "\(remoteDir)/ramdisk.img.magisk", pulledURL.path],
            timeoutSeconds: 60
        )
        guard pullResult.succeeded else {
            throw MagiskRootError.adbTransferFailed(pullResult.combinedOutput)
        }

        guard let attrs = try? fm.attributesOfItem(atPath: pulledURL.path),
              let size = attrs[.size] as? NSNumber,
              size.int64Value >= 65_536 else {
            throw MagiskRootError.patchFailed("生成的 ramdisk 镜像异常为空")
        }

        let destDir = patchedRamdiskDirectory(for: imageRelativePath)
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        let destImgURL = patchedRamdiskURL(for: imageRelativePath)
        let stagingDest = destDir.appendingPathComponent("ramdisk-magisk.img.tmp-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: stagingDest) }
        try fm.copyItem(at: pulledURL, to: stagingDest)

        if fm.fileExists(atPath: destImgURL.path) {
            _ = try fm.replaceItemAt(destImgURL, withItemAt: stagingDest)
        } else {
            try fm.moveItem(at: stagingDest, to: destImgURL)
        }

        let metadata = PatchedRamdiskMetadata(
            systemImageRelPath: imageRelativePath,
            stockRamdiskSHA256: stockHash,
            magiskVersion: release.version,
            magiskVersionCode: release.versionCode,
            abi: abi
        )
        let metaData = try JSONEncoder().encode(metadata)
        try metaData.write(to: patchedRamdiskMetadataURL(for: imageRelativePath), options: .atomic)

        return destImgURL.path
    }

    // MARK: - Guest Provisioning (Magisk Manager APK + /data/adb/magisk)

    /// Installs the Magisk Manager APK and populates `/data/adb/magisk` inside a booted instance
    /// so Magisk reports a healthy environment (no "Additional Setup" nag) and pops up interactive
    /// Superuser permission dialogs when apps invoke `su`.
    public func provisionMagiskEnvironment(
        adbPath: String,
        serial: String,
        abi: String,
        apkURL: URL,
        release: MagiskReleaseInfo
    ) async throws {
        // 1. Ensure Magisk Manager APK is installed
        let pmCheck = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "pm path \(Self.magiskPackageName)"],
            timeoutSeconds: 15
        )
        let needsAPKInstall: Bool
        if !pmCheck.succeeded || !pmCheck.stdout.contains("package:") {
            needsAPKInstall = true
        } else {
            let verCheck = await ShellRunner.run(
                executable: adbPath,
                arguments: ["-s", serial, "shell", "dumpsys package \(Self.magiskPackageName) | grep versionCode="],
                timeoutSeconds: 15
            )
            needsAPKInstall = !verCheck.stdout.contains("versionCode=\(release.versionCode)")
        }

        if needsAPKInstall {
            var install = await ShellRunner.run(
                executable: adbPath,
                arguments: ["-s", serial, "install", "-r", "-g", apkURL.path],
                timeoutSeconds: 90
            )
            if !install.succeeded {
                install = await ShellRunner.run(
                    executable: adbPath,
                    arguments: ["-s", serial, "install", "-r", apkURL.path],
                    timeoutSeconds: 90
                )
            }
            guard install.succeeded else {
                throw MagiskRootError.provisionFailed("安装 Magisk APK 失败：\(install.combinedOutput)")
            }
        }

        // 2. Check whether /data/adb/magisk was already provisioned for this version
        //    (avoiding `su` from shell UID 2000, which would otherwise trigger a Magisk popup).
        let markerPath = "/data/local/tmp/.droiddeck_magisk_v\(release.versionCode)"
        let markerCheck = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "[ -f \(markerPath) ] && echo READY || echo NEED"],
            timeoutSeconds: 10
        )
        if !needsAPKInstall, markerCheck.stdout.contains("READY") {
            return
        }

        // 3. Extract and push /data/adb/magisk payload
        let fm = FileManager.default
        let localTemp = fm.temporaryDirectory.appendingPathComponent("droiddeck-magisk-env-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: localTemp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: localTemp) }

        try await extractMagiskBinaries(from: apkURL, abi: abi, includeScripts: true, into: localTemp)

        let remoteDir = "/data/local/tmp/droiddeck_magisk_env"
        _ = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "rm -rf \(remoteDir) && mkdir -p \(remoteDir)"],
            timeoutSeconds: 15
        )
        let files = try fm.contentsOfDirectory(at: localTemp, includingPropertiesForKeys: nil).map(\.path)
        let push = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "push"] + files + [remoteDir + "/"],
            timeoutSeconds: 60
        )
        guard push.succeeded else {
            throw MagiskRootError.adbTransferFailed(push.combinedOutput)
        }

        let setupBody = """
        set -e
        mkdir -p /data/adb/magisk /data/adb/modules /data/adb/post-fs-data.d /data/adb/service.d
        chmod 700 /data/adb
        rm -rf /data/adb/magisk/*
        cp -af \(remoteDir)/* /data/adb/magisk/
        rm -f /data/adb/magisk/setup_env.sh
        chmod 755 /data/adb/magisk/*
        chown -R 0:0 /data/adb/magisk
        chcon -R u:object_r:system_file:s0 /data/adb/magisk 2>/dev/null || true
        rm -rf \(remoteDir)
        sync
        """
        let scriptURL = localTemp.appendingPathComponent("setup_env.sh")
        try setupBody.write(to: scriptURL, atomically: true, encoding: .utf8)
        let pushScript = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "push", scriptURL.path, "\(remoteDir)/setup_env.sh"],
            timeoutSeconds: 15
        )
        guard pushScript.succeeded else {
            throw MagiskRootError.adbTransferFailed(pushScript.combinedOutput)
        }

        // Prefer `adb root` on userdebug images (avoids prompting Magisk UI for shell),
        // falling back to stock `/system/xbin/su 0`.
        let uidCheck = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "id -u"],
            timeoutSeconds: 10
        )
        var isAdbRoot = uidCheck.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "0"
        if !isAdbRoot {
            let rootAttempt = await ShellRunner.run(
                executable: adbPath,
                arguments: ["-s", serial, "root"],
                timeoutSeconds: 15
            )
            if rootAttempt.succeeded, !rootAttempt.combinedOutput.lowercased().contains("cannot run as root") {
                for _ in 0..<15 {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    let state = await ShellRunner.run(
                        executable: adbPath,
                        arguments: ["-s", serial, "get-state"],
                        timeoutSeconds: 3
                    )
                    if state.succeeded, state.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "device" {
                        let recheck = await ShellRunner.run(
                            executable: adbPath,
                            arguments: ["-s", serial, "shell", "id -u"],
                            timeoutSeconds: 5
                        )
                        isAdbRoot = recheck.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "0"
                        break
                    }
                }
            }
        }

        let execCmd: String
        if isAdbRoot {
            execCmd = "sh \(remoteDir)/setup_env.sh"
        } else {
            execCmd = """
            if [ "$(id -u)" -eq 0 ]; then
              sh \(remoteDir)/setup_env.sh
            elif [ -x /system/xbin/su ]; then
              /system/xbin/su 0 sh \(remoteDir)/setup_env.sh
            else
              exit 1
            fi
            """
        }
        let setupResult = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", execCmd],
            timeoutSeconds: 30
        )
        guard setupResult.succeeded else {
            throw MagiskRootError.provisionFailed(setupResult.combinedOutput)
        }

        // Write shell-readable marker and flush /data so an immediate `adb emu kill` won't lose it.
        _ = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "touch \(markerPath) && chmod 644 \(markerPath) && sync"],
            timeoutSeconds: 10
        )
    }

    // MARK: - Helpers

    private func extractMagiskBinaries(
        from apkURL: URL,
        abi: String,
        includeScripts: Bool,
        into destination: URL
    ) async throws {
        let fm = FileManager.default
        let unzipResult = await ShellRunner.run(
            executable: "/usr/bin/unzip",
            arguments: ["-oj", apkURL.path, "lib/\(abi)/*.so", "assets/stub.apk", "-d", destination.path],
            timeoutSeconds: 30
        )
        guard unzipResult.succeeded else {
            throw MagiskRootError.extractFailed(unzipResult.combinedOutput)
        }

        let items = try fm.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
        for item in items {
            let name = item.lastPathComponent
            if name.hasPrefix("lib"), name.hasSuffix(".so") {
                let stripped = String(name.dropFirst(3).dropLast(3))
                let renamed = destination.appendingPathComponent(stripped)
                if fm.fileExists(atPath: renamed.path) {
                    try fm.removeItem(at: renamed)
                }
                try fm.moveItem(at: item, to: renamed)
            }
        }

        if includeScripts {
            _ = await ShellRunner.run(
                executable: "/usr/bin/unzip",
                arguments: ["-oj", apkURL.path, "assets/*.sh", "-d", destination.path],
                timeoutSeconds: 30
            )
            // Extract 32-bit magisk binary when running on 64-bit ARM if present in APK.
            if abi == "arm64-v8a" {
                let tmp32 = destination.appendingPathComponent("_abi32", isDirectory: true)
                try? fm.createDirectory(at: tmp32, withIntermediateDirectories: true)
                defer { try? fm.removeItem(at: tmp32) }
                let ext32 = await ShellRunner.run(
                    executable: "/usr/bin/unzip",
                    arguments: ["-oj", apkURL.path, "lib/armeabi-v7a/libmagisk.so", "-d", tmp32.path],
                    timeoutSeconds: 15
                )
                let src32 = tmp32.appendingPathComponent("libmagisk.so")
                if ext32.succeeded, fm.fileExists(atPath: src32.path) {
                    try? fm.moveItem(at: src32, to: destination.appendingPathComponent("magisk32"))
                }
            }
        }

        let required = ["busybox", "magisk", "magiskboot", "magiskinit"]
        for bin in required {
            guard fm.fileExists(atPath: destination.appendingPathComponent(bin).path) else {
                throw MagiskRootError.extractFailed("缺少关键组件 \(bin)")
            }
        }
    }

    public static func renderAVDPatchScript() -> String {
        """
        #!/system/bin/sh
        set -e
        WORKDIR="/data/local/tmp/droiddeck_magisk_patch"
        cd "$WORKDIR"
        chmod 755 busybox magisk magiskboot magiskinit magiskpolicy 2>/dev/null || chmod 755 busybox magisk magiskboot magiskinit

        if [ -z "$FIRST_STAGE" ]; then
          export FIRST_STAGE=1
          export ASH_STANDALONE=1
          exec ./busybox sh "$0" "$@"
        fi

        ./magiskboot decompress ramdisk.img ramdisk.cpio
        cp ramdisk.cpio ramdisk.cpio.orig

        export KEEPVERITY=true
        export KEEPFORCEENCRYPT=true

        PREINIT=$(./magisk --preinit-device 2>/dev/null || true)
        if [ -z "$PREINIT" ] && [ -x /system/xbin/su ]; then
          PREINIT=$(/system/xbin/su 0 sh -c "cd '$WORKDIR' && ./magisk --preinit-device" 2>/dev/null || true)
        fi
        if [ -z "$PREINIT" ] && command -v su >/dev/null 2>&1; then
          PREINIT=$(su -c "cd '$WORKDIR' && ./magisk --preinit-device" 2>/dev/null || true)
        fi

        echo "KEEPVERITY=$KEEPVERITY" > config
        echo "KEEPFORCEENCRYPT=$KEEPFORCEENCRYPT" >> config
        if [ -n "$PREINIT" ]; then
          echo "PREINITDEVICE=$PREINIT" >> config
        fi
        API=$(getprop ro.build.version.sdk)
        if [ "$API" = "28" ]; then
          echo "RECOVERYMODE=true" >> config
        fi

        ./magiskboot compress=xz magisk magisk.xz
        ./magiskboot compress=xz init-ld init-ld.xz

        if [ -f stub.apk ]; then
          ./magiskboot compress=xz stub.apk stub.xz
          ./magiskboot cpio ramdisk.cpio \
            "add 0750 init magiskinit" \
            "mkdir 0750 overlay.d" \
            "mkdir 0750 overlay.d/sbin" \
            "add 0644 overlay.d/sbin/magisk.xz magisk.xz" \
            "add 0644 overlay.d/sbin/stub.xz stub.xz" \
            "add 0644 overlay.d/sbin/init-ld.xz init-ld.xz" \
            "patch" \
            "backup ramdisk.cpio.orig" \
            "mkdir 000 .backup" \
            "add 000 .backup/.magisk config"
        else
          ./magiskboot cpio ramdisk.cpio \
            "add 0750 init magiskinit" \
            "mkdir 0750 overlay.d" \
            "mkdir 0750 overlay.d/sbin" \
            "add 0644 overlay.d/sbin/magisk.xz magisk.xz" \
            "add 0644 overlay.d/sbin/init-ld.xz init-ld.xz" \
            "patch" \
            "backup ramdisk.cpio.orig" \
            "mkdir 000 .backup" \
            "add 000 .backup/.magisk config"
        fi

        rm -f ramdisk.cpio.orig config *.xz
        ./magiskboot compress=gzip ramdisk.cpio ramdisk.img.magisk
        chmod 0644 ramdisk.img.magisk
        """
    }
}
