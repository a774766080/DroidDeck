import DroidDeckCore
import AppKit
import SwiftUI

public struct MenuBarView: View {
    @ObservedObject var vm: ManagerViewModel
    let openMainWindow: () -> Void
    @Environment(\.colorScheme) private var scheme

    public init(vm: ManagerViewModel, openMainWindow: @escaping () -> Void) {
        self.vm = vm
        self.openMainWindow = openMainWindow
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 9) {
                BrandAppIconView(size: 26)
                Text("DroidDeck")
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                Spacer()
                DeckBadge(
                    "运行 \(vm.hostStats.runningCount)/\(vm.instances.count)",
                    tint: vm.hostStats.runningCount > 0 ? DeckTheme.accent : .secondary
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(DeckTheme.sidebarBackground(scheme))

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            if vm.instances.isEmpty {
                Text(vm.profileError == nil ? "暂无模拟器" : "配置加载失败，请打开主窗口恢复")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(18)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(vm.instances) { inst in
                            MenuBarInstanceRow(inst: inst, vm: vm)
                        }
                    }
                    .padding(9)
                }
                .frame(maxHeight: 290)
            }

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            VStack(spacing: 2) {
                MenuFooterButton(title: "打开 DroidDeck 主窗口", icon: "macwindow") {
                    openMainWindow()
                }
                MenuFooterButton(title: "一键宫格排列窗口", icon: "rectangle.grid.2x2") {
                    vm.arrangeWindows()
                }
                if vm.hostStats.runningCount > 0 {
                    MenuFooterButton(title: "停止全部模拟器", icon: "stop.circle", tint: DeckTheme.danger) {
                        vm.batchStop(onlySelected: false)
                    }
                }

                Rectangle()
                    .fill(DeckTheme.subtleDivider(scheme))
                    .frame(height: 1)
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)

                MenuFooterButton(title: "退出 DroidDeck", subtitle: "保留运行中模拟器", icon: "power") {
                    NSApp.terminate(nil)
                }
            }
            .padding(6)
            .background(DeckTheme.sidebarBackground(scheme).opacity(0.6))
        }
        .frame(width: 332)
        .background(DeckTheme.canvasBackground(scheme))
    }
}

private struct MenuBarInstanceRow: View {
    let inst: EmulatorInstance
    @ObservedObject var vm: ManagerViewModel
    @Environment(\.colorScheme) private var scheme
    @LocalState private var isHovered = false

    var body: some View {
        HStack(spacing: 9) {
            DeviceAvatarView(state: avatarState, size: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(inst.config.displayName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(inst.readOnly ? vm.status(inst) : ":\(String(inst.effectivePort))")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    if !inst.readOnly {
                        Text("· \(vm.status(inst))")
                            .font(.system(size: 10.5))
                            .foregroundStyle(statusColor)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 4)

            switch inst.state {
            case .stopped:
                Button("启动") {
                    vm.startInstance(inst, headless: false)
                }
                .buttonStyle(DeckPrimaryButtonStyle(compact: true))
            case .runningGUI:
                Button("置顶") {
                    vm.focusInstance(inst)
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true))
                Button("停") {
                    vm.stopInstance(inst)
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
            case .runningHeadless:
                if inst.nativeEndpoint != nil {
                    Button(vm.playerOpen(inst.id) ? "置顶" : "打开") {
                        vm.openNativePlayer(inst)
                    }
                    .buttonStyle(DeckPrimaryButtonStyle(compact: true))
                } else {
                    Button("重启打开") {
                        vm.switchDisplayMode(inst, toHeadless: false)
                    }
                    .buttonStyle(DeckPrimaryButtonStyle(
                        compact: true,
                        tintGradient: LinearGradient(colors: [DeckTheme.amber, Color.orange], startPoint: .leading, endPoint: .trailing)
                    ))
                }
                Button("停") {
                    vm.stopInstance(inst)
                }
                .buttonStyle(DeckSecondaryButtonStyle(compact: true, destructive: true))
            case .starting, .stopping:
                ProgressView().controlSize(.small)
            }
        }
        .disabled(inst.readOnly)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(DeckTheme.cardBackground(scheme, hovered: isHovered))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(DeckTheme.border(scheme), lineWidth: 0.8)
        )
        .onHover { isHovered = $0 }
    }

    private var avatarState: DeviceAvatarView.VisualState {
        if vm.syncSourceID == inst.id { return .syncMaster }
        switch inst.state {
        case .stopped: return .stopped
        case .starting, .stopping: return .busy
        case .runningGUI: return .activeWindow
        case .runningHeadless: return vm.playerOpen(inst.id) ? .activeWindow : .background
        }
    }

    private var statusColor: Color {
        switch inst.state {
        case .stopped: return .secondary
        case .starting, .stopping: return DeckTheme.syncBlue
        case .runningGUI: return DeckTheme.accent
        case .runningHeadless: return vm.playerOpen(inst.id) ? DeckTheme.accent : DeckTheme.amber
        }
    }
}

private struct MenuFooterButton: View {
    let title: String
    var subtitle: String? = nil
    let icon: String
    var tint: Color = .primary
    let action: () -> Void
    @LocalState private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(tint == .primary ? .secondary : tint)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tint)
                Spacer()
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.07) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
