import DroidDeckCore
import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension ManagerViewModel {
// MARK: - Instance Lifecycle

    public func startInstance(_ instance: EmulatorInstance, headless: Bool) {
        guard let item = instances.first(where: { $0.id == instance.id }), item.state == .stopped else { return }
        launch(item, headless: headless, restart: false)
    }

    func launch(_ item: EmulatorInstance, headless: Bool, restart: Bool) {
        let id = item.id
        guard operations[id] == nil, !item.readOnly else { return }
        guard installingImagePath != Self.imageKey(item.config.systemImageRelPath) else {
            showToast("该实例的系统镜像正在安装，请在安装完成后启动。", style: .warning)
            return
        }
        let activePorts = Set(instances.filter { $0.id != id }.compactMap { $0.state.activePort })
        let peerForRoot = instances.first {
            $0.id != id
                && $0.state.isRunning
                && $0.state.bootCompleted
                && Self.imageKey($0.config.systemImageRelPath) == Self.imageKey(item.config.systemImageRelPath)
        }
        let ticket = UUID()
        operations[id] = ticket
        pendingStates[id] = restart ? .stopping(port: item.effectivePort)
            : .starting(port: item.profile.preferredPort, headless: headless)
        applyPendingImmediately(avdId: id)
        let current = settings
        let currentRuntime = runtime
        Task {
            do {
                if item.profile.rootEnabled, !item.profile.useCustomRamdisk {
                    try await ensureRootRamdiskReady(
                        for: item,
                        isTargetRunning: restart && item.state.isRunning,
                        runningPeer: peerForRoot,
                        activePorts: activePorts,
                        settings: current,
                        runtime: currentRuntime
                    )
                }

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
                if !headless {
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

    // MARK: - Built-in Magisk Root

    public func isMagiskRamdiskCached(for systemImageRelPath: String) -> Bool {
        magiskRoot.hasCachedPatchedRamdisk(
            for: systemImageRelPath,
            settings: settings,
            runtime: runtime
        )
    }

    public func magiskCacheSummary() -> MagiskCacheSummary {
        magiskRoot.cacheSummary()
    }

    public func clearMagiskCache() {
        do {
            try magiskRoot.clearCache()
            showToast("已清理 Magisk Root 镜像缓存", style: .info)
        } catch {
            showToast("清理 Root 缓存失败：\(error.localizedDescription)", style: .error)
        }
    }

    public func setRootEnabled(_ enabled: Bool, for instance: EmulatorInstance) {
        guard !instance.readOnly, operations[instance.id] == nil else { return }
        var updatedProfile = instance.profile
        updatedProfile.rootEnabled = enabled
        do {
            var mutableStore = store
            try avdStore.updateInstance(
                config: instance.config,
                profile: updatedProfile,
                avdDirPath: instance.avdDirPath,
                store: &mutableStore
            )
            store = mutableStore
            reloadFromDisk()
        } catch {
            showToast("保存 Root 设置失败：\(error.localizedDescription)", style: .error)
            return
        }

        guard let refreshed = instances.first(where: { $0.id == instance.id }) else { return }
        if refreshed.state.isRunning {
            showToast(
                enabled ? "正在为 \(refreshed.config.displayName) 配置 Magisk Root 并重启..." : "正在关闭 Root 权限并重启 \(refreshed.config.displayName)...",
                style: .info
            )
            restartInstance(refreshed)
        } else if enabled {
            if isMagiskRamdiskCached(for: refreshed.config.systemImageRelPath) {
                showToast("已开启 \(refreshed.config.displayName) 的 Root 权限（Magisk），启动即生效", style: .success)
            } else {
                showToast("已开启 \(refreshed.config.displayName) 的 Root 权限（Magisk），首次启动时将自动生成 Root 镜像", style: .info)
            }
        } else {
            showToast("已关闭 \(refreshed.config.displayName) 的 Root 权限", style: .info)
        }
    }

    func ensureRootRamdiskReady(
        for item: EmulatorInstance,
        isTargetRunning: Bool,
        runningPeer: EmulatorInstance?,
        activePorts: Set<Int>,
        settings: GlobalSettings,
        runtime: ResolvedEngineRuntime
    ) async throws {
        guard let stockRamdisk = MagiskRootService.resolveStockRamdiskPath(
            for: item.config.systemImageRelPath,
            settings: settings,
            runtime: runtime
        ) else {
            throw MagiskRootError.stockRamdiskMissing(item.config.systemImageRelPath)
        }

        let alreadyCached = magiskRoot.cachedPatchedRamdiskPath(
            for: item.config.systemImageRelPath,
            stockRamdiskPath: stockRamdisk
        ) != nil
        if alreadyCached, magiskRoot.cachedMagiskAPKURL() != nil {
            return
        }

        let (apkURL, release) = try await magiskRoot.ensureMagiskAPK(abi: item.config.abiType) { [weak self] stage in
            Task { @MainActor [weak self] in
                self?.showToast(stage, style: .info)
            }
        }

        if magiskRoot.cachedPatchedRamdiskPath(
            for: item.config.systemImageRelPath,
            stockRamdiskPath: stockRamdisk
        ) != nil {
            return
        }

        // Fast path: reuse the currently running target instance (or a running peer on the same image)
        if isTargetRunning, let serial = item.state.adbSerial {
            if !item.state.bootCompleted, let proc = item.process {
                let booted = await EmulatorController.waitForBootCompleted(
                    adbPath: runtime.adbPath,
                    process: proc,
                    maxAttempts: 60
                )
                guard booted else {
                    throw MagiskRootError.bootTimeout(item.config.displayName)
                }
            }
            _ = try await magiskRoot.patchRamdisk(
                adbPath: runtime.adbPath,
                serial: serial,
                imageRelativePath: item.config.systemImageRelPath,
                abi: item.config.abiType,
                stockRamdiskPath: stockRamdisk,
                apkURL: apkURL,
                release: release
            ) { [weak self] stage in
                Task { @MainActor [weak self] in
                    self?.showToast(stage, style: .info)
                }
            }
            try? await magiskRoot.provisionMagiskEnvironment(
                adbPath: runtime.adbPath,
                serial: serial,
                abi: item.config.abiType,
                apkURL: apkURL,
                release: release
            )
            return
        }

        if let peer = runningPeer, let serial = peer.state.adbSerial {
            _ = try await magiskRoot.patchRamdisk(
                adbPath: runtime.adbPath,
                serial: serial,
                imageRelativePath: item.config.systemImageRelPath,
                abi: item.config.abiType,
                stockRamdiskPath: stockRamdisk,
                apkURL: apkURL,
                release: release
            ) { [weak self] stage in
                Task { @MainActor [weak self] in
                    self?.showToast(stage, style: .info)
                }
            }
            return
        }

        // Cold bootstrap: boot the stopped instance once headlessly with stock ramdisk to patch & cache.
        showToast("首次为该系统镜像生成 Magisk Root 引导镜像，正在准备...", style: .info)
        let boot = try await controller.start(
            instance: item,
            headless: true,
            settings: settings,
            activePorts: activePorts,
            skipManagedRoot: true
        )
        let bootProcess = RunningProcessInfo(
            pid: boot.pid,
            ppid: 0,
            avdId: item.id,
            port: boot.port,
            isHeadless: true,
            rssMB: 0,
            cpuPercent: 0,
            commandLine: "-avd \(item.id) -port \(boot.port) -no-window"
        )
        var bootInstance = item
        bootInstance.process = bootProcess
        bootInstance.state = .runningHeadless(
            pid: boot.pid,
            port: boot.port,
            adbReady: true,
            bootCompleted: true,
            cpuPercent: 0,
            memoryMB: 0
        )

        do {
            let booted = await EmulatorController.waitForBootCompleted(
                adbPath: runtime.adbPath,
                process: bootProcess,
                maxAttempts: 90
            )
            guard booted else {
                throw MagiskRootError.bootTimeout(item.config.displayName)
            }
            let serial = "emulator-\(boot.port)"
            _ = try await magiskRoot.patchRamdisk(
                adbPath: runtime.adbPath,
                serial: serial,
                imageRelativePath: item.config.systemImageRelPath,
                abi: item.config.abiType,
                stockRamdiskPath: stockRamdisk,
                apkURL: apkURL,
                release: release
            ) { [weak self] stage in
                Task { @MainActor [weak self] in
                    self?.showToast(stage, style: .info)
                }
            }
            try? await magiskRoot.provisionMagiskEnvironment(
                adbPath: runtime.adbPath,
                serial: serial,
                abi: item.config.abiType,
                apkURL: apkURL,
                release: release
            )
            try? await controller.stop(instance: bootInstance, adbPath: runtime.adbPath, force: false)
            try? await Task.sleep(nanoseconds: 700_000_000)
        } catch {
            try? await controller.stop(instance: bootInstance, adbPath: runtime.adbPath, force: true)
            throw error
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
        players.open(instance, adbPath: runtime.adbPath, settings: settings)
    }

    public var syncCandidates: [EmulatorInstance] {
        selectedInstances.filter {
            $0.nativeEndpoint != nil && playerOpen($0.id) && windowStatus[$0.id] == "原生播放中"
        }
    }

    public func startSynchronization(from id: String) {
        if !players.startSynchronization(sourceID: id) {
            showToast("请勾选至少两台已打开画面的模拟器", style: .warning)
        }
    }

    public func stopSynchronization() { players.stopSynchronization() }

    
}
