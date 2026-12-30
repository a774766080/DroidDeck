import DroidDeckCore
import AppKit
import SwiftUI

// MARK: - Shared Sheet Header Chrome

private struct SheetHeader<Trailing: View>: View {
    let icon: String
    let title: String
    let subtitle: String?
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.colorScheme) private var scheme

    init(icon: String, title: String, subtitle: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(DeckTheme.brandGradient)
                    .frame(width: 34, height: 34)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(DeckTheme.sidebarBackground(scheme))
    }
}

// MARK: - Create or APFS Clone Sheet

public struct CreateOrCloneSheet: View {
    enum Mode: String, CaseIterable {
        case clone = "秒级克隆"
        case fresh = "新建纯净设备"
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var vm: ManagerViewModel

    @LocalState private var mode: Mode
    @LocalState private var selectedSourceId: String = ""
    @LocalState private var displayName: String = ""
    @LocalState private var avdId: String = ""
    @LocalState private var port: Int = 5558
    @LocalState private var selectedImageRelPath: String = ""
    @LocalState private var selectedPresetId: String = "std2g"
    @LocalState private var cpuCores: Int = 2
    @LocalState private var ramMB: Int = 2048
    @LocalState private var lcdWidth: Int = 720
    @LocalState private var lcdHeight: Int = 1280
    @LocalState private var lcdDensity: Int = 320
    @LocalState private var useCustomRamdisk: Bool = true
    @LocalState private var autoLaunchPackage: String = ""
    @LocalState private var errorText: String?
    @LocalState private var isSubmitting: Bool = false

    public init(vm: ManagerViewModel, initialCloneSourceId: String?) {
        self.vm = vm
        let defaultMode: Mode = (initialCloneSourceId != nil || !vm.instances.isEmpty) ? .clone : .fresh
        _mode = State(initialValue: defaultMode)
        _selectedSourceId = State(initialValue: initialCloneSourceId ?? vm.instances.first?.id ?? "")
        _port = State(initialValue: vm.nextSuggestedPort)
        _selectedImageRelPath = State(initialValue: vm.systemImages.first?.relativePath ?? "system-images/android-25/default/arm64-v8a/")
        _useCustomRamdisk = State(initialValue: FileManager.default.fileExists(atPath: vm.settings.defaultRamdiskPath))
        _autoLaunchPackage = State(initialValue: vm.settings.defaultAutoLaunchPackage)
    }

    private var selectedSource: EmulatorInstance? {
        vm.instances.first { $0.id == selectedSourceId }
    }

    public var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                icon: mode == .clone ? "doc.on.doc.fill" : "plus.app.fill",
                title: "新建 / 克隆模拟器",
                subtitle: mode == .clone ? "APFS 写时复制，秒级完成且几乎不额外占盘" : "从本地系统镜像初始化全新 Android 设备"
            ) {
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 230)
            }

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            Form {
                if mode == .clone {
                    cloneFormSection
                } else {
                    freshFormSection
                }

                if let errorText {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(DeckTheme.danger)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(DeckTheme.canvasBackground(scheme))

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            HStack {
                if mode == .clone {
                    Label("自动剔除锁文件与运行态缓存，克隆体完全独立", systemImage: "bolt.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(DeckSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(mode == .clone ? "开始克隆" : "立即创建") {
                    submit()
                }
                .buttonStyle(DeckPrimaryButtonStyle())
                .disabled(isSubmitting || (mode == .clone ? selectedSource == nil : vm.systemImages.isEmpty))
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(DeckTheme.sidebarBackground(scheme))
        }
        .frame(width: 600, height: mode == .clone ? 430 : 560)
        .onAppear { prefillSuggestedNames() }
        .onChange(of: selectedSourceId) { _, _ in prefillSuggestedNames() }
        .onChange(of: mode) { _, _ in
            errorText = nil
            prefillSuggestedNames()
        }
    }

    @ViewBuilder
    private var cloneFormSection: some View {
        Section("选择克隆源") {
            if vm.instances.isEmpty {
                Text("暂无可克隆的模拟器，请切换到「新建纯净设备」。")
                    .foregroundStyle(.secondary)
            } else {
                Picker("源模拟器", selection: $selectedSourceId) {
                    ForEach(vm.instances) { inst in
                        Text("\(inst.config.displayName) (\(inst.config.avdId))\(inst.state.isRunning ? " [运行中]" : "")")
                            .tag(inst.id)
                    }
                }
                if let src = selectedSource, src.state.isRunning {
                    Label("源模拟器正在运行，请先停止它再克隆，以免镜像写入冲突损坏。", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(DeckTheme.amber)
                }
            }
        }

        Section("新模拟器信息") {
            TextField("显示名称", text: $displayName)
            TextField("AVD ID（仅英文/数字/下划线）", text: $avdId)
            Stepper("首选端口：\(String(port))（偶数）", value: $port, in: 5554...5680, step: 2)
        }
    }

    @ViewBuilder
    private var freshFormSection: some View {
        Section("基本信息") {
            TextField("显示名称", text: $displayName)
            TextField("AVD ID（仅英文/数字/下划线）", text: $avdId)
            Stepper("首选端口：\(String(port))（偶数）", value: $port, in: 5554...5680, step: 2)

            if vm.systemImages.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(DeckTheme.amber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("未找到可用的 Android 系统镜像")
                            .font(.system(size: 12, weight: .semibold))
                        Text("可一键从 Google 官方源下载 Android 7.1.1（约 294 MB）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("前往下载") {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            vm.activeSheet = .imageCenter
                        }
                    }
                    .buttonStyle(DeckPrimaryButtonStyle(compact: true))
                }
                .padding(.vertical, 4)
            } else {
                Picker("系统镜像", selection: $selectedImageRelPath) {
                    ForEach(vm.systemImages) { img in
                        Text(img.displayName).tag(img.relativePath)
                    }
                }
            }
        }

        Section("硬件档位预设") {
            HStack(spacing: 10) {
                ForEach(HardwarePreset.presets) { preset in
                    let active = selectedPresetId == preset.id
                    Button {
                        selectedPresetId = preset.id
                        cpuCores = preset.cpuCores
                        ramMB = preset.ramMB
                        lcdWidth = preset.width
                        lcdHeight = preset.height
                        lcdDensity = preset.dpi
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(preset.title)
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(active ? DeckTheme.accent : .primary)
                                Spacer()
                                if active {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(DeckTheme.accent)
                                }
                            }
                            Text(preset.subtitle)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(active ? DeckTheme.accent.opacity(0.14) : DeckTheme.elevatedSurface(scheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(active ? DeckTheme.accent : DeckTheme.border(scheme), lineWidth: active ? 1.5 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Stepper("CPU 核数：\(cpuCores) 核", value: $cpuCores, in: 1...8)
            Stepper("内存大小：\(String(ramMB)) MB", value: $ramMB, in: 512...8192, step: 512)
        }

        Section("常用定制") {
            Toggle("挂载默认 Root 镜像", isOn: $useCustomRamdisk)
                .disabled(vm.settings.defaultRamdiskPath.isEmpty)
            TextField("启动后自启 App 包名（留空不自启）", text: $autoLaunchPackage)
        }
    }

    private func prefillSuggestedNames() {
        port = vm.nextSuggestedPort
        let existingIds = Set(vm.instances.map(\.config.avdId))
        let existingNames = Set(vm.instances.map(\.config.displayName))
        if mode == .clone, let src = selectedSource {
            let suggestion = AVDStore.suggestClonedInstanceNames(
                sourceDisplayName: src.config.displayName,
                sourceAvdId: src.config.avdId,
                existingIds: existingIds,
                existingDisplayNames: existingNames
            )
            displayName = suggestion.displayName
            avdId = suggestion.avdId
        } else {
            let suggestion = AVDStore.suggestNewInstanceNames(
                existingIds: existingIds,
                existingDisplayNames: existingNames
            )
            displayName = suggestion.displayName
            avdId = suggestion.avdId
        }
    }

    private func submit() {
        errorText = nil
        let cleanId = AVDStore.sanitizeAvdId(avdId.trimmingCharacters(in: .whitespacesAndNewlines))
        let cleanName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else {
            errorText = "请填写有效的 AVD ID（字母、数字、下划线）"
            return
        }
        guard !cleanName.isEmpty else {
            errorText = "请填写显示名称"
            return
        }

        isSubmitting = true
        if mode == .clone {
            guard let src = selectedSource else {
                isSubmitting = false
                return
            }
            Task {
                do {
                    try await vm.cloneAVD(
                        source: src,
                        newAvdId: cleanId,
                        newDisplayName: cleanName,
                        newPort: port
                    )
                    dismiss()
                } catch {
                    errorText = error.localizedDescription
                    isSubmitting = false
                }
            }
        } else {
            let img = vm.systemImages.first { $0.relativePath == selectedImageRelPath }
            let target = "android-\(img?.apiLevel ?? 25)"
            let config = AVDConfig(
                avdId: cleanId,
                displayName: cleanName,
                abiType: img?.abi ?? "arm64-v8a",
                cpuArch: (img?.abi.contains("arm64") ?? true) ? "arm64" : "x86_64",
                cpuCores: cpuCores,
                ramMB: ramMB,
                lcdWidth: lcdWidth,
                lcdHeight: lcdHeight,
                lcdDensity: lcdDensity,
                gpuMode: "host",
                systemImageRelPath: selectedImageRelPath,
                target: target,
                enforceKeycodeForwarding: true,
                pauseWhenMinimized: false
            )
            let profile = InstanceProfile(
                avdId: cleanId,
                preferredPort: port,
                useCustomRamdisk: useCustomRamdisk,
                customRamdiskPath: useCustomRamdisk ? vm.settings.defaultRamdiskPath : "",
                autoLaunchPackage: autoLaunchPackage.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            do {
                try vm.createNewAVD(config: config, profile: profile)
                dismiss()
            } catch {
                errorText = error.localizedDescription
                isSubmitting = false
            }
        }
    }
}

// MARK: - Edit Profile Sheet

public struct EditProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var vm: ManagerViewModel
    let original: EmulatorInstance

    @LocalState private var config: AVDConfig
    @LocalState private var profile: InstanceProfile
    @LocalState private var errorText: String?

    public init(vm: ManagerViewModel, instance: EmulatorInstance) {
        self.vm = vm
        self.original = instance
        _config = State(initialValue: instance.config)
        _profile = State(initialValue: instance.profile)
    }

    public var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                icon: "slider.horizontal.3",
                title: "设备参数 · \(original.config.displayName)",
                subtitle: "AVD ID: \(original.config.avdId)"
            ) {
                if original.state.isRunning {
                    DeckBadge("重启后生效", icon: "arrow.triangle.2.circlepath", tint: DeckTheme.amber)
                }
            }

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            Form {
                Section("基本与端口") {
                    TextField("显示名称", text: $config.displayName)
                    TextField("备注标签（可选）", text: $profile.note)
                    Stepper("首选端口：\(String(profile.preferredPort))（ADB: emulator-\(String(profile.preferredPort))）",
                            value: $profile.preferredPort, in: 5554...5680, step: 2)
                }

                Section("性能与显示") {
                    Stepper("CPU 核数：\(String(config.cpuCores)) 核", value: $config.cpuCores, in: 1...8)
                    Stepper("内存大小：\(String(config.ramMB)) MB", value: $config.ramMB, in: 512...8192, step: 256)

                    Menu("套用分辨率预设（当前 \(String(config.lcdWidth))×\(String(config.lcdHeight)) @ \(String(config.lcdDensity))dpi）") {
                        ForEach(ResolutionPreset.presets) { p in
                            Button(p.label) {
                                config.lcdWidth = p.width
                                config.lcdHeight = p.height
                                config.lcdDensity = p.dpi
                            }
                        }
                    }

                    HStack {
                        TextField("宽", value: $config.lcdWidth, format: .number)
                            .frame(width: 80)
                        Text("×")
                        TextField("高", value: $config.lcdHeight, format: .number)
                            .frame(width: 80)
                        Text("DPI")
                        TextField("DPI", value: $config.lcdDensity, format: .number)
                            .frame(width: 70)
                    }

                    Picker("GPU 渲染模式", selection: $config.gpuMode) {
                        Text("host（硬件加速 · 推荐）").tag("host")
                        Text("auto（自动）").tag("auto")
                        Text("swiftshader_indirect（软件兼容）").tag("swiftshader_indirect")
                    }
                }

                Section("Root 镜像与启动行为") {
                    Toggle("挂载自定义 Root Ramdisk", isOn: $profile.useCustomRamdisk)
                    if profile.useCustomRamdisk {
                        HStack {
                            TextField("Ramdisk 路径", text: $profile.customRamdiskPath)
                            Button("选择...") {
                                let panel = NSOpenPanel()
                                panel.canChooseDirectories = false
                                panel.allowsMultipleSelection = false
                                if panel.runModal() == .OK, let url = panel.url {
                                    profile.customRamdiskPath = url.path
                                }
                            }
                        }
                    }
                    TextField("启动就绪后自动打开 App 包名", text: $profile.autoLaunchPackage)
                    Toggle("开启 macOS 键位转发（快捷键/Ctrl）", isOn: $config.enforceKeycodeForwarding)
                    Toggle("使用原生播放窗口（下次启动生效）", isOn: Binding(
                        get: { profile.useNativeWindow ?? true },
                        set: { profile.useNativeWindow = $0 }
                    ))
                    Toggle("关闭模拟器声音 (-no-audio)", isOn: $profile.noAudio)
                    Toggle("跳过开机动画 (-no-boot-anim)", isOn: $profile.noBootAnim)
                    Toggle("禁用快照 (-no-snapshot)", isOn: $profile.noSnapshot)
                    Toggle("最小化时不暂停模拟", isOn: Binding(
                        get: { !config.pauseWhenMinimized },
                        set: { config.pauseWhenMinimized = !$0 }
                    ))
                    TextField("额外启动参数（可选，如 -show-kernel）", text: $profile.extraArgs)
                }

                if let errorText {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(DeckTheme.danger)
                        .font(.caption)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(DeckTheme.canvasBackground(scheme))

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(DeckSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("保存配置") {
                    profile.useKeycodeForwarding = config.enforceKeycodeForwarding
                    do {
                        try vm.saveEditedInstance(
                            config: config,
                            profile: profile,
                            avdDirPath: original.avdDirPath
                        )
                        dismiss()
                    } catch {
                        errorText = error.localizedDescription
                    }
                }
                .buttonStyle(DeckPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(DeckTheme.sidebarBackground(scheme))
        }
        .frame(width: 600, height: 640)
    }
}

// MARK: - Live Log Viewer Sheet

public struct LogViewerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var vm: ManagerViewModel
    let instance: EmulatorInstance

    @LocalState private var logText: String = ""
    @LocalState private var filterText: String = ""
    @LocalState private var autoRefresh: Bool = true
    @LocalState private var logURL: URL = URL(fileURLWithPath: "/dev/null")

    public init(vm: ManagerViewModel, instance: EmulatorInstance) {
        self.vm = vm
        self.instance = instance
    }

    private var displayedText: String {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return logText }
        return logText
            .components(separatedBy: .newlines)
            .filter { $0.lowercased().contains(q) }
            .joined(separator: "\n")
    }

    public var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                icon: "doc.text.magnifyingglass",
                title: "运行日志 · \(instance.config.displayName)",
                subtitle: logURL.path
            ) {
                HStack(spacing: 8) {
                    TextField("过滤关键字", text: $filterText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                    Toggle("自动刷新", isOn: $autoRefresh)
                        .toggleStyle(.checkbox)
                    Button("清空") {
                        try? vm.toolbox.clearLog(url: logURL)
                        reloadLog()
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    Button("定位") {
                        NSWorkspace.shared.activateFileViewerSelecting([logURL])
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                }
            }

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            ScrollView {
                Text(displayedText)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Color(red: 0.85, green: 0.90, blue: 0.92))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .background(Color(red: 0.06, green: 0.072, blue: 0.09))

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            HStack {
                Button("手动刷新") { reloadLog() }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(DeckPrimaryButtonStyle(compact: true))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(DeckTheme.sidebarBackground(scheme))
        }
        .frame(width: 760, height: 520)
        .onAppear {
            logURL = vm.toolbox.resolveLogFileURL(for: instance, settings: vm.settings)
            reloadLog()
        }
        .task(id: autoRefresh) {
            while autoRefresh && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                reloadLog()
            }
        }
    }

    private func reloadLog() {
        logText = vm.toolbox.readLogTail(url: logURL)
    }
}

// MARK: - Global Settings Sheet

public struct GlobalSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var vm: ManagerViewModel
    @LocalState private var draft: GlobalSettings
    @LocalState private var axTrusted: Bool = WindowArranger.isAccessibilityTrusted(prompt: false)

    public init(vm: ManagerViewModel) {
        self.vm = vm
        _draft = State(initialValue: vm.settings)
    }

    private var sdkReport: SDKEnvironmentReport {
        SDKEnvironmentChecker.inspect(settings: draft, runtime: vm.runtime)
    }

    public var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                icon: "gearshape.fill",
                title: "全局与引擎设置",
                subtitle: "管理模拟器引擎、系统镜像存储与宫格排列规则"
            )

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            Form {
                Section("引擎状态") {
                    HStack {
                        Label(
                            vm.runtime.isBundled ? "已启用内置引擎（Google Emulator + ADB）" : "使用外部 Android SDK",
                            systemImage: vm.runtime.isBundled ? "checkmark.seal.fill" : "shippingbox"
                        )
                        .foregroundStyle(vm.runtime.isBundled ? DeckTheme.accent : .primary)
                        Spacer()
                        DeckBadge(vm.runtime.kind.rawValue, tint: vm.runtime.isBundled ? DeckTheme.accent : .secondary)
                    }
                    Text("已发现 \(vm.systemImages.count) 个本地系统镜像 · 默认下载目录：\(vm.imageDownloadRoot)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Section("外部 SDK 兼容与默认配置") {
                    TextField("外部 Android SDK 路径（可选回退）", text: $draft.sdkRoot)
                    TextField("默认 Root Ramdisk 镜像", text: $draft.defaultRamdiskPath)
                    TextField("新建默认自启 App 包名", text: $draft.defaultAutoLaunchPackage)
                    Toggle("启用原生播放窗口（内置引擎前台启动需要）", isOn: $draft.nativePlayerEnabled)
                }

                Section("运行环境检查") {
                    Label(sdkReport.isReady ? "模拟器引擎与 ADB 已就绪" : "发现环境问题",
                          systemImage: sdkReport.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(sdkReport.isReady ? DeckTheme.accent : DeckTheme.amber)
                    if sdkReport.issues.isEmpty {
                        Text("启动和重启前会检查镜像、Root Ramdisk 和实例所在磁盘的可用空间（至少 5 GB）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(sdkReport.issues, id: \.self) { issue in
                            Text(issue)
                                .font(.caption)
                                .foregroundStyle(DeckTheme.danger)
                                .textSelection(.enabled)
                        }
                    }
                }

                Section("多开与宫格排列") {
                    Stepper("批量启动间隔：\(draft.batchLaunchIntervalSeconds) 秒",
                            value: $draft.batchLaunchIntervalSeconds, in: 1...30)
                    Stepper("宫格排列列数：\(draft.gridColumns) 列",
                            value: $draft.gridColumns, in: 1...6)
                    Stepper("宫格单窗推荐宽度：\(draft.gridWindowWidth) px",
                            value: $draft.gridWindowWidth, in: 240...720, step: 20)
                    Stepper("窗口间距：\(draft.gridGap) px",
                            value: $draft.gridGap, in: 4...40, step: 4)
                }

                Section("macOS 辅助功能权限（排列 Qt 窗口所需，原生窗口无需权限）") {
                    HStack {
                        Label(
                            axTrusted ? "已授权，可直接移动与缩放外部 Qt 窗口" : "未授权（原生播放窗口不受影响）",
                            systemImage: axTrusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill"
                        )
                        .foregroundStyle(axTrusted ? DeckTheme.accent : DeckTheme.amber)
                        Spacer()
                        if !axTrusted {
                            Button("打开系统设置") {
                                _ = WindowArranger.isAccessibilityTrusted(prompt: true)
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        }
                        Button("重检") {
                            axTrusted = WindowArranger.isAccessibilityTrusted(prompt: false)
                        }
                    }
                }

            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(DeckTheme.canvasBackground(scheme))

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(DeckSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    try? vm.saveGlobalSettings(draft)
                    dismiss()
                }
                .buttonStyle(DeckPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(DeckTheme.sidebarBackground(scheme))
        }
        .frame(width: 590, height: 540)
    }
}

// MARK: - Batch APK Results Sheet

public struct APKResultsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let fileName: String
    let results: [APKInstallResult]

    public var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                icon: "shippingbox.fill",
                title: "APK 安装结果",
                subtitle: fileName
            )

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            List(results) { item in
                HStack(spacing: 10) {
                    Image(systemName: item.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(item.success ? DeckTheme.accent : DeckTheme.danger)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.displayName).font(.system(size: 13, weight: .semibold))
                        Text(item.message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        if let details = item.details {
                            DisclosureGroup("ADB 原始输出") {
                                Text(details).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            }
                            .font(.caption)
                        }
                    }
                }
                .padding(.vertical, 3)
            }
            .scrollContentBackground(.hidden)
            .background(DeckTheme.canvasBackground(scheme))

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            HStack {
                Spacer()
                Button("确定") { dismiss() }
                    .buttonStyle(DeckPrimaryButtonStyle())
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(DeckTheme.sidebarBackground(scheme))
        }
        .frame(width: 480, height: 340)
    }
}

// MARK: - Google Official System Image Center Sheet

public struct ImageCenterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var vm: ManagerViewModel
    @LocalState private var acceptedLicense: Bool = true

    public init(vm: ManagerViewModel) {
        self.vm = vm
    }

    public var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                icon: "opticaldisc.fill",
                title: "系统镜像管理",
                subtitle: "自动复用本地镜像，缺失时直接从 Google 官方源高速拉取并校验"
            ) {
                Button {
                    vm.loadImageCatalog(force: true)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                        Text("刷新列表")
                    }
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(vm.isLoadingCatalog)
            }

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            VStack(spacing: 12) {
                // Bundled engine status banner
                HStack(spacing: 10) {
                    Image(systemName: vm.runtime.isBundled ? "checkmark.seal.fill" : "info.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(vm.runtime.isBundled ? DeckTheme.accent : DeckTheme.syncBlue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(vm.runtime.isBundled
                             ? "内置模拟器引擎与 ADB 已就绪，仅需下载 Android 系统镜像即可开箱使用"
                             : "当前使用外部 SDK 引擎（打包安装后将自动启用内置引擎）")
                            .font(.system(size: 12, weight: .semibold))
                        Text("本机已安装 \(vm.systemImages.count) 个镜像 · 下载将保存至 \(vm.imageDownloadRoot)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(11)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(DeckTheme.cardBackground(scheme))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(DeckTheme.border(scheme), lineWidth: 1)
                )

                if let error = vm.imageInstallError {
                    HStack {
                        ScrollView {
                            Text(error).font(.caption).foregroundStyle(DeckTheme.danger).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 58)
                        Button("关闭提示") { vm.imageInstallError = nil }
                    }
                }
                // Active download progress banner
                if let progress = vm.imageDownload {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(vm.cancellingDownload ? "正在取消，等待清理临时文件…" : progress.stage)
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Text("\(Int((progress.fraction * 100).rounded()))%")
                                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(DeckTheme.accent)
                            Button("取消") {
                                vm.cancelImageDownload()
                            }
                            .disabled(vm.cancellingDownload)
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                        }
                        ProgressView(value: progress.fraction, total: 1.0)
                            .tint(DeckTheme.accent)
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(DeckTheme.accent.opacity(0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(DeckTheme.accent.opacity(0.35), lineWidth: 1)
                    )
                }

                // Catalog list
                if vm.isLoadingCatalog && vm.remoteImages.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在从 Google 官方仓库获取 ARM64 系统镜像清单...")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = vm.catalogError, vm.remoteImages.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 30))
                            .foregroundStyle(DeckTheme.amber)
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("重试拉取") {
                            vm.loadImageCatalog(force: true)
                        }
                        .buttonStyle(DeckPrimaryButtonStyle(compact: true))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(vm.remoteImages) { img in
                                imageCatalogRow(img)
                            }
                        }
                    }
                }
            }
            .padding(16)
            .background(DeckTheme.canvasBackground(scheme))

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            HStack {
                Toggle("我同意下载的镜像遵守 Google Android SDK 许可协议", isOn: $acceptedLicense)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(DeckSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(DeckTheme.sidebarBackground(scheme))
        }
        .frame(width: 650, height: 530)
        .onAppear {
            vm.loadImageCatalog()
        }
    }

    private func imageCatalogRow(_ img: RemoteSystemImage) -> some View {
        let installed = vm.isImageInstalled(img)
        let isDownloadingThis = vm.imageDownload?.packagePath == img.packagePath

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(installed ? DeckTheme.accent.opacity(0.16) : Color.primary.opacity(0.06))
                    .frame(width: 38, height: 38)
                Image(systemName: installed ? "checkmark.circle.fill" : "opticaldisc")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(installed ? DeckTheme.accent : .secondary)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(img.displayName)
                        .font(.system(size: 13, weight: .semibold))
                    if img.recommended {
                        DeckBadge("推荐", tint: DeckTheme.accent, filled: true)
                    }
                    if installed {
                        DeckBadge("已安装", tint: DeckTheme.accent)
                    }
                }
                Text("\(img.packagePath) · 修订 r\(img.revision) · 压缩包 \(img.formattedSize)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isDownloadingThis {
                ProgressView().controlSize(.small)
            } else if installed {
                Button("重新下载") {
                    vm.downloadSystemImage(img)
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(!acceptedLicense || vm.imageDownload != nil)
            } else {
                Button {
                    vm.downloadSystemImage(img)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.circle.fill")
                        Text("下载安装")
                    }
                }
                .buttonStyle(DeckPrimaryButtonStyle(compact: true))
                .disabled(!acceptedLicense || vm.imageDownload != nil)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(DeckTheme.cardBackground(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(img.recommended ? DeckTheme.accent.opacity(0.32) : DeckTheme.border(scheme), lineWidth: 1)
        )
    }
}
