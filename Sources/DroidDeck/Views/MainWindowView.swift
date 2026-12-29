import DroidDeckCore
import SwiftUI
import UniformTypeIdentifiers

public struct MainWindowView: View {
    @ObservedObject var vm: ManagerViewModel
    @LocalState private var isDropTargeted = false

    public init(vm: ManagerViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            Divider()
            contentListArea
            Divider()
            bottomBatchBar
        }
        .frame(minWidth: 880, minHeight: 540)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) {
            if let toast = vm.toast {
                ToastBanner(toast: toast) {
                    vm.toast = nil
                }
                .padding(.top, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay {
            if isDropTargeted {
                ZStack {
                    Color.accentColor.opacity(0.14)
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.doc.fill")
                            .font(.system(size: 42))
                            .foregroundStyle(Color.accentColor)
                        Text("松开鼠标，安装 APK 到运行中的模拟器")
                            .font(.headline)
                    }
                    .padding(28)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8]))
                    )
                }
                .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            loadDroppedFileURLs(from: providers) { urls in
                vm.handleDroppedFiles(urls, specificTarget: nil)
            }
            return true
        }
        .sheet(item: $vm.activeSheet) { sheet in
            switch sheet {
            case .createOrClone(let sourceId):
                CreateOrCloneSheet(vm: vm, initialCloneSourceId: sourceId)
            case .edit(let instance):
                EditProfileSheet(vm: vm, instance: instance)
            case .logs(let instance):
                LogViewerSheet(vm: vm, instance: instance)
            case .globalSettings:
                GlobalSettingsSheet(vm: vm)
            case .apkResults(let fileName, let results):
                APKResultsSheet(fileName: fileName, results: results)
            }
        }
        .alert(
            "确认删除模拟器？",
            isPresented: Binding(
                get: { vm.deleteCandidate != nil },
                set: { if !$0 { vm.deleteCandidate = nil } }
            ),
            presenting: vm.deleteCandidate
        ) { target in
            Button("取消", role: .cancel) { vm.deleteCandidate = nil }
            Button("永久删除", role: .destructive) { vm.confirmDelete(target) }
        } message: { target in
            Text("将彻底删除「\(target.config.displayName)」(\(target.config.avdId)) 的 AVD 目录及内部全部数据，此操作不可恢复。")
        }
        .animation(.easeInOut(duration: 0.2), value: vm.toast)
    }

    // MARK: - Top Header

    private var topHeaderBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("DroidDeck")
                        .font(.headline)
                    Text("共 \(vm.instances.count) 台 · 运行中 \(vm.hostStats.runningCount) 台")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索名称 / ID / 端口 / 备注", text: $vm.searchText)
                    .textFieldStyle(.plain)
                    .frame(width: 190)
                if !vm.searchText.isEmpty {
                    Button {
                        vm.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1), lineWidth: 1))

            Button {
                vm.activeSheet = .createOrClone(defaultCloneSourceId: nil)
            } label: {
                Label("新建 / 克隆", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)

            Button {
                vm.arrangeWindows()
            } label: {
                Label("宫格排列", systemImage: "rectangle.grid.2x2")
            }
            .buttonStyle(.bordered)
            .help("将所有带窗口运行中的模拟器按宫格整齐排列")

            Button {
                vm.pickAndInstallAPK()
            } label: {
                Label("装 APK", systemImage: "shippingbox")
            }
            .buttonStyle(.bordered)
            .help("也可直接拖拽 .apk 文件到窗口或单台模拟器行上")

            Button {
                Task { await vm.refreshAll() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .help("刷新模拟器列表与状态")

            Button {
                vm.activeSheet = .globalSettings
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.bordered)
            .help("全局设置")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }

    // MARK: - Instance List

    private var contentListArea: some View {
        VStack(spacing: 0) {
            // Table column headers
            HStack(spacing: 12) {
                Button {
                    vm.toggleSelectAllFiltered()
                } label: {
                    Image(systemName: vm.allFilteredSelected ? "checkmark.square.fill" : "square")
                        .foregroundStyle(vm.allFilteredSelected ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .frame(width: 22)

                Text("模拟器")
                    .frame(minWidth: 210, maxWidth: .infinity, alignment: .leading)
                Text("规格与磁盘")
                    .frame(width: 175, alignment: .leading)
                Text("端口 / 状态")
                    .frame(width: 165, alignment: .leading)
                Text("操作")
                    .frame(width: 255, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))

            Divider()

            if vm.filteredInstances.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "iphone.slash")
                        .font(.system(size: 38))
                        .foregroundStyle(.secondary)
                    Text(vm.instances.isEmpty ? "尚未发现本机安卓模拟器" : "没有匹配搜索条件的模拟器")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    if vm.instances.isEmpty {
                        Button("新建一台模拟器") {
                            vm.activeSheet = .createOrClone(defaultCloneSourceId: nil)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(vm.filteredInstances) { instance in
                            InstanceRowView(
                                instance: instance,
                                isSelected: vm.selectedIds.contains(instance.id),
                                vm: vm
                            )
                        }
                    }
                    .padding(14)
                }
            }
        }
    }

    // MARK: - Bottom Batch Bar

    private var bottomBatchBar: some View {
        HStack(spacing: 10) {
            Text("已选 \(vm.selectedIds.count) 台")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(minWidth: 64, alignment: .leading)

            Button {
                vm.batchStart(headless: false)
            } label: {
                Label("批量启动", systemImage: "play.fill")
            }
            .buttonStyle(.bordered)
            .disabled(vm.selectedIds.isEmpty)

            Button {
                vm.batchStart(headless: true)
            } label: {
                Label("批量无窗口", systemImage: "terminal")
            }
            .buttonStyle(.bordered)
            .disabled(vm.selectedIds.isEmpty)

            Button {
                vm.batchStop(onlySelected: true)
            } label: {
                Label("批量停止", systemImage: "stop.fill")
            }
            .buttonStyle(.bordered)
            .disabled(vm.selectedIds.isEmpty)

            if let batchText = vm.batchStatusText {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(batchText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("取消") {
                        vm.cancelBatch()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
                .padding(.horizontal, 8)
            }

            Spacer()

            HStack(spacing: 12) {
                if vm.hostStats.headlessCount > 0 {
                    Label("无窗口 \(vm.hostStats.headlessCount)", systemImage: "eye.slash")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if vm.hostStats.runningCount > 0 {
                    Label("模拟器内存 \(vm.hostStats.totalEmulatorMemoryMB) MB", systemImage: "memorychip")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Label("本机 \(vm.hostStats.totalMemoryGB)GB RAM", systemImage: "desktopcomputer")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.6))
    }
}

// MARK: - Instance Row

private struct InstanceRowView: View {
    let instance: EmulatorInstance
    let isSelected: Bool
    @ObservedObject var vm: ManagerViewModel
    @LocalState private var isRowDropTargeted = false
    @LocalState private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            // Checkbox
            Button {
                vm.toggleSelection(instance.id)
            } label: {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.body)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .frame(width: 22)

            // Status Dot + Name
            HStack(spacing: 10) {
                statusDot
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(instance.config.displayName)
                            .font(.system(.body, weight: .semibold))
                            .lineLimit(1)
                        if !instance.profile.note.isEmpty {
                            Text(instance.profile.note)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                        if instance.hasStaleLocks && !instance.state.isRunning {
                            Image(systemName: "lock.trianglebadge.exclamationmark")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .help("存在残留锁文件，启动时会自动清理")
                        }
                    }
                    HStack(spacing: 6) {
                        Text(instance.config.avdId)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if instance.profile.useCustomRamdisk {
                            Text("ROOT")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.purple.opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
                                .foregroundStyle(.purple)
                        }
                    }
                }
            }
            .frame(minWidth: 210, maxWidth: .infinity, alignment: .leading)

            // Specs + Disk
            VStack(alignment: .leading, spacing: 3) {
                Text(instance.config.specsSummary)
                    .font(.subheadline)
                    .lineLimit(1)
                Text("磁盘占用 \(instance.formattedDiskUsage)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 175, alignment: .leading)

            // Port + Live Status
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(":\(instance.effectivePort)")
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                    Text(instance.state.statusLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(statusTextColor)
                }
                if let resourceText = liveResourceText {
                    Text(resourceText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if !instance.profile.autoLaunchPackage.isEmpty {
                    Text("自启：\(instance.profile.autoLaunchPackage)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: 165, alignment: .leading)

            // Quick Actions
            actionButtons
                .frame(width: 255, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isRowDropTargeted
                      ? Color.accentColor.opacity(0.14)
                      : (isHovered ? Color(nsColor: .controlBackgroundColor) : Color(nsColor: .controlBackgroundColor).opacity(0.65)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(
                    isRowDropTargeted
                        ? Color.accentColor
                        : (isSelected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08)),
                    lineWidth: isRowDropTargeted ? 2 : 1
                )
        )
        .onHover { hovering in
            isHovered = hovering
        }
        .onDrop(of: [.fileURL], isTargeted: $isRowDropTargeted) { providers in
            loadDroppedFileURLs(from: providers) { urls in
                vm.handleDroppedFiles(urls, specificTarget: instance)
            }
            return true
        }
    }

    @ViewBuilder
    private var statusDot: some View {
        switch instance.state {
        case .stopped:
            Circle().fill(Color.gray.opacity(0.45)).frame(width: 10, height: 10)
        case .starting, .stopping:
            ProgressView().controlSize(.small).frame(width: 12, height: 12)
        case .runningGUI:
            Circle().fill(Color.green).frame(width: 10, height: 10)
                .shadow(color: .green.opacity(0.6), radius: 3)
        case .runningHeadless:
            Circle().fill(Color.orange).frame(width: 10, height: 10)
                .shadow(color: .orange.opacity(0.6), radius: 3)
        }
    }

    private var statusTextColor: Color {
        switch instance.state {
        case .stopped: return .secondary
        case .starting, .stopping: return .blue
        case .runningGUI: return .green
        case .runningHeadless: return .orange
        }
    }

    private var liveResourceText: String? {
        switch instance.state {
        case .runningGUI(let pid, _, _, _, let cpu, let mem),
             .runningHeadless(let pid, _, _, _, let cpu, let mem):
            return String(format: "PID %d · %dMB · %.1f%% CPU", pid, mem, cpu)
        default:
            return nil
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        HStack(spacing: 6) {
            switch instance.state {
            case .stopped:
                Button("启动") {
                    vm.startInstance(instance, headless: false)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("无窗口") {
                    vm.startInstance(instance, headless: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("以后台无窗口模式 (-no-window) 启动")

                Button("克隆") {
                    vm.activeSheet = .createOrClone(defaultCloneSourceId: instance.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    vm.activeSheet = .edit(instance)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("修改参数设置")

            case .starting, .stopping:
                Button("强制结束") {
                    vm.stopInstance(instance, force: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

            case .runningGUI:
                Button("置顶") {
                    vm.focusInstance(instance)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("停止") {
                    vm.stopInstance(instance, force: false)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("切无窗口") {
                    vm.switchDisplayMode(instance, toHeadless: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("优雅关闭并保持同端口切为无窗口后台运行")

            case .runningHeadless:
                Button("切有窗口") {
                    vm.switchDisplayMode(instance, toHeadless: false)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
                .help("关闭无窗口进程并保持同端口重启为带窗口模式")

                Button("停止") {
                    vm.stopInstance(instance, force: false)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Menu {
                if instance.state.isRunning {
                    Button {
                        vm.restartInstance(instance)
                    } label: {
                        Label("重启模拟器", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Button {
                        vm.openADBTerminal(for: instance)
                    } label: {
                        Label("打开 ADB 终端", systemImage: "terminal")
                    }
                    Button {
                        vm.pickAndInstallAPK(for: instance)
                    } label: {
                        Label("安装 APK 到此台", systemImage: "shippingbox")
                    }
                    Button(role: .destructive) {
                        vm.stopInstance(instance, force: true)
                    } label: {
                        Label("强制结束进程", systemImage: "xmark.octagon")
                    }
                    Divider()
                }

                Button {
                    vm.activeSheet = .edit(instance)
                } label: {
                    Label("参数设置", systemImage: "slider.horizontal.3")
                }

                Button {
                    vm.activeSheet = .logs(instance)
                } label: {
                    Label("查看日志", systemImage: "doc.text.magnifyingglass")
                }

                Menu("生成独立应用图标") {
                    Button("生成到「应用程序」(/Applications)") {
                        vm.generateLauncherApp(for: instance, toDesktop: false)
                    }
                    Button("生成到「桌面」(Desktop)") {
                        vm.generateLauncherApp(for: instance, toDesktop: true)
                    }
                }

                Button {
                    vm.revealAVDInFinder(instance)
                } label: {
                    Label("在 Finder 中显示 AVD 目录", systemImage: "folder")
                }

                if !instance.state.isRunning {
                    Button {
                        vm.cleanLocks(for: instance)
                    } label: {
                        Label("清理残留锁文件", systemImage: "lock.open")
                    }
                    Divider()
                    Button(role: .destructive) {
                        vm.deleteCandidate = instance
                    } label: {
                        Label("删除模拟器", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .frame(width: 24)
        }
    }
}

private struct ToastBanner: View {
    let toast: ToastMessage
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
                .foregroundStyle(iconColor)
            Text(toast.text)
                .font(.subheadline)
                .lineLimit(2)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(iconColor.opacity(0.35), lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }

    private var iconName: String {
        switch toast.style {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private var iconColor: Color {
        switch toast.style {
        case .info: return .blue
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }
}

private func loadDroppedFileURLs(from providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
    let group = DispatchGroup()
    let lock = NSLock()
    var collected: [URL] = []

    for provider in providers {
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { continue }
        group.enter()
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            defer { group.leave() }
            if let data = item as? Data,
               let url = URL(dataRepresentation: data, relativeTo: nil) {
                lock.lock()
                collected.append(url)
                lock.unlock()
            } else if let url = item as? URL {
                lock.lock()
                collected.append(url)
                lock.unlock()
            }
        }
    }

    group.notify(queue: .main) {
        let urls = collected
        Task { @MainActor in
            completion(urls)
        }
    }
}
