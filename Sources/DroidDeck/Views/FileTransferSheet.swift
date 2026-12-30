import DroidDeckCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct FileTransferSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var vm: ManagerViewModel
    let instance: EmulatorInstance

    @LocalState private var currentPath: String = GuestFileTransferService.defaultGuestSharedPath
    @LocalState private var entries: [GuestFileEntry] = []
    @LocalState private var selectedPaths: Set<String> = []
    @LocalState private var isLoading: Bool = false
    @LocalState private var isSyncing: Bool = false
    @LocalState private var isDropTargeted: Bool = false
    @LocalState private var statusBanner: String?
    @LocalState private var errorText: String?
    @LocalState private var showingNewFolderAlert: Bool = false
    @LocalState private var newFolderName: String = ""

    public init(vm: ManagerViewModel, instance: EmulatorInstance) {
        self.vm = vm
        self.instance = instance
    }

    private var liveInstance: EmulatorInstance {
        vm.instances.first(where: { $0.id == instance.id }) ?? instance
    }

    private var selectedEntries: [GuestFileEntry] {
        entries.filter { selectedPaths.contains($0.remotePath) }
    }

    private var localSharedPath: String {
        vm.fileTransfer.localSharedDirectory(for: instance.id).path
    }

    public var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                icon: "folder.badge.person.crop",
                title: "双向文件传输 · \(liveInstance.config.displayName)",
                subtitle: "端口 :\(liveInstance.effectivePort) · 拖入文件可直接上传至当前目录"
            ) {
                if isLoading || isSyncing {
                    ProgressView().controlSize(.small)
                }
            }

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            // Shared Folder Sync Strip (MuMu / LDPlayer style)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Label("Mac 共享文件夹", systemImage: "arrow.left.arrow.right.circle.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DeckTheme.accent)

                    Text(localSharedPath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)

                    Spacer(minLength: 8)

                    Button {
                        vm.openSharedFolderInFinder(for: liveInstance)
                    } label: {
                        Label("打开 Finder", systemImage: "folder")
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                }

                HStack(spacing: 8) {
                    Button {
                        syncShared(.macToGuest)
                    } label: {
                        Label("Mac → 手机", systemImage: "arrow.up.doc")
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    .disabled(isSyncing || !liveInstance.state.bootCompleted)

                    Button {
                        syncShared(.guestToMac)
                    } label: {
                        Label("手机 → Mac", systemImage: "arrow.down.doc")
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    .disabled(isSyncing || !liveInstance.state.bootCompleted)

                    Button {
                        syncShared(.bidirectional)
                    } label: {
                        Label("一键双向同步", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(DeckPrimaryButtonStyle(compact: true))
                    .disabled(isSyncing || !liveInstance.state.bootCompleted)

                    Spacer()

                    Text("对应手机目录：\(GuestFileTransferService.defaultGuestSharedPath)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(DeckTheme.elevatedSurface(scheme))

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            // Quick Directory Jump Pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(GuestFileTransferService.quickDirectories, id: \.path) { item in
                        let active = currentPath == item.path
                        Button {
                            navigate(to: item.path)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(item.title)
                                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(active ? DeckTheme.accent.opacity(0.18) : Color.primary.opacity(0.055))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(active ? DeckTheme.accent.opacity(0.55) : Color.clear, lineWidth: 1)
                            )
                            .foregroundStyle(active ? DeckTheme.accent : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .background(DeckTheme.canvasBackground(scheme))

            // Path & Action Bar
            HStack(spacing: 8) {
                Button {
                    if let parent = GuestFileTransferService.parentRemotePath(of: currentPath) {
                        navigate(to: parent)
                    }
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(GuestFileTransferService.parentRemotePath(of: currentPath) == nil)
                .help("返回上级目录")

                Text(currentPath)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                Button {
                    refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .help("刷新目录")

                Button {
                    newFolderName = ""
                    showingNewFolderAlert = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .help("新建文件夹")

                Button {
                    pickAndUpload()
                } label: {
                    Label("上传", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(DeckPrimaryButtonStyle(compact: true))
                .disabled(!liveInstance.state.bootCompleted)

                Button {
                    pickAndDownload(selectedEntries)
                } label: {
                    Label("下载\(selectedEntries.isEmpty ? "" : " (\(selectedEntries.count))")", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                .disabled(selectedEntries.isEmpty || !liveInstance.state.bootCompleted)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .background(DeckTheme.canvasBackground(scheme))

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            // File List + Drag-and-Drop Zone
            ZStack {
                if !liveInstance.state.bootCompleted {
                    VStack(spacing: 10) {
                        Image(systemName: "power.circle")
                            .font(.system(size: 32))
                            .foregroundStyle(.secondary)
                        Text("请先启动并等待模拟器完成开机后再浏览文件")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorText, entries.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(DeckTheme.amber)
                        Text(errorText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        Button("重试") { refresh() }
                            .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if entries.isEmpty && !isLoading {
                    VStack(spacing: 8) {
                        Image(systemName: "tray")
                            .font(.system(size: 30))
                            .foregroundStyle(.secondary.opacity(0.65))
                        Text("此目录暂无文件")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("可直接从 Finder 拖入文件到此窗口上传，或点击上方「上传」按钮")
                            .font(.caption)
                            .foregroundStyle(.secondary.opacity(0.8))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(entries) { entry in
                                fileEntryRow(entry)
                            }
                        }
                        .padding(12)
                    }
                }

                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(DeckTheme.accent.opacity(0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(DeckTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                        )
                        .overlay {
                            VStack(spacing: 6) {
                                Image(systemName: "arrow.up.doc.fill")
                                    .font(.system(size: 28))
                                    .foregroundStyle(DeckTheme.accent)
                                Text("松开即可上传到 \(currentPath)")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                        }
                        .padding(10)
                }
            }
            .background(DeckTheme.canvasBackground(scheme))
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                loadDroppedURLs(providers) { urls in
                    uploadURLs(urls)
                }
                return true
            }

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            // Footer
            HStack(spacing: 10) {
                if let statusBanner {
                    Text(statusBanner)
                        .font(.caption)
                        .foregroundStyle(DeckTheme.accent)
                        .lineLimit(1)
                } else if let errorText {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(DeckTheme.danger)
                        .lineLimit(1)
                } else {
                    Text("共 \(entries.count) 项 · 双击文件夹进入 · 勾选后可批量下载到 Mac")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !selectedEntries.isEmpty {
                    Button("删除所选", role: .destructive) {
                        deleteSelected()
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
                }
                Button("关闭") { dismiss() }
                    .buttonStyle(DeckSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(DeckTheme.sidebarBackground(scheme))
        }
        .frame(width: 700, height: 560)
        .onAppear {
            _ = try? vm.fileTransfer.ensureLocalSharedDirectory(for: instance.id)
            refresh()
        }
        .alert("新建文件夹", isPresented: $showingNewFolderAlert) {
            TextField("文件夹名称", text: $newFolderName)
            Button("取消", role: .cancel) {}
            Button("创建") { createFolder() }
        } message: {
            Text("将在 \(currentPath) 下创建新文件夹。")
        }
    }

    private func fileEntryRow(_ entry: GuestFileEntry) -> some View {
        let isSelected = selectedPaths.contains(entry.remotePath)
        return HStack(spacing: 10) {
            Button {
                if isSelected {
                    selectedPaths.remove(entry.remotePath)
                } else {
                    selectedPaths.insert(entry.remotePath)
                }
            } label: {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13.5))
                    .foregroundStyle(isSelected ? DeckTheme.accent : .secondary.opacity(0.7))
            }
            .buttonStyle(.plain)

            Image(systemName: iconForEntry(entry))
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(entry.isDirectory ? DeckTheme.syncBlue : .secondary)
                .frame(width: 20)

            Text(entry.name)
                .font(.system(size: 12.5, weight: entry.isDirectory ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    if entry.isDirectory {
                        navigate(to: entry.remotePath)
                    } else {
                        pickAndDownload([entry])
                    }
                }

            Text(entry.formattedSize)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .trailing)

            Text(entry.modifiedText)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary.opacity(0.85))
                .frame(width: 112, alignment: .trailing)

            Button {
                pickAndDownload([entry])
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(DeckTheme.accent)
            }
            .buttonStyle(.plain)
            .help("下载到 Mac")

            Button {
                deleteEntries([entry])
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("删除")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? DeckTheme.accent.opacity(0.10) : DeckTheme.cardBackground(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isSelected ? DeckTheme.accent.opacity(0.35) : DeckTheme.border(scheme), lineWidth: 0.8)
        )
    }

    private func iconForEntry(_ entry: GuestFileEntry) -> String {
        if entry.isDirectory { return "folder.fill" }
        let ext = (entry.name as NSString).pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "webp", "heic", "gif": return "photo"
        case "mp4", "mov", "mkv", "avi": return "film"
        case "mp3", "wav", "m4a", "flac", "ogg": return "music.note"
        case "apk", "xapk", "apks": return "shippingbox"
        case "zip", "tar", "gz", "7z", "rar": return "doc.zipper"
        case "pdf", "txt", "md", "json", "xml", "log": return "doc.text"
        default: return "doc"
        }
    }

    private func navigate(to path: String) {
        currentPath = path
        selectedPaths.removeAll()
        refresh()
    }

    private func refresh() {
        guard liveInstance.state.bootCompleted else { return }
        isLoading = true
        errorText = nil
        let target = liveInstance
        let path = currentPath
        let adb = vm.runtime.adbPath
        Task {
            defer { isLoading = false }
            do {
                entries = try await vm.fileTransfer.listDirectory(path, on: target, adbPath: adb)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        isLoading = true
        let target = liveInstance
        let dir = currentPath
        let adb = vm.runtime.adbPath
        Task {
            defer { isLoading = false }
            do {
                try await vm.fileTransfer.createDirectory(named: name, in: dir, on: target, adbPath: adb)
                statusBanner = "已创建文件夹：\(name)"
                refresh()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private func pickAndUpload() {
        let panel = NSOpenPanel()
        panel.title = "选择要上传到 \(currentPath) 的文件"
        panel.prompt = "上传"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            uploadURLs(panel.urls)
        }
    }

    private func uploadURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        isLoading = true
        errorText = nil
        statusBanner = "正在上传 \(urls.count) 项..."
        let target = liveInstance
        let dir = currentPath
        let adb = vm.runtime.adbPath
        Task {
            defer { isLoading = false }
            do {
                let results = try await vm.fileTransfer.uploadFiles(urls, to: dir, on: target, adbPath: adb)
                let ok = results.filter(\.success).count
                statusBanner = "上传完成：\(ok)/\(results.count) 项成功"
                refresh()
            } catch {
                errorText = error.localizedDescription
                statusBanner = nil
            }
        }
    }

    private func pickAndDownload(_ targets: [GuestFileEntry]) {
        guard !targets.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = "选择保存到 Mac 的目标文件夹"
        panel.prompt = "保存到此目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = try? vm.fileTransfer.ensureLocalSharedDirectory(for: instance.id)
        guard panel.runModal() == .OK, let destDir = panel.url else { return }

        isLoading = true
        errorText = nil
        statusBanner = "正在下载 \(targets.count) 项到 Mac..."
        let inst = liveInstance
        let adb = vm.runtime.adbPath
        Task {
            defer { isLoading = false }
            do {
                let results = try await vm.fileTransfer.downloadEntries(targets, to: destDir, on: inst, adbPath: adb)
                let ok = results.filter(\.success).count
                statusBanner = "已下载 \(ok)/\(results.count) 项到 \(destDir.lastPathComponent)"
                if ok > 0 {
                    NSWorkspace.shared.open(destDir)
                }
            } catch {
                errorText = error.localizedDescription
                statusBanner = nil
            }
        }
    }

    private func deleteSelected() {
        deleteEntries(selectedEntries)
    }

    private func deleteEntries(_ items: [GuestFileEntry]) {
        guard !items.isEmpty else { return }
        isLoading = true
        errorText = nil
        let inst = liveInstance
        let adb = vm.runtime.adbPath
        Task {
            defer { isLoading = false }
            var deleted = 0
            for item in items {
                do {
                    try await vm.fileTransfer.deleteEntry(item, on: inst, adbPath: adb)
                    selectedPaths.remove(item.remotePath)
                    deleted += 1
                } catch {
                    errorText = error.localizedDescription
                }
            }
            if deleted > 0 {
                statusBanner = "已删除 \(deleted) 项"
                refresh()
            }
        }
    }

    private func syncShared(_ direction: SharedSyncDirection) {
        isSyncing = true
        errorText = nil
        statusBanner = "正在同步共享文件夹..."
        let inst = liveInstance
        let adb = vm.runtime.adbPath
        Task {
            defer { isSyncing = false }
            do {
                let report = try await vm.fileTransfer.syncSharedFolder(for: inst, direction: direction, adbPath: adb)
                statusBanner = report.summaryText
                if currentPath == GuestFileTransferService.defaultGuestSharedPath {
                    refresh()
                }
                if report.pulledCount > 0 {
                    NSWorkspace.shared.open(report.localSharedURL)
                }
            } catch {
                errorText = error.localizedDescription
                statusBanner = nil
            }
        }
    }

    private func loadDroppedURLs(_ providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    lock.lock(); urls.append(url); lock.unlock()
                } else if let url = item as? URL {
                    lock.lock(); urls.append(url); lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            completion(urls)
        }
    }
}
