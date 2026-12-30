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
                case .fileTransfer(let instance):
                    FileTransferSheet(vm: vm, instance: instance)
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
                SidebarActionRow(title: "导入实例备份", icon: "tray.and.arrow.down") {
                    vm.importBackup()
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
