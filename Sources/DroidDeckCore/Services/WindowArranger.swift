import AppKit
import ApplicationServices
import Foundation

public struct GridWindowFrame: Equatable, Sendable {
    public let avdId: String
    public let pid: Int32?
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(avdId: String, pid: Int32?, x: Int, y: Int, width: Int, height: Int) {
        self.avdId = avdId
        self.pid = pid
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public enum WindowArrangeOutcome: Sendable {
    case arrangedLive(count: Int)
    case needsAccessibilityPermission(updatedDefaultsCount: Int)
    case noVisibleWindows(updatedDefaultsCount: Int)
}

public final class WindowArranger: Sendable {
    public init() {}

    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Pure coordinate math in top-left screen coordinates (origin at top-left of screen, matching macOS AX/AppleScript & emulator-user.ini).
    public static func computeGridFrames(
        items: [(avdId: String, pid: Int32?, lcdWidth: Int, lcdHeight: Int)],
        screenOriginX: Int,
        screenTopY: Int,
        screenWidth: Int,
        screenHeight: Int,
        columns: Int,
        preferredWidth: Int,
        gap: Int,
        chromeHeight: Int = 38,
        chromeWidth: Int = 0
    ) -> [GridWindowFrame] {
        guard !items.isEmpty else { return [] }
        let safeCols = max(1, min(columns, items.count))
        let rows = Int(ceil(Double(items.count) / Double(safeCols)))

        let maxCellWidth = max(220, (screenWidth - gap * (safeCols + 1)) / safeCols)
        let maxCellHeight = max(300, (screenHeight - gap * (rows + 1)) / rows)

        var frames: [GridWindowFrame] = []
        for (idx, item) in items.enumerated() {
            let row = idx / safeCols
            let col = idx % safeCols

            let aspect = Double(max(1, item.lcdHeight)) / Double(max(1, item.lcdWidth))
            var targetW = min(preferredWidth, maxCellWidth)
            let canvasWidth = max(100, targetW - chromeWidth)
            var targetH = Int((Double(canvasWidth) * aspect).rounded()) + chromeHeight

            if targetH > maxCellHeight {
                targetH = maxCellHeight
                targetW = max(chromeWidth + 100,
                              Int((Double(max(100, targetH - chromeHeight)) / aspect).rounded()) + chromeWidth)
            }

            let cellX = screenOriginX + gap + col * (maxCellWidth + gap)
            let cellY = screenTopY + gap + row * (maxCellHeight + gap)

            frames.append(GridWindowFrame(
                avdId: item.avdId,
                pid: item.pid,
                x: cellX,
                y: cellY,
                width: targetW,
                height: targetH
            ))
        }
        return frames
    }

    @MainActor
    public func arrangeWindows(
        instances: [EmulatorInstance],
        settings: GlobalSettings,
        nativeWindows: [String: NSWindow] = [:]
    ) async -> WindowArrangeOutcome {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let fullFrame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 875)

        // Convert AppKit bottom-left origin to top-left origin used by AppleScript / AX / emulator-user.ini
        let topBarHeight = Int((NSScreen.screens.first?.frame.maxY ?? fullFrame.maxY) - visibleFrame.maxY)
        let originX = Int(visibleFrame.minX)
        let screenW = Int(visibleFrame.width)
        let screenH = Int(visibleFrame.height)

        let guiRunning = instances.filter {
            if nativeWindows[$0.id] != nil { return true }
            if case .runningGUI = $0.state { return !$0.readOnly }
            return false
        }

        let defaults = instances.filter { $0.nativeEndpoint == nil && $0.profile.useNativeWindow != true && !$0.readOnly }
        // Only Qt reads emulator-user.ini.
        let allFrames = Self.computeGridFrames(
            items: defaults.map { ($0.config.avdId, $0.state.pid, $0.config.lcdWidth, $0.config.lcdHeight) },
            screenOriginX: originX,
            screenTopY: topBarHeight,
            screenWidth: screenW,
            screenHeight: screenH,
            columns: settings.gridColumns,
            preferredWidth: settings.gridWindowWidth,
            gap: settings.gridGap
        )
        var updatedIni = 0
        for (inst, frame) in zip(defaults, allFrames) {
            let userIni = URL(fileURLWithPath: inst.avdDirPath).appendingPathComponent("emulator-user.ini")
            if (try? AVDStore.updateKeyValueFile(at: userIni, updates: [
                "window.x": "\(frame.x)",
                "window.y": "\(frame.y)"
            ])) != nil {
                updatedIni += 1
            }
        }

        guard !guiRunning.isEmpty else {
            return .noVisibleWindows(updatedDefaultsCount: updatedIni)
        }

        let liveFrames = Self.computeGridFrames(
            items: guiRunning.map { item in
                let size = (nativeWindows[item.id]?.windowController as? NativePlayerWindowController)?.canvas.geometry
                return (item.id, item.state.pid, size?.width ?? item.config.lcdWidth, size?.height ?? item.config.lcdHeight)
            },
            screenOriginX: originX,
            screenTopY: topBarHeight,
            screenWidth: screenW,
            screenHeight: screenH,
            columns: settings.gridColumns,
            preferredWidth: settings.gridWindowWidth,
            gap: settings.gridGap,
            chromeHeight: nativeWindows.isEmpty ? 38 : 70
            ,chromeWidth: nativeWindows.isEmpty ? 0 : 47
        )

        var arranged = 0
        for frame in liveFrames {
            guard let window = nativeWindows[frame.avdId] else { continue }
            let x = CGFloat(frame.x)
            let y = visibleFrame.maxY - CGFloat(frame.y - topBarHeight + frame.height)
            window.deminiaturize(nil)
            window.setFrame(CGRect(x: x, y: y, width: CGFloat(frame.width), height: CGFloat(frame.height)), display: true)
            arranged += 1
        }
        let qt = liveFrames.filter { nativeWindows[$0.avdId] == nil }
        guard !qt.isEmpty else { return .arrangedLive(count: arranged) }
        guard Self.isAccessibilityTrusted(prompt: true) else {
            return .needsAccessibilityPermission(updatedDefaultsCount: updatedIni)
        }
        for frame in qt {
            guard let pid = frame.pid else { continue }
            let script = """
            tell application "System Events"
                set targetProc to first process whose unix id is \(pid)
                set frontmost of targetProc to true
                if (count of windows of targetProc) > 0 then
                    set mainWin to window 1 of targetProc
                    set position of mainWin to {\(frame.x), \(frame.y)}
                    try
                        set size of mainWin to {\(frame.width), \(frame.height)}
                    end try
                end if
            end tell
            """
            let res = await ShellRunner.run(
                executable: "/usr/bin/osascript",
                arguments: ["-e", script],
                timeoutSeconds: 4
            )
            if res.succeeded {
                arranged += 1
            }
        }

        return .arrangedLive(count: arranged)
    }
}
