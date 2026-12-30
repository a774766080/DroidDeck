import DroidDeckCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Sidebar Subviews

struct SidebarNavRow: View {
    let title: String
    let icon: String
    let count: Int
    let isSelected: Bool
    let accentTint: Color
    let action: () -> Void
    @LocalState private var isHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? accentTint : .secondary)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.82))
                Spacer()
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isSelected ? accentTint : .secondary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule().fill(isSelected ? accentTint.opacity(0.16) : Color.primary.opacity(0.06))
                    )
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? (scheme == .dark ? Color.white.opacity(0.09) : Color.white)
                            : (isHovered ? Color.primary.opacity(0.045) : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected ? accentTint.opacity(0.32) : Color.clear, lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

struct SidebarActionRow: View {
    let title: String
    let icon: String
    var badgeText: String? = nil
    var badgeTint: Color = .secondary
    let action: () -> Void
    @LocalState private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.85))
                Spacer()
                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(badgeTint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(badgeTint.opacity(0.14), in: Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.06) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - List View Card Row

struct InstanceCardRow: View {
    let instance: EmulatorInstance
    let isSelected: Bool
    @ObservedObject var vm: ManagerViewModel
    @Environment(\.colorScheme) private var scheme
    @LocalState private var isRowDropTargeted = false
    @LocalState private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            // Checkbox
            Button {
                vm.toggleSelection(instance.id)
            } label: {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? DeckTheme.accent : .secondary.opacity(0.75))
            }
            .buttonStyle(.plain)
            .frame(width: 18)

            // Stylized Device Avatar
            DeviceAvatarView(state: avatarState, size: 40)

            // Identity + Badges (flexible width, never overflows)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(instance.config.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if vm.syncSourceID == instance.id {
                        DeckBadge("主控", icon: "link", tint: DeckTheme.syncBlue, filled: true)
                    }
                    if !instance.profile.note.isEmpty {
                        DeckBadge(instance.profile.note, tint: DeckTheme.accent)
                    }
                    if instance.profile.hasRootAccess {
                        DeckBadge("ROOT", tint: DeckTheme.purple)
                    }
                    if instance.hasStaleLocks && !instance.state.isRunning {
                        Image(systemName: "lock.trianglebadge.exclamationmark")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DeckTheme.amber)
                            .help("检测到锁文件，启动时由模拟器检查占用情况")
                    }
                }

                HStack(spacing: 6) {
                    Text(instance.config.avdId)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("·")
                        .foregroundStyle(.secondary.opacity(0.45))
                    Text(instance.config.specsSummary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("·")
                        .foregroundStyle(.secondary.opacity(0.45))
                    Text(instance.formattedDiskUsage)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

            // Live Status & Port Column (compact, single-line guaranteed)
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 7, height: 7)
                        Text(vm.status(instance))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(statusColor)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(instance.readOnly ? "—" : ":\(String(instance.effectivePort))")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .fixedSize(horizontal: true, vertical: false)

                if let resourceText = liveResourceText {
                    Text(resourceText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                } else if !instance.profile.autoLaunchPackage.isEmpty {
                    Text("自启 \(instance.profile.autoLaunchPackage)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary.opacity(0.85))
                        .lineLimit(1)
                        .frame(maxWidth: 160, alignment: .trailing)
                }
            }
            .layoutPriority(1)
            .fixedSize(horizontal: true, vertical: false)

            // Quick Actions (intrinsic size, buttons never wrap)
            InstanceActionsBar(instance: instance, vm: vm, compactGrid: false)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(instance.readOnly)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(
                    isRowDropTargeted
                        ? DeckTheme.accent.opacity(0.16)
                        : DeckTheme.cardBackground(scheme, hovered: isHovered, selected: isSelected)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(
                    isRowDropTargeted
                        ? DeckTheme.accent
                        : (vm.syncSourceID == instance.id
                            ? DeckTheme.syncBlue.opacity(0.65)
                            : DeckTheme.border(scheme, highlighted: isSelected)),
                    lineWidth: isRowDropTargeted ? 2 : 1
                )
        )
        .shadow(color: Color.black.opacity(scheme == .dark ? 0.18 : 0.04), radius: isHovered ? 8 : 3, y: 2)
        .onHover { isHovered = $0 }
        .onDrop(of: [.fileURL], isTargeted: $isRowDropTargeted) { providers in
            loadDroppedFileURLs(from: providers) { urls in
                vm.handleDroppedFiles(urls, specificTarget: instance)
            }
            return true
        }
    }

    private var avatarState: DeviceAvatarView.VisualState {
        if vm.syncSourceID == instance.id { return .syncMaster }
        switch instance.state {
        case .stopped: return .stopped
        case .starting, .stopping: return .busy
        case .runningGUI: return .activeWindow
        case .runningHeadless:
            return vm.playerOpen(instance.id) ? .activeWindow : .background
        }
    }

    private var statusColor: Color {
        if instance.readOnly { return DeckTheme.amber }
        switch instance.state {
        case .stopped: return .secondary
        case .starting, .stopping: return DeckTheme.syncBlue
        case .runningGUI: return DeckTheme.accent
        case .runningHeadless:
            return vm.playerOpen(instance.id) ? DeckTheme.accent : DeckTheme.amber
        }
    }

    private var liveResourceText: String? {
        switch instance.state {
        case .runningGUI(let pid, _, _, _, let cpu, let mem),
             .runningHeadless(let pid, _, _, _, let cpu, let mem):
            return String(format: "PID %d · %dMB · %.1f%%", pid, mem, cpu)
        default:
            return nil
        }
    }
}

// MARK: - Grid View Tile Card (MuMu Pro Grid Style)

struct InstanceGridTile: View {
    let instance: EmulatorInstance
    let isSelected: Bool
    @ObservedObject var vm: ManagerViewModel
    @Environment(\.colorScheme) private var scheme
    @LocalState private var isDropTargeted = false
    @LocalState private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Top bar: avatar + title + checkbox
            HStack(alignment: .top, spacing: 10) {
                DeviceAvatarView(state: avatarState, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(instance.config.displayName)
                        .font(.system(size: 13.5, weight: .bold))
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Circle().fill(statusColor).frame(width: 6.5, height: 6.5)
                        Text(vm.status(instance))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(statusColor)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Text(instance.readOnly ? "—" : ":\(String(instance.effectivePort))")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                Spacer(minLength: 4)
                Button {
                    vm.toggleSelection(instance.id)
                } label: {
                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 15))
                        .foregroundStyle(isSelected ? DeckTheme.accent : .secondary.opacity(0.75))
                }
                .buttonStyle(.plain)
            }

            // Spec & Tag strip
            HStack(spacing: 6) {
                DeckBadge(instance.config.specsSummary, tint: .secondary)
                if instance.profile.hasRootAccess {
                    DeckBadge("ROOT", tint: DeckTheme.purple)
                }
                if vm.syncSourceID == instance.id {
                    DeckBadge("主控", icon: "link", tint: DeckTheme.syncBlue, filled: true)
                } else if !instance.profile.note.isEmpty {
                    DeckBadge(instance.profile.note, tint: DeckTheme.accent)
                }
            }

            // Resource footer line
            HStack {
                Text(instance.config.avdId)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(resourceOrDiskText)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Rectangle()
                .fill(DeckTheme.subtleDivider(scheme))
                .frame(height: 1)

            // Bottom Actions
            InstanceActionsBar(instance: instance, vm: vm, compactGrid: true)
                .disabled(instance.readOnly)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    isDropTargeted
                        ? DeckTheme.accent.opacity(0.16)
                        : DeckTheme.cardBackground(scheme, hovered: isHovered, selected: isSelected)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(
                    isDropTargeted
                        ? DeckTheme.accent
                        : (vm.syncSourceID == instance.id
                            ? DeckTheme.syncBlue.opacity(0.65)
                            : DeckTheme.border(scheme, highlighted: isSelected)),
                    lineWidth: isDropTargeted ? 2 : 1
                )
        )
        .shadow(color: Color.black.opacity(scheme == .dark ? 0.20 : 0.05), radius: isHovered ? 10 : 4, y: 3)
        .onHover { isHovered = $0 }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            loadDroppedFileURLs(from: providers) { urls in
                vm.handleDroppedFiles(urls, specificTarget: instance)
            }
            return true
        }
    }

    private var avatarState: DeviceAvatarView.VisualState {
        if vm.syncSourceID == instance.id { return .syncMaster }
        switch instance.state {
        case .stopped: return .stopped
        case .starting, .stopping: return .busy
        case .runningGUI: return .activeWindow
        case .runningHeadless: return vm.playerOpen(instance.id) ? .activeWindow : .background
        }
    }

    private var statusColor: Color {
        if instance.readOnly { return DeckTheme.amber }
        switch instance.state {
        case .stopped: return .secondary
        case .starting, .stopping: return DeckTheme.syncBlue
        case .runningGUI: return DeckTheme.accent
        case .runningHeadless: return vm.playerOpen(instance.id) ? DeckTheme.accent : DeckTheme.amber
        }
    }

    private var resourceOrDiskText: String {
        switch instance.state {
        case .runningGUI(_, _, _, _, let cpu, let mem),
             .runningHeadless(_, _, _, _, let cpu, let mem):
            return String(format: "%dMB · %.1f%% CPU", mem, cpu)
        default:
            return "磁盘 \(instance.formattedDiskUsage)"
        }
    }
}

// MARK: - Shared Instance Action Controls

struct InstanceActionsBar: View {
    let instance: EmulatorInstance
    @ObservedObject var vm: ManagerViewModel
    let compactGrid: Bool

    var body: some View {
        HStack(spacing: 6) {
            if compactGrid { Spacer(minLength: 0) }
            switch instance.state {
            case .stopped:
                Button {
                    vm.startInstance(instance, headless: false)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10, weight: .bold))
                        Text("启动")
                    }
                }
                .buttonStyle(DeckPrimaryButtonStyle(compact: true))

                Button("后台") {
                    vm.startInstance(instance, headless: true)
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .help("以后台无窗口模式 (-no-window) 启动")

                Button("克隆") {
                    vm.activeSheet = .createOrClone(defaultCloneSourceId: instance.id)
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))

                Button {
                    vm.activeSheet = .edit(instance)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .help("修改参数设置")

            case .starting, .stopping:
                ProgressView().controlSize(.small)

            case .runningGUI:
                Button("置顶") {
                    vm.focusInstance(instance)
                }
                .buttonStyle(DeckPrimaryButtonStyle(compact: true))

                Button("停止") {
                    vm.stopInstance(instance, force: false)
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))

                Button("切后台") {
                    vm.switchDisplayMode(instance, toHeadless: true)
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .help("优雅关闭并保持同端口切为无窗口后台运行")

            case .runningHeadless:
                if instance.nativeEndpoint != nil {
                    Button {
                        vm.openNativePlayer(instance)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: vm.playerOpen(instance.id) ? "macwindow" : "play.rectangle.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(vm.playerOpen(instance.id) ? "置顶" : "打开画面")
                        }
                    }
                    .buttonStyle(DeckPrimaryButtonStyle(compact: true))
                } else {
                    Button("重启打开") {
                        vm.switchDisplayMode(instance, toHeadless: false)
                    }
                    .buttonStyle(DeckPrimaryButtonStyle(
                        compact: true,
                        tintGradient: LinearGradient(
                            colors: [DeckTheme.amber, Color(red: 0.88, green: 0.45, blue: 0.12)],
                            startPoint: .leading, endPoint: .trailing
                        )
                    ))
                    .help("重启该外部后台进程并打开播放窗口")
                }

                Button("停止") {
                    vm.stopInstance(instance, force: false)
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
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
                    Button {
                        vm.activeSheet = .fileTransfer(instance)
                    } label: {
                        Label("文件互传 / 共享目录", systemImage: "folder.badge.person.crop")
                    }
                    Button(role: .destructive) {
                        vm.stopInstance(instance, force: true)
                    } label: {
                        Label("强制结束进程", systemImage: "xmark.octagon")
                    }
                    Divider()
                }

                Button {
                    vm.setRootEnabled(!instance.profile.rootEnabled, for: instance)
                } label: {
                    Label(
                        instance.profile.rootEnabled
                            ? (instance.state.isRunning ? "关闭 Root 权限并重启" : "关闭 Root 权限")
                            : (instance.state.isRunning ? "开启 Root 权限 (Magisk) 并重启" : "开启 Root 权限 (Magisk)"),
                        systemImage: instance.profile.rootEnabled ? "shield.slash" : "shield.lefthalf.filled"
                    )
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

                if instance.state == .stopped {
                    Divider()
                    Button {
                        vm.compactDisk(for: instance)
                    } label: {
                        Label("一键磁盘瘦身（回收空间）", systemImage: "sparkles")
                    }
                    Button {
                        vm.exportBackup(for: instance)
                    } label: {
                        Label("导出实例备份 (.ddbackup)", systemImage: "archivebox")
                    }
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
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}

struct ToastBanner: View {
    let toast: ToastMessage
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: iconName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(iconColor)
            Text(toast.text)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(2)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThickMaterial, in: Capsule())
        .overlay(Capsule().stroke(iconColor.opacity(0.45), lineWidth: 1))
        .shadow(color: .black.opacity(0.24), radius: 14, y: 5)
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
        case .info: return DeckTheme.syncBlue
        case .success: return DeckTheme.accent
        case .warning: return DeckTheme.amber
        case .error: return DeckTheme.danger
        }
    }
}

func loadDroppedFileURLs(from providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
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
