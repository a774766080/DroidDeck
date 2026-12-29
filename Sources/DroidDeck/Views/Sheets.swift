import DroidDeckCore
import AppKit
import SwiftUI

// MARK: - Create or APFS Clone Sheet

public struct CreateOrCloneSheet: View {
    enum Mode: String, CaseIterable {
        case clone = "秒级克隆现有模拟器"
        case fresh = "新建纯净模拟器"
    }

    @Environment(\.dismiss) private var dismiss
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
    @LocalState private var autoLaunchPackage: String = "com.nx.nxprojit"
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
            HStack {
                Text("新建 / 克隆模拟器")
                    .font(.headline)
                Spacer()
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 320)
            }
            .padding()

            Divider()

            Form {
                if mode == .clone {
                    cloneFormSection
                } else {
                    freshFormSection
                }

                if let errorText {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                if mode == .clone {
                    Label("使用 APFS 写时复制，秒级克隆且初始几乎不占额外空间", systemImage: "bolt.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(mode == .clone ? "开始克隆" : "立即创建") {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSubmitting || (mode == .clone && selectedSource == nil))
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 560, height: mode == .clone ? 400 : 520)
        .onAppear {
            prefillSuggestedNames()
        }
        .onChange(of: selectedSourceId) { _, _ in
            prefillSuggestedNames()
        }
        .onChange(of: mode) { _, _ in
            errorText = nil
            prefillSuggestedNames()
        }
    }

    @ViewBuilder
    private var cloneFormSection: some View {
        Section("选择克隆源") {
            if vm.instances.isEmpty {
                Text("暂无可克隆的模拟器，请切换到「新建纯净模拟器」。")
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
                        .foregroundStyle(.orange)
                }
            }
        }

        Section("新模拟器信息") {
            TextField("显示名称", text: $displayName)
            TextField("AVD ID（仅英文/数字/下划线）", text: $avdId)
            Stepper("固定端口：\(port)（偶数）", value: $port, in: 5554...5680, step: 2)
        }
    }

    @ViewBuilder
    private var freshFormSection: some View {
        Section("基本信息") {
            TextField("显示名称", text: $displayName)
            TextField("AVD ID（仅英文/数字/下划线）", text: $avdId)
            Stepper("固定端口：\(port)（偶数）", value: $port, in: 5554...5680, step: 2)

            if vm.systemImages.isEmpty {
                Text("未在 \(vm.settings.sdkRoot)/system-images 找到系统镜像")
                    .foregroundStyle(.red)
                    .font(.caption)
            } else {
                Picker("系统镜像", selection: $selectedImageRelPath) {
                    ForEach(vm.systemImages) { img in
                        Text(img.displayName).tag(img.relativePath)
                    }
                }
            }
        }

        Section("硬件档位预设") {
            HStack(spacing: 8) {
                ForEach(HardwarePreset.presets) { preset in
                    Button {
                        selectedPresetId = preset.id
                        cpuCores = preset.cpuCores
                        ramMB = preset.ramMB
                        lcdWidth = preset.width
                        lcdHeight = preset.height
                        lcdDensity = preset.dpi
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.title).font(.caption.weight(.semibold))
                            Text(preset.subtitle).font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(selectedPresetId == preset.id ? Color.accentColor.opacity(0.15) : Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(selectedPresetId == preset.id ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Stepper("CPU 核数：\(cpuCores) 核", value: $cpuCores, in: 1...8)
            Stepper("内存大小：\(ramMB) MB", value: $ramMB, in: 512...8192, step: 512)
        }

        Section("常用定制") {
            Toggle("挂载默认 Root 镜像 (\(URL(fileURLWithPath: vm.settings.defaultRamdiskPath).lastPathComponent))", isOn: $useCustomRamdisk)
            TextField("启动后自启 App 包名（留空不自启）", text: $autoLaunchPackage)
        }
    }

    private func prefillSuggestedNames() {
        port = vm.nextSuggestedPort
        if mode == .clone, let src = selectedSource {
            displayName = "\(src.config.displayName) \(port)"
            avdId = AVDStore.sanitizeAvdId("\(src.config.avdId)_\(port)")
        } else {
            displayName = "安卓 7.1 模拟器 \(port)"
            avdId = "LR_Android71_\(port)"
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
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("参数设置 · \(original.config.displayName)")
                        .font(.headline)
                    Text("AVD ID: \(original.config.avdId)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if original.state.isRunning {
                    Text("运行中修改需重启生效")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .padding()

            Divider()

            Form {
                Section("基本与端口") {
                    TextField("显示名称", text: $config.displayName)
                    TextField("备注标签（可选）", text: $profile.note)
                    Stepper("固定端口：\(profile.preferredPort)（ADB: emulator-\(profile.preferredPort)）",
                            value: $profile.preferredPort, in: 5554...5680, step: 2)
                }

                Section("性能与显示") {
                    Stepper("CPU 核数：\(config.cpuCores) 核", value: $config.cpuCores, in: 1...8)
                    Stepper("内存大小：\(config.ramMB) MB", value: $config.ramMB, in: 512...8192, step: 256)

                    Menu("套用分辨率预设（当前 \(config.lcdWidth)×\(config.lcdHeight) @ \(config.lcdDensity)dpi）") {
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
                    Text(errorText).foregroundStyle(.red).font(.caption)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("取消") { dismiss() }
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
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 580, height: 610)
    }
}

// MARK: - Live Log Viewer Sheet

public struct LogViewerSheet: View {
    @Environment(\.dismiss) private var dismiss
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
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("运行日志 · \(instance.config.displayName)")
                        .font(.headline)
                    Text(logURL.path)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                TextField("过滤关键字", text: $filterText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 160)
                Toggle("自动刷新", isOn: $autoRefresh)
                    .toggleStyle(.checkbox)
                Button("清空") {
                    try? vm.toolbox.clearLog(url: logURL)
                    reloadLog()
                }
                Button("定位文件") {
                    NSWorkspace.shared.activateFileViewerSelecting([logURL])
                }
            }
            .padding()

            Divider()

            ScrollView {
                Text(displayedText)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color(nsColor: .textBackgroundColor))

            Divider()

            HStack {
                Button("手动刷新") { reloadLog() }
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()
        }
        .frame(width: 720, height: 500)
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
    @ObservedObject var vm: ManagerViewModel
    @LocalState private var draft: GlobalSettings
    @LocalState private var axTrusted: Bool = WindowArranger.isAccessibilityTrusted(prompt: false)

    public init(vm: ManagerViewModel) {
        self.vm = vm
        _draft = State(initialValue: vm.settings)
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("全局设置")
                    .font(.headline)
                Spacer()
            }
            .padding()

            Divider()

            Form {
                Section("Android SDK 与默认配置") {
                    TextField("Android SDK 路径", text: $draft.sdkRoot)
                    TextField("默认 Root Ramdisk 镜像", text: $draft.defaultRamdiskPath)
                    TextField("新建默认自启 App 包名", text: $draft.defaultAutoLaunchPackage)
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

                Section("macOS 辅助功能权限（实时宫格排列所需）") {
                    HStack {
                        Label(
                            axTrusted ? "已授权，可直接移动与缩放模拟器窗口" : "未授权（仅能预设下次启动位置）",
                            systemImage: axTrusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill"
                        )
                        .foregroundStyle(axTrusted ? .green : .orange)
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

            Divider()

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    try? vm.saveGlobalSettings(draft)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 560, height: 470)
    }
}

// MARK: - Batch APK Results Sheet

public struct APKResultsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let fileName: String
    let results: [APKInstallResult]

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("APK 批量安装结果 · \(fileName)")
                    .font(.headline)
                Spacer()
            }
            .padding()

            Divider()

            List(results) { item in
                HStack {
                    Image(systemName: item.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(item.success ? .green : .red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.displayName).font(.body.weight(.medium))
                        Text(item.message).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("确定") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
            .padding()
        }
        .frame(width: 460, height: 320)
    }
}
