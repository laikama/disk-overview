import SpaceHogCore
import SwiftUI

struct ScanSidebarView: View {
    @Bindable var model: ScanViewModel

    var body: some View {
        VStack(spacing: 0) {
            sidebarContent
            Spacer(minLength: 0)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            sidebarFooter
        }
        // Solid, not the system sidebar material: the design is flat white in
        // light mode (flat near-black in dark), and translucency would pull
        // whatever is behind the window into it. With both columns the same
        // white, the hairline is the only thing separating them — it must
        // reach through the safe areas or it stops short of the toolbar.
        .background(Palette.canvas)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Palette.separator)
                .frame(width: 1)
                .ignoresSafeArea()
        }
        .navigationTitle("Disk Overview")
    }

    // A plain `VStack`, not a `ScrollView`: on macOS 26 a `ScrollView` in the
    // sidebar column gets its document view sized to zero and the whole sidebar
    // renders empty. The content is bounded, so it does not need to scroll.
    private var sidebarContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            AppIdentityHeader()

            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(L("扫描位置"))
                    .padding(.horizontal, 8)
                VStack(spacing: 1) {
                    ForEach(QuickScanTarget.all) { target in
                        SidebarRow(
                            title: target.name,
                            symbol: target.symbol,
                            isActive: model.selectedFolder?.path == target.url.path,
                            isScanning: model.isScanning
                        ) {
                            model.selectAndScan(target.url)
                        }
                        .help(L("扫描 %@", target.url.path))
                    }
                    SidebarRow(
                        title: L("其他文件夹…"),
                        symbol: "folder.badge.plus",
                        isActive: false,
                        isScanning: false
                    ) {
                        model.isRequestingFolderChoice = true
                    }
                    .help(L("选择任意文件夹 (⌘O)"))
                }
            }

            if let selectedFolder = model.selectedFolder,
               !QuickScanTarget.all.contains(where: { $0.url.path == selectedFolder.path }) {
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel(L("当前位置"))
                        .padding(.horizontal, 8)
                    SidebarRow(
                        title: selectedFolder.lastPathComponent.nonEmpty ?? selectedFolder.path,
                        symbol: "folder.fill",
                        isActive: true,
                        isScanning: model.isScanning
                    ) {
                        model.beginScan()
                    }
                    .help(selectedFolder.path)
                }
            }

            if model.phase != .idle {
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel(L("扫描统计"))
                        .padding(.horizontal, 8)
                    VStack(spacing: 0) {
                        let rows = statRows
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            SidebarStatRow(row: row, isLast: index == rows.count - 1)
                        }
                    }
                    .card()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Built as data so the card can draw a separator under every row except
    /// whichever one happens to be last for this particular scan.
    private var statRows: [StatRow] {
        var rows: [StatRow] = [
            StatRow(id: "phase", label: L("状态"), value: model.phaseLabel, highlighted: model.isScanning),
            StatRow(id: "visited", label: L("已检查"), value: LN("%ld 项", model.progress.visitedItemCount)),
            StatRow(id: "bytes", label: L("累计占用"), value: model.progress.discoveredAllocatedBytes.storageText)
        ]
        if model.progress.inaccessibleItemCount > 0 {
            rows.append(
                StatRow(
                    id: "unreadable",
                    label: L("无法读取"),
                    value: LN("%ld 项", model.progress.inaccessibleItemCount),
                    tone: .warning
                )
            )
        }
        if model.progress.skippedSymbolicLinkCount > 0 {
            rows.append(
                StatRow(
                    id: "symlinks",
                    label: L("跳过链接"),
                    value: LN("%ld 项", model.progress.skippedSymbolicLinkCount)
                )
            )
        }
        return rows
    }

    @ViewBuilder
    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsFooterRow()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Palette.canvas)
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.separator).frame(height: 1)
        }
    }
}

/// The sidebar's bottom-left settings entry — where every Mac app keeps its
/// quiet chrome. Opens the ⌘, window.
private struct SettingsFooterRow: View {
    @State private var isHovered = false

    var body: some View {
        SettingsLink {
            HStack(spacing: 9) {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(L("设置"))
                    .font(.body)
                Spacer(minLength: 4)
                Text("⌘,")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .contentShape(.rect(cornerRadius: Metrics.rowRadius))
            .background(
                isHovered ? Palette.hoverFill : Color.clear,
                in: .rect(cornerRadius: Metrics.rowRadius)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(L("打开设置 (⌘,)"))
    }
}

// MARK: - Pieces

private struct AppIdentityHeader: View {
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? L("开发版")
    }

    var body: some View {
        HStack(spacing: 9) {
            AppMark(size: 26)
            Text("Disk Overview")
                .font(.headline)
            // The dev fallback is a word, not a number — "v开发版" reads wrong.
            Text(version.first?.isNumber == true ? "v\(version)" : version)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .monospacedDigit()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("Disk Overview，版本 %@", version))
    }
}

private struct SidebarRow: View {
    let title: String
    let symbol: String
    let isActive: Bool
    let isScanning: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                // Monochrome on purpose: one accent (the active row) reads as
                // state; six competing tints read as a toy.
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(isActive ? Palette.brand : Color.secondary)
                    .frame(width: 18)
                Text(title)
                    .font(.body)
                    .fontWeight(isActive ? .medium : .regular)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if isActive {
                    if isScanning {
                        Image(systemName: "ellipsis")
                            .font(.caption)
                            .foregroundStyle(Palette.brand)
                            .symbolEffect(.variableColor.iterative)
                            .accessibilityLabel(L("正在扫描"))
                    } else {
                        Image(systemName: "checkmark")
                            .font(.caption.bold())
                            .foregroundStyle(Palette.brand)
                            .accessibilityLabel(L("当前扫描位置"))
                    }
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .contentShape(.rect(cornerRadius: Metrics.rowRadius))
            .background(
                isActive ? Palette.brandSoft : (isHovered ? Palette.hoverFill : Color.clear),
                in: .rect(cornerRadius: Metrics.rowRadius)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}

private struct StatRow: Identifiable {
    let id: String
    let label: String
    let value: String
    var highlighted = false
    var tone: Chip.Tone = .neutral
}

private struct SidebarStatRow: View {
    let row: StatRow
    let isLast: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(row.label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(row.value)
                .fontWeight(row.highlighted ? .semibold : .regular)
                .foregroundStyle(valueColor)
                .monospacedDigit()
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) {
            if !isLast {
                Rectangle()
                    .fill(Palette.separator)
                    .frame(height: 1)
                    .padding(.leading, 10)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var valueColor: Color {
        if row.tone == .warning { return Palette.warning }
        return row.highlighted ? Palette.brand : .primary
    }
}
