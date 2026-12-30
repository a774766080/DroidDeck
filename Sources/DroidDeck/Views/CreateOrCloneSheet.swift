import DroidDeckCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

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
    @LocalState private var rootEnabled: Bool = false
    @LocalState private var useCustomRamdisk: Bool = false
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
        let hasDefaultRamdisk = FileManager.default.fileExists(atPath: vm.settings.defaultRamdiskPath)
        _useCustomRamdisk = State(initialValue: hasDefaultRamdisk)
        // Root is opt-in. A missing custom ramdisk must not trigger an
        // implicit Magisk download and image patch during the first launch.
        _rootEnabled = State(initialValue: false)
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

        Section("Root 权限与常用定制") {
            Toggle("开启内置 Root 权限（Magisk）", isOn: $rootEnabled)
            if rootEnabled {
                Text(vm.isMagiskRamdiskCached(for: selectedImageRelPath)
                     ? "该系统镜像已缓存 Magisk Root 引导镜像，启动即生效；App 请求 Root 时弹出授权确认框。"
                     : "首次启动将自动下载官方 Magisk 并为该系统镜像生成 Root 引导镜像；App 请求 Root 时弹出授权确认框。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !vm.settings.defaultRamdiskPath.isEmpty {
                Toggle("改用全局默认自定义 Root Ramdisk", isOn: $useCustomRamdisk)
            }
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
                rootEnabled: rootEnabled,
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

