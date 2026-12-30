import DroidDeckCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct APKResultsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let fileName: String
    let results: [APKInstallResult]

    public var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                icon: "shippingbox.fill",
                title: "APK 安装结果",
                subtitle: fileName
            )

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            List(results) { item in
                HStack(spacing: 10) {
                    Image(systemName: item.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(item.success ? DeckTheme.accent : DeckTheme.danger)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.displayName).font(.system(size: 13, weight: .semibold))
                        Text(item.message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        if let details = item.details {
                            DisclosureGroup("ADB 原始输出") {
                                Text(details).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            }
                            .font(.caption)
                        }
                    }
                }
                .padding(.vertical, 3)
            }
            .scrollContentBackground(.hidden)
            .background(DeckTheme.canvasBackground(scheme))

            Rectangle().fill(DeckTheme.subtleDivider(scheme)).frame(height: 1)

            HStack {
                Spacer()
                Button("确定") { dismiss() }
                    .buttonStyle(DeckPrimaryButtonStyle())
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(DeckTheme.sidebarBackground(scheme))
        }
        .frame(width: 480, height: 340)
    }
}

// MARK: - Google Official System Image Center Sheet

