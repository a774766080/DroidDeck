import AppKit
import Foundation

public enum EmulatorControllerError: LocalizedError {
    case emulatorBinaryMissing(String)
    case portAlreadyInUse(Int)
    case alreadyRunning(String)
    case stopTimeout(String)

    public var errorDescription: String? {
        switch self {
        case .emulatorBinaryMissing(let path):
            return "未找到 emulator 可执行文件：\(path)"
        case .portAlreadyInUse(let port):
            return "端口 \(port) 已被其他模拟器占用，请在设置中更换偶数端口"
        case .alreadyRunning(let avdId):
            return "模拟器 \(avdId) 已在运行中"
        case .stopTimeout(let avdId):
            return "等待模拟器 \(avdId) 优雅退出超时"
        }
    }
}

public final class EmulatorController: Sendable {
    private let avdStore: AVDStore
    private let processMonitor: ProcessMonitor

    public init(avdStore: AVDStore, processMonitor: ProcessMonitor) {
        self.avdStore = avdStore
        self.processMonitor = processMonitor
    }

    public static func logDirectoryURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DroidDeck", isDirectory: true)
    }

    public static func logFileURL(for avdId: String) -> URL {
        logDirectoryURL().appendingPathComponent("\(avdId).log")
    }

    public func buildLaunchArguments(
        instance: EmulatorInstance,
        port: Int,
        headless: Bool
    ) -> [String] {
        var args: [String] = [
            "-avd", instance.config.avdId,
            "-port", "\(port)",
            "-memory", "\(instance.config.ramMB)"
        ]

        if instance.profile.useCustomRamdisk,
           !instance.profile.customRamdiskPath.isEmpty,
           FileManager.default.fileExists(atPath: instance.profile.customRamdiskPath) {
            args.append(contentsOf: ["-ramdisk", instance.profile.customRamdiskPath])
        }

        if instance.profile.useKeycodeForwarding {
            args.append("-use-keycode-forwarding")
        }
        if instance.profile.noSnapshot {
            args.append("-no-snapshot")
        }
        if instance.profile.noBootAnim {
            args.append("-no-boot-anim")
        }
        if !instance.config.gpuMode.isEmpty {
            args.append(contentsOf: ["-gpu", instance.config.gpuMode])
        }
        if instance.profile.noAudio {
            args.append("-no-audio")
        }
        if headless {
            args.append("-no-window")
        }

        let extra = ShellRunner.splitExtraArguments(instance.profile.extraArgs)
        args.append(contentsOf: extra)
        return args
    }

    public func start(
        instance: EmulatorInstance,
        headless: Bool,
        settings: GlobalSettings,
        activePorts: Set<Int>
    ) async throws -> Int {
        let emuPath = settings.emulatorPath
        guard FileManager.default.isExecutableFile(atPath: emuPath) else {
            throw EmulatorControllerError.emulatorBinaryMissing(emuPath)
        }

        let snapshot = await processMonitor.poll(adbPath: settings.adbPath)
        if snapshot.runningByAvd[instance.config.avdId] != nil {
            throw EmulatorControllerError.alreadyRunning(instance.config.avdId)
        }

        let runningPorts = Set(snapshot.runningByAvd.values.map(\.port)).union(activePorts)
        let targetPort: Int
        if !runningPorts.contains(instance.profile.preferredPort) {
            targetPort = instance.profile.preferredPort
        } else {
            targetPort = AVDStore.nextAvailablePort(usedPorts: runningPorts)
        }

        // Apply macOS Android Emulator keyboard/clipboard/pinch defaults & ensure AVD.conf keycode forwarding
        await applyEmulatorHostDefaults(avdDirPath: instance.avdDirPath, instance: instance)

        // Clean stale locks since we verified this AVD has no running QEMU process
        avdStore.cleanStaleLocks(avdDirPath: instance.avdDirPath)

        let args = buildLaunchArguments(instance: instance, port: targetPort, headless: headless)
        let env: [String: String] = [
            "ANDROID_HOME": settings.sdkRoot,
            "ANDROID_SDK_ROOT": settings.sdkRoot,
            "PATH": "\(settings.sdkRoot)/platform-tools:\(settings.sdkRoot)/emulator:/usr/bin:/bin:/usr/sbin:/sbin"
        ]

        let logPath = Self.logFileURL(for: instance.config.avdId).path
        try ShellRunner.launchDetached(
            executable: emuPath,
            arguments: args,
            environment: env,
            logFilePath: logPath
        )

        // Kick off background post-boot launcher if autoLaunchPackage is configured
        let pkg = instance.profile.autoLaunchPackage.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pkg.isEmpty {
            let adbPath = settings.adbPath
            let serial = "emulator-\(targetPort)"
            Task.detached(priority: .utility) {
                await Self.waitForBootAndLaunchPackage(adbPath: adbPath, serial: serial, packageName: pkg)
            }
        }

        return targetPort
    }

    public func stop(
        avdId: String,
        port: Int?,
        pid: Int32?,
        adbPath: String,
        force: Bool = false
    ) async {
        if !force, let port {
            let serial = "emulator-\(port)"
            _ = await ShellRunner.run(
                executable: adbPath,
                arguments: ["-s", serial, "emu", "kill"],
                timeoutSeconds: 8
            )
            // Wait up to 12 seconds for graceful shutdown
            for _ in 0..<24 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                let snap = await processMonitor.poll(adbPath: adbPath)
                if snap.runningByAvd[avdId] == nil {
                    return
                }
            }
        }

        // Fallback terminate / kill
        let currentPid: Int32?
        if let pid {
            currentPid = pid
        } else {
            let snap = await processMonitor.poll(adbPath: adbPath)
            currentPid = snap.runningByAvd[avdId]?.pid
        }
        if let targetPid = currentPid {
            kill(targetPid, SIGTERM)
            for _ in 0..<10 {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if kill(targetPid, 0) != 0 { return }
            }
            kill(targetPid, SIGKILL)
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
    }

    public func switchDisplayMode(
        instance: EmulatorInstance,
        toHeadless: Bool,
        settings: GlobalSettings
    ) async throws -> Int {
        await stop(
            avdId: instance.config.avdId,
            port: instance.state.activePort,
            pid: instance.state.pid,
            adbPath: settings.adbPath,
            force: false
        )
        // Brief pause to let QEMU release AVD lock files cleanly
        try? await Task.sleep(nanoseconds: 700_000_000)
        return try await start(
            instance: instance,
            headless: toHeadless,
            settings: settings,
            activePorts: []
        )
    }

    @MainActor
    public func focusWindow(pid: Int32) {
        if let app = NSRunningApplication(processIdentifier: pid) {
            app.activate(options: [.activateAllWindows])
        }
        // AppleScript fallback for Qt/QEMU windows that don't always surface via NSRunningApplication alone
        Task.detached(priority: .userInitiated) {
            _ = await ShellRunner.run(
                executable: "/usr/bin/osascript",
                arguments: [
                    "-e",
                    "tell application \"System Events\" to set frontmost of (first process whose unix id is \(pid)) to true"
                ],
                timeoutSeconds: 3
            )
        }
    }

    private func applyEmulatorHostDefaults(avdDirPath: String, instance: EmulatorInstance) async {
        if instance.profile.useKeycodeForwarding {
            _ = await ShellRunner.run(
                executable: "/usr/bin/defaults",
                arguments: ["write", "com.android.Emulator", "set.forwardShortcutsToDevice", "-int", "1"],
                timeoutSeconds: 3
            )
            _ = await ShellRunner.run(
                executable: "/usr/bin/defaults",
                arguments: ["write", "com.android.Emulator", "set.disablePinchToZoom", "-bool", "true"],
                timeoutSeconds: 3
            )
            _ = await ShellRunner.run(
                executable: "/usr/bin/defaults",
                arguments: ["write", "com.android.Emulator", "set.clipboardSharing", "-bool", "true"],
                timeoutSeconds: 3
            )
        }

        let avdConfURL = URL(fileURLWithPath: avdDirPath).appendingPathComponent("AVD.conf")
        try? AVDStore.updateAVDConf(
            at: avdConfURL,
            enforceKeycodeForwarding: instance.config.enforceKeycodeForwarding,
            pauseWhenMinimized: instance.config.pauseWhenMinimized
        )

        // Ensure LR71Sync LaunchAgent is active if present
        let syncPlist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/local.lr71.sync.plist")
        if FileManager.default.fileExists(atPath: syncPlist.path) {
            let uid = getuid()
            let check = await ShellRunner.run(
                executable: "/bin/launchctl",
                arguments: ["print", "gui/\(uid)/local.lr71.sync"],
                timeoutSeconds: 3
            )
            if !check.succeeded {
                _ = await ShellRunner.run(
                    executable: "/bin/launchctl",
                    arguments: ["bootstrap", "gui/\(uid)", syncPlist.path],
                    timeoutSeconds: 3
                )
            }
        }
    }

    private static func waitForBootAndLaunchPackage(adbPath: String, serial: String, packageName: String) async {
        for _ in 0..<90 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let state = await ShellRunner.run(
                executable: adbPath,
                arguments: ["-s", serial, "get-state"],
                timeoutSeconds: 3
            )
            guard state.succeeded, state.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "device" else {
                continue
            }
            let boot = await ShellRunner.run(
                executable: adbPath,
                arguments: ["-s", serial, "shell", "getprop", "sys.boot_completed"],
                timeoutSeconds: 3
            )
            if boot.succeeded, boot.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
                _ = await ShellRunner.run(
                    executable: adbPath,
                    arguments: ["-s", serial, "shell", "monkey", "-p", packageName, "-c", "android.intent.category.LAUNCHER", "1"],
                    timeoutSeconds: 8
                )
                return
            }
        }
    }
}
