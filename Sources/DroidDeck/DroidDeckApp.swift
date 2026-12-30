import DroidDeckCore
import AppKit
import SwiftUI

/// Bypasses macOS 27.3 SDK `@State` macro lookup (which requires Xcode's SwiftUIMacros plugin)
/// while using the exact same underlying `SwiftUI.State<Value>` property wrapper.
public typealias LocalState<Value> = SwiftUI.State<Value>

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onReopenMainWindow: (() -> Void)?
    var onOpenFiles: (([URL]) -> Void)?
    private var pendingOpenFiles: [URL] = []

    func takePendingOpenFiles() -> [URL] {
        defer { pendingOpenFiles.removeAll() }
        return pendingOpenFiles
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let apkFiles = urls.filter { $0.pathExtension.caseInsensitiveCompare("apk") == .orderedSame }
        guard !apkFiles.isEmpty else { return }
        if let onOpenFiles {
            onOpenFiles(apkFiles)
        } else {
            pendingOpenFiles.append(contentsOf: apkFiles)
        }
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
    @AppStorage("droiddeck.appearance") private var appearanceRaw: String = AppAppearance.dark.rawValue

    private var appearance: AppAppearance {
        AppAppearance(rawValue: appearanceRaw) ?? .dark
    }

    private func syncNSAppearance(_ mode: AppAppearance) {
        switch mode {
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .system: NSApp.appearance = nil
        }
    }

    var body: some Scene {
        Window("DroidDeck", id: "main") {
            MainWindowView(vm: vm, appearanceRaw: $appearanceRaw)
                .preferredColorScheme(appearance.colorScheme)
                .onOpenURL { url in vm.openLauncher(url) }
                .onChange(of: appearanceRaw) { _, newValue in
                    syncNSAppearance(AppAppearance(rawValue: newValue) ?? .dark)
                }
                .onAppear {
                    syncNSAppearance(appearance)
                    appDelegate.onReopenMainWindow = { [openWindow] in
                        openWindow(id: "main")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    appDelegate.onOpenFiles = { [weak vm = vm] urls in
                        vm?.handleOpenedFiles(urls)
                    }
                    let pending = appDelegate.takePendingOpenFiles()
                    if !pending.isEmpty {
                        vm.handleOpenedFiles(pending)
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1140, height: 680)
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            MenuBarView(vm: vm) {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            .preferredColorScheme(appearance.colorScheme)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "iphone.gen3")
                if vm.hostStats.runningCount > 0 {
                    Text("\(vm.hostStats.runningCount)")
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}
