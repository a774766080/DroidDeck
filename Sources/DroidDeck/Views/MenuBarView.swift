import DroidDeckCore
import AppKit
import SwiftUI

public struct MenuBarView: View {
    @ObservedObject var vm: ManagerViewModel
    let openMainWindow: () -> Void

    public init(vm: ManagerViewModel, openMainWindow: @escaping () -> Void) {
        self.vm = vm
        self.openMainWindow = openMainWindow
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("DroidDeck")
                    .font(.headline)
                Spacer()
                Text("运行 \(vm.hostStats.runningCount)/\(vm.instances.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Divider()

            if vm.instances.isEmpty {
                Text("暂无模拟器")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(12)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(vm.instances) { inst in
                            menuInstanceRow(inst)
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 280)
            }

            Divider()

            VStack(spacing: 4) {
                Button {
                    openMainWindow()
                } label: {
                    Label("打开 DroidDeck 主窗口", systemImage: "macwindow")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)

                Button {
                    vm.arrangeWindows()
                } label: {
                    Label("一键宫格排列窗口", systemImage: "rectangle.grid.2x2")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)

                if vm.hostStats.runningCount > 0 {
                    Button {
                        vm.batchStop(onlySelected: false)
                    } label: {
                        Label("停止全部模拟器", systemImage: "stop.circle")
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                }

                Divider().padding(.vertical, 2)

                Button {
                    NSApp.terminate(nil)
                } label: {
                    HStack {
                        Label("退出 DroidDeck", systemImage: "power")
                        Spacer()
                        Text("保留运行中模拟器")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
            }
            .padding(.vertical, 6)
        }
        .frame(width: 310)
    }

    private func menuInstanceRow(_ inst: EmulatorInstance) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(dotColor(for: inst.state))
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 1) {
                Text(inst.config.displayName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(":\(inst.effectivePort) · \(inst.state.statusLabel)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            switch inst.state {
            case .stopped:
                Button("启动") {
                    vm.startInstance(inst, headless: false)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            case .runningGUI:
                Button("置顶") {
                    vm.focusInstance(inst)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                Button("停") {
                    vm.stopInstance(inst)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            case .runningHeadless:
                Button("切窗口") {
                    vm.switchDisplayMode(inst, toHeadless: false)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.mini)
                Button("停") {
                    vm.stopInstance(inst)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            case .starting, .stopping:
                ProgressView().controlSize(.mini)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
    }

    private func dotColor(for state: InstanceRuntimeState) -> Color {
        switch state {
        case .stopped: return .gray.opacity(0.5)
        case .starting, .stopping: return .blue
        case .runningGUI: return .green
        case .runningHeadless: return .orange
        }
    }
}
