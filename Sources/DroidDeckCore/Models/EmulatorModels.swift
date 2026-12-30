import Foundation

public struct SystemImageInfo: Identifiable, Hashable, Sendable {
    public var id: String { relativePath }
    public let apiLevel: Int
    public let tag: String
    public let abi: String
    public let relativePath: String // e.g. "system-images/android-25/default/arm64-v8a/"
    public let displayName: String

    public init(apiLevel: Int, tag: String, abi: String, relativePath: String, displayName: String) {
        self.apiLevel = apiLevel
        self.tag = tag
        self.abi = abi
        self.relativePath = relativePath
        self.displayName = displayName
    }
}

public struct AVDConfig: Equatable, Sendable {
    public var avdId: String
    public var displayName: String
    public var abiType: String
    public var cpuArch: String
    public var cpuCores: Int
    public var ramMB: Int
    public var lcdWidth: Int
    public var lcdHeight: Int
    public var lcdDensity: Int
    public var gpuMode: String
    public var dataPartitionBytes: Int64
    public var systemImageRelPath: String
    public var target: String
    public var enforceKeycodeForwarding: Bool
    public var pauseWhenMinimized: Bool

    public init(
        avdId: String,
        displayName: String,
        abiType: String = "arm64-v8a",
        cpuArch: String = "arm64",
        cpuCores: Int = 2,
        ramMB: Int = 2048,
        lcdWidth: Int = 720,
        lcdHeight: Int = 1280,
        lcdDensity: Int = 320,
        gpuMode: String = "host",
        dataPartitionBytes: Int64 = 6_442_450_944,
        systemImageRelPath: String = "system-images/android-25/default/arm64-v8a/",
        target: String = "android-25",
        enforceKeycodeForwarding: Bool = true,
        pauseWhenMinimized: Bool = false
    ) {
        self.avdId = avdId
        self.displayName = displayName
        self.abiType = abiType
        self.cpuArch = cpuArch
        self.cpuCores = cpuCores
        self.ramMB = ramMB
        self.lcdWidth = lcdWidth
        self.lcdHeight = lcdHeight
        self.lcdDensity = lcdDensity
        self.gpuMode = gpuMode
        self.dataPartitionBytes = dataPartitionBytes
        self.systemImageRelPath = systemImageRelPath
        self.target = target
        self.enforceKeycodeForwarding = enforceKeycodeForwarding
        self.pauseWhenMinimized = pauseWhenMinimized
    }

    public var resolutionText: String {
        "\(lcdWidth)×\(lcdHeight)"
    }

    public var specsSummary: String {
        let ramText = ramMB >= 1024 && ramMB % 1024 == 0
            ? "\(ramMB / 1024)GB"
            : "\(ramMB)MB"
        return "\(cpuCores)核 / \(ramText) · \(resolutionText)"
    }
}

public struct InstanceProfile: Codable, Equatable, Sendable {
    public var avdId: String
    public var preferredPort: Int
    /// Built-in one-click Magisk Root toggle (managed per system image).
    public var rootEnabled: Bool
    public var useCustomRamdisk: Bool
    public var customRamdiskPath: String
    public var autoLaunchPackage: String
    /// Legacy per-instance display switch. Retained for profiles.json decoding.
    public var useNativeWindow: Bool?
    public var defaultHeadless: Bool
    public var noAudio: Bool
    public var noBootAnim: Bool
    public var noSnapshot: Bool
    public var useKeycodeForwarding: Bool
    public var extraArgs: String
    public var note: String
    public var sortOrder: Int
    /// Optional per-instance HTTP proxy passed to the Android emulator.
    public var proxyEnabled: Bool
    public var proxyHost: String
    public var proxyPort: Int
    public var proxyUsername: String
    public var proxyPassword: String

    public var hasRootAccess: Bool {
        rootEnabled || useCustomRamdisk
    }

    private enum CodingKeys: String, CodingKey {
        case avdId, preferredPort, rootEnabled, useCustomRamdisk, customRamdiskPath, autoLaunchPackage,
             useNativeWindow, defaultHeadless, noAudio, noBootAnim, noSnapshot,
             useKeycodeForwarding, extraArgs, note, sortOrder, proxyEnabled, proxyHost,
             proxyPort, proxyUsername
    }

    public init(
        avdId: String,
        preferredPort: Int,
        rootEnabled: Bool = false,
        useCustomRamdisk: Bool = false,
        customRamdiskPath: String = "",
        autoLaunchPackage: String = "",
        useNativeWindow: Bool? = nil,
        defaultHeadless: Bool = false,
        noAudio: Bool = true,
        noBootAnim: Bool = true,
        noSnapshot: Bool = true,
        useKeycodeForwarding: Bool = true,
        extraArgs: String = "",
        note: String = "",
        sortOrder: Int = 0,
        proxyEnabled: Bool = false,
        proxyHost: String = "",
        proxyPort: Int = 8080,
        proxyUsername: String = "",
        proxyPassword: String = ""
    ) {
        self.avdId = avdId
        self.preferredPort = preferredPort
        self.rootEnabled = rootEnabled
        self.useCustomRamdisk = useCustomRamdisk
        self.customRamdiskPath = customRamdiskPath
        self.autoLaunchPackage = autoLaunchPackage
        self.useNativeWindow = useNativeWindow
        self.defaultHeadless = defaultHeadless
        self.noAudio = noAudio
        self.noBootAnim = noBootAnim
        self.noSnapshot = noSnapshot
        self.useKeycodeForwarding = useKeycodeForwarding
        self.extraArgs = extraArgs
        self.note = note
        self.sortOrder = sortOrder
        self.proxyEnabled = proxyEnabled
        self.proxyHost = proxyHost
        self.proxyPort = proxyPort
        self.proxyUsername = proxyUsername
        self.proxyPassword = proxyPassword
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        avdId = try c.decode(String.self, forKey: .avdId)
        preferredPort = try c.decode(Int.self, forKey: .preferredPort)
        rootEnabled = try c.decodeIfPresent(Bool.self, forKey: .rootEnabled) ?? false
        useCustomRamdisk = try c.decodeIfPresent(Bool.self, forKey: .useCustomRamdisk) ?? false
        customRamdiskPath = try c.decodeIfPresent(String.self, forKey: .customRamdiskPath) ?? ""
        autoLaunchPackage = try c.decodeIfPresent(String.self, forKey: .autoLaunchPackage) ?? ""
        useNativeWindow = try c.decodeIfPresent(Bool.self, forKey: .useNativeWindow)
        defaultHeadless = try c.decodeIfPresent(Bool.self, forKey: .defaultHeadless) ?? false
        noAudio = try c.decodeIfPresent(Bool.self, forKey: .noAudio) ?? true
        noBootAnim = try c.decodeIfPresent(Bool.self, forKey: .noBootAnim) ?? true
        noSnapshot = try c.decodeIfPresent(Bool.self, forKey: .noSnapshot) ?? true
        useKeycodeForwarding = try c.decodeIfPresent(Bool.self, forKey: .useKeycodeForwarding) ?? true
        extraArgs = try c.decodeIfPresent(String.self, forKey: .extraArgs) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
        proxyEnabled = try c.decodeIfPresent(Bool.self, forKey: .proxyEnabled) ?? false
        proxyHost = try c.decodeIfPresent(String.self, forKey: .proxyHost) ?? ""
        proxyPort = try c.decodeIfPresent(Int.self, forKey: .proxyPort) ?? 8080
        proxyUsername = try c.decodeIfPresent(String.self, forKey: .proxyUsername) ?? ""
        // Proxy credentials are intentionally session-only. Keeping the password
        // out of profiles.json avoids plaintext secrets and leaves room for a
        // future Keychain-backed credential provider.
        proxyPassword = ""
    }
}

public struct RunningProcessInfo: Equatable, Sendable {
    public let pid: Int32
    public let ppid: Int32
    public let avdId: String
    public let port: Int
    public let isHeadless: Bool
    public let rssMB: Int
    public let cpuPercent: Double
    public let commandLine: String
    public let started: UInt64?

    public static func startTime(_ pid: Int32) -> UInt64? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    public var grpcPort: Int? {
        let args = commandLine.split(whereSeparator: \.isWhitespace)
        guard isHeadless, port > 0, args.contains("-grpc-use-token"),
              args.filter({ $0 == "-grpc" }).count == 1, let index = args.firstIndex(of: "-grpc"),
              index + 1 < args.count, let value = UInt16(args[index + 1]), value > 0 else { return nil }
        return Int(value)
    }

    public init(
        pid: Int32,
        ppid: Int32,
        avdId: String,
        port: Int,
        isHeadless: Bool,
        rssMB: Int,
        cpuPercent: Double,
        commandLine: String
    ) {
        self.pid = pid
        self.ppid = ppid
        self.avdId = avdId
        self.port = port
        self.isHeadless = isHeadless
        self.rssMB = rssMB
        self.cpuPercent = cpuPercent
        self.commandLine = commandLine
        self.started = Self.startTime(pid)
    }
}

public enum InstanceRuntimeState: Equatable, Sendable {
    case stopped
    case starting(port: Int, headless: Bool)
    case runningGUI(pid: Int32, port: Int, adbReady: Bool, bootCompleted: Bool, cpuPercent: Double, memoryMB: Int)
    case runningHeadless(pid: Int32, port: Int, adbReady: Bool, bootCompleted: Bool, cpuPercent: Double, memoryMB: Int)
    case stopping(port: Int)

    public var isRunning: Bool {
        switch self {
        case .runningGUI, .runningHeadless:
            return true
        default:
            return false
        }
    }

    public var isBusy: Bool {
        switch self {
        case .starting, .stopping:
            return true
        default:
            return false
        }
    }

    public var isHeadless: Bool {
        switch self {
        case .runningHeadless:
            return true
        case .starting(_, let headless):
            return headless
        default:
            return false
        }
    }

    public var bootCompleted: Bool {
        switch self {
        case .runningGUI(_, _, _, let ready, _, _), .runningHeadless(_, _, _, let ready, _, _):
            return ready
        default:
            return false
        }
    }

    public var activePort: Int? {
        switch self {
        case .stopped:
            return nil
        case .starting(let port, _):
            return port
        case .runningGUI(_, let port, _, _, _, _):
            return port > 0 ? port : nil
        case .runningHeadless(_, let port, _, _, _, _):
            return port > 0 ? port : nil
        case .stopping(let port):
            return port
        }
    }

    public var pid: Int32? {
        switch self {
        case .runningGUI(let pid, _, _, _, _, _), .runningHeadless(let pid, _, _, _, _, _):
            return pid
        default:
            return nil
        }
    }

    public var adbSerial: String? {
        guard let port = activePort else { return nil }
        return "emulator-\(port)"
    }

    public var statusLabel: String {
        switch self {
        case .stopped:
            return "已停止"
        case .starting(_, let headless):
            return headless ? "无窗口启动中..." : "启动中..."
        case .runningGUI(_, _, let adbReady, let bootCompleted, _, _):
            if bootCompleted { return "运行中" }
            if adbReady { return "系统启动中" }
            return "运行中(连接ADB)"
        case .runningHeadless(_, _, let adbReady, let bootCompleted, _, _):
            if bootCompleted { return "无窗口运行中" }
            if adbReady { return "无窗口(启动中)" }
            return "无窗口运行中"
        case .stopping:
            return "正在停止..."
        }
    }
}

public struct EmulatorInstance: Identifiable, Equatable, Sendable {
    public var id: String { config.avdId }
    public var config: AVDConfig
    public var profile: InstanceProfile
    public var state: InstanceRuntimeState
    public var diskUsageBytes: Int64
    public var hasStaleLocks: Bool
    public var avdDirPath: String
    public var process: RunningProcessInfo?

    public var nativeEndpoint: EmulatorEndpoint? {
        guard let process, process.avdId == id, process.pid == state.pid, process.port == state.activePort,
              let grpc = process.grpcPort, let started = process.started else { return nil }
        return EmulatorEndpoint(pid: process.pid, avd: id, directory: avdDirPath, console: process.port,
                                port: grpc, started: started)
    }

    public var readOnly: Bool {
        state.isRunning && (state.activePort == nil || process?.started == nil)
    }

    public init(
        config: AVDConfig,
        profile: InstanceProfile,
        state: InstanceRuntimeState = .stopped,
        diskUsageBytes: Int64 = 0,
        hasStaleLocks: Bool = false,
        avdDirPath: String
    ) {
        self.config = config
        self.profile = profile
        self.state = state
        self.diskUsageBytes = diskUsageBytes
        self.hasStaleLocks = hasStaleLocks
        self.avdDirPath = avdDirPath
    }

    public var effectivePort: Int {
        state.activePort ?? profile.preferredPort
    }

    public var formattedDiskUsage: String {
        ByteCountFormatter.string(fromByteCount: diskUsageBytes, countStyle: .file)
    }
}

public struct GlobalSettings: Codable, Equatable, Sendable {
    public var sdkRoot: String
    public var defaultRamdiskPath: String
    public var defaultAutoLaunchPackage: String
    public var batchLaunchIntervalSeconds: Int
    public var gridColumns: Int
    public var gridWindowWidth: Int
    public var gridGap: Int
    public var nativePlayerEnabled: Bool
    /// Limit rendering work for windows that are visible but not focused.
    public var throttleBackgroundWindows: Bool
    public var backgroundMaxFPS: Int

    private enum CodingKeys: String, CodingKey {
        case sdkRoot, defaultRamdiskPath, defaultAutoLaunchPackage, batchLaunchIntervalSeconds
        case gridColumns, gridWindowWidth, gridGap, nativePlayerEnabled
        case throttleBackgroundWindows, backgroundMaxFPS
    }

    public init(sdkRoot: String, defaultRamdiskPath: String, defaultAutoLaunchPackage: String,
                batchLaunchIntervalSeconds: Int, gridColumns: Int, gridWindowWidth: Int,
                gridGap: Int, nativePlayerEnabled: Bool = true,
                throttleBackgroundWindows: Bool = true, backgroundMaxFPS: Int = 12) {
        self.sdkRoot = sdkRoot
        self.defaultRamdiskPath = defaultRamdiskPath
        self.defaultAutoLaunchPackage = defaultAutoLaunchPackage
        self.batchLaunchIntervalSeconds = batchLaunchIntervalSeconds
        self.gridColumns = gridColumns
        self.gridWindowWidth = gridWindowWidth
        self.gridGap = gridGap
        self.nativePlayerEnabled = nativePlayerEnabled
        self.throttleBackgroundWindows = throttleBackgroundWindows
        self.backgroundMaxFPS = min(60, max(1, backgroundMaxFPS))
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sdkRoot = try values.decode(String.self, forKey: .sdkRoot)
        defaultRamdiskPath = try values.decode(String.self, forKey: .defaultRamdiskPath)
        defaultAutoLaunchPackage = try values.decode(String.self, forKey: .defaultAutoLaunchPackage)
        batchLaunchIntervalSeconds = try values.decode(Int.self, forKey: .batchLaunchIntervalSeconds)
        gridColumns = try values.decode(Int.self, forKey: .gridColumns)
        gridWindowWidth = try values.decode(Int.self, forKey: .gridWindowWidth)
        gridGap = try values.decode(Int.self, forKey: .gridGap)
        nativePlayerEnabled = try values.decodeIfPresent(Bool.self, forKey: .nativePlayerEnabled) ?? true
        throttleBackgroundWindows = try values.decodeIfPresent(Bool.self, forKey: .throttleBackgroundWindows) ?? true
        backgroundMaxFPS = min(60, max(1, try values.decodeIfPresent(Int.self, forKey: .backgroundMaxFPS) ?? 12))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(sdkRoot, forKey: .sdkRoot)
        try values.encode(defaultRamdiskPath, forKey: .defaultRamdiskPath)
        try values.encode(defaultAutoLaunchPackage, forKey: .defaultAutoLaunchPackage)
        try values.encode(batchLaunchIntervalSeconds, forKey: .batchLaunchIntervalSeconds)
        try values.encode(gridColumns, forKey: .gridColumns)
        try values.encode(gridWindowWidth, forKey: .gridWindowWidth)
        try values.encode(gridGap, forKey: .gridGap)
        try values.encode(nativePlayerEnabled, forKey: .nativePlayerEnabled)
        try values.encode(throttleBackgroundWindows, forKey: .throttleBackgroundWindows)
        try values.encode(backgroundMaxFPS, forKey: .backgroundMaxFPS)
    }

    public static func makeDefault() -> GlobalSettings {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let sdk = "\(home)/Library/Android/sdk"
        return GlobalSettings(
            sdkRoot: sdk,
            defaultRamdiskPath: "",
            defaultAutoLaunchPackage: "",
            batchLaunchIntervalSeconds: 5,
            gridColumns: 3,
            gridWindowWidth: 360,
            gridGap: 16,
            nativePlayerEnabled: true
        )
    }

    public var adbPath: String {
        "\(sdkRoot)/platform-tools/adb"
    }

    public var emulatorPath: String {
        "\(sdkRoot)/emulator/emulator"
    }

    public var avdHomePath: String {
        "\(FileManager.default.homeDirectoryForCurrentUser.path)/.android/avd"
    }
}

public struct PersistedStore: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    // Unversioned profiles.json files predate the first schema.
    public internal(set) var schemaVersion: Int? = currentSchemaVersion
    public var settings: GlobalSettings
    public var profiles: [String: InstanceProfile]

    public init(settings: GlobalSettings = .makeDefault(), profiles: [String: InstanceProfile] = [:]) {
        self.settings = settings
        self.profiles = profiles
    }
}

public struct HostStats: Equatable, Sendable {
    public let totalMemoryGB: Int
    public let runningCount: Int
    public let guiCount: Int
    public let headlessCount: Int
    public let totalEmulatorMemoryMB: Int

    public init(totalMemoryGB: Int = 0, runningCount: Int = 0, guiCount: Int = 0, headlessCount: Int = 0, totalEmulatorMemoryMB: Int = 0) {
        self.totalMemoryGB = totalMemoryGB
        self.runningCount = runningCount
        self.guiCount = guiCount
        self.headlessCount = headlessCount
        self.totalEmulatorMemoryMB = totalEmulatorMemoryMB
    }
}

public struct ResolutionPreset: Identifiable, Hashable, Sendable {
    public var id: String { "\(width)x\(height)@\(dpi)" }
    public let label: String
    public let width: Int
    public let height: Int
    public let dpi: Int

    public static let presets: [ResolutionPreset] = [
        ResolutionPreset(label: "720×1280 (竖屏 320dpi · 推荐)", width: 720, height: 1280, dpi: 320),
        ResolutionPreset(label: "540×960 (轻量竖屏 240dpi)", width: 540, height: 960, dpi: 240),
        ResolutionPreset(label: "1080×1920 (高清竖屏 420dpi)", width: 1080, height: 1920, dpi: 420),
        ResolutionPreset(label: "1280×720 (横屏 240dpi)", width: 1280, height: 720, dpi: 240),
        ResolutionPreset(label: "1600×900 (宽横屏 280dpi)", width: 1600, height: 900, dpi: 280)
    ]
}

public struct HardwarePreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let cpuCores: Int
    public let ramMB: Int
    public let width: Int
    public let height: Int
    public let dpi: Int

    public static let presets: [HardwarePreset] = [
        HardwarePreset(id: "lite1g", title: "1GB 轻量多开", subtitle: "2核 · 1024MB · 720×1280", cpuCores: 2, ramMB: 1024, width: 720, height: 1280, dpi: 320),
        HardwarePreset(id: "std2g", title: "2GB 标准推荐", subtitle: "2核 · 2048MB · 720×1280", cpuCores: 2, ramMB: 2048, width: 720, height: 1280, dpi: 320),
        HardwarePreset(id: "perf4g", title: "4GB 流畅性能", subtitle: "4核 · 4096MB · 1080×1920", cpuCores: 4, ramMB: 4096, width: 1080, height: 1920, dpi: 420)
    ]
}

public struct APKInstallResult: Identifiable, Sendable {
    public let id = UUID()
    public let avdId: String
    public let displayName: String
    public let success: Bool
    public let message: String

    public let details: String?

    public init(avdId: String, displayName: String, success: Bool, message: String, details: String? = nil) {
        self.avdId = avdId
        self.displayName = displayName
        self.success = success
        self.message = message
        self.details = details
    }
}
