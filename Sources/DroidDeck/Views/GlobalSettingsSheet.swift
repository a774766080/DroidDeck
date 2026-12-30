import DroidDeckCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct GlobalSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var vm: ManagerViewModel
    @LocalState private var draft: GlobalSettings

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

                Section("内置 Root (Magisk)") {
                    let cache = vm.magiskCacheSummary()
                    HStack {
                        Label(
                            cache.apkExists
                                ? "已缓存 Magisk v\(cache.magiskVersion ?? MagiskRootService.fallbackRelease.version) · \(cache.cachedImageCount) 个系统镜像 Root 引导已就绪"
                                : "尚未下载 Magisk（首次为实例开启 Root 时自动下载并按系统版本缓存）",
                            systemImage: cache.apkExists ? "checkmark.shield.fill" : "shield.lefthalf.filled"
                        )
                        .font(.callout)
                        .foregroundStyle(cache.apkExists ? DeckTheme.accent : .secondary)
                        Spacer()
                        if cache.apkExists || cache.cachedImageCount > 0 {
                            Button("清理缓存") {
                                vm.clearMagiskCache()
                            }
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                        }
                    }
                    Text("不同 Android 版本的 Root 引导镜像按镜像独立隔离缓存，不会修改 Google 原始系统镜像。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("默认配置") {
                    TextField("外部 Android SDK 路径（可选回退）", text: $draft.sdkRoot)
                    TextField("默认 Root Ramdisk 镜像（可选）", text: $draft.defaultRamdiskPath)
                    TextField("新建默认自启 App 包名（留空不自启）", text: $draft.defaultAutoLaunchPackage)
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
                    Toggle("非焦点窗口降低帧率", isOn: $draft.throttleBackgroundWindows)
                    if draft.throttleBackgroundWindows {
                        Stepper("非焦点窗口上限：\(draft.backgroundMaxFPS) FPS",
                                value: $draft.backgroundMaxFPS, in: 5...15)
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
                    draft.nativePlayerEnabled = true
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
        .frame(width: 590, height: 485)
    }
}

// MARK: - Batch APK Results Sheet

