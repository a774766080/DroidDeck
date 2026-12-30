import DroidDeckCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct LogViewerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var vm: ManagerViewModel
    let instance: EmulatorInstance

    @LocalState private var logText: String = ""
    @LocalState private var filterText: String = ""
    @LocalState private var autoRefresh: Bool = true
    @LocalState private var logURL: URL = URL(fileURLWithPath: "/dev/null")

    public init(vm: ManagerViewModel, instance: EmulatorInstance) {
        self.vm = vm
        self.instance = instance
    }

    private var displayedText: String {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return logText }
        return logText
            .components(separatedBy: .newlines)
            .filter { $0.lowercased().contains(q) }
            .joined(separator: "\n")
    }

    public var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                icon: "doc.text.magnifyingglass",
                title: "运行日志 · \(instance.config.displayName)",
                subtitle: logURL.path
            ) {
                HStack(spacing: 8) {
                    TextField("过滤关键字", text: $filterText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                    Toggle("自动刷新", isOn: $autoRefresh)
                        .toggleStyle(.checkbox)
                    Button("清空") {
                        try? vm.toolbox.clearLog(url: logURL)
                        reloadLog()
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                    Button("定位") {
                        NSWorkspace.shared.activateFileViewerSelecting([logURL])
                    }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                }
            }

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            ScrollView {
                Text(displayedText)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Color(red: 0.85, green: 0.90, blue: 0.92))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .background(Color(red: 0.06, green: 0.072, blue: 0.09))

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            HStack {
                Button("手动刷新") { reloadLog() }
                    .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(DeckPrimaryButtonStyle(compact: true))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(DeckTheme.sidebarBackground(scheme))
        }
        .frame(width: 760, height: 520)
        .onAppear {
            logURL = vm.toolbox.resolveLogFileURL(for: instance, settings: vm.settings)
            reloadLog()
        }
        .task(id: autoRefresh) {
            while autoRefresh && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                reloadLog()
            }
        }
    }

    private func reloadLog() {
        logText = vm.toolbox.readLogTail(url: logURL)
    }
}

// MARK: - Global Settings Sheet

