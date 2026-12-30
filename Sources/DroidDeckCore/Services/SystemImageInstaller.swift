import CryptoKit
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
            return "解压后的镜像目录缺少 system.img"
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
                  !raw.urlString.isEmpty,
                  raw.sizeBytes > 0 else {
                continue
            }
            let fullURL: URL
            if raw.urlString.hasPrefix("http://") || raw.urlString.hasPrefix("https://"),
               let direct = URL(string: raw.urlString) {
                fullURL = direct
            } else if let rel = URL(string: raw.urlString, relativeTo: repositoryBaseURL)?.absoluteURL {
                fullURL = rel
            } else {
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
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("droiddeck-img-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let zipURL = tempDir.appendingPathComponent(image.downloadURL.lastPathComponent)
        onProgress(ImageDownloadProgress(
            packagePath: image.packagePath,
            stage: "正在连接 Google 服务器...",
            fraction: 0.01,
            downloadedBytes: 0,
            totalBytes: image.sizeBytes
        ))

        try await downloadFile(
            from: image.downloadURL,
            to: zipURL,
            expectedBytes: image.sizeBytes,
            packagePath: image.packagePath,
            onProgress: onProgress
        )

        try Task.checkCancellation()

        // SHA-1 integrity verification
        if !image.sha1Hex.isEmpty {
            onProgress(ImageDownloadProgress(
                packagePath: image.packagePath,
                stage: "正在校验镜像完整性 (SHA-1)...",
                fraction: 0.88,
                downloadedBytes: image.sizeBytes,
                totalBytes: image.sizeBytes
            ))
            let actual = try Self.sha1Hex(of: zipURL)
            if actual.lowercased() != image.sha1Hex.lowercased() {
                throw SystemImageInstallerError.checksumMismatch(expected: image.sha1Hex, actual: actual)
            }
        }

        try Task.checkCancellation()

        // Extract using macOS native ditto (preserves permissions & symlinks cleanly)
        onProgress(ImageDownloadProgress(
            packagePath: image.packagePath,
            stage: "正在解压系统镜像...",
            fraction: 0.93,
            downloadedBytes: image.sizeBytes,
            totalBytes: image.sizeBytes
        ))
        let extractDir = tempDir.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        let unzip = await ShellRunner.run(
            executable: "/usr/bin/ditto",
            arguments: ["-xk", zipURL.path, extractDir.path],
            timeoutSeconds: 300
        )
        guard unzip.succeeded else {
            throw SystemImageInstallerError.extractFailed(unzip.stderr.isEmpty ? "ditto 退出码 \(unzip.exitCode)" : unzip.stderr)
        }

        // Locate directory containing system.img (Google zips normally unpack into `arm64-v8a/system.img`)
        guard let payloadDir = Self.findSystemImagePayloadDir(in: extractDir, fileManager: fm) else {
            throw SystemImageInstallerError.invalidArchiveLayout
        }

        let targetDir = URL(fileURLWithPath: sdkRoot, isDirectory: true)
            .appendingPathComponent(image.relativePath, isDirectory: true)
        let parentDir = targetDir.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        if fm.fileExists(atPath: targetDir.path) {
            try fm.removeItem(at: targetDir)
        }
        try fm.moveItem(at: payloadDir, to: targetDir)

        // Remove quarantine attributes if any so macOS never blocks access
        _ = await ShellRunner.run(
            executable: "/usr/bin/xattr",
            arguments: ["-dr", "com.apple.quarantine", targetDir.path],
            timeoutSeconds: 10
        )

        onProgress(ImageDownloadProgress(
            packagePath: image.packagePath,
            stage: "安装完成",
            fraction: 1.0,
            downloadedBytes: image.sizeBytes,
            totalBytes: image.sizeBytes
        ))
        return targetDir
    }

    private func downloadFile(
        from url: URL,
        to destination: URL,
        expectedBytes: Int64,
        packagePath: String,
        onProgress: @escaping @Sendable (ImageDownloadProgress) -> Void
    ) async throws {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue("DroidDeck/1.0", forHTTPHeaderField: "User-Agent")

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await URLSession.shared.bytes(for: request)
        } catch {
            throw SystemImageInstallerError.downloadFailed(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw SystemImageInstallerError.downloadFailed("HTTP \(http.statusCode)")
        }

        let total = response.expectedContentLength > 0 ? response.expectedContentLength : max(1, expectedBytes)
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(262_144)
        var downloaded: Int64 = 0
        var lastReported = Date.distantPast

        for try await byte in bytes {
            try Task.checkCancellation()
            buffer.append(byte)
            if buffer.count >= 131_072 {
                try handle.write(contentsOf: buffer)
                downloaded += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)

                let now = Date()
                if now.timeIntervalSince(lastReported) >= 0.15 {
                    lastReported = now
                    let frac = min(0.85, Double(downloaded) / Double(total) * 0.85)
                    let dlStr = ByteCountFormatter.string(fromByteCount: downloaded, countStyle: .file)
                    let totStr = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                    onProgress(ImageDownloadProgress(
                        packagePath: packagePath,
                        stage: "正在从 Google 下载（\(dlStr) / \(totStr)）...",
                        fraction: frac,
                        downloadedBytes: downloaded,
                        totalBytes: total
                    ))
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            downloaded += Int64(buffer.count)
        }
    }

    public static func sha1Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = Insecure.SHA1()
        while true {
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
