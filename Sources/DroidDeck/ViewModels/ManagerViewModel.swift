import DroidDeckCore
import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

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
    case fileTransfer(EmulatorInstance)

    public var id: String {
        switch self {
        case .createOrClone(let src): return "create-\(src ?? "new")"
        case .edit(let inst): return "edit-\(inst.id)"
        case .logs(let inst): return "logs-\(inst.id)"
        case .globalSettings: return "settings"
        case .imageCenter: return "images"
        case .apkResults(let name, _): return "apk-\(name)"
        case .fileTransfer(let inst): return "files-\(inst.id)"
        }
    }
}

@MainActor
public final class ManagerViewModel: ObservableObject {
    @Published public var instances: [EmulatorInstance] = []
    @Published public var selectedIds: Set<String> = [] {
        didSet { players.syncSelection = selectedIds }
    }
    @Published public internal(set) var syncSourceID: String?
    @Published public var searchText: String = ""
    @Published public var settings: GlobalSettings = .makeDefault()
    @Published public var systemImages: [SystemImageInfo] = []
    @Published public var hostStats: HostStats = HostStats()
    @Published public internal(set) var runtime: ResolvedEngineRuntime = EngineRuntimeResolver.resolve(settings: .makeDefault())
    @Published public var remoteImages: [RemoteSystemImage] = []
    @Published public var isLoadingCatalog: Bool = false
    @Published public var catalogError: String?
    @Published public var imageDownload: ImageDownloadProgress?

    @Published public var activeSheet: ActiveSheet?
    @Published public var toast: ToastMessage?
    @Published public var batchStatusText: String?
    @Published public var isWorking: Bool = false
    @Published public var deleteCandidate: EmulatorInstance?
    let players = NativePlayerCoordinator()
    let imageInstaller = SystemImageInstaller()
    var imageDownloadTask: Task<Void, Never>?
    var downloadID: UUID?
    var installingImagePath: String?
    @Published public internal(set) var cancellingDownload = false
    @Published public var imageInstallError: String?
    @Published var windowIDs = Set<String>()
    var refreshID = 0
    @Published var windowStatus = [String: String]()
    var launches = [String: UUID]()

    @Published public internal(set) var profileError: String?
    var store = PersistedStore()
    let avdStore = AVDStore()
    let monitor = ProcessMonitor()
    public let magiskRoot = MagiskRootService()
    lazy var controller = EmulatorController(avdStore: avdStore, processMonitor: monitor, magiskRoot: magiskRoot)
    let arranger = WindowArranger()
    public let toolbox = ToolboxService()
    public let maintenance = InstanceMaintenanceService()
    public let fileTransfer = GuestFileTransferService()

    var pendingStates: [String: InstanceRuntimeState] = [:]
    var opening: [String: Int32] = [:]
    var operations: [String: UUID] = [:]
    var pollTask: Task<Void, Never>?
    var batchTask: Task<Void, Never>?
    var toastTask: Task<Void, Never>?
    // Android 7 and lower gate package-installer launches behind the global
    // Unknown sources switch. Prepare each emulator generation once after it
    // reaches boot-complete, so an APK opened from Downloads can install.
    var preparedLegacyPackageInstallers = Set<String>()

    public init() {
        players.syncSourceChanged = { [weak self] in self?.syncSourceID = $0 }
        players.statusChanged = { [weak self] id, text in self?.windowStatus[id] = text }
        players.openFileTransferRequested = { [weak self] id in
            guard let self, let inst = self.instances.first(where: { $0.id == id }) else { return }
            NSApp.activate(ignoringOtherApps: true)
            if let mainWindow = NSApp.windows.first(where: { $0.canBecomeMain && !self.players.visibleWindows.values.contains($0) }) {
                mainWindow.makeKeyAndOrderFront(nil)
            }
            self.activeSheet = .fileTransfer(inst)
        }
        players.filesDropped = { [weak self] id, urls in
            guard let self, let instance = self.instances.first(where: { $0.id == id }) else { return }
            self.handleDroppedFiles(urls, specificTarget: instance)
        }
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
                if bootReady {
                    let generation = "\(proc.pid):\(proc.started ?? 0)"
                    let preparationKey = "\(avdId):\(generation)"
                    if preparedLegacyPackageInstallers.insert(preparationKey).inserted {
                        let adbPath = runtime.adbPath
                        Task.detached(priority: .utility) {
                            await Self.preparePackageInstaller(adbPath: adbPath, serial: serial)
                        }
                    }
                }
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
                players.open(instance, adbPath: runtime.adbPath, settings: settings)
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
            return playerOpen(item.id) ? "运行中" : "后台挂机"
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
                showToast("此实例由外部无窗口启动，请点击重启打开画面", style: .warning)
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
}
