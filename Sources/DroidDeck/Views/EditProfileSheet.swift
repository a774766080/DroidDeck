import DroidDeckCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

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

                Section("Root 权限与启动行为") {
                    Toggle("开启内置 Root 权限（Magisk）", isOn: $profile.rootEnabled)
                    if profile.rootEnabled && !profile.useCustomRamdisk {
                        let cached = vm.isMagiskRamdiskCached(for: config.systemImageRelPath)
                        HStack(spacing: 6) {
                            Image(systemName: cached ? "checkmark.shield.fill" : "arrow.down.circle")
                                .foregroundStyle(cached ? DeckTheme.accent : DeckTheme.syncBlue)
                            Text(cached
                                 ? "该系统镜像已缓存 Magisk Root 引导镜像，重启/启动即生效；App 请求 Root 时弹出授权确认框。"
                                 : "首次启动或重启时将自动下载官方 Magisk 并生成对应版本 Root 引导镜像，自动安装 Magisk 管理器用于弹窗授权。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Toggle("高级：挂载自定义 Root Ramdisk（覆盖内置 Magisk）", isOn: $profile.useCustomRamdisk)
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
                    Toggle("启用独立 HTTP 代理", isOn: $profile.proxyEnabled)
                    if profile.proxyEnabled {
                        TextField("代理主机", text: $profile.proxyHost)
                        HStack {
                            TextField("端口", value: $profile.proxyPort, format: .number)
                            TextField("用户名（可选）", text: $profile.proxyUsername)
                            SecureField("密码（可选）", text: $profile.proxyPassword)
                        }
                    }
                    Toggle("跳过开机动画 (-no-boot-anim)", isOn: $profile.noBootAnim)
                    Toggle("禁用快照 (-no-snapshot)", isOn: $profile.noSnapshot)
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
                    profile.useNativeWindow = true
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

