import AppKit
import Foundation

public final class ToolboxService: Sendable {
    public init() {}

    // MARK: - Batch APK Installation

    public func installAPK(
        apkURL: URL,
        targets: [EmulatorInstance],
        adbPath: String
    ) async -> [APKInstallResult] {
        await withTaskGroup(of: APKInstallResult.self) { group in
            for target in targets {
                group.addTask {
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
                    let res = await ShellRunner.run(
                        executable: adbPath,
                        arguments: ["-s", serial, "install", "-r", apkURL.path],
                        timeoutSeconds: 120
                    )
                    let combined = (res.stdout + "\n" + res.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
                    let ok = res.succeeded && combined.contains("Success")
                    return APKInstallResult(
                        avdId: target.config.avdId,
                        displayName: target.config.displayName,
                        success: ok,
                        message: ok ? "安装成功" : (combined.isEmpty ? "安装失败（退出码 \(res.exitCode)）" : combined)
                    )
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
