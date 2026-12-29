import DroidDeckCore
import AppKit
import Foundation
import SwiftUI

public struct ToastMessage: Identifiable, Equatable {
    public enum Style {
        case info, success, warning, error
    }
    public let id = UUID()
    public let text: String
    public let style: Style
}

public enum ActiveSheet: Identifiable {
    case createOrClone(defaultCloneSourceId: String?)
    case edit(EmulatorInstance)
    case logs(EmulatorInstance)
    case globalSettings
    case apkResults(fileName: String, results: [APKInstallResult])

    public var id: String {
        switch self {
        case .createOrClone(let src): return "create-\(src ?? "new")"
        case .edit(let inst): return "edit-\(inst.id)"
        case .logs(let inst): return "logs-\(inst.id)"
        case .globalSettings: return "settings"
        case .apkResults(let name, _): return "apk-\(name)"
        }
    }
}

@MainActor
public final class ManagerViewModel: ObservableObject {
    @Published public var instances: [EmulatorInstance] = []
    @Published public var selectedIds: Set<String> = []
    @Published public var searchText: String = ""
    @Published public var settings: GlobalSettings = .makeDefault()
    @Published public var systemImages: [SystemImageInfo] = []
    @Published public var hostStats: HostStats = HostStats()

    @Published public var activeSheet: ActiveSheet?
    @Published public var toast: ToastMessage?
    @Published public var batchStatusText: String?
    @Published public var isWorking: Bool = false
    @Published public var deleteCandidate: EmulatorInstance?

    private var store: PersistedStore
    private let avdStore = AVDStore()
    private let monitor = ProcessMonitor()
    private lazy var controller = EmulatorController(avdStore: avdStore, processMonitor: monitor)
    private let arranger = WindowArranger()
    public let toolbox = ToolboxService()

    private var pendingStates: [String: InstanceRuntimeState] = [:]
    private var pollTask: Task<Void, Never>?
    private var batchTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    public init() {
        let loaded = avdStore.loadPersistedStore()
        self.store = loaded
        self.settings = loaded.settings
        reloadFromDisk()
        startPolling()
    }

    deinit {
        pollTask?.cancel()
        batchTask?.cancel()
    }

    // MARK: - Computed

    public var filteredInstances: [EmulatorInstance] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return instances }
        return instances.filter {
            $0.config.displayName.lowercased().contains(q)
                || $0.config.avdId.lowercased().contains(q)
                || $0.profile.note.lowercased().contains(q)
                || "\($0.effectivePort)".contains(q)
        }
    }

    public var selectedInstances: [EmulatorInstance] {
        instances.filter { selectedIds.contains($0.id) }
    }

    public var allFilteredSelected: Bool {
        let ids = Set(filteredInstances.map(\.id))
        return !ids.isEmpty && ids.isSubset(of: selectedIds)
    }

    public var nextSuggestedPort: Int {
        let used = Set(instances.map(\.profile.preferredPort))
            .union(instances.compactMap { $0.state.activePort })
        return AVDStore.nextAvailablePort(usedPorts: used)
    }

    // MARK: - Reload & Polling

    public func reloadFromDisk() {
        var mutableStore = store
        let loaded = avdStore.loadInstances(store: &mutableStore)
        self.store = mutableStore
        self.settings = mutableStore.settings
        self.systemImages = avdStore.discoverSystemImages(sdkRoot: settings.sdkRoot)

        // Preserve current live runtime states while reloading disk metadata
        let previousStates = Dictionary(uniqueKeysWithValues: instances.map { ($0.id, $0.state) })
        self.instances = loaded.map { item in
            var copy = item
            if let pending = pendingStates[item.id] {
                copy.state = pending
            } else if let prev = previousStates[item.id] {
                copy.state = prev
            }
            return copy
        }

        let validIds = Set(instances.map(\.id))
        selectedIds = selectedIds.intersection(validIds)
    }

    public func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshRuntime()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    public func refreshAll() async {
        reloadFromDisk()
        await refreshRuntime()
    }

    public func refreshRuntime() async {
        let snap = await monitor.poll(adbPath: settings.adbPath)
        self.hostStats = snap.hostStats

        var updated = instances
        for idx in updated.indices {
            let avdId = updated[idx].config.avdId
            if let proc = snap.runningByAvd[avdId] {
                let serial = "emulator-\(proc.port)"
                let adbReady = snap.adbStates[serial] == "device"
                let bootReady = snap.bootCompletedSerials.contains(serial)
                // Clear starting pending state once process appears
                if case .starting = pendingStates[avdId] {
                    pendingStates.removeValue(forKey: avdId)
                }
                if case .stopping = pendingStates[avdId] {
                    updated[idx].state = .stopping(port: proc.port)
                } else if proc.isHeadless {
                    updated[idx].state = .runningHeadless(
                        pid: proc.pid,
                        port: proc.port,
                        adbReady: adbReady,
                        bootCompleted: bootReady,
                        cpuPercent: proc.cpuPercent,
                        memoryMB: proc.rssMB
                    )
                } else {
                    updated[idx].state = .runningGUI(
                        pid: proc.pid,
                        port: proc.port,
                        adbReady: adbReady,
                        bootCompleted: bootReady,
                        cpuPercent: proc.cpuPercent,
                        memoryMB: proc.rssMB
                    )
                }
            } else {
                // Process not running
                if case .stopping = pendingStates[avdId] {
                    pendingStates.removeValue(forKey: avdId)
                }
                if let pending = pendingStates[avdId] {
                    updated[idx].state = pending
                } else {
                    updated[idx].state = .stopped
                }
            }
        }
        self.instances = updated
    }

    // MARK: - Selection

    public func toggleSelection(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    public func toggleSelectAllFiltered() {
        let ids = Set(filteredInstances.map(\.id))
        if allFilteredSelected {
            selectedIds.subtract(ids)
        } else {
            selectedIds.formUnion(ids)
        }
    }

    // MARK: - Instance Lifecycle

    public func startInstance(_ instance: EmulatorInstance, headless: Bool) {
        guard !instance.state.isRunning, !instance.state.isBusy else { return }
        let avdId = instance.config.avdId
        pendingStates[avdId] = .starting(port: instance.profile.preferredPort, headless: headless)
        applyPendingImmediately(avdId: avdId)

        let activePorts = Set(instances.compactMap { $0.state.activePort })
        let currentSettings = settings
        Task {
            do {
                let port = try await controller.start(
                    instance: instance,
                    headless: headless,
                    settings: currentSettings,
                    activePorts: activePorts
                )
                pendingStates[avdId] = .starting(port: port, headless: headless)
                showToast(
                    "\(instance.config.displayName) 正在\(headless ? "无窗口" : "")启动（端口 \(port)）",
                    style: .info
                )
                // Auto-clear starting indicator if process fails to appear after 15s
                Task {
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    if case .starting = self.pendingStates[avdId] {
                        self.pendingStates.removeValue(forKey: avdId)
                        await self.refreshRuntime()
                    }
                }
            } catch {
                pendingStates.removeValue(forKey: avdId)
                await refreshRuntime()
                showToast("启动失败：\(error.localizedDescription)", style: .error)
            }
        }
    }

    public func stopInstance(_ instance: EmulatorInstance, force: Bool = false) {
        let avdId = instance.config.avdId
        let port = instance.state.activePort ?? instance.profile.preferredPort
        let pid = instance.state.pid
        pendingStates[avdId] = .stopping(port: port)
        applyPendingImmediately(avdId: avdId)

        let adbPath = settings.adbPath
        Task {
            await controller.stop(avdId: avdId, port: port, pid: pid, adbPath: adbPath, force: force)
            pendingStates.removeValue(forKey: avdId)
            await refreshRuntime()
            showToast("已停止 \(instance.config.displayName)", style: .success)
        }
    }

    public func restartInstance(_ instance: EmulatorInstance) {
        let headless = instance.state.isHeadless
        switchDisplayMode(instance, toHeadless: headless)
    }

    public func switchDisplayMode(_ instance: EmulatorInstance, toHeadless: Bool) {
        let avdId = instance.config.avdId
        let port = instance.state.activePort ?? instance.profile.preferredPort
        pendingStates[avdId] = .stopping(port: port)
        applyPendingImmediately(avdId: avdId)

        let currentSettings = settings
        Task {
            do {
                let newPort = try await controller.switchDisplayMode(
                    instance: instance,
                    toHeadless: toHeadless,
                    settings: currentSettings
                )
                pendingStates[avdId] = .starting(port: newPort, headless: toHeadless)
                applyPendingImmediately(avdId: avdId)
                showToast(
                    "\(instance.config.displayName) 正在切换为\(toHeadless ? "无窗口" : "有窗口")模式（端口 \(newPort)）",
                    style: .info
                )
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                if case .starting = pendingStates[avdId] {
                    pendingStates.removeValue(forKey: avdId)
                }
                await refreshRuntime()
            } catch {
                pendingStates.removeValue(forKey: avdId)
                await refreshRuntime()
                showToast("切换模式失败：\(error.localizedDescription)", style: .error)
            }
        }
    }

    public func focusInstance(_ instance: EmulatorInstance) {
        guard case .runningGUI(let pid, _, _, _, _, _) = instance.state else { return }
        controller.focusWindow(pid: pid)
    }

    // MARK: - Batch Operations

    public func batchStart(headless: Bool) {
        let targets = selectedInstances.filter { !$0.state.isRunning && !$0.state.isBusy }
        guard !targets.isEmpty else {
            showToast("请先勾选处于「已停止」状态的模拟器", style: .warning)
            return
        }

        batchTask?.cancel()
        let interval = max(1, settings.batchLaunchIntervalSeconds)
        batchTask = Task {
            for (idx, inst) in targets.enumerated() {
                if Task.isCancelled { break }
                batchStatusText = "批量启动中 (\(idx + 1)/\(targets.count))：\(inst.config.displayName)"
                startInstance(inst, headless: headless)
                if idx + 1 < targets.count {
                    for sec in stride(from: interval, through: 1, by: -1) {
                        if Task.isCancelled { break }
                        batchStatusText = "已启动 \(idx + 1)/\(targets.count)，\(sec)s 后启动下一台..."
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                }
            }
            batchStatusText = nil
        }
    }

    public func cancelBatch() {
        batchTask?.cancel()
        batchTask = nil
        batchStatusText = nil
        showToast("已取消剩余批量队列", style: .info)
    }

    public func batchStop(onlySelected: Bool = true) {
        let source = onlySelected ? selectedInstances : instances
        let targets = source.filter { $0.state.isRunning }
        guard !targets.isEmpty else {
            showToast("没有可停止的运行中模拟器", style: .warning)
            return
        }
        for inst in targets {
            stopInstance(inst, force: false)
        }
    }

    public func arrangeWindows() {
        Task {
            let outcome = await arranger.arrangeWindows(instances: instances, settings: settings)
            switch outcome {
            case .arrangedLive(let count):
                showToast("已将 \(count) 个模拟器窗口按宫格排列", style: .success)
            case .needsAccessibilityPermission(let updated):
                showToast("请先在系统设置中授予「DroidDeck」辅助功能权限（已预设 \(updated) 台启动坐标）", style: .warning)
            case .noVisibleWindows(let updated):
                showToast("当前无带窗口运行中的模拟器，已为 \(updated) 台写入宫格默认坐标", style: .info)
            }
        }
    }

    // MARK: - Create / Clone / Edit / Delete

    public func createNewAVD(config: AVDConfig, profile: InstanceProfile) throws {
        var mutableStore = store
        try avdStore.createNewAVD(
            config: config,
            profile: profile,
            sdkRoot: settings.sdkRoot,
            store: &mutableStore
        )
        store = mutableStore
        reloadFromDisk()
        showToast("已创建模拟器：\(config.displayName)（端口 \(profile.preferredPort)）", style: .success)
    }

    public func cloneAVD(
        source: EmulatorInstance,
        newAvdId: String,
        newDisplayName: String,
        newPort: Int
    ) async throws {
        isWorking = true
        defer { isWorking = false }
        var mutableStore = store
        try await avdStore.cloneAVD(
            sourceAvdId: source.config.avdId,
            newAvdId: newAvdId,
            newDisplayName: newDisplayName,
            newPort: newPort,
            sourceIsRunning: source.state.isRunning,
            store: &mutableStore
        )
        store = mutableStore
        reloadFromDisk()
        showToast("秒级克隆完成：\(newDisplayName)（端口 \(newPort)）", style: .success)
    }

    public func saveEditedInstance(config: AVDConfig, profile: InstanceProfile, avdDirPath: String) throws {
        var mutableStore = store
        try avdStore.updateInstance(
            config: config,
            profile: profile,
            avdDirPath: avdDirPath,
            store: &mutableStore
        )
        store = mutableStore
        reloadFromDisk()
        showToast("已保存 \(config.displayName) 的配置（重启模拟器生效）", style: .success)
    }

    public func saveGlobalSettings(_ newSettings: GlobalSettings) throws {
        var mutableStore = store
        mutableStore.settings = newSettings
        try avdStore.savePersistedStore(mutableStore)
        store = mutableStore
        settings = newSettings
        systemImages = avdStore.discoverSystemImages(sdkRoot: settings.sdkRoot)
        showToast("全局设置已保存", style: .success)
    }

    public func confirmDelete(_ instance: EmulatorInstance) {
        do {
            var mutableStore = store
            try avdStore.deleteAVD(
                avdId: instance.config.avdId,
                avdDirPath: instance.avdDirPath,
                isRunning: instance.state.isRunning,
                store: &mutableStore
            )
            store = mutableStore
            selectedIds.remove(instance.id)
            deleteCandidate = nil
            reloadFromDisk()
            showToast("已删除模拟器：\(instance.config.displayName)", style: .success)
        } catch {
            showToast("删除失败：\(error.localizedDescription)", style: .error)
        }
    }

    public func cleanLocks(for instance: EmulatorInstance) {
        guard !instance.state.isRunning else {
            showToast("运行中的模拟器无法清理锁文件", style: .warning)
            return
        }
        let count = avdStore.cleanStaleLocks(avdDirPath: instance.avdDirPath)
        reloadFromDisk()
        showToast(count > 0 ? "已清理 \(count) 个残留锁文件" : "没有发现残留锁文件", style: .info)
    }

    // MARK: - Toolbox Actions

    public func pickAndInstallAPK(for specificTarget: EmulatorInstance? = nil) {
        let targets: [EmulatorInstance]
        if let specificTarget {
            targets = [specificTarget]
        } else {
            let selectedRunning = selectedInstances.filter { $0.state.isRunning }
            targets = selectedRunning.isEmpty ? instances.filter { $0.state.isRunning } : selectedRunning
        }

        guard !targets.isEmpty else {
            showToast("没有正在运行的模拟器可安装 APK", style: .warning)
            return
        }

        let panel = NSOpenPanel()
        panel.title = "选择要安装的 APK 文件"
        panel.allowedContentTypes = [.init(filenameExtension: "apk")!]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            installAPK(url: url, targets: targets)
        }
    }

    public func handleDroppedFiles(_ urls: [URL], specificTarget: EmulatorInstance? = nil) {
        let apks = urls.filter { $0.pathExtension.lowercased() == "apk" }
        guard let firstAPK = apks.first else {
            showToast("请拖入 .apk 安装包文件", style: .warning)
            return
        }
        let targets: [EmulatorInstance]
        if let specificTarget {
            targets = [specificTarget]
        } else {
            let selectedRunning = selectedInstances.filter { $0.state.isRunning }
            targets = selectedRunning.isEmpty ? instances.filter { $0.state.isRunning } : selectedRunning
        }
        guard !targets.isEmpty else {
            showToast("请先启动至少一台模拟器再拖入 APK", style: .warning)
            return
        }
        installAPK(url: firstAPK, targets: targets)
    }

    private func installAPK(url: URL, targets: [EmulatorInstance]) {
        isWorking = true
        showToast("正在向 \(targets.count) 台模拟器安装 \(url.lastPathComponent)...", style: .info)
        let adbPath = settings.adbPath
        Task {
            let results = await toolbox.installAPK(apkURL: url, targets: targets, adbPath: adbPath)
            isWorking = false
            let okCount = results.filter(\.success).count
            if results.count == 1, let first = results.first {
                showToast("\(first.displayName)：\(first.message)", style: first.success ? .success : .error)
            } else {
                showToast("APK 安装完成：\(okCount)/\(results.count) 台成功", style: okCount == results.count ? .success : .warning)
                activeSheet = .apkResults(fileName: url.lastPathComponent, results: results)
            }
        }
    }

    public func openADBTerminal(for instance: EmulatorInstance) {
        guard let serial = instance.state.adbSerial else {
            showToast("模拟器未运行", style: .warning)
            return
        }
        let adbPath = settings.adbPath
        Task {
            await toolbox.openADBTerminal(serial: serial, adbPath: adbPath)
        }
    }

    public func generateLauncherApp(for instance: EmulatorInstance, toDesktop: Bool) {
        let destDir: URL = toDesktop
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
            : URL(fileURLWithPath: "/Applications", isDirectory: true)
        let currentSettings = settings
        Task {
            do {
                let appURL = try await toolbox.generateStandaloneLauncherApp(
                    for: instance,
                    settings: currentSettings,
                    destinationDir: destDir
                )
                showToast("已生成独立图标：\(appURL.lastPathComponent)", style: .success)
            } catch {
                showToast("生成图标失败：\(error.localizedDescription)", style: .error)
            }
        }
    }

    public func revealAVDInFinder(_ instance: EmulatorInstance) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: instance.avdDirPath)
    }

    // MARK: - Helpers

    private func applyPendingImmediately(avdId: String) {
        guard let pending = pendingStates[avdId] else { return }
        if let idx = instances.firstIndex(where: { $0.id == avdId }) {
            instances[idx].state = pending
        }
    }

    public func showToast(_ text: String, style: ToastMessage.Style) {
        toastTask?.cancel()
        toast = ToastMessage(text: text, style: style)
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if !Task.isCancelled {
                toast = nil
            }
        }
    }
}
