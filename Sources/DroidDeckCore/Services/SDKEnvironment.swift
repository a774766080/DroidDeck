import Foundation

public struct SDKEnvironmentReport: Equatable, Sendable {
    public let sdkRoot: String
    public let emulatorPath: String
    public let adbPath: String
    public let systemImagePath: String
    public let issues: [String]
    public let usesBundledEngine: Bool

    public var isReady: Bool { issues.isEmpty }

    public init(sdkRoot: String, emulatorPath: String, adbPath: String,
                systemImagePath: String, issues: [String], usesBundledEngine: Bool = false) {
        self.sdkRoot = sdkRoot
        self.emulatorPath = emulatorPath
        self.adbPath = adbPath
        self.systemImagePath = systemImagePath
        self.issues = issues
        self.usesBundledEngine = usesBundledEngine
    }
}

public enum SDKEnvironmentChecker {
    public static func inspect(
        settings: GlobalSettings,
        instance: EmulatorInstance? = nil,
        runtime: ResolvedEngineRuntime? = nil,
        fileManager: FileManager = .default
    ) -> SDKEnvironmentReport {
        let resolved = runtime ?? EngineRuntimeResolver.resolve(settings: settings, fileManager: fileManager)

        var issues = [String]()
        let emulatorPath = resolved.emulatorPath
        let adbPath = resolved.adbPath
        var effectiveSDKRoot = settings.sdkRoot

        if resolved.isBundled {
            for (path, component) in [(emulatorPath, "内置 Android Emulator"), (adbPath, "内置 ADB")] {
                if !readableFile(path, fileManager) || !fileManager.isExecutableFile(atPath: path) {
                    issues.append("内置引擎文件缺失或无执行权限：\(component)（\(path)）。")
                }
            }
        } else {
            guard validAbsolutePath(settings.sdkRoot) else {
                return SDKEnvironmentReport(sdkRoot: settings.sdkRoot, emulatorPath: settings.emulatorPath,
                                            adbPath: settings.adbPath, systemImagePath: "",
                                            issues: ["请在全局设置中选择 Android SDK 目录的绝对路径。"],
                                            usesBundledEngine: false)
            }
            let root = URL(fileURLWithPath: settings.sdkRoot, isDirectory: true).standardizedFileURL
            effectiveSDKRoot = root.path
            var directory: ObjCBool = false
            guard fileManager.fileExists(atPath: root.path, isDirectory: &directory), directory.boolValue else {
                return SDKEnvironmentReport(sdkRoot: root.path, emulatorPath: emulatorPath, adbPath: adbPath,
                                            systemImagePath: "", issues: ["请在全局设置中重新选择 Android SDK 目录，当前目录不可用（\(root.path)）。"],
                                            usesBundledEngine: false)
            }
            for (path, component) in [(emulatorPath, "Android Emulator"), (adbPath, "Android SDK Platform-Tools")] {
                if !readableFile(path, fileManager) || !fileManager.isExecutableFile(atPath: path) {
                    issues.append("请在 SDK Manager 中安装或修复 \(component)，并检查执行权限（\(path)）。")
                }
            }
        }

        var imagePath = ""
        if let instance {
            let candidateRoots: [String] = resolved.isBundled
                ? EngineRuntimeResolver.imageSearchRoots(settings: settings, managedImagesRoot: resolved.managedImagesRoot)
                : [effectiveSDKRoot, resolved.managedImagesRoot]

            var foundValidDir = false
            var foundReadableImg = false
            var checkedPathHint = ""

            for rootStr in candidateRoots {
                guard validAbsolutePath(rootStr) else { continue }
                let rootURL = URL(fileURLWithPath: rootStr, isDirectory: true).standardizedFileURL
                if let image = systemImageDirectory(instance.config.systemImageRelPath, in: rootURL) {
                    foundValidDir = true
                    let file = image.appendingPathComponent("system.img").path
                    if checkedPathHint.isEmpty { checkedPathHint = file }
                    if readableFile(file, fileManager) {
                        imagePath = image.path
                        effectiveSDKRoot = rootURL.path
                        foundReadableImg = true
                        break
                    }
                }
            }

            if !foundValidDir {
                issues.append("系统镜像路径无效，请检查该实例 config.ini 的 image.sysdir.1 并使用 SDK 目录内的相对路径。")
            } else if !foundReadableImg {
                issues.append("未找到该实例所需的系统镜像（\(checkedPathHint)），可在「系统镜像管理」中一键从 Google 下载安装。")
            }

            if instance.profile.useCustomRamdisk {
                let path = instance.profile.customRamdiskPath
                if !validAbsolutePath(path) || !readableFile(path, fileManager) {
                    let detail = path.isEmpty ? "" : "（\(path)）"
                    issues.append("请在实例设置中选择可读的 Root Ramdisk 文件，或关闭自定义挂载\(detail)。")
                }
            }
        }

        return SDKEnvironmentReport(
            sdkRoot: effectiveSDKRoot,
            emulatorPath: emulatorPath,
            adbPath: adbPath,
            systemImagePath: imagePath,
            issues: issues,
            usesBundledEngine: resolved.isBundled
        )
    }

    private static func validAbsolutePath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private static func readableFile(_ path: String, _ fileManager: FileManager) -> Bool {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let attributes = try? fileManager.attributesOfItem(atPath: resolved),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.int64Value > 0 else { return false }
        return fileManager.isReadableFile(atPath: path)
    }

    private static func systemImageDirectory(_ relative: String, in root: URL) -> URL? {
        EngineRuntimeResolver.safeSystemImageDirectory(relative, in: root)
    }
}
