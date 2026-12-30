import AppKit
import Metal
import QuartzCore

@MainActor
public final class NativePlayerCoordinator {
    private(set) var windows = [String: NativePlayerWindowController]()
    private var draining = [String: (EmulatorEndpoint, Task<PlayerInput?, Never>)]()
    private let synchronizer = MultiInstanceSynchronizer()
    private var syncSource: String?
    private var syncArmedID: String? {
        didSet {
            guard oldValue != syncArmedID else { return }
            if let oldValue { windows[oldValue]?.setSyncSource(false) }
            if let syncArmedID { windows[syncArmedID]?.setSyncSource(true) }
            syncSourceChanged?(syncArmedID)
        }
    }
    public var syncSelection = Set<String>() {
        didSet { if oldValue != syncSelection { stopSynchronization() } }
    }
    public var syncSourceChanged: ((String?) -> Void)?
    private var participants = Set<String>()
    public var changed: ((Set<String>) -> Void)?
    public var statusChanged: ((String, String) -> Void)?
    public var filesDropped: ((String, [URL]) -> Void)?
    public var openFileTransferRequested: ((String) -> Void)?
    public init() {}

    public func open(_ instance: EmulatorInstance, adbPath: String = GlobalSettings.makeDefault().adbPath,
                    settings: GlobalSettings = .makeDefault()) {
        guard let endpoint = instance.nativeEndpoint else { return }
        let id = instance.id
        if let existing = windows[id], existing.endpoint == endpoint {
            existing.focus()
            return
        }
        close(id)
        let player = NativePlayerWindowController(instance: instance, endpoint: endpoint, adbPath: adbPath, settings: settings)
        attach(player)
        let previous = draining.removeValue(forKey: id)
        player.start(after: previous?.0 == endpoint ? previous?.1 : nil)
        player.focus()
    }

    func attach(_ player: NativePlayerWindowController) {
        let endpoint = player.endpoint
        let id = endpoint.avd
        player.onClose = { [weak self, weak player] in
            guard let self, let player, windows[id] === player else { return }
            player.canvas.syncBegin = nil
            player.canvas.syncMove = nil
            player.canvas.syncEnd = nil
            player.canvas.syncCancel = nil
            player.onStatus = nil
            player.onOpenFileTransfer = nil
            self.participants.remove(id)
            self.synchronizer.removeTarget(id: id)
            if self.syncArmedID == id || self.participants.count < 2 { self.stopSynchronization() }
            windows[id] = nil
            draining[id] = (endpoint, Task { await player.drained() })
            changed?(Set(windows.keys))
        }
        player.onStatus = { [weak self] text in self?.statusChanged?(id, text) }
        player.onFilesDropped = { [weak self] urls in self?.filesDropped?(id, urls) }
        player.onOpenFileTransfer = { [weak self] in self?.openFileTransferRequested?(id) }
        player.canvas.syncBegin = { [weak self, weak player] point in
            guard let self, let player, self.windows[id] === player else { return false }
            return self.beginSynchronization(sourceID: id, at: point)
        }
        player.canvas.syncMove = { [weak self] point in
            guard let self, self.syncSource == id else { return }
            self.synchronizer.move(to: point)
        }
        player.canvas.syncEnd = { [weak self] point in
            guard let self, self.syncSource == id else { return }
            self.synchronizer.end(at: point)
            self.syncSource = nil
        }
        player.canvas.syncCancel = { [weak self] in
            guard let self, self.syncSource == id else { return }
            self.synchronizer.releaseAll()
            self.syncSource = nil
        }
        player.onSyncToggle = { [weak self, weak player] in
            guard let self, let player, self.windows[id] === player else { return }
            if self.syncArmedID == id {
                self.stopSynchronization()
            } else if !self.startSynchronization(sourceID: id) {
                player.window?.subtitle = "请在管理器勾选本机和至少一台已连接的原生窗口"
            }
        }
        windows[id] = player
        changed?(Set(windows.keys))
    }

    public func close(_ id: String) { windows[id]?.window?.close() }

    public func showOperationStatus(_ id: String, _ text: String,
                                    completed: Bool = false, failed: Bool = false) {
        windows[id]?.showOperationStatus(text, completed: completed, failed: failed)
    }

    public func startSynchronization(sourceID: String, focus: Bool = true) -> Bool {
        // Snapshot only explicitly selected and authenticated windows. Opening
        // another window later cannot add it to an ongoing session.
        let ready = syncSelection.filter { id in
            guard let canvas = windows[id]?.canvas else { return false }
            return canvas.geometry != nil && canvas.input != nil
        }
        guard ready.contains(sourceID), ready.count >= 2 else { return false }
        stopSynchronization()
        participants = ready
        syncArmedID = sourceID
        if focus { windows[sourceID]?.focus() }
        return true
    }

    private func beginSynchronization(sourceID: String, at point: SyncPoint) -> Bool {
        guard syncArmedID == sourceID, syncSource == nil else { return false }
        // A fresh gesture always reads current geometry and input queues.
        // No new connection can inherit part of a previous gesture.
        for id in synchronizer.targetIDs { synchronizer.removeTarget(id: id) }
        for id in participants {
            guard let canvas = windows[id]?.canvas, let input = canvas.input,
                  let geometry = canvas.geometry else { continue }
            synchronizer.addTarget(id: id, input: input, geometry: geometry)
        }
        guard synchronizer.targetIDs.contains(sourceID), synchronizer.targetIDs.count > 1 else {
            return false
        }
        syncSource = sourceID
        synchronizer.begin(at: point)
        return true
    }

    public func stopSynchronization() {
        if let syncSource { windows[syncSource]?.canvas.cancelSynchronizedGesture() }
        for id in synchronizer.targetIDs { synchronizer.removeTarget(id: id) }
        syncSource = nil
        syncArmedID = nil
        participants.removeAll()
    }

    public func reconcile(_ items: [EmulatorInstance]) {
        let endpoints = Dictionary(uniqueKeysWithValues: items.compactMap { item in
            item.nativeEndpoint.map { (item.id, $0) }
        })
        let itemsById = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        for (id, controller) in windows {
            if endpoints[id] != controller.endpoint {
                close(id)
            } else if let item = itemsById[id] {
                switch item.state {
                case .runningGUI(_, _, let adbReady, let bootCompleted, _, _),
                     .runningHeadless(_, _, let adbReady, let bootCompleted, _, _):
                    controller.updateBootState(adbReady: adbReady, bootCompleted: bootCompleted)
                default:
                    break
                }
            }
        }
        draining = draining.filter { endpoints[$0.key] == $0.value.0 }
    }

    public var visibleWindows: [String: NSWindow] {
        windows.compactMapValues { $0.window }
    }
}
