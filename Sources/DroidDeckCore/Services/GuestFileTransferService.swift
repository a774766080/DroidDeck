import Foundation

public struct GuestFileEntry: Identifiable, Hashable, Sendable {
    public var id: String { remotePath }
    public let name: String
    public let remotePath: String
    public let isDirectory: Bool
    public let sizeBytes: Int64
    public let modifiedText: String

    public init(name: String, remotePath: String, isDirectory: Bool, sizeBytes: Int64, modifiedText: String) {
        self.name = name
        self.remotePath = remotePath
        self.isDirectory = isDirectory
        self.sizeBytes = sizeBytes
        self.modifiedText = modifiedText
    }

    public var formattedSize: String {
        if isDirectory { return "文件夹" }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

public enum SharedSyncDirection: String, Sendable {
    case macToGuest
    case guestToMac
    case bidirectional
}

public struct SharedFolderSyncReport: Equatable, Sendable {
    public let pushedCount: Int
    public let pulledCount: Int
    public let failedCount: Int
    public let localSharedURL: URL
    public let remoteSharedPath: String

    public var summaryText: String {
        var parts: [String] = []
        if pushedCount > 0 { parts.append("上传 \(pushedCount) 个") }
        if pulledCount > 0 { parts.append("拉取 \(pulledCount) 个") }
        if failedCount > 0 { parts.append("失败 \(failedCount) 个") }
        if parts.isEmpty { return "共享目录已是最新" }
        return "共享目录同步完成：" + parts.joined(separator: " · ")
    }
}

public enum GuestFileTransferError: LocalizedError, Equatable {
    case instanceUnavailable
    case invalidPath(String)
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .instanceUnavailable:
            return "模拟器未完成开机或无法核对 ADB 目标，请稍候重试。"
        case .invalidPath(let path):
            return "不允许访问该路径（仅支持 /sdcard 目录内操作）：\(path)"
        case .commandFailed(let detail):
            return "文件操作失败：\(detail)"
        }
    }
}

/// Provides bidirectional Android `/sdcard` file browsing, upload/download,
/// and MuMu/LDPlayer-style local Shared Folder synchronization.
public final class GuestFileTransferService: Sendable {
    public static let defaultGuestSharedPath = "/sdcard/DroidDeckShared"

    public static let quickDirectories: [(title: String, icon: String, path: String)] = [
        ("共享目录", "folder.badge.person.crop", "/sdcard/DroidDeckShared"),
        ("下载", "arrow.down.circle", "/sdcard/Download"),
        ("相册", "photo.on.rectangle", "/sdcard/DCIM"),
        ("图片", "photo", "/sdcard/Pictures"),
        ("文档", "doc.text", "/sdcard/Documents"),
        ("根目录", "internaldrive", "/sdcard")
    ]

    public let sharedBaseDirectory: URL

    public static func defaultSharedBaseDirectory(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/DroidDeck/Shared", isDirectory: true)
    }

    public init(sharedBaseDirectory: URL = GuestFileTransferService.defaultSharedBaseDirectory()) {
        self.sharedBaseDirectory = sharedBaseDirectory
    }

    public func localSharedDirectory(for avdId: String) -> URL {
        let safeId = AVDStore.sanitizeAvdId(avdId)
        return sharedBaseDirectory.appendingPathComponent(safeId.isEmpty ? "default" : safeId, isDirectory: true)
    }

    public func ensureLocalSharedDirectory(for avdId: String) throws -> URL {
        let dir = localSharedDirectory(for: avdId)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Path Validation & LS Parsing

    /// Normalizes and validates an Android guest path, restricting access to `/sdcard` or `/storage/emulated/0`.
    public static func sanitizeRemotePath(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.hasPrefix("/"),
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
            return nil
        }
        var components: [String] = []
        for segment in trimmed.split(separator: "/") {
            if segment == "." { continue }
            if segment == ".." { return nil }
            components.append(String(segment))
        }
        let normalized = "/" + components.joined(separator: "/")
        if normalized == "/sdcard" || normalized.hasPrefix("/sdcard/") {
            return normalized
        }
        if normalized == "/storage/emulated/0" || normalized.hasPrefix("/storage/emulated/0/") {
            return normalized
        }
        return nil
    }

    public static func parentRemotePath(of path: String) -> String? {
        guard let clean = sanitizeRemotePath(path),
              clean != "/sdcard", clean != "/storage/emulated/0" else {
            return nil
        }
        let parts = clean.split(separator: "/")
        guard parts.count > 1 else { return "/sdcard" }
        return sanitizeRemotePath("/" + parts.dropLast().joined(separator: "/"))
    }

    /// Parses Android toybox/toolbox `ls -la` output into sorted `GuestFileEntry` values.
    public static func parseLSOutput(_ output: String, in directory: String) -> [GuestFileEntry] {
        let base = directory.hasSuffix("/") && directory.count > 1
            ? String(directory.dropLast())
            : directory
        var entries: [GuestFileEntry] = []
        var names = Set<String>()

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            guard !line.isEmpty, !line.hasPrefix("total ") else { continue }
            guard let first = line.first, first == "-" || first == "d" || first == "l" else { continue }

            // Android toybox `ls -la` formats:
            //   drwxrwx--x 2 root sdcard_rw 4096 2026-12-30 15:20 Download
            //   -rw-rw---- 1 root sdcard_rw 12345 2026-12-30 15:20 my file name.png
            // Older Android toolbox `ls -la` (without link count column):
            //   drwxrwx--x root sdcard_rw 2026-12-30 15:20 Download
            let tokens = line.split(maxSplits: 7, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard tokens.count >= 6 else { continue }

            let isDir = (first == "d")
            var sizeBytes: Int64 = 0
            var modifiedText = ""
            var name = ""

            if tokens.count >= 8, Int(tokens[1]) != nil {
                // Standard 8-column toybox format: perms links owner group size date time name...
                sizeBytes = Int64(tokens[4]) ?? 0
                modifiedText = "\(tokens[5]) \(tokens[6])"
                name = String(tokens[7])
            } else if tokens.count >= 7, Int64(tokens[3]) != nil {
                // 7-column format: perms owner group size date time name
                sizeBytes = Int64(tokens[3]) ?? 0
                modifiedText = "\(tokens[4]) \(tokens[5])"
                name = tokens.dropFirst(6).joined(separator: " ")
            } else if tokens.count >= 7, tokens[4].contains("-") {
                // 7-column format without link count and without size for dirs
                modifiedText = "\(tokens[4]) \(tokens[5])"
                name = tokens.dropFirst(6).joined(separator: " ")
            } else {
                continue
            }

            // Strip symlink target suffix if any
            if first == "l", let arrow = name.range(of: " -> ") {
                name = String(name[..<arrow.lowerBound])
            }
            guard !name.isEmpty, name != ".", name != ".." else { continue }
            guard names.insert(name).inserted else { continue }

            let fullPath = base + "/" + name
            entries.append(GuestFileEntry(
                name: name,
                remotePath: fullPath,
                isDirectory: isDir,
                sizeBytes: sizeBytes,
                modifiedText: modifiedText
            ))
        }

        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Returns a local destination that never overwrites an existing item.
    /// Finder-style suffixes keep repeated downloads readable and preserve the
    /// original extension, including names containing spaces or CJK characters.
    public static func nonConflictingLocalURL(
        named name: String,
        in directory: URL,
        fileManager: FileManager = .default
    ) -> URL {
        let original = URL(fileURLWithPath: name).lastPathComponent
        let safeName = original.isEmpty || original == "." || original == ".." ? "download" : original
        let first = directory.appendingPathComponent(safeName)
        guard fileManager.fileExists(atPath: first.path) else { return first }

        let ext = first.pathExtension
        let stem = ext.isEmpty ? first.lastPathComponent : first.deletingPathExtension().lastPathComponent
        for index in 1...Int.max {
            let candidateName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
        }
        return first
    }

    // MARK: - Guest Verification

    private func verifiedSerial(for instance: EmulatorInstance, adbPath: String) async throws -> String {
        guard instance.state.bootCompleted,
              let serial = instance.state.adbSerial,
              let process = instance.process,
              process.pid == instance.state.pid,
              process.port == instance.state.activePort,
              process.avdId == instance.id,
              await ProcessMonitor.matchesGuest(process, adbPath: adbPath) else {
            throw GuestFileTransferError.instanceUnavailable
        }
        return serial
    }

    // MARK: - Directory Browsing & File Operations

    public func listDirectory(
        _ remotePath: String,
        on instance: EmulatorInstance,
        adbPath: String
    ) async throws -> [GuestFileEntry] {
        guard let clean = Self.sanitizeRemotePath(remotePath) else {
            throw GuestFileTransferError.invalidPath(remotePath)
        }
        let serial = try await verifiedSerial(for: instance, adbPath: adbPath)
        let quotedDir = ShellRunner.shellQuote(clean)
        // Always include a trailing slash for `ls -la` so symlinks like `/sdcard -> /storage/self/primary` are dereferenced.
        let quotedListingTarget = ShellRunner.shellQuote(clean + "/")
        // Auto-create the DroidDeckShared folder when first visited
        let cmd: String
        if clean == Self.defaultGuestSharedPath {
            cmd = "mkdir -p \(quotedDir) && ls -la \(quotedListingTarget)"
        } else {
            cmd = "ls -la \(quotedListingTarget)"
        }
        let result = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", cmd],
            timeoutSeconds: 20
        )
        guard result.succeeded else {
            throw GuestFileTransferError.commandFailed(result.combinedOutput)
        }
        return Self.parseLSOutput(result.stdout, in: clean)
    }

    public func createDirectory(
        named name: String,
        in remoteDirectory: String,
        on instance: EmulatorInstance,
        adbPath: String
    ) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), trimmed != ".", trimmed != "..",
              let base = Self.sanitizeRemotePath(remoteDirectory),
              let full = Self.sanitizeRemotePath("\(base)/\(trimmed)") else {
            throw GuestFileTransferError.invalidPath(name)
        }
        let serial = try await verifiedSerial(for: instance, adbPath: adbPath)
        let result = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "mkdir -p \(ShellRunner.shellQuote(full))"],
            timeoutSeconds: 15
        )
        guard result.succeeded else {
            throw GuestFileTransferError.commandFailed(result.combinedOutput)
        }
    }

    public func deleteEntry(
        _ entry: GuestFileEntry,
        on instance: EmulatorInstance,
        adbPath: String
    ) async throws {
        guard let clean = Self.sanitizeRemotePath(entry.remotePath),
              clean != "/sdcard", clean != "/storage/emulated/0" else {
            throw GuestFileTransferError.invalidPath(entry.remotePath)
        }
        let serial = try await verifiedSerial(for: instance, adbPath: adbPath)
        let result = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "rm -rf \(ShellRunner.shellQuote(clean))"],
            timeoutSeconds: 20
        )
        guard result.succeeded else {
            throw GuestFileTransferError.commandFailed(result.combinedOutput)
        }
    }

    public func uploadFiles(
        _ localURLs: [URL],
        to remoteDirectory: String,
        on instance: EmulatorInstance,
        adbPath: String
    ) async throws -> [FileTransferResult] {
        guard let cleanDir = Self.sanitizeRemotePath(remoteDirectory) else {
            throw GuestFileTransferError.invalidPath(remoteDirectory)
        }
        let serial = try await verifiedSerial(for: instance, adbPath: adbPath)
        _ = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "mkdir -p \(ShellRunner.shellQuote(cleanDir))"],
            timeoutSeconds: 10
        )

        var results: [FileTransferResult] = []
        for url in localURLs {
            guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else {
                results.append(FileTransferResult(success: false, remotePath: cleanDir, message: "本地文件不存在：\(url.lastPathComponent)"))
                continue
            }
            let destination = cleanDir + "/" + url.lastPathComponent
            let pushed = await ShellRunner.run(
                executable: adbPath,
                arguments: ["-s", serial, "push", url.path, destination],
                timeoutSeconds: 180
            )
            if pushed.succeeded {
                _ = await ShellRunner.run(
                    executable: adbPath,
                    arguments: [
                        "-s", serial, "shell",
                        "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d \(ShellRunner.shellQuote("file://\(destination)"))"
                    ],
                    timeoutSeconds: 10
                )
                results.append(FileTransferResult(success: true, remotePath: destination, message: "已上传：\(url.lastPathComponent)"))
            } else {
                results.append(FileTransferResult(success: false, remotePath: destination, message: pushed.combinedOutput))
            }
        }
        return results
    }

    public func downloadEntries(
        _ entries: [GuestFileEntry],
        to localDirectory: URL,
        on instance: EmulatorInstance,
        adbPath: String
    ) async throws -> [FileTransferResult] {
        let serial = try await verifiedSerial(for: instance, adbPath: adbPath)
        try FileManager.default.createDirectory(at: localDirectory, withIntermediateDirectories: true)

        var results: [FileTransferResult] = []
        for entry in entries {
            guard let clean = Self.sanitizeRemotePath(entry.remotePath) else {
                results.append(FileTransferResult(success: false, remotePath: entry.remotePath, message: "路径无效"))
                continue
            }
            let localDest = Self.nonConflictingLocalURL(named: entry.name, in: localDirectory)
            let pulled = await ShellRunner.run(
                executable: adbPath,
                arguments: ["-s", serial, "pull", clean, localDest.path],
                timeoutSeconds: 180
            )
            if pulled.succeeded {
                results.append(FileTransferResult(success: true, remotePath: clean, message: "已保存到 \(localDest.path)"))
            } else {
                results.append(FileTransferResult(success: false, remotePath: clean, message: pulled.combinedOutput))
            }
        }
        return results
    }

    // MARK: - Shared Folder Sync (Mac <-> /sdcard/DroidDeckShared)

    public func syncSharedFolder(
        for instance: EmulatorInstance,
        direction: SharedSyncDirection,
        adbPath: String
    ) async throws -> SharedFolderSyncReport {
        let localDir = try ensureLocalSharedDirectory(for: instance.id)
        let remoteDir = Self.defaultGuestSharedPath
        let serial = try await verifiedSerial(for: instance, adbPath: adbPath)

        // Ensure remote shared folder exists and read its current listing
        let remoteEntries = try await listDirectory(remoteDir, on: instance, adbPath: adbPath)
        let remoteByName = Dictionary(uniqueKeysWithValues: remoteEntries.map { ($0.name, $0) })

        let fm = FileManager.default
        let localURLs = (try? fm.contentsOfDirectory(
            at: localDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let localByName = Dictionary(uniqueKeysWithValues: localURLs.map { ($0.lastPathComponent, $0) })

        var pushed = 0
        var pulled = 0
        var failed = 0

        if direction == .macToGuest || direction == .bidirectional {
            for localURL in localURLs {
                let name = localURL.lastPathComponent
                if let remote = remoteByName[name], remote.isDirectory {
                    failed += 1
                    continue
                }
                let localSize = (try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? -1
                if let remote = remoteByName[name], !remote.isDirectory, remote.sizeBytes == localSize, direction == .bidirectional {
                    continue
                }
                let destination = "\(remoteDir)/\(name)"
                let res = await ShellRunner.run(
                    executable: adbPath,
                    arguments: ["-s", serial, "push", localURL.path, destination],
                    timeoutSeconds: 180
                )
                if res.succeeded {
                    pushed += 1
                    _ = await ShellRunner.run(
                        executable: adbPath,
                        arguments: [
                            "-s", serial, "shell",
                            "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d \(ShellRunner.shellQuote("file://\(destination)"))"
                        ],
                        timeoutSeconds: 10
                    )
                } else {
                    failed += 1
                }
            }
        }

        if direction == .guestToMac || direction == .bidirectional {
            for entry in remoteEntries {
                let name = entry.name
                if let localURL = localByName[name] {
                    let localIsDirectory = (try? localURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    let localSize = (try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? -1
                    if direction == .bidirectional && !entry.isDirectory && !localIsDirectory && localSize == entry.sizeBytes {
                        continue
                    }
                    // Never pull over an existing local item. Besides protecting
                    // user files, this prevents adb pull from creating a nested
                    // directory when the guest and host types differ.
                    failed += 1
                    continue
                }
                let localDest = localDir.appendingPathComponent(name)
                let res = await ShellRunner.run(
                    executable: adbPath,
                    arguments: ["-s", serial, "pull", entry.remotePath, localDest.path],
                    timeoutSeconds: 180
                )
                if res.succeeded {
                    pulled += 1
                } else {
                    failed += 1
                }
            }
        }

        return SharedFolderSyncReport(
            pushedCount: pushed,
            pulledCount: pulled,
            failedCount: failed,
            localSharedURL: localDir,
            remoteSharedPath: remoteDir
        )
    }
}
