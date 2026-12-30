import Foundation

public struct DiskCompactionResult: Equatable, Sendable {
    public let avdId: String
    public let beforeBytes: Int64
    public let afterBytes: Int64
    public let compactedImages: [String]
    public let cleanedTempCount: Int

    public var savedBytes: Int64 {
        max(0, beforeBytes - afterBytes)
    }

    public var formattedSummary: String {
        let beforeText = ByteCountFormatter.string(fromByteCount: beforeBytes, countStyle: .file)
        let afterText = ByteCountFormatter.string(fromByteCount: afterBytes, countStyle: .file)
        let savedText = ByteCountFormatter.string(fromByteCount: savedBytes, countStyle: .file)
        if savedBytes > 0 {
            return "已释放 \(savedText)（\(beforeText) → \(afterText)）"
        }
        return "磁盘已较紧凑（当前 \(afterText)，清理 \(cleanedTempCount) 项临时文件）"
    }
}

public struct InstanceBackupManifest: Codable, Equatable, Sendable {
    public static let currentFormatVersion = 1
    public let formatVersion: Int
    public let avdId: String
    public let displayName: String
    public let target: String
    public let systemImageRelPath: String
    public let profile: InstanceProfile
    public let createdAt: Date

    public init(
        formatVersion: Int = currentFormatVersion,
        avdId: String,
        displayName: String,
        target: String,
        systemImageRelPath: String,
        profile: InstanceProfile,
        createdAt: Date = Date()
    ) {
        self.formatVersion = formatVersion
        self.avdId = avdId
        self.displayName = displayName
        self.target = target
        self.systemImageRelPath = systemImageRelPath
        self.profile = profile
        self.createdAt = createdAt
    }
}

public struct InstanceBackupExportResult: Equatable, Sendable {
    public let archiveURL: URL
    public let archiveBytes: Int64

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: archiveBytes, countStyle: .file)
    }
}

public struct InstanceBackupImportResult: Equatable, Sendable {
    public let avdId: String
    public let displayName: String
    public let preferredPort: Int
}

public enum InstanceMaintenanceError: LocalizedError, Equatable {
    case instanceRunning(String)
    case avdDirectoryMissing(String)
    case qemuImgMissing(String)
    case compactionFailed(String)
    case backupFailed(String)
    case invalidBackupArchive(String)
    case unsafeBackupEntry(String)

    public var errorDescription: String? {
        switch self {
        case .instanceRunning(let name):
            return "实例 \(name) 正在运行，请先停止后再执行此操作。"
        case .avdDirectoryMissing(let path):
            return "未找到实例数据目录：\(path)"
        case .qemuImgMissing(let path):
            return "未找到 qemu-img 工具（\(path)），无法执行磁盘压缩。"
        case .compactionFailed(let detail):
            return "磁盘瘦身失败：\(detail)"
        case .backupFailed(let detail):
            return "实例备份失败：\(detail)"
        case .invalidBackupArchive(let detail):
            return "备份文件无效或已损坏：\(detail)"
        case .unsafeBackupEntry(let entry):
            return "备份文件包含不安全路径或符号链接，已拒绝还原：\(entry)"
        }
    }
}

/// Provides stopped-instance disk compaction (`qemu-img` qcow2 reclamation)
/// and portable sparse-aware `.ddbackup` export/import.
public final class InstanceMaintenanceService: Sendable {
    public static let backupFileExtension = "ddbackup"

    static let excludedTransientNames: Set<String> = [
        "hardware-qemu.ini",
        "hardware-qemu.ini.lock",
        "multiinstance.lock",
        "emu-launch-params.txt",
        "read-snapshot.txt",
        "tmpAdbCmds",
        "snapshots",
        "boot.log",
        "emulator-user.ini"
    ]

    public init() {}

    // MARK: - qemu-img Discovery & JSON Parsing

    public static func resolveQemuImgPath(runtime: ResolvedEngineRuntime, fileManager: FileManager = .default) -> String? {
        let emuDir = URL(fileURLWithPath: runtime.emulatorPath).deletingLastPathComponent()
        let candidate = emuDir.appendingPathComponent("qemu-img").path
        return EngineRuntimeResolver.isExecutableRegularFile(candidate, fileManager) ? candidate : nil
    }

    public struct Qcow2Info: Equatable, Sendable {
        public let format: String
        public let virtualSize: Int64
        public let actualSize: Int64
        public let backingFilename: String?
        public let backingFormat: String?
    }

    public static func parseQemuImgInfo(_ jsonData: Data) -> Qcow2Info? {
        struct RawInfo: Decodable {
            let format: String
            let virtualSize: Int64
            let actualSize: Int64?
            let backingFilename: String?
            let backingFormat: String?

            enum CodingKeys: String, CodingKey {
                case format
                case virtualSize = "virtual-size"
                case actualSize = "actual-size"
                case backingFilename = "backing-filename"
                case backingFormat = "backing-filename-format"
            }
        }
        guard let decoded = try? JSONDecoder().decode(RawInfo.self, from: jsonData) else { return nil }
        return Qcow2Info(
            format: decoded.format,
            virtualSize: decoded.virtualSize,
            actualSize: decoded.actualSize ?? 0,
            backingFilename: decoded.backingFilename,
            backingFormat: decoded.backingFormat
        )
    }

    /// Builds `qemu-img convert` arguments while preserving any backing file link
    /// (critical so sparse `userdata-qemu.img` backing layers are never flattened).
    public static func buildCompactConvertArguments(
        sourceName: String,
        destinationName: String,
        info: Qcow2Info
    ) -> [String] {
        var args = ["convert", "-f", "qcow2", "-O", "qcow2"]
        if let backing = info.backingFilename, !backing.isEmpty {
            args.append(contentsOf: ["-B", backing])
            if let fmt = info.backingFormat, !fmt.isEmpty {
                args.append(contentsOf: ["-o", "backing_fmt=\(fmt)"])
            }
        }
        args.append(contentsOf: [sourceName, destinationName])
        return args
    }

    /// Computes actual APFS allocated disk usage (respecting sparse files like `userdata-qemu.img`).
    public static func allocatedDirectorySize(at directoryURL: URL, fileManager: FileManager = .default) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = fileManager.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            if let allocated = values.totalFileAllocatedSize ?? values.fileAllocatedSize {
                total += Int64(allocated)
            } else if let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private static func allocatedFileSize(at url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
    }

    // MARK: - One-Click Disk Compaction

    /// Reclaims unused blocks inside stopped instance `.qcow2` overlays and clears transient runtime files.
    public func compactDisk(
        for instance: EmulatorInstance,
        runtime: ResolvedEngineRuntime
    ) async throws -> DiskCompactionResult {
        guard !instance.state.isRunning, !instance.state.isBusy else {
            throw InstanceMaintenanceError.instanceRunning(instance.config.displayName)
        }
        let fm = FileManager.default
        let avdURL = URL(fileURLWithPath: instance.avdDirPath, isDirectory: true)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: avdURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw InstanceMaintenanceError.avdDirectoryMissing(instance.avdDirPath)
        }

        let beforeBytes = Self.allocatedDirectorySize(at: avdURL, fileManager: fm)

        // 1. Remove safe transient files & stale locks
        let cleanableNames: Set<String> = [
            "boot.log", "tmpAdbCmds", "read-snapshot.txt", "emu-launch-params.txt",
            "multiinstance.lock", "hardware-qemu.ini.lock"
        ]
        var cleanedCount = 0
        if let items = try? fm.contentsOfDirectory(at: avdURL, includingPropertiesForKeys: nil) {
            for item in items {
                let name = item.lastPathComponent
                if cleanableNames.contains(name) || name.hasSuffix(".lock") || name.hasPrefix("AVD.conf.bak") {
                    if (try? fm.removeItem(at: item)) != nil {
                        cleanedCount += 1
                    }
                }
            }
        }

        // 2. Compact each `.qcow2` overlay with `qemu-img convert`, preserving backing file chains
        var compactedImages: [String] = []
        let qcow2Files = ((try? fm.contentsOfDirectory(at: avdURL, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "qcow2" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        if !qcow2Files.isEmpty {
            guard let qemuImg = Self.resolveQemuImgPath(runtime: runtime, fileManager: fm) else {
                let expected = URL(fileURLWithPath: runtime.emulatorPath)
                    .deletingLastPathComponent()
                    .appendingPathComponent("qemu-img").path
                throw InstanceMaintenanceError.qemuImgMissing(expected)
            }

            for fileURL in qcow2Files {
                let name = fileURL.lastPathComponent
                let infoRes = await ShellRunner.run(
                    executable: qemuImg,
                    arguments: ["info", "--output=json", name],
                    currentDirectoryURL: avdURL,
                    timeoutSeconds: 30
                )
                guard infoRes.succeeded,
                      let infoData = infoRes.stdout.data(using: .utf8),
                      let info = Self.parseQemuImgInfo(infoData),
                      info.format == "qcow2" else {
                    continue
                }

                let tempName = "\(name).compact-\(UUID().uuidString).tmp"
                let tempURL = avdURL.appendingPathComponent(tempName)
                defer { try? fm.removeItem(at: tempURL) }

                let convertArgs = Self.buildCompactConvertArguments(
                    sourceName: name,
                    destinationName: tempName,
                    info: info
                )
                let convertRes = await ShellRunner.run(
                    executable: qemuImg,
                    arguments: convertArgs,
                    currentDirectoryURL: avdURL,
                    timeoutSeconds: 300
                )
                guard convertRes.succeeded else {
                    throw InstanceMaintenanceError.compactionFailed("\(name)：\(convertRes.combinedOutput)")
                }

                // Verify compacted image integrity before replacing original
                let checkRes = await ShellRunner.run(
                    executable: qemuImg,
                    arguments: ["check", tempName],
                    currentDirectoryURL: avdURL,
                    timeoutSeconds: 60
                )
                guard checkRes.succeeded else {
                    throw InstanceMaintenanceError.compactionFailed("\(name) 完整性校验未通过")
                }

                let oldSize = Self.allocatedFileSize(at: fileURL)
                let newSize = Self.allocatedFileSize(at: tempURL)
                if newSize < oldSize {
                    _ = try fm.replaceItemAt(fileURL, withItemAt: tempURL)
                    compactedImages.append(name)
                }
            }
        }

        let afterBytes = Self.allocatedDirectorySize(at: avdURL, fileManager: fm)
        return DiskCompactionResult(
            avdId: instance.id,
            beforeBytes: beforeBytes,
            afterBytes: afterBytes,
            compactedImages: compactedImages,
            cleanedTempCount: cleanedCount
        )
    }

    // MARK: - Instance Backup Export & Restore (.ddbackup)

    /// Validates tar listing lines before extracting a `.ddbackup` archive.
    /// Rejects path traversal, absolute paths, symlinks, hardlinks, and special devices.
    public static func validateTarListing(_ verboseListing: String) throws {
        let lines = verboseListing.split(whereSeparator: \.isNewline).map(String.init)
        guard !lines.isEmpty else {
            throw InstanceMaintenanceError.invalidBackupArchive("归档内容为空")
        }
        var hasManifest = false
        var hasConfigINI = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            guard let firstChar = trimmed.first else { continue }
            // Only allow regular files ('-') and directories ('d'). Reject symlinks ('l'), hardlinks ('h'), devices, etc.
            guard firstChar == "-" || firstChar == "d" else {
                throw InstanceMaintenanceError.unsafeBackupEntry(trimmed)
            }
            // bsdtar -tvzf format has 8 metadata columns before the entry name
            let parts = trimmed.split(maxSplits: 8, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count >= 9 else { continue }
            let rawPath = String(parts[8])
            let normalized = rawPath.hasPrefix("./") ? String(rawPath.dropFirst(2)) : rawPath
            guard !normalized.isEmpty else { continue }
            if normalized.hasPrefix("/")
                || normalized.split(separator: "/").contains("..")
                || normalized.contains(" -> ")
                || normalized.contains(" link to ")
                || normalized.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) {
                throw InstanceMaintenanceError.unsafeBackupEntry(rawPath)
            }
            let clean = normalized.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if clean == "manifest.json" { hasManifest = true }
            if clean == "avd/config.ini" { hasConfigINI = true }
        }

        guard hasManifest, hasConfigINI else {
            throw InstanceMaintenanceError.invalidBackupArchive("缺少 manifest.json 或 avd/config.ini")
        }
    }

    /// Exports a stopped instance into a sparse-preserving compressed `.ddbackup` archive.
    public func exportBackup(
        for instance: EmulatorInstance,
        to destinationURL: URL
    ) async throws -> InstanceBackupExportResult {
        guard !instance.state.isRunning, !instance.state.isBusy else {
            throw InstanceMaintenanceError.instanceRunning(instance.config.displayName)
        }
        let fm = FileManager.default
        let sourceAVD = URL(fileURLWithPath: instance.avdDirPath, isDirectory: true)
        guard fm.fileExists(atPath: sourceAVD.path) else {
            throw InstanceMaintenanceError.avdDirectoryMissing(instance.avdDirPath)
        }

        let staging = fm.temporaryDirectory.appendingPathComponent("droiddeck-backup-\(UUID().uuidString)", isDirectory: true)
        let stagedAVD = staging.appendingPathComponent("avd", isDirectory: true)
        try fm.createDirectory(at: stagedAVD, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        // Copy non-transient AVD files using APFS clonefile (instant, zero extra disk space on same volume)
        let items = try fm.contentsOfDirectory(at: sourceAVD, includingPropertiesForKeys: nil)
        for item in items {
            let name = item.lastPathComponent
            if Self.excludedTransientNames.contains(name)
                || name.hasSuffix(".lock")
                || name.hasPrefix("AVD.conf.bak") {
                continue
            }
            let dst = stagedAVD.appendingPathComponent(name)
            // Try APFS CoW copy first; fallback to standard copy if cross-volume
            let cp = await ShellRunner.run(
                executable: "/bin/cp",
                arguments: ["-cR", item.path, dst.path],
                timeoutSeconds: 120
            )
            if !cp.succeeded {
                try fm.copyItem(at: item, to: dst)
            }
        }

        let manifest = InstanceBackupManifest(
            avdId: instance.config.avdId,
            displayName: instance.config.displayName,
            target: instance.config.target,
            systemImageRelPath: instance.config.systemImageRelPath,
            profile: instance.profile
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)

        let tempArchive = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(destinationURL.lastPathComponent).tmp-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempArchive) }

        // Use bsdtar PAX + gzip which preserves sparse holes on macOS APFS
        let tarRes = await ShellRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-czf", tempArchive.path, "--format", "pax", "-C", staging.path, "manifest.json", "avd"],
            timeoutSeconds: 600
        )
        guard tarRes.succeeded else {
            throw InstanceMaintenanceError.backupFailed(tarRes.combinedOutput)
        }

        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempArchive)
        } else {
            try fm.moveItem(at: tempArchive, to: destinationURL)
        }

        let size = Self.allocatedFileSize(at: destinationURL)
        return InstanceBackupExportResult(archiveURL: destinationURL, archiveBytes: size)
    }

    /// Restores a `.ddbackup` archive as a new isolated instance in `avdStore` and `store`.
    public func importBackup(
        from archiveURL: URL,
        avdStore: AVDStore,
        existingIds: Set<String>,
        existingDisplayNames: Set<String>,
        nextPort: Int,
        store: inout PersistedStore
    ) async throws -> InstanceBackupImportResult {
        let fm = FileManager.default
        guard archiveURL.isFileURL, fm.fileExists(atPath: archiveURL.path) else {
            throw InstanceMaintenanceError.invalidBackupArchive("文件不存在")
        }

        let listRes = await ShellRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-tvzf", archiveURL.path],
            timeoutSeconds: 60
        )
        guard listRes.succeeded else {
            throw InstanceMaintenanceError.invalidBackupArchive(listRes.combinedOutput)
        }
        try Self.validateTarListing(listRes.stdout)

        let staging = fm.temporaryDirectory.appendingPathComponent("droiddeck-restore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let extractRes = await ShellRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-xzf", archiveURL.path, "-C", staging.path],
            timeoutSeconds: 600
        )
        guard extractRes.succeeded else {
            throw InstanceMaintenanceError.invalidBackupArchive("解压失败：\(extractRes.combinedOutput)")
        }

        let manifestURL = staging.appendingPathComponent("manifest.json")
        let stagedAVD = staging.appendingPathComponent("avd", isDirectory: true)
        guard let manifestData = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(InstanceBackupManifest.self, from: manifestData),
              fm.fileExists(atPath: stagedAVD.appendingPathComponent("config.ini").path) else {
            throw InstanceMaintenanceError.invalidBackupArchive("无法解析备份清单或 config.ini")
        }

        // Choose a non-colliding AVD ID & display name so existing instances are never overwritten
        let suggested = AVDStore.suggestClonedInstanceNames(
            sourceDisplayName: manifest.displayName,
            sourceAvdId: manifest.avdId,
            existingIds: existingIds,
            existingDisplayNames: existingDisplayNames
        )
        let sanitizedManifestID = AVDStore.sanitizeAvdId(manifest.avdId)
        let newAvdId = sanitizedManifestID.isEmpty || existingIds.contains(sanitizedManifestID)
            ? suggested.avdId
            : sanitizedManifestID
        let newDisplayName = existingDisplayNames.contains(manifest.displayName)
            ? "\(manifest.displayName) (还原)"
            : manifest.displayName

        try fm.createDirectory(at: avdStore.avdHomeURL, withIntermediateDirectories: true)
        let targetDirURL = avdStore.avdHomeURL.appendingPathComponent("\(newAvdId).avd", isDirectory: true)
        let targetIniURL = avdStore.avdHomeURL.appendingPathComponent("\(newAvdId).ini")
        if fm.fileExists(atPath: targetDirURL.path) || fm.fileExists(atPath: targetIniURL.path) {
            throw InstanceMaintenanceError.backupFailed("目标目录已存在：\(targetDirURL.path)")
        }

        try fm.moveItem(at: stagedAVD, to: targetDirURL)
        let previousProfile = store.profiles[newAvdId]
        var committed = false
        defer {
            if !committed {
                try? fm.removeItem(at: targetDirURL)
                try? fm.removeItem(at: targetIniURL)
                if let previousProfile {
                    store.profiles[newAvdId] = previousProfile
                } else {
                    store.profiles.removeValue(forKey: newAvdId)
                }
            }
        }

        // Update config.ini with the restored instance's AvdId and displayName
        let configURL = targetDirURL.appendingPathComponent("config.ini")
        try AVDStore.updateKeyValueFile(
            at: configURL,
            updates: [
                "AvdId": newAvdId,
                "avd.ini.displayname": newDisplayName
            ]
        )

        let iniContent = """
        avd.ini.encoding=UTF-8
        path=\(targetDirURL.path)
        path.rel=avd/\(newAvdId).avd
        target=\(manifest.target)
        """
        try (iniContent + "\n").write(to: targetIniURL, atomically: true, encoding: .utf8)

        var restoredProfile = manifest.profile
        restoredProfile.avdId = newAvdId
        restoredProfile.preferredPort = nextPort
        restoredProfile.sortOrder = (store.profiles.values.map(\.sortOrder).max() ?? -1) + 1
        store.profiles[newAvdId] = restoredProfile
        try avdStore.savePersistedStore(store)
        committed = true

        return InstanceBackupImportResult(
            avdId: newAvdId,
            displayName: newDisplayName,
            preferredPort: nextPort
        )
    }
}
