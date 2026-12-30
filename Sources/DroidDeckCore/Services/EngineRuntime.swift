import Foundation

/// Abstraction over the underlying Android virtualization engine so DroidDeck can
/// ship bundled Google Emulator + ADB today and swap in a self-developed engine later.
public enum EngineBackendKind: String, Equatable, Sendable {
    case bundledGoogleEmulator = "内置引擎 (Google Emulator)"
    case externalSDK = "外部 Android SDK"
    case customEngine = "自研引擎"
}

public struct ResolvedEngineRuntime: Equatable, Sendable {
    public let kind: EngineBackendKind
    public let engineRoot: String
    public let emulatorPath: String
    public let adbPath: String
    public let managedImagesRoot: String

    public init(
        kind: EngineBackendKind,
        engineRoot: String,
        emulatorPath: String,
        adbPath: String,
        managedImagesRoot: String
    ) {
        self.kind = kind
        self.engineRoot = engineRoot
        self.emulatorPath = emulatorPath
        self.adbPath = adbPath
        self.managedImagesRoot = managedImagesRoot
    }

    public var isBundled: Bool { kind == .bundledGoogleEmulator }
}

public enum EngineRuntimeResolver {
    /// Default writable root where DroidDeck stores downloaded Android system images.
    public static func defaultManagedSDKRoot(fileManager: FileManager = .default) -> String {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/DroidDeck/SDK", isDirectory: true)
            .path
    }

    /// Locates the read-only Runtime bundled inside `DroidDeck.app/Contents/Resources/Runtime`.
    public static func bundledRuntimeRoot(bundle: Bundle = .main, fileManager: FileManager = .default) -> String? {
        guard bundle.bundleURL.pathExtension == "app",
              let resources = bundle.resourceURL else {
            return nil
        }
        let runtimeDir = resources.appendingPathComponent("Runtime", isDirectory: true)
        let emu = runtimeDir.appendingPathComponent("emulator/emulator").path
        let adb = runtimeDir.appendingPathComponent("platform-tools/adb").path
        if isExecutableRegularFile(emu, fileManager) && isExecutableRegularFile(adb, fileManager) {
            return runtimeDir.path
        }
        return nil
    }

    /// Resolves the active engine runtime:
    /// 1. Embedded `DroidDeck.app/Contents/Resources/Runtime` (commercial turnkey mode)
    /// 2. External `settings.sdkRoot` fallback (for CLI dev runs or user-provided SDKs)
    public static func resolve(
        settings: GlobalSettings,
        bundledRoot: String? = bundledRuntimeRoot(),
        managedImagesRoot: String = defaultManagedSDKRoot(),
        fileManager: FileManager = .default
    ) -> ResolvedEngineRuntime {
        if let bundledRoot {
            let emu = URL(fileURLWithPath: bundledRoot).appendingPathComponent("emulator/emulator").path
            let adb = URL(fileURLWithPath: bundledRoot).appendingPathComponent("platform-tools/adb").path
            if isExecutableRegularFile(emu, fileManager) && isExecutableRegularFile(adb, fileManager) {
                return ResolvedEngineRuntime(
                    kind: .bundledGoogleEmulator,
                    engineRoot: bundledRoot,
                    emulatorPath: emu,
                    adbPath: adb,
                    managedImagesRoot: managedImagesRoot
                )
            }
        }
        return ResolvedEngineRuntime(
            kind: .externalSDK,
            engineRoot: settings.sdkRoot,
            emulatorPath: settings.emulatorPath,
            adbPath: settings.adbPath,
            managedImagesRoot: managedImagesRoot
        )
    }

    /// Ordered roots to search for installed `system-images/`.
    /// Checks DroidDeck's own managed SDK directory first, then user's configured `sdkRoot`.
    public static func imageSearchRoots(
        settings: GlobalSettings,
        managedImagesRoot: String = defaultManagedSDKRoot()
    ) -> [String] {
        var roots: [String] = []
        let candidates = [managedImagesRoot, settings.sdkRoot]
        for path in candidates {
            let normalized = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
            if !normalized.isEmpty, !roots.contains(normalized) {
                roots.append(normalized)
            }
        }
        return roots
    }

    /// Finds which SDK root contains a valid `system.img` for the given `image.sysdir.1` relative path.
    public static func findImageRoot(
        for relativePath: String,
        settings: GlobalSettings,
        managedImagesRoot: String = defaultManagedSDKRoot(),
        fileManager: FileManager = .default
    ) -> String? {
        for rootPath in imageSearchRoots(settings: settings, managedImagesRoot: managedImagesRoot) {
            let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL
            if let imageDir = safeSystemImageDirectory(relativePath, in: rootURL) {
                let sysImg = imageDir.appendingPathComponent("system.img").path
                if isReadableRegularFile(sysImg, fileManager) {
                    return rootURL.path
                }
            }
        }
        return nil
    }

    /// Preferred destination directory for newly downloaded system images.
    public static func preferredDownloadSDKRoot(
        settings: GlobalSettings,
        managedImagesRoot: String = defaultManagedSDKRoot(),
        fileManager: FileManager = .default
    ) -> String {
        // When running with bundled engine, store downloaded images in DroidDeck's own Application Support/SDK
        // unless user already has a writable ~/Library/Android/sdk/system-images.
        let externalSysImgs = URL(fileURLWithPath: settings.sdkRoot)
            .appendingPathComponent("system-images", isDirectory: true)
        if fileManager.fileExists(atPath: externalSysImgs.path),
           fileManager.isWritableFile(atPath: externalSysImgs.path) {
            return settings.sdkRoot
        }
        return managedImagesRoot
    }

    /// Ensures Google's `emulator` recognizes `sdkRoot` as a valid ANDROID_SDK_ROOT
    /// (requires `platforms/` and `platform-tools/` alongside `system-images/`).
    public static func ensureValidSDKRootLayout(
        sdkRoot: String,
        runtime: ResolvedEngineRuntime,
        fileManager: FileManager = .default
    ) {
        let rootURL = URL(fileURLWithPath: sdkRoot, isDirectory: true)
        let platformsURL = rootURL.appendingPathComponent("platforms", isDirectory: true)
        try? fileManager.createDirectory(at: platformsURL, withIntermediateDirectories: true)

        let platformToolsURL = rootURL.appendingPathComponent("platform-tools", isDirectory: true)
        let runtimePTDir = URL(fileURLWithPath: runtime.adbPath).deletingLastPathComponent()
        if !fileManager.fileExists(atPath: platformToolsURL.path) {
            // Symlink to bundled platform-tools when possible; otherwise create empty dir.
            if runtimePTDir.standardizedFileURL.path != platformToolsURL.standardizedFileURL.path {
                try? fileManager.createSymbolicLink(at: platformToolsURL, withDestinationURL: runtimePTDir)
            } else {
                try? fileManager.createDirectory(at: platformToolsURL, withIntermediateDirectories: true)
            }
        }
    }

    static func safeSystemImageDirectory(_ relative: String, in root: URL) -> URL? {
        guard !relative.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !relative.hasPrefix("/"),
              !relative.split(separator: "/").contains(".."),
              relative.rangeOfCharacter(from: .controlCharacters) == nil else {
            return nil
        }
        let image = root.appendingPathComponent(relative, isDirectory: true).standardizedFileURL
        let rootComponents = root.resolvingSymlinksInPath().pathComponents
        let fileComponents = image.appendingPathComponent("system.img").resolvingSymlinksInPath().pathComponents
        guard fileComponents.count > rootComponents.count + 1,
              fileComponents.starts(with: rootComponents) else {
            return nil
        }
        return image
    }

    static func isReadableRegularFile(_ path: String, _ fileManager: FileManager) -> Bool {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let attributes = try? fileManager.attributesOfItem(atPath: resolved),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.int64Value > 0 else {
            return false
        }
        return fileManager.isReadableFile(atPath: path)
    }

    static func isExecutableRegularFile(_ path: String, _ fileManager: FileManager) -> Bool {
        isReadableRegularFile(path, fileManager) && fileManager.isExecutableFile(atPath: path)
    }
}
