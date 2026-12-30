import AppKit
import Foundation

public enum EmulatorControllerError: LocalizedError {
    case emulatorBinaryMissing(String)
    case portAlreadyInUse(Int)
    case alreadyRunning(String)
    case stopTimeout(String)
    case conflictingArgument(String)
    case noPorts
    case sdkEnvironment(String)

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
        case .noPorts: return "没有可用的模拟器端口组，请先关闭其他实例"
        case .conflictingArgument(let arg):
            return "原生窗口模式不允许额外参数 \(arg)，请在配置中移除它"
        case .sdkEnvironment(let detail):
            return "Android SDK 环境不可用：\(detail)"
        }
    }
}

public final class EmulatorController: Sendable {
    private let avdStore: AVDStore
    private let processMonitor: ProcessMonitor
    private let logs: URL
    public let magiskRoot: MagiskRootService

    public init(
        avdStore: AVDStore,
        processMonitor: ProcessMonitor,
        logs: URL = EmulatorController.logDirectoryURL(),
        magiskRoot: MagiskRootService = MagiskRootService()
    ) {
        self.logs = logs
        self.avdStore = avdStore
        self.processMonitor = processMonitor
        self.magiskRoot = magiskRoot
    }

    public static func logDirectoryURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DroidDeck", isDirectory: true)
    }

    public static func logFileURL(for avdId: String) -> URL {
        logDirectoryURL().appendingPathComponent("\(avdId).log")
    }

    static func usesNativeWindow(_ instance: EmulatorInstance, enabled: Bool) -> Bool {
        // Existing profiles predate the per-instance switch. An absent value
        // adopts the new native player, while an explicit false keeps Qt.
        enabled && instance.profile.useNativeWindow != false
    }

    public func buildLaunchArguments(
        instance: EmulatorInstance,
        port: Int,
        headless: Bool,
        nativePlayerEnabled: Bool = true,
        managedRootRamdiskPath: String? = nil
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
        } else if instance.profile.rootEnabled,
                  let managedPath = managedRootRamdiskPath,
                  !managedPath.isEmpty,
                  FileManager.default.fileExists(atPath: managedPath) {
            args.append(contentsOf: ["-ramdisk", managedPath])
        }

        if instance.profile.useKeycodeForwarding {
            args.append("-use-keycode-forwarding")
        }

        if instance.profile.noSnapshot {
            args.append("-no-snapshot")
        } else if instance.profile.rootEnabled, managedRootRamdiskPath != nil {
            args.append("-no-snapshot-load")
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
        if instance.profile.proxyEnabled {
            let host = instance.profile.proxyHost.trimmingCharacters(in: .whitespacesAndNewlines)
            let port = instance.profile.proxyPort
            if !host.isEmpty, (1...65535).contains(port) {
                args.append(contentsOf: ["-http-proxy", "\(host):\(port)"])
            }
        }
        let nativePlayer = Self.usesNativeWindow(instance, enabled: nativePlayerEnabled)
        if headless || nativePlayer {
            args.append("-no-window")
        }

        let extra = ShellRunner.splitExtraArguments(instance.profile.extraArgs)
        if nativePlayer {
            args.append(contentsOf: ["-grpc", "\(port + 3000)", "-grpc-use-token"])
        }
        args.append(contentsOf: extra)
        return args
    }

    // Run the same checks before stopping a working guest and again before spawning.
    static func preflight(
        _ instance: EmulatorInstance, headless: Bool, settings: GlobalSettings, runtime: ResolvedEngineRuntime,
        availableBytes: (String) -> Int64? = { path in
            let attributes = try? FileManager.default.attributesOfFileSystem(forPath: path)
            return (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
        }
    ) throws -> SDKEnvironmentReport {
        let report = SDKEnvironmentChecker.inspect(settings: settings, instance: instance, runtime: runtime)
        guard report.isReady else {
            throw EmulatorControllerError.sdkEnvironment(report.issues.joined(separator: "\n"))
        }
        if runtime.isBundled && instance.config.abiType != "arm64-v8a" {
            throw EmulatorControllerError.sdkEnvironment("内置引擎仅支持 ARM64。请使用 arm64-v8a 镜像创建实例。")
        }
        if usesNativeWindow(instance, enabled: settings.nativePlayerEnabled) {
            try validateNativeArguments(instance.profile.extraArgs)
        } else if runtime.isBundled && !headless {
            throw EmulatorControllerError.sdkEnvironment("内置引擎没有 Qt 窗口，请在全局和实例设置中启用原生播放窗口，或选择后台启动。")
        }
        guard (5554...5680).contains(instance.profile.preferredPort), instance.profile.preferredPort.isMultiple(of: 2) else {
            throw EmulatorControllerError.sdkEnvironment("请在实例设置中选择 5554 至 5680 之间的偶数端口。")
        }
        if instance.profile.proxyEnabled {
            let host = instance.profile.proxyHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty, host.range(of: #"^[A-Za-z0-9._:-]+$"#, options: .regularExpression) != nil,
                  (1...65535).contains(instance.profile.proxyPort) else {
                throw EmulatorControllerError.sdkEnvironment("HTTP 代理地址或端口无效，请检查实例代理设置。")
            }
        }
        if let bytes = availableBytes(instance.avdDirPath), bytes < 5_000_000_000 {
            let mb = max(0, bytes / 1_000_000)
            throw EmulatorControllerError.sdkEnvironment("实例所在磁盘仅剩 \(mb) MB，请释放空间至至少 5 GB 后重试（\(instance.avdDirPath)）。")
        }
        return report
    }

    public func start(
        instance: EmulatorInstance,
        headless: Bool,
        settings: GlobalSettings,
        activePorts: Set<Int>,
        skipManagedRoot: Bool = false
    ) async throws -> (port: Int, pid: Int32) {
        let runtime = EngineRuntimeResolver.resolve(settings: settings)
        let environment = try Self.preflight(instance, headless: headless, settings: settings, runtime: runtime)
        let emuPath = environment.emulatorPath
        let adbPath = environment.adbPath
        let imageSDKRoot = environment.sdkRoot
        EngineRuntimeResolver.ensureValidSDKRootLayout(sdkRoot: imageSDKRoot, runtime: runtime)

        let managedRootRamdiskPath: String?
        if !skipManagedRoot, !instance.profile.useCustomRamdisk, instance.profile.rootEnabled,
           let stock = MagiskRootService.resolveStockRamdiskPath(
               for: instance.config.systemImageRelPath,
               settings: settings,
               runtime: runtime
           ) {
            managedRootRamdiskPath = magiskRoot.cachedPatchedRamdiskPath(
                for: instance.config.systemImageRelPath,
                stockRamdiskPath: stock
            )
        } else {
            managedRootRamdiskPath = nil
        }

        let nativePlayer = Self.usesNativeWindow(instance, enabled: settings.nativePlayerEnabled)
        let snapshot = await processMonitor.poll(adbPath: adbPath)
        guard snapshot.valid else { throw TransportError.unavailable }
        guard snapshot.runningByAvd[instance.id] == nil else {
            throw EmulatorControllerError.alreadyRunning(instance.id)
        }
        let busy = Set(snapshot.runningByAvd.values.map(\.port)).union(activePorts)
        let lease = try await LaunchPorts.shared.reserve(avd: instance.id, preferred: instance.profile.preferredPort,
                                                         native: nativePlayer, busy: busy)
        let targetPort = lease.console
        if !nativePlayer {
            await applyEmulatorHostDefaults(avdDirPath: instance.avdDirPath, instance: instance)
        }
        // QEMU arbitrates ownership. A missing ps row is not proof that a disk lock is stale.
        let args = buildLaunchArguments(instance: instance, port: targetPort, headless: headless,
                                        nativePlayerEnabled: settings.nativePlayerEnabled,
                                        managedRootRamdiskPath: managedRootRamdiskPath)
        let adbDir = URL(fileURLWithPath: adbPath).deletingLastPathComponent().path
        let emuDir = URL(fileURLWithPath: emuPath).deletingLastPathComponent().path
        let env: [String: String] = [
            "ANDROID_HOME": imageSDKRoot,
            "ANDROID_AVD_HOME": avdStore.avdHomeURL.path,
            "ANDROID_SDK_ROOT": imageSDKRoot,
            "PATH": "\(adbDir):\(emuDir):/usr/bin:/bin:/usr/sbin:/sbin"
        ]

        let logPath = logs.appendingPathComponent(instance.id + ".log").path
        let child: Int32
        do {
            try Task.checkCancellation()
            child = try ShellRunner.launchDetached(executable: emuPath, arguments: args,
                                                   environment: env, logFilePath: logPath)
        } catch {
            await LaunchPorts.shared.finish(avd: instance.id, lease: lease, launched: false)
            throw error
        }
        await LaunchPorts.shared.finish(avd: instance.id, lease: lease, launched: true)

        let process = RunningProcessInfo(pid: child, ppid: 0, avdId: instance.id, port: targetPort,
                                         isHeadless: headless || nativePlayer, rssMB: 0, cpuPercent: 0,
                                         commandLine: args.joined(separator: " "))

        // Kick off background post-boot Magisk Manager & /data/adb/magisk provisioning
        if managedRootRamdiskPath != nil {
            let rootService = magiskRoot
            let abi = instance.config.abiType
            Task.detached(priority: .utility) {
                await Self.waitForBootAndProvisionMagisk(
                    adbPath: adbPath,
                    process: process,
                    abi: abi,
                    rootService: rootService
                )
            }
        }

        // Kick off background post-boot launcher if autoLaunchPackage is configured
        let pkg = instance.profile.autoLaunchPackage.trimmingCharacters(in: .whitespacesAndNewlines)
        if pkg.range(of: #"^[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)*$"#, options: .regularExpression) != nil {
            Task.detached(priority: .utility) {
                await Self.waitForBootAndLaunchPackage(adbPath: adbPath, process: process, packageName: pkg)
            }
        }

        return (targetPort, child)
    }

    static func validateNativeArguments(_ raw: String) throws {
        let managed: Set<String> = ["avd", "port", "ports", "no-window", "window", "qt-hide-window",
                                    "no-qt-hide-window", "idle-grpc-timeout", "qemu", "report-console",
                                    "read-only", "is-restart", "hide-window"]
        for arg in ShellRunner.splitExtraArguments(raw) where arg.hasPrefix("-") || arg.hasPrefix("@") {
            let flag = arg.drop(while: { $0 == "-" }).prefix(while: { $0 != "=" })
                .replacingOccurrences(of: "_", with: "-").lowercased()
            if managed.contains(flag) || flag.hasPrefix("grpc") || flag.hasPrefix("@") {
                throw EmulatorControllerError.conflictingArgument("-" + flag)
            }
        }
    }

    public func stop(instance: EmulatorInstance, adbPath: String, force: Bool = false) async throws {
        guard let proc = instance.process, instance.state.pid == proc.pid, instance.state.activePort == proc.port,
              proc.avdId == instance.id, ProcessMonitor.current(proc) else { throw TransportError.identity }
        if !force, await ProcessMonitor.matchesGuest(proc, adbPath: adbPath) {
            _ = await ShellRunner.run(executable: adbPath,
                arguments: ["-s", "emulator-\(proc.port)", "emu", "kill"], timeoutSeconds: 8)
            for _ in 0..<24 {
                if !ProcessMonitor.current(proc) { return }
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        for signal in [SIGTERM, SIGKILL] {
            guard ProcessMonitor.current(proc) else { return }
            kill(proc.pid, signal)
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(300))
                if !ProcessMonitor.current(proc) { return }
            }
        }
        throw EmulatorControllerError.stopTimeout(instance.id)
    }

    public func switchDisplayMode(
        instance: EmulatorInstance,
        toHeadless: Bool,
        settings: GlobalSettings
    ) async throws -> (port: Int, pid: Int32) {
        let runtime = EngineRuntimeResolver.resolve(settings: settings)
        let report = try Self.preflight(instance, headless: toHeadless, settings: settings, runtime: runtime)
        try await stop(instance: instance, adbPath: report.adbPath)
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

    }

    public static func waitForBootCompleted(
        adbPath: String,
        process: RunningProcessInfo,
        maxAttempts: Int = 90
    ) async -> Bool {
        let serial = "emulator-\(process.port)"
        for _ in 0..<maxAttempts {
            if Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard ProcessMonitor.current(process) else { return false }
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
                return await ProcessMonitor.matchesGuest(process, adbPath: adbPath)
            }
        }
        return false
    }

    private static func waitForBootAndProvisionMagisk(
        adbPath: String,
        process: RunningProcessInfo,
        abi: String,
        rootService: MagiskRootService
    ) async {
        guard await waitForBootCompleted(adbPath: adbPath, process: process) else { return }
        guard let apkURL = rootService.cachedMagiskAPKURL() else { return }
        let release = rootService.cachedMagiskRelease() ?? MagiskRootService.fallbackRelease
        let serial = "emulator-\(process.port)"
        try? await rootService.provisionMagiskEnvironment(
            adbPath: adbPath,
            serial: serial,
            abi: abi,
            apkURL: apkURL,
            release: release
        )
    }

    private static func waitForBootAndLaunchPackage(adbPath: String, process: RunningProcessInfo, packageName: String) async {
        guard await waitForBootCompleted(adbPath: adbPath, process: process) else { return }
        let serial = "emulator-\(process.port)"
        _ = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "monkey", "-p", packageName, "-c", "android.intent.category.LAUNCHER", "1"],
            timeoutSeconds: 8
        )
    }
}
