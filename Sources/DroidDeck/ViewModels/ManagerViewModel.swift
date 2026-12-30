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
    case imageCenter
    case apkResults(fileName: String, results: [APKInstallResult])

    public var id: String {
        switch self {
        case .createOrClone(let src): return "create-\(src ?? "new")"
        case .edit(let inst): return "edit-\(inst.id)"
        case .logs(let inst): return "logs-\(inst.id)"
        case .globalSettings: return "settings"
        case .imageCenter: return "images"
        case .apkResults(let name, _): return "apk-\(name)"
        }
    }
}

@MainActor
public final class ManagerViewModel: ObservableObject {
    @Published public var instances: [EmulatorInstance] = []
    @Published public var selectedIds: Set<String> = [] {
        didSet { players.syncSelection = selectedIds }
    }
    @Published public private(set) var syncSourceID: String?
    @Published public var searchText: String = ""
    @Published public var settings: GlobalSettings = .makeDefault()
    @Published public var systemImages: [SystemImageInfo] = []
    @Published public var hostStats: HostStats = HostStats()
    @Published public private(set) var runtime: ResolvedEngineRuntime = EngineRuntimeResolver.resolve(settings: .makeDefault())
    @Published public var remoteImages: [RemoteSystemImage] = []
    @Published public var isLoadingCatalog: Bool = false
    @Published public var catalogError: String?
    @Published public var imageDownload: ImageDownloadProgress?

    @Published public var activeSheet: ActiveSheet?
    @Published public var toast: ToastMessage?
    @Published public var batchStatusText: String?
    @Published public var isWorking: Bool = false
    @Published public var deleteCandidate: EmulatorInstance?
    private let players = NativePlayerCoordinator()
    private let imageInstaller = SystemImageInstaller()
    private var imageDownloadTask: Task<Void, Never>?
    private var downloadID: UUID?
    private var installingImagePath: String?
    @Published public private(set) var cancellingDownload = false
    @Published public var imageInstallError: String?
    @Published private var windowIDs = Set<String>()
    private var refreshID = 0
    @Published private var windowStatus = [String: String]()
    private var launches = [String: UUID]()

    @Published public private(set) var profileError: String?
    private var store = PersistedStore()
    private let avdStore = AVDStore()
    private let monitor = ProcessMonitor()
    private lazy var controller = EmulatorController(avdStore: avdStore, processMonitor: monitor)
    private let arranger = WindowArranger()
    public let toolbox = ToolboxService()

    private var pendingStates: [String: InstanceRuntimeState] = [:]
    private var opening: [String: Int32] = [:]
    private var operations: [String: UUID] = [:]
    private var pollTask: Task<Void, Never>?
    private var batchTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    public init() {
        players.syncSourceChanged = { [weak self] in self?.syncSourceID = $0 }
        players.statusChanged = { [weak self] id, text in self?.windowStatus[id] = text }
        players.changed = { [weak self] ids in
            guard let self else { return }
            self.windowIDs = ids
            // Drop status entries as soon as a native window is closed. This
            // keeps a later instance with the same identifier from inheriting
            // a stale connection error before its first status callback.
            self.windowStatus = self.windowStatus.filter { ids.contains($0.key) }
        }
        reloadFromDisk()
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
        var mutableStore: PersistedStore
        let loaded: [EmulatorInstance]
        do {
            mutableStore = try avdStore.loadPersistedStore()
            loaded = try avdStore.loadInstances(store: &mutableStore)
        } catch {
            pollTask?.cancel()
            pollTask = nil
            batchTask?.cancel()
            profileError = error.localizedDescription
            activeSheet = nil
            players.reconcile([])
            opening.removeAll()
            instances = []
            selectedIds = []
            hostStats = HostStats()
            windowStatus.removeAll()
            return
        }
        profileError = nil
        if pollTask == nil { startPolling() }
        self.store = mutableStore
        self.settings = mutableStore.settings
        refreshEngineAndImages()

        // Preserve current live runtime states while reloading disk metadata
        let previousStates = Dictionary(uniqueKeysWithValues: instances.map { ($0.id, $0) })
        self.instances = loaded.map { item in
            var copy = item
            copy.process = previousStates[item.id]?.process
            if let pending = pendingStates[item.id] {
                copy.state = pending
            } else if let prev = previousStates[item.id] {
                copy.state = prev.state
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
        refreshID += 1
        let ticket = refreshID
        let snap = await monitor.poll(adbPath: runtime.adbPath)
        guard ticket == refreshID, snap.valid, profileError == nil else { return }
        self.hostStats = snap.hostStats

        var updated = instances
        for idx in updated.indices {
            let avdId = updated[idx].config.avdId
            updated[idx].process = snap.runningByAvd[avdId]
            if let proc = updated[idx].process {
                let serial = "emulator-\(proc.port)"
                let adbReady = snap.adbStates[serial] == "device"
                let bootReady = snap.bootCompletedSerials.contains(serial)
                // Clear starting pending state once process appears
                if case .starting = pendingStates[avdId], operations[avdId] == nil {
                    pendingStates.removeValue(forKey: avdId)
                    launches[avdId] = nil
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
                if let pending = pendingStates[avdId] {
                    updated[idx].state = pending
                } else {
                    updated[idx].state = .stopped
                }
            }
        }
        self.instances = updated
        players.reconcile(updated)
        for instance in updated where instance.state.isRunning {
            if let pid = opening.removeValue(forKey: instance.id), instance.state.pid == pid,
               instance.nativeEndpoint != nil {
                players.open(instance, adbPath: runtime.adbPath)
            }
        }
    }

    public func playerOpen(_ id: String) -> Bool { windowIDs.contains(id) }
    public var backgroundCount: Int { max(0, hostStats.headlessCount - windowIDs.count) }

    public func status(_ item: EmulatorInstance) -> String {
        if item.readOnly { return "只读 · 未确认端口" }
        if item.nativeEndpoint != nil {
            if playerOpen(item.id), let status = windowStatus[item.id], status != "原生播放中" { return status }
            if !item.state.bootCompleted { return "系统启动中" }
            return playerOpen(item.id) ? "原生播放中" : "后台运行"
        }
        return item.state.statusLabel
    }

    public func openLauncher(_ url: URL) {
        guard let id = ToolboxService.launcherID(url), instances.contains(where: { $0.id == id }) else { return }
        Task {
            await refreshRuntime()
            guard let item = instances.first(where: { $0.id == id }), !item.readOnly else { return }
            if item.nativeEndpoint != nil { openNativePlayer(item) }
            else if item.state.isHeadless {
                showToast("此实例已在后台运行，切换到 Qt 窗口需要手动重启", style: .warning)
            } else if item.state.isRunning { focusInstance(item) }
            else if !item.state.isBusy { startInstance(item, headless: false) }
        }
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
        guard let item = instances.first(where: { $0.id == instance.id }), item.state == .stopped else { return }
        launch(item, headless: headless, restart: false)
    }

    private func launch(_ item: EmulatorInstance, headless: Bool, restart: Bool) {
        let id = item.id
        guard operations[id] == nil, !item.readOnly else { return }
        guard installingImagePath != Self.imageKey(item.config.systemImageRelPath) else {
            showToast("该实例的系统镜像正在安装，请在安装完成后启动。", style: .warning)
            return
        }
        let activePorts = Set(instances.filter { $0.id != id }.compactMap { $0.state.activePort })
        let ticket = UUID()
        operations[id] = ticket
        pendingStates[id] = restart ? .stopping(port: item.effectivePort)
            : .starting(port: item.profile.preferredPort, headless: headless)
        applyPendingImmediately(avdId: id)
        let current = settings
        Task {
            do {
                let result: (port: Int, pid: Int32)
                if restart {
                    result = try await controller.switchDisplayMode(instance: item, toHeadless: headless, settings: current)
                } else {
                    result = try await controller.start(instance: item, headless: headless, settings: current,
                                                        activePorts: activePorts)
                }
                operations[id] = nil
                launches[id] = ticket
                pendingStates[id] = .starting(port: result.port, headless: headless)
                if !headless && current.nativePlayerEnabled && item.profile.useNativeWindow != false {
                    opening[id] = result.pid
                }
                applyPendingImmediately(avdId: id)
                showToast("\(item.config.displayName) 正在\(headless ? "后台" : "")启动（端口 \(result.port)）", style: .info)
                await refreshRuntime()
                try await Task.sleep(for: .seconds(15))
                if case .starting(let port, _) = pendingStates[id], port == result.port,
                   operations[id] == nil, launches[id] == ticket {
                    launches[id] = nil
                    pendingStates[id] = nil
                    opening[id] = nil
                    await refreshRuntime()
                    showToast("\(item.config.displayName) 启动失败，请查看日志", style: .error)
                }
            } catch {
                operations[id] = nil
                pendingStates[id] = nil
                opening[id] = nil
                await refreshRuntime()
                showToast("启动失败，\(error.localizedDescription)", style: .error)
            }
        }
    }

    public func stopInstance(_ instance: EmulatorInstance, force: Bool = false) {
        let id = instance.id
        guard instance.state.isRunning, !instance.readOnly, operations[id] == nil else { return }
        operations[id] = UUID()
        opening[id] = nil
        pendingStates[id] = .stopping(port: instance.effectivePort)
        applyPendingImmediately(avdId: id)
        players.close(id)
        let adbPath = runtime.adbPath
        Task {
            do {
                try await controller.stop(instance: instance, adbPath: adbPath, force: force)
                showToast("已停止 \(instance.config.displayName)", style: .success)
            } catch {
                showToast(error.localizedDescription, style: .error)
            }
            operations[id] = nil
            pendingStates[id] = nil
            await refreshRuntime()
        }
    }

    public func restartInstance(_ instance: EmulatorInstance) {
        let background = instance.nativeEndpoint == nil ? instance.state.isHeadless : !playerOpen(instance.id)
        launch(instance, headless: background, restart: true)
    }

    public func switchDisplayMode(_ instance: EmulatorInstance, toHeadless: Bool) {
        if instance.nativeEndpoint != nil {
            if toHeadless { players.close(instance.id) } else { openNativePlayer(instance) }
            return
        }
        launch(instance, headless: toHeadless, restart: true)
    }

    public func focusInstance(_ instance: EmulatorInstance) {
        guard case .runningGUI(let pid, _, _, _, _, _) = instance.state,
              let proc = instance.process, proc.pid == pid, ProcessMonitor.current(proc) else { return }
        controller.focusWindow(pid: pid)
    }

    public func openNativePlayer(_ instance: EmulatorInstance) {
        guard let endpoint = instance.nativeEndpoint, let proc = instance.process, ProcessMonitor.current(proc),
              instances.first(where: { $0.id == instance.id })?.nativeEndpoint == endpoint else { return }
        opening[instance.id] = nil
        players.open(instance, adbPath: runtime.adbPath)
    }

    public var syncCandidates: [EmulatorInstance] {
        selectedInstances.filter {
            $0.nativeEndpoint != nil && playerOpen($0.id) && windowStatus[$0.id] == "原生播放中"
        }
    }

    public func startSynchronization(from id: String) {
        if !players.startSynchronization(sourceID: id) {
            showToast("请勾选至少两台已连接的原生播放窗口", style: .warning)
        }
    }

    public func stopSynchronization() { players.stopSynchronization() }

    // MARK: - Batch Operations

    public func batchStart(headless: Bool) {
        let targets = selectedInstances.filter { $0.state == .stopped }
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
        let targets = source.filter { $0.state.isRunning && !$0.readOnly }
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
            let outcome = await arranger.arrangeWindows(instances: instances, settings: settings, nativeWindows: players.visibleWindows)
            switch outcome {
            case .arrangedLive(let count):
                showToast("已将 \(count) 个模拟器窗口按宫格排列", style: .success)
            case .needsAccessibilityPermission(let updated):
                showToast("排列外部窗口需要辅助功能权限，已预设 \(updated) 台启动坐标", style: .warning)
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
            additionalImageRoots: [runtime.managedImagesRoot],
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
        refreshEngineAndImages()
        showToast("全局设置已保存", style: .success)
    }

    private func refreshEngineAndImages() {
        runtime = EngineRuntimeResolver.resolve(settings: settings)
        let imgRoots = EngineRuntimeResolver.imageSearchRoots(settings: settings, managedImagesRoot: runtime.managedImagesRoot)
        systemImages = avdStore.discoverSystemImages(in: imgRoots).filter { !runtime.isBundled || $0.abi == "arm64-v8a" }
    }

    // MARK: - Google Official System Image Center

    public var imageDownloadRoot: String {
        runtime.isBundled ? runtime.managedImagesRoot : EngineRuntimeResolver.preferredDownloadSDKRoot(
            settings: settings, managedImagesRoot: runtime.managedImagesRoot
        )
    }

    private static func imageKey(_ relative: String) -> String {
        relative.split(separator: "/").filter { $0 != "." }.joined(separator: "/").lowercased()
    }

    public func isImageInstalled(_ remote: RemoteSystemImage) -> Bool {
        systemImages.contains { $0.relativePath == remote.relativePath }
    }

    public func loadImageCatalog(force: Bool = false) {
        if !force, !remoteImages.isEmpty { return }
        guard !isLoadingCatalog else { return }
        isLoadingCatalog = true
        catalogError = nil
        Task {
            do {
                let items = try await imageInstaller.fetchCatalog()
                remoteImages = items
                isLoadingCatalog = false
            } catch {
                catalogError = error.localizedDescription
                isLoadingCatalog = false
            }
        }
    }

    public func downloadSystemImage(_ image: RemoteSystemImage) {
        guard imageDownload == nil else {
            showToast("当前有镜像正在下载，请稍候或先取消", style: .warning)
            return
        }
        let key = Self.imageKey(image.relativePath)
        if let user = instances.first(where: {
            Self.imageKey($0.config.systemImageRelPath) == key && ($0.state.isRunning || $0.state.isBusy)
        }) {
            imageInstallError = "请先停止使用此镜像的实例（如 \(user.config.displayName)），再重新下载。"
            return
        }
        installingImagePath = key
        let destRoot = imageDownloadRoot
        let ticket = UUID()
        downloadID = ticket
        imageInstallError = nil
        imageDownload = ImageDownloadProgress(packagePath: image.packagePath, stage: "准备下载 \(image.displayName)...",
                                              fraction: 0, downloadedBytes: 0, totalBytes: image.sizeBytes)
        imageDownloadTask = Task { [weak self] in
            guard let self else { return }
            defer {
                installingImagePath = nil
                downloadID = nil
                imageDownload = nil
                imageDownloadTask = nil
                cancellingDownload = false
            }
            do {
                _ = try await imageInstaller.install(image: image, intoSDKRoot: destRoot) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.downloadID == ticket, !self.cancellingDownload,
                              let current = self.imageDownload, progress.fraction >= current.fraction else { return }
                        self.imageDownload = progress
                    }
                }
                reloadFromDisk()
                showToast("镜像安装完成：\(image.displayName)", style: .success)
            } catch is CancellationError {
                showToast("已取消镜像下载", style: .info)
            } catch {
                imageInstallError = "\(image.displayName) · \(error.localizedDescription)"
                showToast(error.localizedDescription, style: .error)
            }
        }
    }

    public func cancelImageDownload() {
        guard let imageDownloadTask else { return }
        cancellingDownload = true
        imageDownloadTask.cancel()
    }

    public func confirmDelete(_ instance: EmulatorInstance) {
        do {
            var mutableStore = store
            try avdStore.deleteAVD(
                avdId: instance.config.avdId,
                avdDirPath: instance.avdDirPath,
                isRunning: instance.state.isRunning || instance.state.isBusy,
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
        guard !instance.state.isRunning, !instance.state.isBusy else {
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
            targets = selectedIds.isEmpty ? instances.filter { $0.state.isRunning } : selectedRunning
        }

        guard !targets.isEmpty else {
            showToast("没有正在运行的模拟器可安装 APK", style: .warning)
            return
        }

        let panel = NSOpenPanel()
        panel.title = "选择要安装的 APK 文件"
        panel.message = "将安装到 \(targets.count) 台实例。可选择一个完整 APK，或同时选择同一应用、同一版本的基础包和所需分包。"
        panel.prompt = "安装"
        panel.allowedContentTypes = [.init(filenameExtension: "apk")!]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            installAPK(urls: panel.urls, targets: targets)
        }
    }

    public func handleDroppedFiles(_ urls: [URL], specificTarget: EmulatorInstance? = nil) {
        let apks = urls.filter { $0.pathExtension.lowercased() == "apk" }
        guard let firstAPK = apks.first else {
            showToast("请拖入 .apk 安装包文件", style: .warning)
            return
        }
        guard apks.count == 1 else {
            showToast("拖放仅支持单个 APK。请用「安装 APK」同时选择基础包和分包。", style: .warning)
            return
        }
        let targets: [EmulatorInstance]
        if let specificTarget {
            targets = [specificTarget]
        } else {
            let selectedRunning = selectedInstances.filter { $0.state.isRunning }
            targets = selectedIds.isEmpty ? instances.filter { $0.state.isRunning } : selectedRunning
        }
        guard !targets.isEmpty else {
            showToast("请先启动至少一台模拟器再拖入 APK", style: .warning)
            return
        }
        installAPK(urls: [firstAPK], targets: targets)
    }

    /// Handles Finder or Launch Services opening an APK with DroidDeck.
    public func handleOpenedFiles(_ urls: [URL]) {
        let apks = urls.filter { $0.pathExtension.caseInsensitiveCompare("apk") == .orderedSame }
        guard let firstAPK = apks.first else {
            showToast("只能用 DroidDeck 打开 .apk 安装包", style: .warning)
            return
        }
        if apks.count > 1 {
            showToast("一次打开了多个 APK，请使用「批量安装 APK」选择基础包和分包。", style: .warning)
            return
        }
        let selectedRunning = selectedInstances.filter { $0.state.isRunning }
        let targets = selectedIds.isEmpty ? instances.filter { $0.state.isRunning } : selectedRunning
        guard !targets.isEmpty else {
            showToast("APK 已打开，但没有正在运行的模拟器可安装。请先启动实例。", style: .warning)
            return
        }
        installAPK(urls: [firstAPK], targets: targets)
    }

    private func installAPK(urls: [URL], targets: [EmulatorInstance]) {
        let fileName = urls.map(\.lastPathComponent).joined(separator: "、")
        isWorking = true
        showToast("正在向 \(targets.count) 台模拟器安装 \(fileName)...", style: .info)
        let adbPath = runtime.adbPath
        Task {
            let results = await toolbox.installAPK(apkURLs: urls, targets: targets, adbPath: adbPath)
            isWorking = false
            let okCount = results.filter(\.success).count
            if results.count == 1, let first = results.first, first.success {
                showToast("\(first.displayName)：\(first.message)", style: .success)
            } else {
                showToast("APK 安装完成：\(okCount)/\(results.count) 台成功", style: okCount == results.count ? .success : .warning)
                activeSheet = .apkResults(fileName: fileName, results: results)
            }
        }
    }

    public func openADBTerminal(for instance: EmulatorInstance) {
        guard let serial = instance.state.adbSerial, instance.state.isRunning else {
            showToast("模拟器未运行", style: .warning)
            return
        }
        let adbPath = runtime.adbPath
        Task {
            guard let process = instance.process, process.pid == instance.state.pid,
                  process.port == instance.state.activePort, process.avdId == instance.id,
                  await ProcessMonitor.matchesGuest(process, adbPath: adbPath) else {
                showToast("无法核对 ADB 目标", style: .warning)
                return
            }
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
