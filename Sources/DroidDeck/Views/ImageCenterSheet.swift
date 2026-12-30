import DroidDeckCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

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

// MARK: - Bidirectional File Transfer & Shared Folder Sheet

