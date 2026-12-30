import Foundation

public enum AVDStoreError: LocalizedError {
    case invalidAvdId(String)
    case avdAlreadyExists(String)
    case avdNotFound(String)
    case sourceIsRunning(String)
    case systemImageMissing(String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidAvdId(let id):
            return "模拟器 ID 无效：\(id)（仅支持字母、数字、下划线和短横线）"
        case .avdAlreadyExists(let id):
            return "已存在同 ID 的模拟器：\(id)"
        case .avdNotFound(let id):
            return "找不到模拟器：\(id)"
        case .sourceIsRunning(let id):
            return "模拟器 \(id) 正在运行，请先停止后再克隆或删除，以免镜像损坏"
        case .systemImageMissing(let path):
            return "未找到系统镜像目录：\(path)"
        case .ioFailed(let detail):
            return "文件操作失败：\(detail)"
        }
    }
}

public final class AVDStore: @unchecked Sendable {
    public let avdHomeURL: URL
    public let storeFileURL: URL
    let fileManager: FileManager

    public init(
        avdHomeURL: URL? = nil,
        storeFileURL: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        let home = fileManager.homeDirectoryForCurrentUser
        self.avdHomeURL = avdHomeURL ?? home.appendingPathComponent(".android/avd", isDirectory: true)
        self.storeFileURL = storeFileURL ?? home
            .appendingPathComponent("Library/Application Support/DroidDeck/profiles.json")
    }

    // MARK: - System Images Discovery

    public func discoverSystemImages(sdkRoot: String) -> [SystemImageInfo] {
        discoverSystemImages(in: [sdkRoot])
    }

    public func discoverSystemImages(in roots: [String]) -> [SystemImageInfo] {
        var seen = Set<String>()
        var results: [SystemImageInfo] = []

        for root in roots {
            let sysImagesRoot = URL(fileURLWithPath: root).appendingPathComponent("system-images", isDirectory: true)
            guard let apiDirs = try? fileManager.contentsOfDirectory(at: sysImagesRoot, includingPropertiesForKeys: nil) else {
                continue
            }

            for apiDir in apiDirs where apiDir.lastPathComponent.hasPrefix("android-") {
                let apiStr = apiDir.lastPathComponent.replacingOccurrences(of: "android-", with: "")
                let apiLevel = Int(apiStr) ?? 0
                guard let tagDirs = try? fileManager.contentsOfDirectory(at: apiDir, includingPropertiesForKeys: nil) else {
                    continue
                }
                for tagDir in tagDirs where !tagDir.lastPathComponent.hasPrefix(".") {
                    guard let abiDirs = try? fileManager.contentsOfDirectory(at: tagDir, includingPropertiesForKeys: nil) else {
                        continue
                    }
                    for abiDir in abiDirs where !abiDir.lastPathComponent.hasPrefix(".") {
                        let relPath = "system-images/\(apiDir.lastPathComponent)/\(tagDir.lastPathComponent)/\(abiDir.lastPathComponent)/"
                        guard validImage(relPath, root: root), seen.insert(relPath).inserted else { continue }
                        let versionLabel = Self.androidVersionName(for: apiLevel)
                        let displayName = "\(versionLabel) (API \(apiLevel) · \(tagDir.lastPathComponent) · \(abiDir.lastPathComponent))"
                        results.append(SystemImageInfo(
                            apiLevel: apiLevel,
                            tag: tagDir.lastPathComponent,
                            abi: abiDir.lastPathComponent,
                            relativePath: relPath,
                            displayName: displayName
                        ))
                    }
                }
            }
        }
        return results.sorted {
            if $0.apiLevel != $1.apiLevel { return $0.apiLevel > $1.apiLevel }
            return $0.relativePath < $1.relativePath
        }
    }

    private func validImage(_ relative: String, root: String) -> Bool {
        guard root.hasPrefix("/"), let directory = EngineRuntimeResolver.safeSystemImageDirectory(
            relative, in: URL(fileURLWithPath: root, isDirectory: true)
        ) else { return false }
        return EngineRuntimeResolver.isReadableRegularFile(directory.appendingPathComponent("system.img").path, fileManager)
    }

    private static func androidVersionName(for api: Int) -> String {
        switch api {
        case 25: return "Android 7.1.1"
        case 28: return "Android 9"
        case 29: return "Android 10"
        case 30: return "Android 11"
        case 31: return "Android 12"
        case 33: return "Android 13"
        case 34: return "Android 14"
        case 35: return "Android 15"
        default: return "Android API \(api)"
        }
    }

    // MARK: - Load All AVDs

    public func loadInstances(store: inout PersistedStore) throws -> [EmulatorInstance] {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: avdHomeURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let iniFiles = entries.filter { $0.pathExtension == "ini" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var usedPorts = Set(store.profiles.values.map(\.preferredPort))
        var instances: [EmulatorInstance] = []
        var storeDirty = false

        for iniURL in iniFiles {
            let avdIdFromFile = iniURL.deletingPathExtension().lastPathComponent
            let iniMap = Self.parseKeyValueFile(at: iniURL)
            let avdDirPath = iniMap["path"] ?? avdHomeURL.appendingPathComponent("\(avdIdFromFile).avd").path
            let avdDirURL = URL(fileURLWithPath: avdDirPath, isDirectory: true)
            let configURL = avdDirURL.appendingPathComponent("config.ini")
            guard fileManager.fileExists(atPath: configURL.path) else { continue }

            let target = iniMap["target"] ?? "android-25"
            let config = Self.parseAVDConfig(
                avdIdFallback: avdIdFromFile,
                target: target,
                configURL: configURL,
                avdConfURL: avdDirURL.appendingPathComponent("AVD.conf")
            )

            let profile: InstanceProfile
            if let existing = store.profiles[config.avdId] {
                profile = existing
            } else {
                let assignedPort = Self.defaultPortForKnownAvd(
                    avdId: config.avdId,
                    avdDirURL: avdDirURL,
                    usedPorts: usedPorts
                )
                usedPorts.insert(assignedPort)
                let ramdiskExists = fileManager.fileExists(atPath: store.settings.defaultRamdiskPath)
                let newProfile = InstanceProfile(
                    avdId: config.avdId,
                    preferredPort: assignedPort,
                    useCustomRamdisk: ramdiskExists,
                    customRamdiskPath: ramdiskExists ? store.settings.defaultRamdiskPath : "",
                    autoLaunchPackage: store.settings.defaultAutoLaunchPackage,
                    defaultHeadless: false,
                    noAudio: true,
                    noBootAnim: true,
                    noSnapshot: true,
                    useKeycodeForwarding: config.enforceKeycodeForwarding,
                    extraArgs: "",
                    note: "",
                    sortOrder: store.profiles.count
                )
                store.profiles[config.avdId] = newProfile
                profile = newProfile
                storeDirty = true
            }

            let diskBytes = Self.allocatedDirectorySize(at: avdDirURL)
            let staleLocks = Self.hasLockFiles(in: avdDirURL)
            instances.append(EmulatorInstance(
                config: config,
                profile: profile,
                state: .stopped,
                diskUsageBytes: diskBytes,
                hasStaleLocks: staleLocks,
                avdDirPath: avdDirURL.path
            ))
        }

        if storeDirty {
            try savePersistedStore(store)
        }

        return instances.sorted {
            if $0.profile.sortOrder != $1.profile.sortOrder {
                return $0.profile.sortOrder < $1.profile.sortOrder
            }
            return $0.profile.preferredPort < $1.profile.preferredPort
        }
    }

    private static func defaultPortForKnownAvd(avdId: String, avdDirURL: URL, usedPorts: Set<Int>) -> Int {
        // Check emu-launch-params.txt for last used port if present
        let launchParamsURL = avdDirURL.appendingPathComponent("emu-launch-params.txt")
        if let text = try? String(contentsOf: launchParamsURL, encoding: .utf8) {
            let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            if let idx = lines.firstIndex(of: "-port"), idx + 1 < lines.count,
               let port = Int(lines[idx + 1]), port >= 5554, port % 2 == 0, !usedPorts.contains(port) {
                return port
            }
        }
        return nextAvailablePort(usedPorts: usedPorts)
    }

    public static func nextAvailablePort(usedPorts: Set<Int>, startingAt start: Int = 5554) -> Int {
        var port = max(5554, start % 2 == 0 ? start : start + 1)
        while usedPorts.contains(port) && port <= 5680 {
            port += 2
        }
        return port
    }

    public static func sanitizeAvdId(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        var result = ""
        for scalar in raw.unicodeScalars {
            if allowed.contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else if scalar == " " {
                result.append("_")
            }
        }
        return result
    }

    /// LDPlayer / MuMu-style auto-incrementing default naming: `DroidDeck-1`, `DroidDeck-2`, ...
    public static func suggestNewInstanceNames(
        existingIds: Set<String>,
        existingDisplayNames: Set<String>
    ) -> (displayName: String, avdId: String) {
        var index = 1
        while true {
            let name = "DroidDeck-\(index)"
            let id = "DroidDeck_\(index)"
            if !existingDisplayNames.contains(name) && !existingIds.contains(id) {
                return (name, id)
            }
            index += 1
        }
    }

    /// Smart clone naming: if cloning `DroidDeck-1`, suggests `DroidDeck-2`;
    /// if cloning a custom name like `游戏主号`, suggests `游戏主号-1`, `游戏主号-2`, ...
    public static func suggestClonedInstanceNames(
        sourceDisplayName: String,
        sourceAvdId: String,
        existingIds: Set<String>,
        existingDisplayNames: Set<String>
    ) -> (displayName: String, avdId: String) {
        if sourceDisplayName.range(of: #"^DroidDeck-\d+$"#, options: .regularExpression) != nil {
            return suggestNewInstanceNames(
                existingIds: existingIds,
                existingDisplayNames: existingDisplayNames
            )
        }

        let baseId = sanitizeAvdId(sourceAvdId)
        let effectiveBaseId = baseId.isEmpty ? "DroidDeck" : baseId
        var index = 1
        while true {
            let name = "\(sourceDisplayName)-\(index)"
            let id = "\(effectiveBaseId)_\(index)"
            if !existingDisplayNames.contains(name) && !existingIds.contains(id) {
                return (name, id)
            }
            index += 1
        }
    }

    // MARK: - Create Fresh AVD

    public func createNewAVD(
        config: AVDConfig,
        profile: InstanceProfile,
        sdkRoot: String,
        additionalImageRoots: [String] = [],
        store: inout PersistedStore
    ) throws {
        try validateProfileDestination()
        try validateNewAvdId(config.avdId)
        let candidateRoots = [sdkRoot] + additionalImageRoots
        let hasImage = candidateRoots.contains { root in
            validImage(config.systemImageRelPath, root: root)
        }
        guard hasImage else {
            let fallbackPath = URL(fileURLWithPath: sdkRoot).appendingPathComponent(config.systemImageRelPath).path
            throw AVDStoreError.systemImageMissing(fallbackPath)
        }

        try fileManager.createDirectory(at: avdHomeURL, withIntermediateDirectories: true)
        let avdDirURL = avdHomeURL.appendingPathComponent("\(config.avdId).avd", isDirectory: true)
        let iniURL = avdHomeURL.appendingPathComponent("\(config.avdId).ini")

        try fileManager.createDirectory(at: avdDirURL, withIntermediateDirectories: true)

        let iniContent = """
        avd.ini.encoding=UTF-8
        path=\(avdDirURL.path)
        path.rel=avd/\(config.avdId).avd
        target=\(config.target)
        """
        try (iniContent + "\n").write(to: iniURL, atomically: true, encoding: .utf8)

        let configContent = Self.renderFreshConfigINI(config)
        try configContent.write(
            to: avdDirURL.appendingPathComponent("config.ini"),
            atomically: true,
            encoding: .utf8
        )

        let avdConfContent = Self.renderFreshAVDConf(
            enforceKeycodeForwarding: config.enforceKeycodeForwarding,
            pauseWhenMinimized: config.pauseWhenMinimized
        )
        try avdConfContent.write(
            to: avdDirURL.appendingPathComponent("AVD.conf"),
            atomically: true,
            encoding: .utf8
        )

        let userIni = Self.renderFreshEmulatorUserINI(x: 100, y: 100)
        try userIni.write(
            to: avdDirURL.appendingPathComponent("emulator-user.ini"),
            atomically: true,
            encoding: .utf8
        )

        var newProfile = profile
        newProfile.avdId = config.avdId
        newProfile.sortOrder = (store.profiles.values.map(\.sortOrder).max() ?? -1) + 1
        store.profiles[config.avdId] = newProfile
        try savePersistedStore(store)
    }

    // MARK: - APFS Instant Clone

    public func cloneAVD(
        sourceAvdId: String,
        newAvdId: String,
        newDisplayName: String,
        newPort: Int,
        sourceIsRunning: Bool,
        store: inout PersistedStore
    ) async throws {
        if sourceIsRunning {
            throw AVDStoreError.sourceIsRunning(sourceAvdId)
        }
        try validateProfileDestination()
        try validateNewAvdId(newAvdId)

        let sourceIniURL = avdHomeURL.appendingPathComponent("\(sourceAvdId).ini")
        let sourceIniMap = Self.parseKeyValueFile(at: sourceIniURL)
        let sourceDirPath = sourceIniMap["path"] ?? avdHomeURL.appendingPathComponent("\(sourceAvdId).avd").path
        let sourceDirURL = URL(fileURLWithPath: sourceDirPath, isDirectory: true)
        guard fileManager.fileExists(atPath: sourceDirURL.path) else {
            throw AVDStoreError.avdNotFound(sourceAvdId)
        }

        let targetDirURL = avdHomeURL.appendingPathComponent("\(newAvdId).avd", isDirectory: true)
        let targetIniURL = avdHomeURL.appendingPathComponent("\(newAvdId).ini")
        try fileManager.createDirectory(at: targetDirURL, withIntermediateDirectories: true)

        // Skip transient runtime/lock/host-path files so cloned instance is 100% isolated.
        let excludedNames: Set<String> = [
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

        let items = try fileManager.contentsOfDirectory(at: sourceDirURL, includingPropertiesForKeys: nil)
        do {
            for item in items {
                let name = item.lastPathComponent
                if excludedNames.contains(name) || name.hasSuffix(".lock") || name.hasPrefix("AVD.conf.bak") {
                    continue
                }
                let dest = targetDirURL.appendingPathComponent(name)
                // Use APFS copy-on-write clone (`cp -c -R`), fallback to regular `cp -R` if non-APFS.
                let cowResult = await ShellRunner.run(
                    executable: "/bin/cp",
                    arguments: ["-c", "-R", item.path, dest.path],
                    timeoutSeconds: 300
                )
                if !cowResult.succeeded {
                    let fallback = await ShellRunner.run(
                        executable: "/bin/cp",
                        arguments: ["-R", item.path, dest.path],
                        timeoutSeconds: 300
                    )
                    if !fallback.succeeded {
                        throw AVDStoreError.ioFailed(fallback.stderr.isEmpty ? "复制 \(name) 失败" : fallback.stderr)
                    }
                }
            }

            // Rewrite config.ini AvdId and displayname
            let targetConfigURL = targetDirURL.appendingPathComponent("config.ini")
            try Self.updateKeyValueFile(at: targetConfigURL, updates: [
                "AvdId": newAvdId,
                "avd.ini.displayname": newDisplayName
            ])

            // Fresh emulator-user.ini with new UUID and slight offset
            let offset = (store.profiles.count % 6) * 40
            let userIni = Self.renderFreshEmulatorUserINI(x: 100 + offset, y: 80 + offset)
            try userIni.write(
                to: targetDirURL.appendingPathComponent("emulator-user.ini"),
                atomically: true,
                encoding: .utf8
            )

            // Write <newAvdId>.ini
            let targetVersion = sourceIniMap["target"] ?? "android-25"
            let iniContent = """
            avd.ini.encoding=UTF-8
            path=\(targetDirURL.path)
            path.rel=avd/\(newAvdId).avd
            target=\(targetVersion)
            """
            try (iniContent + "\n").write(to: targetIniURL, atomically: true, encoding: .utf8)

            // Clone profile metadata
            var clonedProfile = store.profiles[sourceAvdId] ?? InstanceProfile(
                avdId: newAvdId,
                preferredPort: newPort,
                useCustomRamdisk: fileManager.fileExists(atPath: store.settings.defaultRamdiskPath),
                customRamdiskPath: store.settings.defaultRamdiskPath,
                autoLaunchPackage: store.settings.defaultAutoLaunchPackage
            )
            clonedProfile.avdId = newAvdId
            clonedProfile.preferredPort = newPort
            clonedProfile.sortOrder = (store.profiles.values.map(\.sortOrder).max() ?? -1) + 1
            store.profiles[newAvdId] = clonedProfile
            try savePersistedStore(store)
        } catch {
            // Rollback partial clone on failure
            try? fileManager.removeItem(at: targetDirURL)
            try? fileManager.removeItem(at: targetIniURL)
            throw error
        }
    }

    // MARK: - Update Config & Profile

    public func updateInstance(
        config: AVDConfig,
        profile: InstanceProfile,
        avdDirPath: String,
        store: inout PersistedStore
    ) throws {
        try validateProfileDestination()
        let avdDirURL = URL(fileURLWithPath: avdDirPath, isDirectory: true)
        let configURL = avdDirURL.appendingPathComponent("config.ini")
        guard fileManager.fileExists(atPath: configURL.path) else {
            throw AVDStoreError.avdNotFound(config.avdId)
        }

        try Self.updateKeyValueFile(at: configURL, updates: [
            "avd.ini.displayname": config.displayName,
            "hw.cpu.ncore": "\(config.cpuCores)",
            "hw.ramSize": "\(config.ramMB)",
            "hw.lcd.width": "\(config.lcdWidth)",
            "hw.lcd.height": "\(config.lcdHeight)",
            "hw.lcd.density": "\(config.lcdDensity)",
            "hw.gpu.mode": config.gpuMode,
            "disk.dataPartition.size": "\(config.dataPartitionBytes)"
        ])

        let avdConfURL = avdDirURL.appendingPathComponent("AVD.conf")
        try Self.updateAVDConf(
            at: avdConfURL,
            enforceKeycodeForwarding: config.enforceKeycodeForwarding,
            pauseWhenMinimized: config.pauseWhenMinimized
        )

        store.profiles[config.avdId] = profile
        try savePersistedStore(store)
    }

    // MARK: - Delete AVD & Clean Locks

    public func deleteAVD(avdId: String, avdDirPath: String, isRunning: Bool, store: inout PersistedStore) throws {
        if isRunning {
            throw AVDStoreError.sourceIsRunning(avdId)
        }
        try validateProfileDestination()
        let iniURL = avdHomeURL.appendingPathComponent("\(avdId).ini")
        let dirURL = URL(fileURLWithPath: avdDirPath, isDirectory: true)
        if fileManager.fileExists(atPath: dirURL.path) {
            try fileManager.removeItem(at: dirURL)
        }
        if fileManager.fileExists(atPath: iniURL.path) {
            try fileManager.removeItem(at: iniURL)
        }
        store.profiles.removeValue(forKey: avdId)
        try savePersistedStore(store)
    }

    @discardableResult
    public func cleanStaleLocks(avdDirPath: String) -> Int {
        let dirURL = URL(fileURLWithPath: avdDirPath, isDirectory: true)
        guard let items = try? fileManager.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil) else {
            return 0
        }
        var removed = 0
        for item in items where item.lastPathComponent.hasSuffix(".lock") {
            if (try? fileManager.removeItem(at: item)) != nil {
                removed += 1
            }
        }
        return removed
    }

    // MARK: - INI & AVD.conf Parsers / Writers

    private func validateNewAvdId(_ avdId: String) throws {
        let valid = !avdId.isEmpty && Self.sanitizeAvdId(avdId) == avdId
        guard valid else { throw AVDStoreError.invalidAvdId(avdId) }
        let iniURL = avdHomeURL.appendingPathComponent("\(avdId).ini")
        let dirURL = avdHomeURL.appendingPathComponent("\(avdId).avd")
        if fileManager.fileExists(atPath: iniURL.path) || fileManager.fileExists(atPath: dirURL.path) {
            throw AVDStoreError.avdAlreadyExists(avdId)
        }
    }

    public static func parseKeyValueFile(at url: URL) -> [String: String] {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var map: [String: String] = [:]
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("[") { continue }
            guard let eqIdx = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            map[key] = value
        }
        return map
    }

    public static func parseAVDConfig(
        avdIdFallback: String,
        target: String,
        configURL: URL,
        avdConfURL: URL
    ) -> AVDConfig {
        let cfg = parseKeyValueFile(at: configURL)
        let avdConf = parseKeyValueFile(at: avdConfURL)

        let avdId = cfg["AvdId"] ?? avdIdFallback
        let displayName = cfg["avd.ini.displayname"] ?? avdId
        let abiType = cfg["abi.type"] ?? "arm64-v8a"
        let cpuArch = cfg["hw.cpu.arch"] ?? "arm64"
        let cpuCores = Int(cfg["hw.cpu.ncore"] ?? "") ?? 2
        let ramMB = parseMemoryMB(cfg["hw.ramSize"]) ?? 2048
        let lcdWidth = Int(cfg["hw.lcd.width"] ?? "") ?? 720
        let lcdHeight = Int(cfg["hw.lcd.height"] ?? "") ?? 1280
        let lcdDensity = Int(cfg["hw.lcd.density"] ?? "") ?? 320
        let gpuMode = cfg["hw.gpu.mode"] ?? "host"
        let dataPartitionBytes = parseBytes(cfg["disk.dataPartition.size"]) ?? 6_442_450_944
        let sysImg = cfg["image.sysdir.1"] ?? "system-images/android-25/default/arm64-v8a/"

        let keycode = (avdConf["set\\enforceKeycodeForwarding"] ?? "true").lowercased() == "true"
        let pauseMin = (avdConf["set\\pauseAvdWhenMinimized"] ?? "false").lowercased() == "true"

        return AVDConfig(
            avdId: avdId,
            displayName: displayName,
            abiType: abiType,
            cpuArch: cpuArch,
            cpuCores: cpuCores,
            ramMB: ramMB,
            lcdWidth: lcdWidth,
            lcdHeight: lcdHeight,
            lcdDensity: lcdDensity,
            gpuMode: gpuMode,
            dataPartitionBytes: dataPartitionBytes,
            systemImageRelPath: sysImg,
            target: target,
            enforceKeycodeForwarding: keycode,
            pauseWhenMinimized: pauseMin
        )
    }

    public static func parseMemoryMB(_ raw: String?) -> Int? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let direct = Int(raw) { return direct }
        let lower = raw.lowercased()
        if lower.hasSuffix("m"), let val = Int(lower.dropLast()) { return val }
        if lower.hasSuffix("mb"), let val = Int(lower.dropLast(2)) { return val }
        if lower.hasSuffix("g"), let val = Int(lower.dropLast()) { return val * 1024 }
        if lower.hasSuffix("gb"), let val = Int(lower.dropLast(2)) { return val * 1024 }
        return nil
    }

    public static func parseBytes(_ raw: String?) -> Int64? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let direct = Int64(raw) { return direct }
        let lower = raw.lowercased()
        if lower.hasSuffix("g"), let val = Int64(lower.dropLast()) { return val * 1024 * 1024 * 1024 }
        if lower.hasSuffix("m"), let val = Int64(lower.dropLast()) { return val * 1024 * 1024 }
        return nil
    }

    public static func updateKeyValueFile(at url: URL, updates: [String: String]) throws {
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var lines = existing.isEmpty ? [] : existing.components(separatedBy: .newlines)
        // Trim trailing empty line for clean rewrite
        while lines.last == "" { lines.removeLast() }

        var remaining = updates
        var output: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let eqIdx = trimmed.firstIndex(of: "="), !trimmed.hasPrefix("#"), !trimmed.hasPrefix("[") {
                let key = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
                if let newVal = remaining.removeValue(forKey: key) {
                    let separator = line.contains(" = ") ? " = " : "="
                    output.append("\(key)\(separator)\(newVal)")
                    continue
                }
            }
            output.append(line)
        }
        for key in remaining.keys.sorted() {
            if let val = remaining[key] {
                output.append("\(key) = \(val)")
            }
        }
        try (output.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    public static func updateAVDConf(
        at url: URL,
        enforceKeycodeForwarding: Bool,
        pauseWhenMinimized: Bool
    ) throws {
        let keycodeKey = "set\\enforceKeycodeForwarding"
        let pauseKey = "set\\pauseAvdWhenMinimized"
        let desired: [String: String] = [
            keycodeKey: enforceKeycodeForwarding ? "true" : "false",
            pauseKey: pauseWhenMinimized ? "true" : "false"
        ]

        if !FileManager.default.fileExists(atPath: url.path) {
            let fresh = renderFreshAVDConf(
                enforceKeycodeForwarding: enforceKeycodeForwarding,
                pauseWhenMinimized: pauseWhenMinimized
            )
            try fresh.write(to: url, atomically: true, encoding: .utf8)
            return
        }

        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var lines = existing.components(separatedBy: .newlines)
        while lines.last == "" { lines.removeLast() }

        var remaining = desired
        var out: [String] = []
        var hasPerAvdSection = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "[perAvd]" { hasPerAvdSection = true }
            if let eqIdx = trimmed.firstIndex(of: "=") {
                let key = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
                if let newVal = remaining.removeValue(forKey: key) {
                    out.append("\(key)=\(newVal)")
                    continue
                }
            }
            out.append(line)
        }
        if !remaining.isEmpty {
            if !hasPerAvdSection {
                out.append("[perAvd]")
            }
            for key in remaining.keys.sorted() {
                if let val = remaining[key] {
                    out.append("\(key)=\(val)")
                }
            }
        }
        try (out.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    public static func renderFreshConfigINI(_ config: AVDConfig) -> String {
        let image = config.systemImageRelPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = image.split(separator: "/", omittingEmptySubsequences: true)
        let api = components.first(where: { $0.hasPrefix("android-") }).flatMap { Int($0.dropFirst("android-".count)) }
            ?? Int(config.target.replacingOccurrences(of: "android-", with: "")) ?? 25
        let apiIndex = components.firstIndex(where: { $0.hasPrefix("android-") })
        let tag = apiIndex.flatMap { idx in components.indices.contains(idx + 1) ? String(components[idx + 1]) : nil } ?? "default"
        let heap = api >= 33 ? 512 : (api >= 30 ? 384 : 256)
        return """
        AvdId = \(config.avdId)
        avd.ini.displayname = \(config.displayName)
        abi.type = \(config.abiType)
        hw.cpu.arch = \(config.cpuArch)
        hw.cpu.ncore = \(config.cpuCores)
        hw.ramSize = \(config.ramMB)
        hw.lcd.width = \(config.lcdWidth)
        hw.lcd.height = \(config.lcdHeight)
        hw.lcd.density = \(config.lcdDensity)
        hw.keyboard = yes
        hw.gpu.enabled = yes
        hw.gpu.mode = \(config.gpuMode)
        hw.mainKeys = no
        disk.dataPartition.size = \(config.dataPartitionBytes)
        image.sysdir.1 = \(config.systemImageRelPath)
        tag.id = \(tag)
        tag.display = \(tag == "default" ? "Default" : tag.replacingOccurrences(of: "_", with: " ").capitalized)
        vm.heapSize = \(heap)
        showDeviceFrame = no
        """
    }

    public static func renderFreshAVDConf(enforceKeycodeForwarding: Bool, pauseWhenMinimized: Bool) -> String {
        """
        [perAvd]
        mic\\available=false
        set\\enforceKeycodeForwarding=\(enforceKeycodeForwarding ? "true" : "false")
        set\\pauseAvdWhenMinimized=\(pauseWhenMinimized ? "true" : "false")
        """
    }

    public static func renderFreshEmulatorUserINI(x: Int, y: Int) -> String {
        let uuid = Int64(Date().timeIntervalSince1970 * 1000)
        return """
        window.x = \(x)
        window.y = \(y)
        window.scale = -1.000000
        resizable.config.id = -1
        posture = 0
        uuid = \(uuid)
        """ + "\n"
    }

    public static func hasLockFiles(in dirURL: URL) -> Bool {
        guard let items = try? FileManager.default.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil) else {
            return false
        }
        return items.contains { $0.lastPathComponent.hasSuffix(".lock") }
    }

    /// Computes actual allocated disk blocks (`st_blocks * 512`) so sparse files reflect real disk usage.
    public static func allocatedDirectorySize(at url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }
}
