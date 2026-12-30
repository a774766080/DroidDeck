import DroidDeckCore
import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension ManagerViewModel {
// MARK: - Helpers

    static func preparePackageInstaller(adbPath: String, serial: String) async {
        let apiResult = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "getprop", "ro.build.version.sdk"],
            timeoutSeconds: 3
        )
        let api = Int(apiResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        guard api > 0, api <= 25 else { return }
        _ = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "settings", "put", "secure", "install_non_market_apps", "1"],
            timeoutSeconds: 3
        )
    }

    func applyPendingImmediately(avdId: String) {
        guard let pending = pendingStates[avdId] else { return }
        if let idx = instances.firstIndex(where: { $0.id == avdId }) {
            instances[idx].state = pending
        }
    }

    public func showToast(_ text: String, style: ToastMessage.Style) {
        toastTask?.cancel()
        toast = ToastMessage(text: text, style: style)
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if !Task.isCancelled {
                toast = nil
            }
        }
    }
}
