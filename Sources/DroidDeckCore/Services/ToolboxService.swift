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
                    guard let serial = target.state.adbSerial else {
                        return APKInstallResult(
                            avdId: target.config.avdId,
                            displayName: target.config.displayName,
                            success: false,
                            message: "模拟器未运行"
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

    public func resolveLogFileURL(for instance: EmulatorInstance, settings: GlobalSettings) -> URL {
        let managed = EmulatorController.logFileURL(for: instance.config.avdId)
        if FileManager.default.fileExists(atPath: managed.path) {
            return managed
        }
        // Fallback to legacy SDK logs if user hasn't started via manager yet
        let sdkURL = URL(fileURLWithPath: settings.sdkRoot)
        if instance.config.avdId == "LR_1G_Android71" {
            let legacy = sdkURL.appendingPathComponent("LR71-1g.log")
            if FileManager.default.fileExists(atPath: legacy.path) { return legacy }
        } else if instance.config.avdId == "LR_Android71" {
            let legacy = sdkURL.appendingPathComponent("LR71.log")
            if FileManager.default.fileExists(atPath: legacy.path) { return legacy }
        }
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

    // MARK: - Generate Standalone .app Launcher (Headless-aware!)

    public func generateStandaloneLauncherApp(
        for instance: EmulatorInstance,
        settings: GlobalSettings,
        destinationDir: URL
    ) async throws -> URL {
        let safeDisplay = instance.config.displayName.replacingOccurrences(of: "/", with: "-")
        let appName = "\(safeDisplay) (\(instance.profile.preferredPort)).app"
        let appURL = destinationDir.appendingPathComponent(appName, isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        let resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)

        let fm = FileManager.default
        if fm.fileExists(atPath: appURL.path) {
            try fm.removeItem(at: appURL)
        }
        try fm.createDirectory(at: macOSURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

        // Reuse existing Android.icns if available, or our own app's icon
        let candidateIcons = [
            URL(fileURLWithPath: "/Applications/DroidDeck.app/Contents/Resources/AppIcon.icns"),
            URL(fileURLWithPath: "/Applications/安卓 7.1 模拟器.app/Contents/Resources/Android.icns")
        ]
        var iconName = "AppIcon.icns"
        if let iconSrc = candidateIcons.first(where: { fm.fileExists(atPath: $0.path) }) {
            iconName = iconSrc.lastPathComponent
            try? fm.copyItem(at: iconSrc, to: resourcesURL.appendingPathComponent(iconName))
        }

        let execName = "Launch_\(instance.config.avdId)"
        let bundleId = "com.droiddeck.launcher.\(instance.config.avdId.lowercased())"
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleDisplayName</key>
            <string>\(safeDisplay) \(instance.profile.preferredPort)</string>
            <key>CFBundleExecutable</key>
            <string>\(execName)</string>
            <key>CFBundleIconFile</key>
            <string>\(iconName)</string>
            <key>CFBundleIdentifier</key>
            <string>\(bundleId)</string>
            <key>CFBundleName</key>
            <string>\(safeDisplay) \(instance.profile.preferredPort)</string>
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

        let controller = EmulatorController(avdStore: AVDStore(), processMonitor: ProcessMonitor())
        let launchArgs = controller.buildLaunchArguments(
            instance: instance,
            port: instance.profile.preferredPort,
            headless: false
        )
        let quotedLaunchArgs = launchArgs.map(ShellRunner.shellQuote).joined(separator: " ")
        let logPath = EmulatorController.logFileURL(for: instance.config.avdId).path
        let autoPkg = instance.profile.autoLaunchPackage.trimmingCharacters(in: .whitespacesAndNewlines)

        let script = """
        #!/bin/zsh
        export ANDROID_HOME=\(ShellRunner.shellQuote(settings.sdkRoot))
        export ANDROID_SDK_ROOT="$ANDROID_HOME"
        export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
        AVD_ID=\(ShellRunner.shellQuote(instance.config.avdId))
        PORT=\(instance.profile.preferredPort)

        # Check if already running with GUI
        gui_pid="$(ps -axo pid=,command= | awk -v avd="$AVD_ID" '$0 ~ /qemu-system-/ && $0 !~ /headless/ && $0 !~ /-no-window/ && index($0, "-avd " avd) {print $1; exit}')"
        if [[ -n "$gui_pid" ]]; then
          osascript -e "tell application \\"System Events\\" to set frontmost of (first process whose unix id is $gui_pid) to true" >/dev/null 2>&1 || true
          exit 0
        fi

        # Check if currently running in headless (-no-window) mode
        headless_pid="$(ps -axo pid=,command= | awk -v avd="$AVD_ID" '$0 ~ /qemu-system-/ && ($0 ~ /headless/ || $0 ~ /-no-window/) && index($0, "-avd " avd) {print $1; exit}')"
        if [[ -n "$headless_pid" ]]; then
          choice="$(osascript -e 'button returned of (display dialog "模拟器 '"$AVD_ID"' 当前正在后台无窗口运行，是否关闭无窗口实例并切换为带窗口模式？" buttons {"取消", "切换为有窗口"} default button "切换为有窗口" with title "DroidDeck")' 2>/dev/null)"
          if [[ "$choice" != "切换为有窗口" ]]; then
            exit 0
          fi
          adb -s "emulator-$PORT" emu kill >/dev/null 2>&1 || true
          for _ in {1..20}; do
            kill -0 "$headless_pid" 2>/dev/null || break
            sleep 0.5
          done
          kill -0 "$headless_pid" 2>/dev/null && kill -TERM "$headless_pid" 2>/dev/null && sleep 1
        fi

        defaults write com.android.Emulator set.forwardShortcutsToDevice -int 1 2>/dev/null || true
        defaults write com.android.Emulator set.disablePinchToZoom -bool true 2>/dev/null || true
        defaults write com.android.Emulator set.clipboardSharing -bool true 2>/dev/null || true
        mkdir -p \(ShellRunner.shellQuote(EmulatorController.logDirectoryURL().path))

        nohup "$ANDROID_HOME/emulator/emulator" \(quotedLaunchArgs) </dev/null >\(ShellRunner.shellQuote(logPath)) 2>&1 &!

        AUTO_PKG=\(ShellRunner.shellQuote(autoPkg))
        if [[ -n "$AUTO_PKG" ]]; then
          for _ in {1..90}; do
            if [[ "$(adb -s "emulator-$PORT" get-state 2>/dev/null)" == "device" ]] && \
               [[ "$(adb -s "emulator-$PORT" shell getprop sys.boot_completed 2>/dev/null | tr -d '\\r')" == "1" ]]; then
              adb -s "emulator-$PORT" shell monkey -p "$AUTO_PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
              exit 0
            fi
            sleep 2
          done
        fi
        exit 0
        """

        let execURL = macOSURL.appendingPathComponent(execName)
        try script.write(to: execURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)

        _ = await ShellRunner.run(
            executable: "/usr/bin/codesign",
            arguments: ["--force", "--deep", "--sign", "-", appURL.path],
            timeoutSeconds: 15
        )

        return appURL
    }
}
