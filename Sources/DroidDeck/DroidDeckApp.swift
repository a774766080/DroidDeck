import DroidDeckCore
import AppKit
import SwiftUI

/// Bypasses macOS 27.3 SDK `@State` macro lookup (which requires Xcode's SwiftUIMacros plugin)
/// while using the exact same underlying `SwiftUI.State<Value>` property wrapper.
public typealias LocalState<Value> = SwiftUI.State<Value>

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onReopenMainWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in the menu bar when the main window is closed
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            onReopenMainWindow?()
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }
}

@main
struct DroidDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var vm = ManagerViewModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("DroidDeck", id: "main") {
            MainWindowView(vm: vm)
                .onAppear {
                    appDelegate.onReopenMainWindow = { [openWindow] in
                        openWindow(id: "main")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
        }
        .defaultSize(width: 980, height: 620)
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            MenuBarView(vm: vm) {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: vm.hostStats.runningCount > 0 ? "square.grid.2x2.fill" : "square.grid.2x2")
                if vm.hostStats.runningCount > 0 {
                    Text("\(vm.hostStats.runningCount)")
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}
