import Foundation

public enum ProfileStoreError: LocalizedError, Equatable {
    case unreadable(URL)
    case malformed(URL)
    case unsupportedVersion(URL, Int)
    case migrationRequired(URL)
    case writeFailed(URL)
    case verificationFailed(URL, backup: URL)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let url):
            return "无法读取配置，请检查访问权限。\n\(url.path)"
        case .malformed(let url):
            return "配置内容损坏或字段不完整。请先保留原文件，再从备份恢复。\n\(url.path)"
        case .unsupportedVersion(let url, let version):
            return "此配置使用暂不支持的版本 \(version)，请使用兼容的 DroidDeck 打开。\n\(url.path)"
        case .migrationRequired(let url):
            return "发现未迁移的配置，请重新读取后再保存。\n\(url.path)"
        case .writeFailed(let url):
            return "无法保存配置或备份，请检查目录权限和磁盘空间。\n\(url.path)"
        case .verificationFailed(let url, let backup):
            return "迁移校验失败，请从备份恢复。\n配置 \(url.path)\n备份 \(backup.path)"
        }
    }
}

extension AVDStore {
    private struct Header: Decodable {
        let schemaVersion: Int?

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = fields.contains(.schemaVersion) ? try fields.decode(Int.self, forKey: .schemaVersion) : nil
        }

        enum CodingKeys: CodingKey { case schemaVersion }
    }

    private func readProfiles(at url: URL) throws -> (data: Data, store: PersistedStore)? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            throw ProfileStoreError.unreadable(url)
        }

        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else {
            throw ProfileStoreError.malformed(url)
        }
        if let version = header.schemaVersion, version != PersistedStore.currentSchemaVersion {
            throw ProfileStoreError.unsupportedVersion(url, version)
        }
        guard let decoded = try? decoder.decode(PersistedStore.self, from: data) else {
            throw ProfileStoreError.malformed(url)
        }
        return (data, decoded)
    }

    public func loadPersistedStore() throws -> PersistedStore {
        if let current = try readProfiles(at: storeFileURL) {
            if current.store.schemaVersion != nil { return current.store }
            return try migrate(current.data, store: current.store)
        }
        return PersistedStore()
    }

    private func migrate(_ original: Data, store: PersistedStore) throws -> PersistedStore {
        let dir = storeFileURL.deletingLastPathComponent()
        let backup = dir.appendingPathComponent("profiles-\(UUID().uuidString).json.bak")
        do {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            try original.write(to: backup, options: .withoutOverwriting)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
            guard try Data(contentsOf: backup) == original else {
                throw ProfileStoreError.writeFailed(backup)
            }
        } catch {
            throw ProfileStoreError.writeFailed(backup)
        }
        var updated = store
        updated.schemaVersion = PersistedStore.currentSchemaVersion
        try writeProfiles(updated)
        guard let verified = try? readProfiles(at: storeFileURL), verified.store == updated else {
            throw ProfileStoreError.verificationFailed(storeFileURL, backup: backup)
        }
        return updated
    }

    // Check the destination again before a scan or edit writes it. It may have
    // been replaced by a newer app or damaged since the last successful load.
    func validateProfileDestination() throws {
        if let current = try readProfiles(at: storeFileURL) {
            if current.store.schemaVersion == nil {
                throw ProfileStoreError.migrationRequired(storeFileURL)
            }
        }
    }

    public func savePersistedStore(_ store: PersistedStore) throws {
        try validateProfileDestination()
        var current = store
        current.schemaVersion = PersistedStore.currentSchemaVersion
        try writeProfiles(current)
    }

    private func writeProfiles(_ store: PersistedStore) throws {
        do {
            try fileManager.createDirectory(at: storeFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(store).write(to: storeFileURL, options: .atomic)
        } catch {
            throw ProfileStoreError.writeFailed(storeFileURL)
        }
    }
}
