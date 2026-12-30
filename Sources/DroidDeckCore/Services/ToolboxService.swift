import AppKit
import Foundation

public enum ToolboxArchiveError: LocalizedError, Equatable {
    case unsupportedType
    case emptyArchive
    case unsafePath(String)
    case noAPK
    case invalidFile

    public var errorDescription: String? {
        switch self {
        case .unsupportedType: return "仅支持 .xapk 或 .apks 安装包。"
        case .emptyArchive: return "安装包为空。"
        case .unsafePath(let path): return "安装包包含不安全路径：\(path)"
        case .noAPK: return "安装包内没有 APK 文件。"
        case .invalidFile: return "文件不存在或不是普通文件。"
        }
    }
}

public struct ArchiveInstallPlan: Equatable, Sendable {
    public let archive: URL
    public let apkEntries: [String]
    public let obbEntries: [String]
    public init(archive: URL, apkEntries: [String], obbEntries: [String]) {
        self.archive = archive; self.apkEntries = apkEntries; self.obbEntries = obbEntries
    }
}

public struct FileTransferResult: Sendable {
    public let success: Bool
    public let remotePath: String
    public let message: String
}

public final class ToolboxService: Sendable {
    public init() {}

    /// Validates archive member names before extraction. Keeping this pure
    /// makes path traversal protection testable without invoking unzip.
    public static func archiveInstallPlan(archiveURL: URL, entries: [String]) throws -> ArchiveInstallPlan {
        let ext = archiveURL.pathExtension.lowercased()
        guard ext == "xapk" || ext == "apks" else { throw ToolboxArchiveError.unsupportedType }
        guard archiveURL.isFileURL else { throw ToolboxArchiveError.invalidFile }
        var apks: [String] = [], obb: [String] = []
        for raw in entries {
            let path = raw.replacingOccurrences(of: "\\", with: "/")
            guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains(".."),
                  !path.hasPrefix("~"), !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
                throw ToolboxArchiveError.unsafePath(raw)
            }
            if path.lowercased().hasSuffix(".apk") { apks.append(path) }
            if path.lowercased().hasPrefix("android/obb/") && !path.hasSuffix("/") { obb.append(path) }
        }
        guard !apks.isEmpty else { throw ToolboxArchiveError.noAPK }
        return ArchiveInstallPlan(archive: archiveURL, apkEntries: apks.sorted(), obbEntries: obb.sorted())
    }

    /// Lists and validates a local XAPK/APKS archive, extracts it in a private
    /// temporary directory, and installs every APK as one atomic split set.
    public func installArchive(
        archiveURL: URL, targets: [EmulatorInstance], adbPath: String
    ) async -> [APKInstallResult] {
        guard archiveURL.isFileURL,
              FileManager.default.fileExists(atPath: archiveURL.path),
              (try? archiveURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            return targets.map { APKInstallResult(avdId: $0.id, displayName: $0.config.displayName,
                                                  success: false, message: ToolboxArchiveError.invalidFile.localizedDescription) }
        }
        let listing = await ShellRunner.run(executable: "/usr/bin/unzip", arguments: ["-Z1", archiveURL.path], timeoutSeconds: 30)
        guard listing.succeeded else {
            return targets.map { APKInstallResult(avdId: $0.id, displayName: $0.config.displayName,
                                                  success: false, message: "无法读取安装包目录：\(listing.stderr)") }
        }
        let entries = listing.stdout.split(whereSeparator: \.isNewline).map(String.init)
        // `unzip` will materialize symlinks during extraction. Reject them up
        // front using zipinfo's long listing so an archive cannot redirect a
        // staging path outside the private temporary directory.
        let details = await ShellRunner.run(executable: "/usr/bin/zipinfo", arguments: ["-l", archiveURL.path], timeoutSeconds: 30)
        guard details.succeeded else {
            return targets.map { APKInstallResult(avdId: $0.id, displayName: $0.config.displayName,
                                                  success: false, message: "无法验证安装包目录：\(details.stderr)") }
        }
        let hasSymlink = details.stdout.split(whereSeparator: \.isNewline).contains { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.hasPrefix("l") || trimmed.contains(" -> ")
        }
        if hasSymlink {
            return targets.map { APKInstallResult(avdId: $0.id, displayName: $0.config.displayName,
                                                  success: false, message: "安装包包含符号链接，已拒绝。") }
        }
        let plan: ArchiveInstallPlan
        do { plan = try Self.archiveInstallPlan(archiveURL: archiveURL, entries: entries) }
        catch {
            return targets.map { APKInstallResult(avdId: $0.id, displayName: $0.config.displayName,
                                                  success: false, message: error.localizedDescription) }
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DroidDeck-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        catch { return targets.map { APKInstallResult(avdId: $0.id, displayName: $0.config.displayName, success: false, message: error.localizedDescription) } }
        let extracted = await ShellRunner.run(executable: "/usr/bin/unzip", arguments: ["-q", "-o", archiveURL.path, "-d", dir.path], timeoutSeconds: 120)
        guard extracted.succeeded else {
            return targets.map { APKInstallResult(avdId: $0.id, displayName: $0.config.displayName, success: false, message: extracted.stderr) }
        }
        let rootComponents = dir.resolvingSymlinksInPath().pathComponents
        let urls = plan.apkEntries.map { dir.appendingPathComponent($0) }
        guard urls.allSatisfy({
            let resolved = $0.resolvingSymlinksInPath()
            return resolved.pathComponents.starts(with: rootComponents) &&
                FileManager.default.fileExists(atPath: resolved.path)
        }) else {
            return targets.map { APKInstallResult(avdId: $0.id, displayName: $0.config.displayName,
                                                  success: false, message: "安装包包含越界或缺失的 APK 文件。") }
        }
        let results = await installAPK(apkURLs: urls, targets: targets, adbPath: adbPath)
        // XAPK may carry expansion files. Push them only after the split APK
        // install succeeds, preserving the Android/obb directory structure.
        var finalResults = results
        if !plan.obbEntries.isEmpty {
            for target in targets where finalResults.first(where: { $0.avdId == target.id })?.success == true {
                guard let serial = target.state.adbSerial else {
                    if let index = finalResults.firstIndex(where: { $0.avdId == target.id }) {
                        let old = finalResults[index]
                        finalResults[index] = APKInstallResult(avdId: old.avdId, displayName: old.displayName,
                                                               success: false,
                                                               message: "APK 已安装，但无法核对 OBB 推送目标。",
                                                               details: old.details)
                    }
                    continue
                }
                var obbFailed = false
                for entry in plan.obbEntries {
                    let source = dir.appendingPathComponent(entry)
                    guard source.resolvingSymlinksInPath().pathComponents.starts(with: rootComponents) else { continue }
                    let relative = String(entry.dropFirst("Android/obb/".count))
                    let destination = "/sdcard/Android/obb/\(relative)"
                    let pushed = await ShellRunner.run(executable: adbPath,
                                              arguments: ["-s", serial, "push", source.path, destination],
                                              timeoutSeconds: 120)
                    if !pushed.succeeded { obbFailed = true }
                }
                if obbFailed, let index = finalResults.firstIndex(where: { $0.avdId == target.id }) {
                    let old = finalResults[index]
                    finalResults[index] = APKInstallResult(avdId: old.avdId, displayName: old.displayName,
                                                           success: false,
                                                           message: "APK 已安装，但 OBB 数据推送失败，请重试。",
                                                           details: old.details)
                }
            }
        }
        return finalResults
    }

    public func pushFile(
        fileURL: URL, to target: EmulatorInstance, adbPath: String, remoteDirectory: String = "/sdcard/Download"
    ) async -> FileTransferResult {
        guard let safeDirectory = Self.sanitizeRemoteDirectory(remoteDirectory) else {
            return FileTransferResult(success: false, remotePath: remoteDirectory, message: "共享目录必须位于 /sdcard 下。")
        }
        guard fileURL.isFileURL, FileManager.default.fileExists(atPath: fileURL.path),
              target.state.bootCompleted, let serial = target.state.adbSerial,
              let process = target.process, process.pid == target.state.pid,
              process.port == target.state.activePort, process.avdId == target.id,
              await ProcessMonitor.matchesGuest(process, adbPath: adbPath) else {
            return FileTransferResult(success: false, remotePath: remoteDirectory, message: "无法核对目标实例或文件。")
        }
        let remote = safeDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + fileURL.lastPathComponent
        let destination = "/" + remote
        let pushed = await ShellRunner.run(executable: adbPath, arguments: ["-s", serial, "push", fileURL.path, destination], timeoutSeconds: 120)
        guard pushed.succeeded else { return FileTransferResult(success: false, remotePath: destination, message: pushed.stderr) }
        _ = await ShellRunner.run(executable: adbPath, arguments: ["-s", serial, "shell", "am", "broadcast", "-a", "android.intent.action.MEDIA_SCANNER_SCAN_FILE", "-d", "file://\(destination)"], timeoutSeconds: 15)
        return FileTransferResult(success: true, remotePath: destination, message: "文件已推送到 \(destination)")
    }

    public static func sanitizeRemoteDirectory(_ raw: String) -> String? {
        guard !raw.isEmpty,
              !raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return nil }
        let components = raw.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.contains(where: { $0 == "." || $0 == ".." }),
              components.first == "sdcard" else { return nil }
        return "/" + components.joined(separator: "/")
    }

    // MARK: - Batch APK Installation

    static func apkResult(_ result: CommandResult, target: EmulatorInstance) -> APKInstallResult {
        let output = (result.stdout + "\n" + result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        let success = result.succeeded && output.split(whereSeparator: \.isNewline).contains {
            $0.trimmingCharacters(in: .whitespaces) == "Success"
        }
        let fallback = output.isEmpty ? "安装失败（退出码 \(result.exitCode)），请检查 ADB 连接后重试。" : output
        let hint = success ? nil : installHint(output, config: target.config)
        return APKInstallResult(avdId: target.id, displayName: target.config.displayName, success: success,
                                message: success ? "安装成功" : (hint ?? fallback),
                                details: hint == nil ? nil : output)
    }

    private static func installHint(_ output: String, config: AVDConfig) -> String? {
        let code = output.firstMatch(of: #/INSTALL_(?:FAILED|PARSE_FAILED)_[A-Z0-9_]+/#)?.output
        switch code {
        case "INSTALL_FAILED_NO_MATCHING_ABIS", "INSTALL_FAILED_CPU_ABI_INCOMPATIBLE":
            return "应用的原生库与实例架构不匹配。请选择支持 \(config.abiType) 的 APK 或通用版。"
        case "INSTALL_FAILED_OLDER_SDK":
            return "此应用需要更高版本的 Android（当前 \(config.target)）。请在系统镜像管理中下载符合要求的镜像并新建实例。"
        case "INSTALL_FAILED_INSUFFICIENT_STORAGE":
            return "Android 实例内存储不足。请在该实例的系统设置中释放存储空间后重试。"
        case "INSTALL_FAILED_UPDATE_INCOMPATIBLE", "INSTALL_PARSE_FAILED_INCONSISTENT_CERTIFICATES":
            return "更新签名不匹配。请使用与已安装版本签名一致的 APK，避免卸载丢失数据。"
        case "INSTALL_FAILED_VERSION_DOWNGRADE":
            return "已安装版本较新。请选择相同或更高版本的 APK。"
        case "INSTALL_FAILED_MISSING_SPLIT":
            return "缺少分包组件。请在「安装 APK」中同时选择同一版本的基础包和所需分包，或使用完整单文件 APK。"
        case "INSTALL_FAILED_INVALID_APK", "INSTALL_PARSE_FAILED_NOT_APK", "INSTALL_PARSE_FAILED_NO_CERTIFICATES":
            return "安装包无效或缺少签名。请重新获取完整且已签名的 APK。"
        default:
            if output.localizedCaseInsensitiveContains("device offline") {
                return "设备已离线。请等待实例恢复连接并完成开机后重试。"
            }
            return nil
        }
    }

    public func installAPK(
        apkURL: URL,
        targets: [EmulatorInstance],
        adbPath: String
    ) async -> [APKInstallResult] {
        await installAPK(apkURLs: [apkURL], targets: targets, adbPath: adbPath)
    }

    static func installArguments(serial: String, files: [URL]) -> [String]? {
        guard !files.isEmpty, Set(files.map(\.standardizedFileURL)).count == files.count,
              files.allSatisfy({ $0.isFileURL && $0.pathExtension.lowercased() == "apk" }) else { return nil }
        return ["-s", serial, files.count == 1 ? "install" : "install-multiple", "-r"] + files.map(\.path)
    }

    public func installAPK(
        apkURLs: [URL],
        targets: [EmulatorInstance],
        adbPath: String
    ) async -> [APKInstallResult] {
        await withTaskGroup(of: APKInstallResult.self) { group in
            for target in targets {
                group.addTask {
                    guard target.state.bootCompleted else {
                        return APKInstallResult(avdId: target.id, displayName: target.config.displayName,
                                                success: false, message: "实例未完成开机或已离线。请等待系统就绪后重试。")
                    }
                    guard let serial = target.state.adbSerial, let process = target.process,
                          process.pid == target.state.pid, process.port == target.state.activePort,
                          process.avdId == target.id, await ProcessMonitor.matchesGuest(process, adbPath: adbPath) else {
                        return APKInstallResult(
                            avdId: target.config.avdId,
                            displayName: target.config.displayName,
                            success: false,
                            message: "无法核对目标实例，已取消安装"
                        )
                    }
                    guard let arguments = Self.installArguments(serial: serial, files: apkURLs) else {
                        return APKInstallResult(avdId: target.id, displayName: target.config.displayName,
                                                success: false, message: "请选择有效且不重复的 APK 文件。")
                    }
                    let res = await ShellRunner.run(
                        executable: adbPath,
                        arguments: arguments,
                        timeoutSeconds: 120
                    )
                    return Self.apkResult(res, target: target)
                }
            }

            var results: [APKInstallResult] = []
            for await r in group {
                results.append(r)
            }
            return results.sorted { $0.displayName < $1.displayName }
        }
    }

    // MARK: - Open ADB Shell in Terminal.app

    public func openADBTerminal(serial: String, adbPath: String) async {
        let shellCmd = "\(ShellRunner.shellQuote(adbPath)) -s \(serial) shell"
        let escapedForAppleScript = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Terminal"
            activate
            do script "\(escapedForAppleScript)"
        end tell
        """
        _ = await ShellRunner.run(
            executable: "/usr/bin/osascript",
            arguments: ["-e", script],
            timeoutSeconds: 5
        )
    }

    // MARK: - Logs

    public func resolveLogFileURL(for instance: EmulatorInstance, settings _: GlobalSettings) -> URL {
        let managed = EmulatorController.logFileURL(for: instance.config.avdId)
        return managed
    }

    public func readLogTail(url: URL, maxBytes: Int = 128_000) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return "暂无日志文件：\(url.path)"
        }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        let offset = fileSize > UInt64(maxBytes) ? fileSize - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: offset)
        let data = (try? handle.readToEnd()) ?? Data()
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    public func clearLog(url: URL) throws {
        try "".write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - Generate launcher for a registered AVD

    public static func launcherID(_ url: URL?) -> String? {
        guard let url, url.scheme == "droiddeck", url.host == "open" else { return nil }
        let id = String(url.path.dropFirst())
        guard id.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil,
              id != ".", id != "..", url.absoluteString == "droiddeck://open/" + id else { return nil }
        return id
    }

    public func generateStandaloneLauncherApp(
        for instance: EmulatorInstance,
        settings: GlobalSettings,
        destinationDir: URL
    ) async throws -> URL {
        guard Self.launcherID(URL(string: "droiddeck://open/" + instance.id)) == instance.id else {
            throw TransportError.identity
        }
        let safeDisplay = instance.config.displayName.replacingOccurrences(of: "/", with: "-")
        let appName = "\(safeDisplay) (\(instance.profile.preferredPort)).app"
        let appURL = destinationDir.appendingPathComponent(appName, isDirectory: true)
        let fm = FileManager.default
        let bundleId = "com.droiddeck.launcher.\(instance.config.avdId.lowercased())"
        if fm.fileExists(atPath: appURL.path) {
            let info = appURL.appendingPathComponent("Contents/Info.plist")
            guard let data = try? Data(contentsOf: info),
                  let fields = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  fields["CFBundleIdentifier"] as? String == bundleId,
                  fields["CFBundleExecutable"] as? String == "Launch_" + instance.id else {
                throw AVDStoreError.ioFailed("目标目录已有其他同名应用，请更改显示名称")
            }
        }
        let staging = destinationDir.appendingPathComponent(".DroidDeck-\(UUID().uuidString).app", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        let contentsURL = staging.appendingPathComponent("Contents", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        let resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)

        try fm.createDirectory(at: macOSURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

        // Reuse the manager's own icon for generated launchers.
        let candidateIcons = [
            URL(fileURLWithPath: "/Applications/DroidDeck.app/Contents/Resources/AppIcon.icns")
        ]
        var iconName = "AppIcon.icns"
        if let iconSrc = candidateIcons.first(where: { fm.fileExists(atPath: $0.path) }) {
            iconName = iconSrc.lastPathComponent
            try? fm.copyItem(at: iconSrc, to: resourcesURL.appendingPathComponent(iconName))
        }

        let execName = "Launch_\(instance.config.avdId)"
        let title = safeDisplay.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleDisplayName</key>
            <string>\(title) \(instance.profile.preferredPort)</string>
            <key>CFBundleExecutable</key>
            <string>\(execName)</string>
            <key>CFBundleIconFile</key>
            <string>\(iconName)</string>
            <key>CFBundleIdentifier</key>
            <string>\(bundleId)</string>
            <key>CFBundleName</key>
            <string>\(title) \(instance.profile.preferredPort)</string>
            <key>CFBundlePackageType</key>
            <string>APPL</string>
            <key>CFBundleShortVersionString</key>
            <string>1.0</string>
            <key>CFBundleVersion</key>
            <string>1</string>
            <key>LSUIElement</key>
            <true/>
        </dict>
        </plist>
        """
        try plist.write(to: contentsURL.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)

        let script = """
        #!/bin/zsh
        exec /usr/bin/open -b com.droiddeck.app \(ShellRunner.shellQuote("droiddeck://open/" + instance.id))
        """

        let execURL = macOSURL.appendingPathComponent(execName)
        try script.write(to: execURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)

        let signed = await ShellRunner.run(
            executable: "/usr/bin/codesign",
            arguments: ["--force", "--deep", "--sign", "-", staging.path],
            timeoutSeconds: 15
        )

        guard signed.succeeded else { throw AVDStoreError.ioFailed("启动器签名失败") }
        if fm.fileExists(atPath: appURL.path) {
            _ = try fm.replaceItemAt(appURL, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: appURL)
        }
        return appURL
    }
}
