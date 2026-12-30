import CryptoKit
import Darwin
import Foundation

public struct RemoteSystemImage: Identifiable, Hashable, Sendable {
    public var id: String { packagePath }
    public let packagePath: String       // e.g. "system-images;android-25;default;arm64-v8a"
    public let relativePath: String      // e.g. "system-images/android-25/default/arm64-v8a/"
    public let apiLevel: Int
    public let tag: String               // "default"
    public let abi: String               // "arm64-v8a"
    public let displayName: String
    public let revision: String
    public let downloadURL: URL
    public let sizeBytes: Int64
    public let sha1Hex: String
    public let recommended: Bool

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

public struct ImageDownloadProgress: Equatable, Sendable {
    public let packagePath: String
    public let stage: String
    public let fraction: Double // 0.0 ... 1.0
    public let downloadedBytes: Int64
    public let totalBytes: Int64

    public init(packagePath: String, stage: String, fraction: Double, downloadedBytes: Int64, totalBytes: Int64) {
        self.packagePath = packagePath
        self.stage = stage
        self.fraction = fraction
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
    }
}

public enum SystemImageInstallerError: LocalizedError {
    case manifestFetchFailed(String)
    case manifestParseFailed
    case downloadFailed(String)
    case checksumMismatch(expected: String, actual: String)
    case extractFailed(String)
    case invalidArchiveLayout
    case replacementFailed(String)

    public var errorDescription: String? {
        switch self {
        case .manifestFetchFailed(let detail):
            return "无法拉取 Google 官方镜像清单：\(detail)"
        case .manifestParseFailed:
            return "解析 Google 镜像清单失败"
        case .downloadFailed(let detail):
            return "下载镜像失败：\(detail)"
        case .checksumMismatch(let expected, let actual):
            return "镜像 SHA-1 校验失败（期望 \(expected.prefix(10))，实际 \(actual.prefix(10))）"
        case .extractFailed(let detail):
            return "解压系统镜像失败：\(detail)"
        case .invalidArchiveLayout:
            return "镜像缺少有效的 system.img 或 ramdisk.img，请刷新列表后重新下载。"
        case .replacementFailed(let detail):
            return "无法安全替换镜像，已保留原目录。请检查磁盘空间和目录权限后重试（\(detail)）。"
        }
    }
}

public final class SystemImageInstaller: Sendable {
    public static let manifestURL = URL(string: "https://dl.google.com/android/repository/sys-img/android/sys-img2-3.xml")!
    public static let repositoryBaseURL = URL(string: "https://dl.google.com/android/repository/sys-img/android/")!

    public init() {}

    /// Fetches the official Google Android system image manifest and returns Apple Silicon (arm64-v8a) images.
    public func fetchCatalog() async throws -> [RemoteSystemImage] {
        var req = URLRequest(url: Self.manifestURL)
        req.timeoutInterval = 20
        req.setValue("DroidDeck/1.0", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw SystemImageInstallerError.manifestFetchFailed(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw SystemImageInstallerError.manifestFetchFailed("HTTP \(http.statusCode)")
        }

        let parsed = try Self.parseManifest(data: data)
        guard !parsed.isEmpty else {
            throw SystemImageInstallerError.manifestParseFailed
        }
        return parsed
    }

    /// Parses Google's `sys-img2-3.xml` into sorted ARM64 `RemoteSystemImage` entries (Android 7.1 recommended first).
    public static func parseManifest(data: Data) throws -> [RemoteSystemImage] {
        let delegate = SysImgXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw SystemImageInstallerError.manifestParseFailed
        }

        // Keep default AOSP arm64-v8a images for clean compatibility (API 25, 28, 29, 30, 31, 33, 34, 35)
        let allowedAPIs: Set<Int> = [25, 28, 29, 30, 31, 33, 34, 35]
        var bestByPath: [String: RemoteSystemImage] = [:]

        for raw in delegate.entries {
            guard raw.abi == "arm64-v8a",
                  raw.tag == "default",
                  allowedAPIs.contains(raw.apiLevel),
                  raw.packagePath == "system-images;android-\(raw.apiLevel);default;arm64-v8a",
                  raw.sizeBytes > 0,
                  raw.sha1Hex.utf8.count == 40, raw.sha1Hex.allSatisfy(\.isHexDigit),
                  let fullURL = URL(string: raw.urlString, relativeTo: repositoryBaseURL)?.absoluteURL,
                  fullURL.deletingLastPathComponent() == repositoryBaseURL,
                  fullURL.pathExtension == "zip" else {
                continue
            }

            let relPath = "system-images/android-\(raw.apiLevel)/\(raw.tag)/\(raw.abi)/"
            let versionTitle = androidName(for: raw.apiLevel)
            let display = "\(versionTitle) (API \(raw.apiLevel) · ARM64)"
            let candidate = RemoteSystemImage(
                packagePath: raw.packagePath,
                relativePath: relPath,
                apiLevel: raw.apiLevel,
                tag: raw.tag,
                abi: raw.abi,
                displayName: display,
                revision: raw.revision,
                downloadURL: fullURL,
                sizeBytes: raw.sizeBytes,
                sha1Hex: raw.sha1Hex.lowercased(),
                recommended: raw.apiLevel == 25
            )
            if let existing = bestByPath[candidate.packagePath] {
                if candidate.revision.compare(existing.revision, options: .numeric) == .orderedDescending {
                    bestByPath[candidate.packagePath] = candidate
                }
            } else {
                bestByPath[candidate.packagePath] = candidate
            }
        }

        return bestByPath.values.sorted { lhs, rhs in
            if lhs.recommended != rhs.recommended { return lhs.recommended }
            return lhs.apiLevel < rhs.apiLevel
        }
    }

    /// Downloads, verifies SHA-1, and extracts an official Google system image into `<sdkRoot>/system-images/...`.
    public func install(
        image: RemoteSystemImage,
        intoSDKRoot sdkRoot: String,
        onProgress: @escaping @Sendable (ImageDownloadProgress) -> Void
    ) async throws -> URL {
        try Task.checkCancellation()
        onProgress(.init(packagePath: image.packagePath, stage: "正在连接 Google 服务器...",
                         fraction: 0, downloadedBytes: 0, totalBytes: image.sizeBytes))
        var request = URLRequest(url: image.downloadURL)
        request.timeoutInterval = 60
        request.setValue("DroidDeck/1.0", forHTTPHeaderField: "User-Agent")
        let zipURL: URL
        let response: URLResponse
        do {
            let progress = DownloadObserver(image: image, report: onProgress)
            (zipURL, response) = try await URLSession.shared.download(for: request, delegate: progress)
        } catch {
            try Task.checkCancellation()
            throw SystemImageInstallerError.downloadFailed(error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: zipURL) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw SystemImageInstallerError.downloadFailed("HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)，请检查网络后重试。")
        }
        return try await installArchive(zipURL, image: image, sdkRoot: sdkRoot, onProgress: onProgress)
    }

    func installArchive(_ zipURL: URL, image: RemoteSystemImage, sdkRoot: String,
                        onProgress: @escaping @Sendable (ImageDownloadProgress) -> Void) async throws -> URL {
        try Task.checkCancellation()
        let fm = FileManager.default
        let attributes = try fm.attributesOfItem(atPath: zipURL.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard size == image.sizeBytes else {
            throw SystemImageInstallerError.downloadFailed("文件大小不符（收到 \(size) 字节，预期 \(image.sizeBytes) 字节），请刷新列表后重试。")
        }
        func stage(_ name: String, _ fraction: Double) {
            onProgress(.init(packagePath: image.packagePath, stage: name, fraction: fraction,
                             downloadedBytes: size, totalBytes: size))
        }
        stage("正在校验镜像完整性 (SHA-1)...", 0.88)
        let actual = try Self.sha1Hex(of: zipURL)
        guard actual == image.sha1Hex.lowercased() else {
            throw SystemImageInstallerError.checksumMismatch(expected: image.sha1Hex, actual: actual)
        }
        try Task.checkCancellation()

        // Stage beside the destination so the final directory exchange is a single filesystem operation.
        let root = URL(fileURLWithPath: sdkRoot, isDirectory: true)
        guard let target = EngineRuntimeResolver.safeSystemImageDirectory(image.relativePath, in: root) else {
            throw SystemImageInstallerError.replacementFailed("镜像路径超出 SDK 目录")
        }
        let parent = target.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        guard parent.resolvingSymlinksInPath().pathComponents.starts(with: root.resolvingSymlinksInPath().pathComponents) else {
            throw SystemImageInstallerError.replacementFailed("镜像路径超出 SDK 目录")
        }
        let staging = parent.appendingPathComponent(".droiddeck-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        stage("正在解压系统镜像...", 0.93)
        let unzip = await ShellRunner.run(executable: "/usr/bin/ditto",
            arguments: ["-xk", zipURL.path, staging.path], timeoutSeconds: 300)
        try Task.checkCancellation()
        guard unzip.succeeded else {
            throw SystemImageInstallerError.extractFailed(unzip.stderr.isEmpty ? "ditto 退出码 \(unzip.exitCode)" : unzip.stderr)
        }
        guard let payload = Self.findSystemImagePayloadDir(in: staging, fileManager: fm),
              ["system.img", "ramdisk.img"].allSatisfy({ name in
                  let file = payload.appendingPathComponent(name)
                  return file.resolvingSymlinksInPath().pathComponents.starts(with: staging.resolvingSymlinksInPath().pathComponents)
                      && EngineRuntimeResolver.isReadableRegularFile(file.path, fm)
              }) else { throw SystemImageInstallerError.invalidArchiveLayout }

        try Self.commit(payload, to: target)
        stage("安装完成", 1)
        return target
    }

    static func commit(_ payload: URL, to target: URL) throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        var directory: ObjCBool = false
        let exists = fm.fileExists(atPath: target.path, isDirectory: &directory)
        if exists {
            guard directory.boolValue, (try target.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
                throw SystemImageInstallerError.replacementFailed("目标不是普通目录")
            }
        }
        // On success the old directory is inside staging and its defer cleans it up.
        let flags = exists ? RENAME_SWAP : RENAME_EXCL
        guard renamex_np(payload.path, target.path, UInt32(flags)) == 0 else {
            throw SystemImageInstallerError.replacementFailed(String(cString: strerror(errno)))
        }
    }

    public static func sha1Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = Insecure.SHA1()
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func findSystemImagePayloadDir(in root: URL, fileManager: FileManager) -> URL? {
        if fileManager.fileExists(atPath: root.appendingPathComponent("system.img").path) {
            return root
        }
        guard let children = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for child in children {
            if fileManager.fileExists(atPath: child.appendingPathComponent("system.img").path) {
                return child
            }
        }
        return nil
    }

    private static func androidName(for api: Int) -> String {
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
}

// URLSession's async download API owns its completion handler. Observe the
// single created task instead of relying on download delegate callbacks.
private final class DownloadObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private var observation: NSKeyValueObservation?
    let image: RemoteSystemImage
    let report: @Sendable (ImageDownloadProgress) -> Void

    init(image: RemoteSystemImage, report: @escaping @Sendable (ImageDownloadProgress) -> Void) {
        self.image = image
        self.report = report
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.observe(\.countOfBytesReceived, options: [.old, .new]) { [image, report] task, change in
            guard let bytes = change.newValue, bytes > 0 else { return }
            let total = image.sizeBytes
            guard bytes <= total else { task.cancel(); return }
            let percent = Double(bytes) / Double(total) * 100
            guard Int(percent) > Int(Double(change.oldValue ?? 0) / Double(total) * 100) else { return }
            let current = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            report(.init(packagePath: image.packagePath, stage: "正在下载（\(current) / \(image.formattedSize)）...",
                         fraction: percent * 0.0085, downloadedBytes: bytes, totalBytes: total))
        }
    }
}

// MARK: - Minimal XMLParser for Google sys-img2-3.xml

private final class SysImgXMLDelegate: NSObject, XMLParserDelegate {
    struct RawEntry {
        var packagePath = ""
        var apiLevel = 0
        var tag = ""
        var abi = ""
        var revision = ""
        var urlString = ""
        var sizeBytes: Int64 = 0
        var sha1Hex = ""
    }

    var entries: [RawEntry] = []

    private var inPackage = false
    private var inRevision = false
    private var inTag = false
    private var inComplete = false
    private var currentText = ""

    private var currentPath = ""
    private var currentAPI = 0
    private var currentTag = ""
    private var currentABI = ""
    private var revMajor = ""
    private var revMinor = ""
    private var revMicro = ""
    private var currentSize: Int64 = 0
    private var currentURL = ""
    private var currentSHA1 = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = localName(elementName)
        currentText = ""
        switch local {
        case "remotePackage":
            inPackage = true
            currentPath = attributeDict["path"] ?? ""
            currentAPI = 0
            currentTag = ""
            currentABI = ""
            revMajor = ""; revMinor = ""; revMicro = ""
            currentSize = 0; currentURL = ""; currentSHA1 = ""
        case "revision" where inPackage:
            inRevision = true
        case "tag" where inPackage:
            inTag = true
        case "complete" where inPackage:
            inComplete = true
            currentSize = 0; currentURL = ""; currentSHA1 = ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText.append(string)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        let local = localName(elementName)
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        switch local {
        case "api-level" where inPackage:
            currentAPI = Int(text) ?? 0
        case "abi" where inPackage:
            currentABI = text
        case "id" where inTag:
            currentTag = text
        case "tag":
            inTag = false
        case "major" where inRevision:
            revMajor = text
        case "minor" where inRevision:
            revMinor = text
        case "micro" where inRevision:
            revMicro = text
        case "revision":
            inRevision = false
        case "size" where inComplete:
            currentSize = Int64(text) ?? 0
        case "checksum" where inComplete:
            currentSHA1 = text
        case "url" where inComplete:
            currentURL = text
        case "complete":
            inComplete = false
        case "remotePackage":
            let rev = [revMajor, revMinor, revMicro].filter { !$0.isEmpty }.joined(separator: ".")
            if !currentPath.isEmpty && !currentURL.isEmpty {
                entries.append(RawEntry(
                    packagePath: currentPath,
                    apiLevel: currentAPI,
                    tag: currentTag,
                    abi: currentABI,
                    revision: rev.isEmpty ? "1" : rev,
                    urlString: currentURL,
                    sizeBytes: currentSize,
                    sha1Hex: currentSHA1
                ))
            }
            inPackage = false
        default:
            break
        }
        currentText = ""
    }

    private func localName(_ name: String) -> String {
        if let idx = name.lastIndex(of: ":") {
            return String(name[name.index(after: idx)...])
        }
        return name
    }
}
