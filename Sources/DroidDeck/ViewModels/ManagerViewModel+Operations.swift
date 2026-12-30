import DroidDeckCore
import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension ManagerViewModel {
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
                showToast("请先打开至少一台模拟器画面后再排列（已预设 \(updated) 台坐标）", style: .info)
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

    func refreshEngineAndImages() {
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

    static func imageKey(_ relative: String) -> String {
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
        if let apkType = UTType(filenameExtension: "apk") {
            panel.allowedContentTypes = [apkType]
        }
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            installAPK(urls: panel.urls, targets: targets)
        }
    }

    public func handleDroppedFiles(_ urls: [URL], specificTarget: EmulatorInstance? = nil) {
        let archives = urls.filter {
            let ext = $0.pathExtension.lowercased()
            return ext == "xapk" || ext == "apks"
        }
        if let archive = archives.first {
            guard archives.count == 1, urls.count == 1 else {
                showToast("一次只能拖入一个 XAPK/APKS 文件", style: .warning)
                return
            }
            let targets = dropTargets(specificTarget)
            guard !targets.isEmpty else {
                showToast("请先启动至少一台模拟器再拖入安装包", style: .warning)
                return
            }
            isWorking = true
            for target in targets { players.showOperationStatus(target.id, "正在刷新目标实例…") }
            showToast("正在解包并安装 \(archive.lastPathComponent)...", style: .info)
            let adbPath = runtime.adbPath
            let targetIDs = Set(targets.map(\.id))
            Task { [weak self] in
                guard let self else { return }
                await self.refreshRuntime()
                let liveTargets = self.instances.filter { targetIDs.contains($0.id) && $0.state.isRunning }
                for target in liveTargets { self.players.showOperationStatus(target.id, "正在安装复合 APK…") }
                var results = await self.toolbox.installArchive(archiveURL: archive, targets: liveTargets, adbPath: adbPath)
                let liveIDs = Set(liveTargets.map(\.id))
                results += targets.filter { !liveIDs.contains($0.id) }.map {
                    APKInstallResult(avdId: $0.id, displayName: $0.config.displayName, success: false,
                                     message: "刷新后实例已停止或消失，已取消安装。")
                }
                results.sort { $0.displayName < $1.displayName }
                isWorking = false
                let okCount = results.filter(\.success).count
                for result in results {
                    self.players.showOperationStatus(result.avdId,
                        result.success ? "安装成功" : "安装失败：\(Self.shortInstallMessage(result.message))",
                        completed: result.success, failed: !result.success)
                }
                showToast("复合安装包处理完成：\(okCount)/\(results.count) 台成功",
                          style: okCount == results.count ? .success : .warning)
                if results.count > 1 {
                    activeSheet = .apkResults(fileName: archive.lastPathComponent, results: results)
                }
            }
            return
        }
        let apks = urls.filter { $0.pathExtension.lowercased() == "apk" }
        if apks.isEmpty {
            guard let target = specificTarget else {
                showToast("请将文件拖到具体实例窗口或卡片，以推送到 Download", style: .warning)
                return
            }
            pushFiles(urls, to: target)
            return
        }
        guard let firstAPK = apks.first else { return }
        guard apks.count == 1 else {
            showToast("拖放仅支持单个 APK。请用「安装 APK」同时选择基础包和分包。", style: .warning)
            return
        }
        let targets = dropTargets(specificTarget)
        guard !targets.isEmpty else {
            showToast("请先启动至少一台模拟器再拖入 APK", style: .warning)
            return
        }
        installAPK(urls: [firstAPK], targets: targets)
    }

    func dropTargets(_ specificTarget: EmulatorInstance?) -> [EmulatorInstance] {
        if let specificTarget { return [specificTarget] }
        let selectedRunning = selectedInstances.filter { $0.state.isRunning }
        return selectedIds.isEmpty ? instances.filter { $0.state.isRunning } : selectedRunning
    }

    func pushFiles(_ urls: [URL], to target: EmulatorInstance) {
        let files = urls.filter { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }
        guard !files.isEmpty else { showToast("未找到可推送的文件", style: .warning); return }
        isWorking = true
        let adbPath = runtime.adbPath
        Task {
            var successes = 0
            for file in files {
                let result = await toolbox.pushFile(fileURL: file, to: target, adbPath: adbPath)
                if result.success { successes += 1 }
                else { showToast("\(file.lastPathComponent)：\(result.message)", style: .warning) }
            }
            isWorking = false
            if successes == files.count {
                showToast("已推送 \(successes) 个文件到 \(target.config.displayName) 的 Download", style: .success)
            }
        }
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

    func installAPK(urls: [URL], targets: [EmulatorInstance]) {
        let fileName = urls.map(\.lastPathComponent).joined(separator: "、")
        isWorking = true
        for target in targets { players.showOperationStatus(target.id, "正在刷新目标实例…") }
        showToast("正在向 \(targets.count) 台模拟器安装 \(fileName)...", style: .info)
        let adbPath = runtime.adbPath
        let targetIDs = Set(targets.map(\.id))
        Task { [weak self] in
            guard let self else { return }
            // The player callback can outlive the process snapshot captured
            // when the window was opened. Refresh PID, start time and ADB
            // readiness immediately before identity validation.
            await self.refreshRuntime()
            let liveTargets = self.instances.filter { targetIDs.contains($0.id) && $0.state.isRunning }
            for target in liveTargets { self.players.showOperationStatus(target.id, "正在安装 APK…") }
            var results = await self.toolbox.installAPK(apkURLs: urls, targets: liveTargets, adbPath: adbPath)
            let liveIDs = Set(liveTargets.map(\.id))
            results += targets.filter { !liveIDs.contains($0.id) }.map {
                APKInstallResult(avdId: $0.id, displayName: $0.config.displayName, success: false,
                                 message: "刷新后实例已停止或消失，已取消安装。")
            }
            results.sort { $0.displayName < $1.displayName }
            isWorking = false
            let okCount = results.filter(\.success).count
            for result in results {
                self.players.showOperationStatus(result.avdId,
                    result.success ? "安装成功" : "安装失败：\(Self.shortInstallMessage(result.message))",
                    completed: result.success, failed: !result.success)
            }
            if results.count == 1, let first = results.first, first.success {
                showToast("\(first.displayName)：\(first.message)", style: .success)
            } else {
                showToast("APK 安装完成：\(okCount)/\(results.count) 台成功", style: okCount == results.count ? .success : .warning)
                if results.count > 1 {
                    activeSheet = .apkResults(fileName: fileName, results: results)
                }
            }
        }
    }

    static func shortInstallMessage(_ message: String) -> String {
        let firstLine = message.split(whereSeparator: \.isNewline).first.map(String.init) ?? message
        let compact = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(compact.prefix(54))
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

    // MARK: - Maintenance: Disk Compaction & Backup / Restore

    public func compactDisk(for instance: EmulatorInstance) {
        guard instance.state == .stopped, operations[instance.id] == nil else {
            showToast("请先停止 \(instance.config.displayName) 再执行磁盘瘦身", style: .warning)
            return
        }
        let id = instance.id
        operations[id] = UUID()
        isWorking = true
        showToast("正在对 \(instance.config.displayName) 执行磁盘瘦身（回收空闲空间）...", style: .info)
        let currentRuntime = runtime
        Task {
            defer {
                operations[id] = nil
                isWorking = false
            }
            do {
                let result = try await maintenance.compactDisk(for: instance, runtime: currentRuntime)
                reloadFromDisk()
                showToast("\(instance.config.displayName)：\(result.formattedSummary)", style: .success)
            } catch {
                showToast(error.localizedDescription, style: .error)
            }
        }
    }

    public func exportBackup(for instance: EmulatorInstance) {
        guard instance.state == .stopped, operations[instance.id] == nil else {
            showToast("请先停止 \(instance.config.displayName) 再导出备份", style: .warning)
            return
        }
        let panel = NSSavePanel()
        panel.title = "导出模拟器实例备份"
        panel.message = "将「\(instance.config.displayName)」完整系统数据与配置打包为 .\(InstanceMaintenanceService.backupFileExtension) 备份文件。"
        panel.prompt = "导出备份"
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        let safeName = instance.config.displayName.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = "\(safeName)-\(formatter.string(from: Date())).\(InstanceMaintenanceService.backupFileExtension)"
        if let utType = UTType(filenameExtension: InstanceMaintenanceService.backupFileExtension) {
            panel.allowedContentTypes = [utType]
        }
        guard panel.runModal() == .OK, let destURL = panel.url else { return }

        let id = instance.id
        operations[id] = UUID()
        isWorking = true
        showToast("正在打包备份 \(instance.config.displayName)（请勿关闭应用）...", style: .info)
        Task {
            defer {
                operations[id] = nil
                isWorking = false
            }
            do {
                let result = try await maintenance.exportBackup(for: instance, to: destURL)
                showToast("备份完成：\(result.archiveURL.lastPathComponent)（\(result.formattedSize)）", style: .success)
            } catch {
                showToast(error.localizedDescription, style: .error)
            }
        }
    }

    public func importBackup() {
        guard !isWorking else {
            showToast("当前有任务正在进行，请稍候", style: .warning)
            return
        }
        let panel = NSOpenPanel()
        panel.title = "选择要还原的 DroidDeck 实例备份"
        panel.message = "请选择之前导出的 .\(InstanceMaintenanceService.backupFileExtension) 备份文件，将还原为一台独立的新实例。"
        panel.prompt = "导入还原"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if let utType = UTType(filenameExtension: InstanceMaintenanceService.backupFileExtension) {
            panel.allowedContentTypes = [utType]
        }
        guard panel.runModal() == .OK, let archiveURL = panel.url else { return }

        isWorking = true
        showToast("正在从 \(archiveURL.lastPathComponent) 还原实例...", style: .info)
        let existingIds = Set(instances.map(\.config.avdId))
        let existingNames = Set(instances.map(\.config.displayName))
        let port = nextSuggestedPort
        var mutableStore = store
        Task {
            defer { isWorking = false }
            do {
                let result = try await maintenance.importBackup(
                    from: archiveURL,
                    avdStore: avdStore,
                    existingIds: existingIds,
                    existingDisplayNames: existingNames,
                    nextPort: port,
                    store: &mutableStore
                )
                store = mutableStore
                reloadFromDisk()
                showToast("备份还原成功：\(result.displayName)（端口 \(result.preferredPort)）", style: .success)
            } catch {
                showToast(error.localizedDescription, style: .error)
            }
        }
    }

    public func openSharedFolderInFinder(for instance: EmulatorInstance) {
        do {
            let dir = try fileTransfer.ensureLocalSharedDirectory(for: instance.id)
            NSWorkspace.shared.open(dir)
        } catch {
            showToast("无法打开共享文件夹：\(error.localizedDescription)", style: .error)
        }
    }

    
}
