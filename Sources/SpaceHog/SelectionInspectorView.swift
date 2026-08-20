import AppKit
import SpaceHogCore
import SwiftUI

struct SelectionInspectorView: View {
    let model: ScanViewModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.selectedEntryIDs.count > 1 {
                MultipleSelectionView(model: model)
            } else if let entry = model.selectedEntry {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        IdentityCard(entry: entry)
                        if let notable = model.notableCategory(for: entry) {
                            NotableCard(category: notable)
                        }
                        FactsCard(entry: entry, shareOfLargest: shareOfLargest(entry))
                        LocationCard(path: entry.url.path, copyPath: { model.copyPath(entry) })
                        actions(for: entry)
                        if entry.kind == .folder {
                            Text(L("文件夹体积包含其中的内容，列表里的数值可能互相重叠，不能直接相加。"))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(14)
                }
            } else {
                ContentUnavailableView {
                    Label {
                        Text(L("选择一个项目"))
                    } icon: {
                        TreemapGlyph(style: .select)
                    }
                } description: {
                    Text(L("这里会显示完整路径、占用空间和可执行的操作。"))
                }
                .frame(maxHeight: .infinity)
            }
        }
        .background(Palette.canvas)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(L("详情"))
                .font(.callout.weight(.semibold))
            Spacer()
            IconActionButton(symbol: "sidebar.right", help: L("隐藏详情面板 (⌥⌘I)")) {
                model.showsInspector = false
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// How much of the largest visible item this one accounts for — a cheap way
    /// to answer "is this actually worth deleting?" without another scan.
    private func shareOfLargest(_ entry: DiskEntry) -> Double? {
        let largest = model.largestVisibleSize
        guard largest > 0, entry.allocatedSize <= largest else { return nil }
        return Double(entry.allocatedSize) / Double(largest)
    }

    @ViewBuilder
    private func actions(for entry: DiskEntry) -> some View {
        VStack(spacing: 8) {
            Button {
                model.reveal(entry)
            } label: {
                Label(L("在访达中显示"), systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.brand)

            Button {
                model.quickLook(entry)
            } label: {
                Label(L("快速查看"), systemImage: "eye")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.subtle)
            .help(L("用快速查看预览 (空格)"))

        }
    }
}

// MARK: - Multiple selection

private struct MultipleSelectionView: View {
    @Bindable var model: ScanViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 11) {
                    IconBadge(symbol: "square.stack.3d.up.fill", tint: Palette.brand, size: 40, symbolSize: 19)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(LN("已选 %ld 项", model.selectedEntryIDs.count))
                            .font(.headline)
                        Text(L("合计占用 %@", model.selectedTotalBytes.storageText))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .card()

                // Nested items are folded into their ancestor, so the total
                // above is not double counted — say so rather than leave the
                // user to wonder why the numbers do not add up.
                if model.effectiveSelection.count != model.selectedEntryIDs.count {
                    Text(LN("其中 %ld 项位于已选文件夹内部，占用已包含在上层文件夹中，不重复计算。", model.selectedEntryIDs.count - model.effectiveSelection.count))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 0) {
                    ForEach(model.effectiveSelection.prefix(12)) { entry in
                        HStack(spacing: 8) {
                            Image(nsImage: FileIconCache.icon(for: entry))
                                .resizable()
                                .frame(width: 18, height: 18)
                            Text(entry.name)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 6)
                            Text(entry.allocatedSize.storageText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    }
                    if model.effectiveSelection.count > 12 {
                        Text(LN("还有 %ld 项…", model.effectiveSelection.count - 12))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                    }
                }
                .card()

                VStack(spacing: 8) {
                    Button {
                        model.revealSelected()
                    } label: {
                        Label(L("在访达中显示主要项目"), systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.brand)

                    Button(L("取消选择")) { model.clearSelection() }
                        .buttonStyle(.subtle)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(14)
        }
    }
}

// MARK: - Cards

/// The advisory card for a classified entry: what this thing is and what
/// removing it could affect. Disk Overview stays read-only; any file operation
/// remains visible and user-controlled in Finder.
private struct NotableCard: View {
    let category: NotableCategory

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Chip(text: category.localizedName, tone: .notable)
            Text(category.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .card()
        .accessibilityElement(children: .combine)
    }
}

private struct IdentityCard: View {
    let entry: DiskEntry

    var body: some View {
        HStack(spacing: 11) {
            Image(nsImage: FileIconCache.icon(for: entry))
                .resizable()
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name)
                    .font(.headline)
                    .textSelection(.enabled)
                    .lineLimit(2)
                HStack(spacing: 4) {
                    Chip(text: entry.kind.localizedName, tone: entry.kind == .folder ? .brand : .neutral)
                    if entry.isHidden {
                        Chip(text: L("隐藏"))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .card()
    }
}

private struct FactsCard: View {
    let entry: DiskEntry
    let shareOfLargest: Double?

    var body: some View {
        VStack(spacing: 0) {
            InspectorFact(label: L("实际占用"), value: entry.allocatedSize.storageText, accent: true)
            if let shareOfLargest {
                InspectorFact(
                    label: L("占最大项"),
                    value: shareOfLargest.formatted(.percent.precision(.fractionLength(0...1))),
                    meter: shareOfLargest
                )
            }
            InspectorFact(
                label: L("修改时间"),
                value: entry.modifiedAt?.formatted(date: .abbreviated, time: .shortened) ?? L("未知"),
                isLast: true
            )
        }
        .card()
    }
}

private struct LocationCard: View {
    let path: String
    let copyPath: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionLabel(L("位置"))
                Spacer()
                IconActionButton(symbol: "doc.on.doc", help: L("拷贝路径"), action: copyPath)
            }
            Text(path)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .card()
    }
}

private struct InspectorFact: View {
    let label: String
    let value: String
    var accent = false
    var meter: Double?
    var isLast = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 10)
                Text(value)
                    .fontWeight(accent ? .semibold : .regular)
                    .foregroundStyle(accent ? Palette.brand : Color.primary)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
            }
            if let meter {
                // Fixed width rather than a flexible one: `MeterBar` is
                // deliberately `GeometryReader`-free, and the inspector column
                // is itself a fixed 280 pt.
                MeterBar(fraction: meter, width: 224, height: 4)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) {
            if !isLast {
                Rectangle()
                    .fill(Palette.separator)
                    .frame(height: 1)
                    .padding(.leading, 12)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
