import SpaceHogCore
import SwiftUI

/// The 重复 view mode: byte-identical copies among the retained files.
///
/// Hashing reads real bytes, so it runs on demand — the user starts it,
/// watches an honest progress bar, and can cancel. The view deliberately does
/// not offer an automatic deletion action: a group is a point-in-time result,
/// and files can change after hashing. Users inspect each path and hand off any
/// file operation to Finder.
struct DuplicatesView: View {
    @Bindable var model: ScanViewModel

    var body: some View {
        switch model.duplicateSearchPhase {
        case .idle:
            intro
        case let .working(progress):
            working(progress)
        case .finished where model.duplicateGroups.isEmpty:
            noneFound
        case .finished:
            groupList
        }
    }

    // MARK: States

    private var intro: some View {
        ContentUnavailableView {
            Label {
                Text(L("查找重复文件"))
            } icon: {
                TreemapGlyph(style: .select)
            }
        } description: {
            Text(L("在扫描保留的 %@ 个大文件中比较内容，找出完全相同的副本。同一文件的硬链接不会被当成重复。", fileCount.formatted()))
        } actions: {
            Button(L("开始查找")) { model.findDuplicates() }
                .buttonStyle(.brand)
                .disabled(model.isScanning || fileCount < 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func working(_ progress: DuplicateScanProgress?) -> some View {
        VStack(spacing: 12) {
            Text(L("正在比较文件内容…"))
                .font(.headline)
            if let progress, progress.totalBytes > 0 {
                MeterBar(
                    fraction: Double(progress.comparedBytes) / Double(progress.totalBytes),
                    width: 260,
                    height: 5
                )
                Text(L("%@ / %@", progress.comparedBytes.storageText, progress.totalBytes.storageText))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                IndeterminateBar()
                    .frame(width: 260)
            }
            Button(L("取消")) { model.cancelDuplicateSearch() }
                .buttonStyle(.subtle)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var noneFound: some View {
        ContentUnavailableView {
            Label {
                Text(L("没有发现重复文件"))
            } icon: {
                TreemapGlyph(style: .empty)
            }
        } description: {
            Text(L("扫描保留的大文件中没有内容完全相同的副本。"))
        } actions: {
            Button(L("重新查找")) { model.findDuplicates() }
                .buttonStyle(.subtle)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Results

    private var wastedTotal: Int64 {
        model.duplicateGroups.reduce(into: Int64(0)) { $0 += $1.wastedBytes }
    }

    private var fileCount: Int {
        model.entries.lazy.filter { $0.kind == .file }.count
    }

    private var groupList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(LN("发现 %ld 组重复", model.duplicateGroups.count))
                        .font(.callout.weight(.medium))
                    Text(L("额外副本最多占用 %@", wastedTotal.storageText))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer(minLength: 8)
                    Button(L("重新查找")) { model.findDuplicates() }
                        .buttonStyle(.subtle)
                        .disabled(model.isScanning)
                }
                .padding(.horizontal, 4)

                ForEach(model.duplicateGroups) { group in
                    DuplicateGroupCard(model: model, group: group)
                }
            }
            .padding(14)
        }
        .scrollContentBackground(.hidden)
    }
}

private struct DuplicateGroupCard: View {
    @Bindable var model: ScanViewModel
    let group: DuplicateGroup

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(LN("%ld 份", group.entries.count))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Palette.brand)
                Text(group.fileSize.storageText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 8)
                Text(L("额外占用 %@", group.wastedBytes.storageText))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Palette.surfaceMuted)

            Rectangle().fill(Palette.separator).frame(height: 1)

            ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                DuplicateEntryRow(
                    model: model,
                    entry: entry,
                    isLast: index == group.entries.count - 1
                )
            }
        }
        .card()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            L("%@ 份重复，每份 %@", group.entries.count.formatted(), group.fileSize.storageText)
        )
    }
}

private struct DuplicateEntryRow: View {
    @Bindable var model: ScanViewModel
    let entry: DiskEntry
    let isLast: Bool
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: FileIconCache.quickIcon(for: entry))
                .resizable()
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(entry.parentPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if isHovered {
                IconActionButton(symbol: "magnifyingglass", help: L("在访达中显示")) {
                    model.reveal(entry)
                }
                IconActionButton(symbol: "eye", help: L("快速查看")) {
                    model.quickLook(entry)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .onTapGesture { model.select(entry) }
        .overlay(alignment: .bottom) {
            if !isLast {
                Rectangle()
                    .fill(Palette.separator)
                    .frame(height: 1)
                    .padding(.leading, 12)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("%@，%@", entry.name, entry.parentPath))
    }
}
