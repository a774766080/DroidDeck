import DroidDeckCore
import SwiftUI
import UniformTypeIdentifiers

public struct MainWindowView: View {
    @ObservedObject var vm: ManagerViewModel
    @Binding var appearanceRaw: String
    @Environment(\.colorScheme) private var scheme

    @LocalState private var isDropTargeted = false
    @LocalState private var filter: InstanceFilter = .all
    @LocalState private var layoutMode: LayoutMode = .list

    public init(vm: ManagerViewModel, appearanceRaw: Binding<String>) {
        self.vm = vm
        self._appearanceRaw = appearanceRaw
    }

    private var appearance: AppAppearance {
        AppAppearance(rawValue: appearanceRaw) ?? .dark
    }

    private var displayedInstances: [EmulatorInstance] {
        vm.filteredInstances.filter { matchesFilter($0, filter: filter) }
    }

    private var allDisplayedSelected: Bool {
        let ids = Set(displayedInstances.map(\.id))
        return !ids.isEmpty && ids.isSubset(of: vm.selectedIds)
    }

    public var body: some View {
        Group {
            if let message = vm.profileError {
                ContentUnavailableView {
                    Label("已暂停配置写入", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(DeckTheme.amber)
                } description: {
                    Text(message).textSelection(.enabled)
                } actions: {
                    Button("重新读取配置") { vm.reloadFromDisk() }
                        .buttonStyle(DeckPrimaryButtonStyle())
                }
                .frame(minWidth: 960, minHeight: 600)
                .background(DeckTheme.canvasBackground(scheme))
            } else {
                managerShell
            }
        }
        .tint(DeckTheme.accent)
    }

    // MARK: - Root Shell (Sidebar + Main Stage)

    private var managerShell: some View {
        HStack(spacing: 0) {
            sidebarView
                .frame(width: 218)
                .background(DeckTheme.sidebarBackground(scheme))

            Rectangle()
                .fill(DeckTheme.subtleDivider(scheme))
                .frame(width: 1)

            VStack(spacing: 0) {
                topToolbar
                Rectangle()
                    .fill(DeckTheme.subtleDivider(scheme))
                    .frame(height: 1)
                mainContentArea
                Rectangle()
                    .fill(DeckTheme.subtleDivider(scheme))
                    .frame(height: 1)
                bottomBatchDock
            }
            .background(DeckTheme.canvasBackground(scheme))
        }
        .frame(minWidth: 1020, minHeight: 600)
        .overlay(alignment: .top) {
            if let toast = vm.toast {
                ToastBanner(toast: toast) {
                    vm.toast = nil
                }
                .padding(.top, 14)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay {
            if isDropTargeted {
                dropOverlay
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            loadDroppedFileURLs(from: providers) { urls in
                vm.handleDroppedFiles(urls, specificTarget: nil)
            }
            return true
        }
        .sheet(item: $vm.activeSheet) { sheet in
            Group {
                switch sheet {
                case .createOrClone(let sourceId):
                    CreateOrCloneSheet(vm: vm, initialCloneSourceId: sourceId)
                case .edit(let instance):
                    EditProfileSheet(vm: vm, instance: instance)
                case .logs(let instance):
                    LogViewerSheet(vm: vm, instance: instance)
                case .globalSettings:
                    GlobalSettingsSheet(vm: vm)
                case .imageCenter:
                    ImageCenterSheet(vm: vm)
                case .apkResults(let fileName, let results):
                    APKResultsSheet(fileName: fileName, results: results)
                }
            }
            .preferredColorScheme(appearance.colorScheme)
            .tint(DeckTheme.accent)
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
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: vm.toast)
    }

    // MARK: - Left Sidebar (MuMu Pro / BlueStacks Air Style)

    private var sidebarView: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Space for hidden titlebar traffic lights + brand header
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    BrandAppIconView(size: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("DroidDeck")
                            .font(.system(size: 15.5, weight: .bold, design: .rounded))
                        Text("安卓模拟器")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    vm.activeSheet = .createOrClone(defaultCloneSourceId: nil)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("新建 / 克隆设备")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(DeckPrimaryButtonStyle())
            }
            .padding(.top, 36)
            .padding(.horizontal, 14)
            .padding(.bottom, 16)

            // Filter Navigation
            VStack(alignment: .leading, spacing: 3) {
                Text("设备视图")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)

                ForEach(InstanceFilter.allCases) { item in
                    SidebarNavRow(
                        title: item.title,
                        icon: item.icon,
                        count: countForFilter(item),
                        isSelected: filter == item,
                        accentTint: tintForFilter(item)
                    ) {
                        filter = item
                    }
                }
            }
            .padding(.horizontal, 10)

            Rectangle()
                .fill(DeckTheme.subtleDivider(scheme))
                .frame(height: 1)
                .padding(.horizontal, 14)
                .padding(.vertical, 14)

            // Quick Tools
            VStack(alignment: .leading, spacing: 3) {
                Text("快捷工具")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)

                SidebarActionRow(
                    title: "系统镜像管理",
                    icon: "opticaldisc",
                    badgeText: vm.systemImages.isEmpty ? "待安装" : "\(vm.systemImages.count)",
                    badgeTint: vm.systemImages.isEmpty ? DeckTheme.amber : .secondary
                ) {
                    vm.activeSheet = .imageCenter
                }
                SidebarActionRow(title: "一键宫格排列", icon: "rectangle.grid.2x2") {
                    vm.arrangeWindows()
                }
                SidebarActionRow(title: "批量安装 APK", icon: "shippingbox") {
                    vm.pickAndInstallAPK()
                }
                SidebarActionRow(title: "全局与引擎设置", icon: "gearshape") {
                    vm.activeSheet = .globalSettings
                }
            }
            .padding(.horizontal, 10)

            Spacer(minLength: 12)

            // Host Resource Card
            hostResourceCard
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
        }
    }

    private var hostResourceCard: some View {
        let totalMB = max(1, vm.hostStats.totalMemoryGB * 1024)
        let ratio = min(1.0, Double(vm.hostStats.totalEmulatorMemoryMB) / Double(totalMB))

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("系统资源", systemImage: "cpu")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(vm.hostStats.runningCount)/\(vm.instances.count) 运行")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(vm.hostStats.runningCount > 0 ? DeckTheme.accent : .secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("模拟器内存")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(String(vm.hostStats.totalEmulatorMemoryMB)) MB / \(String(vm.hostStats.totalMemoryGB)) GB")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.primary)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(ratio > 0.7 ? AnyShapeStyle(DeckTheme.amber) : AnyShapeStyle(DeckTheme.brandGradient))
                            .frame(width: max(ratio > 0 ? 6 : 0, geo.size.width * ratio))
                    }
                }
                .frame(height: 5)
            }

            if vm.backgroundCount > 0 || vm.syncSourceID != nil {
                HStack(spacing: 6) {
                    if vm.backgroundCount > 0 {
                        DeckBadge("后台 \(vm.backgroundCount)", icon: "moon.zzz.fill", tint: DeckTheme.amber)
                    }
                    if vm.syncSourceID != nil {
                        DeckBadge("同步中", icon: "link", tint: DeckTheme.syncBlue, filled: true)
                    }
                }
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(DeckTheme.cardBackground(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(DeckTheme.border(scheme), lineWidth: 1)
        )
    }

    // MARK: - Top Toolbar

    private var topToolbar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(filter.title)
                        .font(.system(size: 16, weight: .bold))
                    Text("\(displayedInstances.count)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
                if let source = vm.syncSourceID {
                    HStack(spacing: 5) {
                        Circle().fill(DeckTheme.syncBlue).frame(width: 6, height: 6)
                        Text("手势同步激活中 · 主控 \(source)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(DeckTheme.syncBlue)
                    }
                } else {
                    Text("拖拽 .apk 到任意设备卡片或窗口即可直接安装")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            // Search bar
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField("搜索名称、ID、端口、备注...", text: $vm.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .frame(width: 195)
                if !vm.searchText.isEmpty {
                    Button {
                        vm.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(DeckTheme.elevatedSurface(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(DeckTheme.border(scheme), lineWidth: 1)
            )

            // List / Grid toggle
            HStack(spacing: 2) {
                viewModeButton(.list, icon: "list.bullet", tip: "列表视图")
                viewModeButton(.grid, icon: "square.grid.2x2", tip: "卡片网格视图")
            }
            .padding(3)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(DeckTheme.elevatedSurface(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(DeckTheme.border(scheme), lineWidth: 1)
            )

            // Appearance switcher (click to cycle dark -> light -> auto, no system dropdown arrow)
            Button {
                let all = AppAppearance.allCases
                if let idx = all.firstIndex(of: appearance) {
                    appearanceRaw = all[(idx + 1) % all.count].rawValue
                }
            } label: {
                Image(systemName: appearance.icon)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 28, height: 28)
                    .background(DeckTheme.elevatedSurface(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(DeckTheme.border(scheme), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("切换外观主题（当前：\(appearance.title)，点击切换）")

            // Refresh
            Button {
                Task { await vm.refreshAll() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12.5, weight: .medium))
                    .frame(width: 28, height: 28)
                    .background(DeckTheme.elevatedSurface(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(DeckTheme.border(scheme), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("刷新模拟器状态")
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private func viewModeButton(_ mode: LayoutMode, icon: String, tip: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                layoutMode = mode
            }
        } label: {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(layoutMode == mode ? Color.white : .secondary)
                .frame(width: 26, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(layoutMode == mode ? AnyShapeStyle(DeckTheme.brandGradient) : AnyShapeStyle(Color.clear))
                )
        }
        .buttonStyle(.plain)
        .help(tip)
    }

    // MARK: - Main Content Area

    @ViewBuilder
    private var mainContentArea: some View {
        if displayedInstances.isEmpty {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(DeckTheme.accent.opacity(0.10))
                        .frame(width: 74, height: 74)
                    Image(systemName: vm.instances.isEmpty ? "iphone.gen3" : "magnifyingglass")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(DeckTheme.accent)
                }
                Text(vm.instances.isEmpty ? "还没有安卓模拟器设备" : "当前筛选下没有匹配的模拟器")
                    .font(.system(size: 15, weight: .semibold))
                Text(vm.instances.isEmpty ? "点击下方按钮立即创建一台全新的 Android 7.1 设备" : "尝试切换左侧分组或清空搜索关键字")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                if vm.instances.isEmpty {
                    HStack(spacing: 10) {
                        if vm.systemImages.isEmpty {
                            Button {
                                vm.activeSheet = .imageCenter
                            } label: {
                                Label("下载 Android 7.1 系统镜像", systemImage: "arrow.down.circle.fill")
                            }
                            .buttonStyle(DeckPrimaryButtonStyle())
                        }
                        Button {
                            vm.activeSheet = .createOrClone(defaultCloneSourceId: nil)
                        } label: {
                            Label("新建一台模拟器", systemImage: "plus")
                        }
                        .buttonStyle(DeckPrimaryButtonStyle())
                    }
                    .padding(.top, 4)
                } else if filter != .all || !vm.searchText.isEmpty {
                    Button("查看全部设备") {
                        filter = .all
                        vm.searchText = ""
                    }
                    .buttonStyle(DeckSecondaryButtonStyle())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                if layoutMode == .list {
                    LazyVStack(spacing: 10) {
                        ForEach(displayedInstances) { instance in
                            InstanceCardRow(
                                instance: instance,
                                isSelected: vm.selectedIds.contains(instance.id),
                                vm: vm
                            )
                        }
                    }
                    .padding(18)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 270, maximum: 360), spacing: 14)],
                        spacing: 14
                    ) {
                        ForEach(displayedInstances) { instance in
                            InstanceGridTile(
                                instance: instance,
                                isSelected: vm.selectedIds.contains(instance.id),
                                vm: vm
                            )
                        }
                    }
                    .padding(18)
                }
            }
        }
    }

    // MARK: - Bottom Batch Action Dock

    private var bottomBatchDock: some View {
        HStack(spacing: 10) {
            Button {
                toggleSelectDisplayed()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: allDisplayedSelected ? "checkmark.square.fill" : "square")
                        .foregroundStyle(allDisplayedSelected ? DeckTheme.accent : .secondary)
                    Text(vm.selectedIds.isEmpty ? "全选" : "已选 \(vm.selectedIds.count) 台")
                        .font(.system(size: 12, weight: .semibold))
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            Button {
                vm.batchStart(headless: false)
            } label: {
                Label("批量启动", systemImage: "play.fill")
            }
            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            .disabled(vm.selectedIds.isEmpty)

            Button {
                vm.batchStart(headless: true)
            } label: {
                Label("批量后台", systemImage: "moon.zzz")
            }
            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
            .disabled(vm.selectedIds.isEmpty)

            Button {
                vm.batchStop(onlySelected: true)
            } label: {
                Label("批量停止", systemImage: "stop.fill")
            }
            .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: !vm.selectedIds.isEmpty))
            .disabled(vm.selectedIds.isEmpty)

            if let source = vm.syncSourceID {
                Button {
                    vm.stopSynchronization()
                } label: {
                    Label("停止同步", systemImage: "link.badge.plus")
                }
                .buttonStyle(DeckPrimaryButtonStyle(
                    compact: true,
                    tintGradient: LinearGradient(
                        colors: [DeckTheme.syncBlue, Color(red: 0.42, green: 0.34, blue: 0.96)],
                        startPoint: .leading, endPoint: .trailing
                    )
                ))
                .help("当前主控 · \(source)")
            } else {
                Menu {
                    let choices = vm.syncCandidates
                    if choices.count < 2 {
                        Text("请勾选至少两台已打开画面的模拟器")
                    } else {
                        Text("选择主控窗口 · 共 \(choices.count) 台")
                        ForEach(choices) { item in
                            Button("\(item.config.displayName) · :\(String(item.effectivePort))") {
                                vm.startSynchronization(from: item.id)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "link")
                            .font(.system(size: 11, weight: .semibold))
                        Text("手势同步")
                            .font(.system(size: 11.5, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(DeckTheme.border(scheme), lineWidth: 0.8)
                    )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("仅同步勾选窗口的左键点击和拖动，修改勾选会停止同步")
            }

            if let batchText = vm.batchStatusText {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(batchText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button("取消") {
                        vm.cancelBatch()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5, weight: .semibold))
                }
                .padding(.horizontal, 8)
            }

            Spacer()

            if vm.isWorking {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("处理中...")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(DeckTheme.sidebarBackground(scheme).opacity(0.7))
    }

    private var dropOverlay: some View {
        ZStack {
            DeckTheme.accent.opacity(0.14)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(DeckTheme.brandGradient)
                        .frame(width: 60, height: 60)
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(.white)
                }
                Text("松开鼠标，立即安装 APK")
                    .font(.system(size: 15, weight: .bold))
                Text("将安装至已勾选（或全部）运行中的模拟器")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 26)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(DeckTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [8]))
            )
            .shadow(color: .black.opacity(0.25), radius: 20, y: 8)
        }
        .allowsHitTesting(false)
    }

    // MARK: - Filter Helpers

    private func toggleSelectDisplayed() {
        let ids = Set(displayedInstances.map(\.id))
        if allDisplayedSelected {
            vm.selectedIds.subtract(ids)
        } else {
            vm.selectedIds.formUnion(ids)
        }
    }

    private func matchesFilter(_ item: EmulatorInstance, filter: InstanceFilter) -> Bool {
        switch filter {
        case .all:
            return true
        case .running:
            return item.state.isRunning || item.state.isBusy
        case .background:
            return item.state.isHeadless && !vm.playerOpen(item.id)
        case .stopped:
            return item.state == .stopped
        }
    }

    private func countForFilter(_ item: InstanceFilter) -> Int {
        vm.instances.filter { matchesFilter($0, filter: item) }.count
    }

    private func tintForFilter(_ item: InstanceFilter) -> Color {
        switch item {
        case .all: return DeckTheme.accent
        case .running: return DeckTheme.accent
        case .background: return DeckTheme.amber
        case .stopped: return .secondary
        }
    }
}

// MARK: - Sidebar Subviews

private struct SidebarNavRow: View {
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

private struct SidebarActionRow: View {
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

private struct InstanceCardRow: View {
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
                    if instance.profile.useCustomRamdisk {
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

private struct InstanceGridTile: View {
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
                if instance.profile.useCustomRamdisk {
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

private struct InstanceActionsBar: View {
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

                if instance.state == .stopped {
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

private struct ToastBanner: View {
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
