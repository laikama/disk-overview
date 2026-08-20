import QuickLook
import SpaceHogCore
import SwiftUI

/// Shared column geometry. The header and the rows read the same numbers so
/// they cannot drift apart.
private enum Columns {
    static let icon: CGFloat = 30
    static let iconSpacing: CGFloat = 10
    static let actions: CGFloat = 54
    static let kind: CGFloat = 64
    static let modified: CGFloat = 100
    static let size: CGFloat = 132
    static let spacing: CGFloat = 12
    static let horizontalPadding: CGFloat = 14
    /// Rows are inset so their selection fill floats clear of the card edge.
    /// The header has to carry the same inset or every column drifts.
    static let rowInset: CGFloat = 6

    static var nameIndent: CGFloat { icon + iconSpacing }
    static var headerPadding: CGFloat { horizontalPadding + rowInset }

    /// Width a row actually has for its columns, given the width of the
    /// workspace column that contains the card.
    static func rowContentWidth(workspaceWidth: CGFloat) -> CGFloat {
        workspaceWidth - Metrics.gutter * 2 - horizontalPadding * 2 - rowInset * 2
    }
}

/// Which optional columns fit. The name column must keep roughly 200 pt to stay
/// readable, so the metadata columns drop away before it is squeezed — without
/// this the fixed columns simply overflow the card and clip.
struct ColumnVisibility: Equatable {
    var showsKind: Bool
    var showsModified: Bool
    /// Below this the filter bar swaps the kind segments for a compact menu —
    /// with four kind segments and three view modes, a narrow workspace would
    /// otherwise truncate every label to "…".
    var compactFilterBar: Bool

    init(rowContentWidth: CGFloat) {
        showsModified = rowContentWidth >= 600
        showsKind = rowContentWidth >= 490
        compactFilterBar = rowContentWidth < 660
    }
}

struct ResultWorkspaceView: View {
    @Bindable var model: ScanViewModel
    let workspaceWidth: CGFloat

    private var columnVisibility: ColumnVisibility {
        ColumnVisibility(rowContentWidth: Columns.rowContentWidth(workspaceWidth: workspaceWidth))
    }

    var body: some View {
        Group {
            switch model.phase {
            case .idle:
                LaunchView(model: model)
            case .failed:
                ScanFailedView(
                    errorMessage: model.errorMessage,
                    retry: model.selectedFolder == nil ? nil : { model.beginScan() },
                    chooseFolder: { model.isRequestingFolderChoice = true }
                )
            case .scanning, .finished, .cancelled:
                ResultsView(model: model, columnVisibility: columnVisibility)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.canvas)
        // Attached here, not inside the list: Quick Look must also work from
        // the treemap's context menu, the inspector and the ⌘Y menu item.
        .quickLookPreview($model.quickLookURL)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let actionMessage = model.actionMessage {
                StatusToast(
                    message: actionMessage,
                    dismiss: { model.dismissActionMessage() }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.actionMessage)
    }
}

// MARK: - Launch

private struct LaunchView: View {
    @Bindable var model: ScanViewModel

    // Sized so the five quick locations land on one row at the default window
    // width, and reflow to three or two as the window narrows.
    private let cardColumns = [GridItem(.adaptive(minimum: 158, maximum: 186), spacing: 14)]

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            AppMark(size: 56)
                .padding(.bottom, 18)

            Text(L("要盘点哪里的空间？"))
                .font(.title.weight(.semibold))
            Text(L("选择一个位置，Disk Overview 会按实际占用空间排出最大的文件和文件夹。"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 6)

            LazyVGrid(columns: cardColumns, spacing: 14) {
                ForEach(QuickScanTarget.all) { target in
                    LaunchCard(target: target) {
                        model.selectAndScan(target.url)
                    }
                }
            }
            .frame(maxWidth: 920)
            .padding(.top, 30)

            Button(L("选择其他文件夹…")) {
                model.isRequestingFolderChoice = true
            }
            .buttonStyle(.subtle)
            .padding(.top, 22)

            Spacer(minLength: 24)
        }
        .padding(.horizontal, 40)
        .multilineTextAlignment(.center)
    }
}

private struct LaunchCard: View {
    let target: QuickScanTarget
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                IconBadge(symbol: target.symbol, tint: Palette.brand)
                Spacer(minLength: 14)
                Text(target.name)
                    .font(.headline)
                Text(target.displayPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.top, 2)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 90, alignment: .leading)
            .padding(14)
            .contentShape(.rect(cornerRadius: Metrics.cardRadius))
            .card(elevated: isHovered)
            .overlay {
                RoundedRectangle(cornerRadius: Metrics.cardRadius)
                    .strokeBorder(isHovered ? Palette.brand.opacity(0.55) : .clear, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(L("扫描 %@", target.url.path))
        .accessibilityLabel(L("扫描%@", target.name))
    }
}

// MARK: - Failure

private struct ScanFailedView: View {
    let errorMessage: String?
    let retry: (() -> Void)?
    let chooseFolder: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            IconBadge(symbol: "exclamationmark.triangle.fill", tint: Palette.warning, size: 48, symbolSize: 22)
            Text(L("这次没能扫描"))
                .font(.title2.weight(.semibold))
                .padding(.top, 4)
            Text(errorMessage ?? L("读取所选位置时出现问题。"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            HStack(spacing: 10) {
                if let retry {
                    Button(L("重试"), action: retry)
                        .buttonStyle(.brand)
                }
                Button(L("选择其他文件夹…"), action: chooseFolder)
                    .buttonStyle(.subtle)
            }
            .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .padding(40)
    }
}

// MARK: - Results

private struct ResultsView: View {
    @Bindable var model: ScanViewModel
    let columnVisibility: ColumnVisibility

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(model: model)
            StatStrip(model: model)
            if model.showsFullDiskAccessNotice {
                FullDiskAccessBanner(dismiss: { model.isFullDiskAccessNoticeDismissed = true })
            }
            ResultsCard(model: model, columnVisibility: columnVisibility)
        }
        .padding(Metrics.gutter)
    }
}

private struct PageHeader: View {
    @Bindable var model: ScanViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(model.locationTitle)
                            .font(.title2.weight(.semibold))
                        if model.phase == .cancelled {
                            Chip(text: L("已取消"), tone: .warning)
                        }
                    }
                    Text(model.locationSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 12)
                if model.isScanning {
                    Button(L("停止扫描")) { model.cancelScan() }
                        .buttonStyle(.subtle)
                        .help(L("停止当前扫描 (⌘.)"))
                } else {
                    Button(L("重新扫描")) { model.beginScan() }
                        .buttonStyle(.brand)
                        .disabled(model.selectedFolder == nil)
                        .help(L("重新扫描当前位置 (⇧⌘R)"))
                }
            }

            if model.isScanning {
                VStack(alignment: .leading, spacing: 5) {
                    IndeterminateBar()
                        .accessibilityLabel(L("正在扫描"))
                    Text(model.progress.currentPath)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }
}

private struct StatStrip: View {
    @Bindable var model: ScanViewModel

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            StatTile(
                label: L("累计占用"),
                value: totalBytes.storageText,
                caption: L("所选位置内的文件总和")
            )
            StatTile(
                label: L("已检查"),
                value: model.progress.visitedItemCount.formatted(),
                caption: model.phaseLabel
            )
            // The largest match, not the first row — those differ as soon as
            // the user sorts by name or by date.
            StatTile(
                label: L("最大单项"),
                value: (model.largestVisibleEntry?.allocatedSize ?? 0).storageText,
                caption: model.largestVisibleEntry?.name ?? L("暂无匹配项")
            )
            DiskTile(volume: model.volume)
        }
    }

    private var totalBytes: Int64 {
        model.report?.rootAllocatedBytes ?? model.progress.discoveredAllocatedBytes
    }
}

private struct DiskTile: View {
    let volume: VolumeSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L("磁盘可用"))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let volume, let available = volume.availableBytes, let total = volume.totalBytes, total > 0 {
                Text(available.storageText)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                let used = volume.usedBytes ?? 0
                MeterBar(fraction: Double(used) / Double(total), width: 96, height: 4)
                    .padding(.top, 3)
                    .padding(.bottom, 1)
                Text(L("已用 %@ / %@", used.storageText, total.storageText))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                Text("—")
                    .font(.title3.weight(.semibold))
                Text(L("无法读取磁盘容量"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card()
        .accessibilityElement(children: .combine)
    }
}

private struct FullDiskAccessBanner: View {
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 15))
                .foregroundStyle(Palette.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("部分文件夹无法读取"))
                    .font(.callout.weight(.medium))
                Text(L("没有「完全磁盘访问权限」时，系统会对本应用隐藏邮件、信息、容器等目录，统计结果会偏小。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(L("打开系统设置")) {
                FullDiskAccess.openSystemSettings()
            }
            .buttonStyle(.subtle)
            IconActionButton(symbol: "xmark", help: L("忽略此提示"), action: dismiss)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Palette.warningSoft, in: .rect(cornerRadius: Metrics.cardRadius))
        .overlay {
            RoundedRectangle(cornerRadius: Metrics.cardRadius)
                .strokeBorder(Palette.warning.opacity(0.28), lineWidth: 1)
        }
    }
}

// MARK: - Results card

private struct ResultsCard: View {
    @Bindable var model: ScanViewModel
    let columnVisibility: ColumnVisibility
    @FocusState private var isSearchFocused: Bool
    @FocusState private var isListFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            FilterBar(
                model: model,
                compact: columnVisibility.compactFilterBar,
                isSearchFocused: $isSearchFocused
            )
            Rectangle().fill(Palette.separator).frame(height: 1)

            if model.viewMode == .duplicates {
                // Works from the retained entries directly — the list filters
                // (search, kind, minimum size) do not narrow duplicate groups.
                DuplicatesView(model: model)
            } else if model.visibleEntries.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.viewMode == .treemap {
                TreemapView(model: model)
                if model.selectedEntryIDs.count > 1 {
                    Rectangle().fill(Palette.separator).frame(height: 1)
                    SelectionBar(model: model)
                }
            } else {
                resultList
                if model.selectedEntryIDs.count > 1 {
                    Rectangle().fill(Palette.separator).frame(height: 1)
                    SelectionBar(model: model)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .card()
        // Without these the list only becomes focusable after the user clicks a
        // row, so the arrow keys appear dead on a freshly finished scan.
        // `defaultFocus` alone is not enough: while a scan is still starting
        // the list does not exist yet, so there is nothing for it to target.
        .defaultFocus($isListFocused, true)
        .onChange(of: model.visibleEntries.isEmpty) { _, isEmpty in
            guard !isEmpty, !isSearchFocused else { return }
            isListFocused = true
        }
        .onChange(of: model.searchFocusToken) {
            isSearchFocused = true
        }
        .onKeyPress(.escape) {
            guard !model.searchText.isEmpty else { return .ignored }
            model.searchText = ""
            return .handled
        }
    }

    private var resultList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // The column header lives *inside* the scroll view, pinned:
                // outside it, a visible legacy scrollbar insets the rows but
                // not the header, and every fixed-width column drifts ~15 pt
                // out of line with its title. Sharing the layout context is
                // the only arrangement that cannot misalign.
                LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                    Section {
                        rowsSection
                    } header: {
                        VStack(spacing: 0) {
                            ResultColumnHeader(
                                sortOrder: model.sortOrder,
                                columnVisibility: columnVisibility,
                                toggle: { model.toggleSort($0) }
                            )
                            Rectangle().fill(Palette.separator).frame(height: 1)
                        }
                    }
                }
                .padding(.bottom, 4)
            }
            .scrollContentBackground(.hidden)
            .focusable()
            .focused($isListFocused)
            .focusEffectDisabled()
            .accessibilityLabel(L("扫描结果列表"))
            .onKeyPress(keys: [.upArrow, .downArrow, .pageUp, .pageDown]) { press in
                let offset: Int
                switch press.key.character {
                case KeyEquivalent.upArrow.character: offset = -1
                case KeyEquivalent.downArrow.character: offset = 1
                case KeyEquivalent.pageUp.character: offset = -12
                default: offset = 12
                }
                return step(offset, extending: press.modifiers.contains(.shift), proxy)
            }
            .onKeyPress(.home) { jump(toLast: false, proxy) }
            .onKeyPress(.end) { jump(toLast: true, proxy) }
            .onKeyPress(.return) {
                guard model.selectedEntry != nil else { return .ignored }
                model.revealSelected()
                return .handled
            }
            // Space previews, exactly like the Finder. With no selection the
            // key falls through to the scroll view's page-down behaviour.
            .onKeyPress(.space) {
                guard model.selectedEntry != nil else { return .ignored }
                model.toggleQuickLook()
                return .handled
            }
        }
    }

    private var rowsSection: some View {
        ForEach(model.visibleEntries) { entry in
            ResultRowView(
                entry: entry,
                isSelected: model.selectedEntryIDs.contains(entry.id),
                largestSize: model.largestVisibleSize,
                columnVisibility: columnVisibility,
                notable: model.notableCategory(for: entry),
                select: {
                    isListFocused = true
                    // SwiftUI's tap gestures do not report modifier keys, and
                    // stacking `.modifiers(...)` gestures makes a plain click
                    // fire twice. Reading the live flag state at the moment of
                    // the click is both simpler and accurate.
                    let modifiers = NSEvent.modifierFlags
                    if modifiers.contains(.command) {
                        model.toggleSelection(entry)
                    } else if modifiers.contains(.shift) {
                        model.extendSelection(to: entry)
                    } else {
                        model.select(entry)
                    }
                },
                reveal: { model.reveal(entry) },
                quickLook: { model.quickLook(entry) },
                copyPath: { model.copyPath(entry) }
            )
            .id(entry.id)
        }
    }

    private func step(_ offset: Int, extending: Bool, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard let entry = model.moveSelection(by: offset, extending: extending) else { return .ignored }
        proxy.scrollTo(entry.id)
        return .handled
    }

    private func jump(toLast: Bool, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard let entry = model.selectEdge(last: toLast) else { return .ignored }
        proxy.scrollTo(entry.id)
        return .handled
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.isScanning && model.entries.isEmpty {
            ScanningPlaceholderView(currentPath: model.progress.currentPath)
        } else if model.entries.isEmpty {
            // "Nothing here" and "we were not allowed to look" are very
            // different answers, and saying the first when the second is true
            // is the app lying about the user's disk.
            if model.phase == .cancelled {
                ContentUnavailableView {
                    Label(L("扫描已停止"), systemImage: "stop.circle")
                } description: {
                    Text(L("在找到任何大项目之前扫描就停止了。"))
                } actions: {
                    Button(L("重新扫描")) { model.beginScan() }
                        .buttonStyle(.brand)
                }
            } else if model.progress.inaccessibleItemCount > 0 {
                ContentUnavailableView {
                    Label(L("没有可以读取的内容"), systemImage: "lock.shield")
                } description: {
                    Text(LN("这个位置里有 %ld 个项目无法读取，可能需要「完全磁盘访问权限」。", model.progress.inaccessibleItemCount))
                } actions: {
                    Button(L("打开系统设置")) { FullDiskAccess.openSystemSettings() }
                        .buttonStyle(.brand)
                }
            } else {
                ContentUnavailableView {
                    Label {
                        Text(L("没有找到大项目"))
                    } icon: {
                        TreemapGlyph(style: .empty)
                    }
                } description: {
                    Text(L("这个位置里没有超过筛选下限的文件或文件夹。"))
                } actions: {
                    Button(L("重新扫描")) { model.beginScan() }
                        .buttonStyle(.subtle)
                }
            }
        } else {
            ContentUnavailableView {
                Label(L("筛选后没有匹配项"), systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text(L("扫描结果还在，只是当前搜索或筛选条件没有匹配的项目。"))
            } actions: {
                Button(L("清除筛选")) { model.clearFilters() }
                    .buttonStyle(.subtle)
            }
        }
    }
}

/// Appears only for a multi-row selection: what is selected, how much it is
/// worth reclaiming, and the one action that applies to all of it.
private struct SelectionBar: View {
    @Bindable var model: ScanViewModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Palette.brand)
                .accessibilityHidden(true)
            Text(LN("已选 %ld 项", model.selectedEntryIDs.count))
                .font(.callout.weight(.medium))
                .monospacedDigit()
            Text(L("合计占用 %@", model.selectedTotalBytes.storageText))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer(minLength: 8)
            Button(L("在访达中显示")) { model.revealSelected() }
                .buttonStyle(.subtle)
            Button(L("取消选择")) { model.clearSelection() }
                .buttonStyle(.subtle)
        }
        .padding(.horizontal, Columns.headerPadding)
        .padding(.vertical, 9)
        .background(Palette.brandSoft)
        .accessibilityElement(children: .contain)
    }
}

private struct FilterBar: View {
    @Bindable var model: ScanViewModel
    let compact: Bool
    var isSearchFocused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 10) {
            SearchField(text: $model.searchText, focus: isSearchFocused)
                .frame(minWidth: 120, maxWidth: 220)

            if compact {
                // Narrow workspace: the four kind segments fold into a menu
                // so nothing on the bar ever truncates to "…".
                InlineMenuPicker(
                    title: L("显示"),
                    selection: $model.itemKindFilter,
                    options: ItemKindFilter.allCases,
                    label: \.label
                ) { value in
                    FilterTrigger(text: value.label)
                }
            } else {
                SegmentedFilter(
                    selection: $model.itemKindFilter,
                    options: ItemKindFilter.allCases,
                    label: \.label
                )
            }

            InlineMenuPicker(
                title: L("最小体积"),
                selection: $model.minimumSize,
                options: SizeThreshold.allCases,
                label: \.label
            ) { value in
                FilterTrigger(text: value.label, symbol: "line.3.horizontal.decrease")
            }

            Spacer(minLength: 8)

            // The count is information, not a control — it is the first thing
            // to give way when the bar runs out of room.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    Text(model.matchCountText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                    viewModePicker
                }
                viewModePicker
            }
        }
        .padding(.horizontal, Columns.horizontalPadding)
        .padding(.vertical, 11)
    }

    private var viewModePicker: some View {
        SegmentedFilter(
            selection: $model.viewMode,
            options: ResultViewMode.allCases,
            label: \.label
        )
    }
}

private struct ResultColumnHeader: View {
    let sortOrder: SortOrder
    let columnVisibility: ColumnVisibility
    let toggle: (SortField) -> Void

    var body: some View {
        HStack(spacing: Columns.spacing) {
            SortableHeader(field: .name, sortOrder: sortOrder, alignment: .leading, toggle: toggle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Columns.nameIndent)
            // 类型 and 修改日期 centre: their values are short fixed-width
            // tokens (a chip, a date), and centring reads as deliberate where
            // left-alignment reads as drift. Names stay left (they truncate),
            // numbers stay right (they compare).
            if columnVisibility.showsKind {
                Text(L("类型"))
                    .frame(width: Columns.kind, alignment: .center)
            }
            if columnVisibility.showsModified {
                SortableHeader(field: .modified, sortOrder: sortOrder, alignment: .center, toggle: toggle)
                    .frame(width: Columns.modified, alignment: .center)
            }
            SortableHeader(field: .size, sortOrder: sortOrder, alignment: .trailing, toggle: toggle)
                .frame(width: Columns.size, alignment: .trailing)
            Color.clear.frame(width: Columns.actions, height: 1)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, Columns.headerPadding)
        .padding(.vertical, 7)
        .background(Palette.surfaceMuted)
    }
}

private struct SortableHeader: View {
    let field: SortField
    let sortOrder: SortOrder
    let alignment: HorizontalAlignment
    let toggle: (SortField) -> Void
    @State private var isHovered = false

    private var isActive: Bool { sortOrder.field == field }

    var body: some View {
        Button {
            toggle(field)
        } label: {
            HStack(spacing: 3) {
                if alignment != .leading { Spacer(minLength: 0) }
                Text(field.label)
                    .foregroundStyle(isActive ? Palette.brand : .secondary)
                Image(systemName: sortOrder.descending ? "chevron.down" : "chevron.up")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Palette.brand)
                    .opacity(isActive ? 1 : (isHovered ? 0.35 : 0))
                if alignment != .trailing { Spacer(minLength: 0) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(L("按%@排序", field.label))
        .accessibilityLabel(L("按%@排序", field.label))
        .accessibilityValue(isActive ? (sortOrder.descending ? L("降序") : L("升序")) : L("未启用"))
    }
}

// Deliberately not a SwiftUI `List`: the `NSTableView` behind `List` hits a
// reentrant-layout crash when rows stream in during a scan. A `LazyVStack` has
// no AppKit layout engine underneath, so it stays stable under rapid updates.
private struct ResultRowView: View {
    let entry: DiskEntry
    let isSelected: Bool
    let largestSize: Int64
    let columnVisibility: ColumnVisibility
    /// Non-nil when the classifier recognises this entry as a well-known
    /// space sink; drawn as an advisory chip, never as an action.
    let notable: NotableCategory?
    let select: () -> Void
    let reveal: () -> Void
    let quickLook: () -> Void
    let copyPath: () -> Void
    @State private var isHovered = false
    /// Filled in by the async fetch for entries whose icon needs a path lookup.
    @State private var fetchedIcon: NSImage?

    var body: some View {
        // Formatted once and reused by the label and the accessibility string;
        // `ByteCountFormatter` is not cheap enough to run twice per row.
        let sizeText = entry.allocatedSize.storageText
        return HStack(spacing: Columns.spacing) {
            HStack(spacing: Columns.iconSpacing) {
                Image(nsImage: fetchedIcon ?? FileIconCache.quickIcon(for: entry))
                    .resizable()
                    .frame(width: Columns.icon, height: Columns.icon)
                    .accessibilityHidden(true)
                    .task(id: entry.id) {
                        fetchedIcon = await FileIconCache.resolvedIcon(for: entry)
                    }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(entry.name)
                            .font(.body)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if entry.isHidden {
                            Chip(text: L("隐藏"))
                        }
                        if let notable {
                            Chip(text: notable.localizedName, tone: .notable)
                                .help(notable.explanation)
                        }
                    }
                    Text(entry.parentPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if columnVisibility.showsKind {
                Chip(text: entry.kind.localizedName, tone: entry.kind == .folder ? .brand : .neutral)
                    .frame(width: Columns.kind, alignment: .center)
            }

            if columnVisibility.showsModified {
                Text(entry.modifiedAt.map { Formatters.numericDate.format($0) } ?? "—")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(width: Columns.modified, alignment: .center)
            }

            VStack(alignment: .trailing, spacing: 4) {
                Text(sizeText)
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                MeterBar(fraction: Double(entry.allocatedSize) / Double(max(largestSize, 1)))
            }
            .frame(width: Columns.size, alignment: .trailing)

            // Anchored to the trailing edge of the card, where hover actions
            // live in every other Mac list. The width is reserved whether or
            // not the buttons are showing, so a row never reflows under the
            // pointer — and the buttons are *hidden*, not removed: rows sweep
            // under a stationary cursor while the list scrolls, and inserting
            // two buttons per crossing is a re-layout where an opacity flip is
            // a repaint.
            HStack(spacing: 2) {
                IconActionButton(symbol: "magnifyingglass", help: L("在访达中显示"), action: reveal)
            }
            .opacity(isHovered || isSelected ? 1 : 0)
            .allowsHitTesting(isHovered || isSelected)
            .frame(width: Columns.actions, alignment: .trailing)
        }
        .padding(.horizontal, Columns.horizontalPadding)
        .frame(height: Metrics.rowHeight)
        .background(
            isSelected ? Palette.brandSoft : (isHovered ? Palette.hoverFill : Color.clear),
            in: .rect(cornerRadius: Metrics.rowRadius)
        )
        .overlay(alignment: .leading) {
            if isSelected {
                Capsule()
                    .fill(Palette.brand)
                    .frame(width: 3, height: Metrics.rowHeight - 16)
                    .padding(.leading, 3)
            }
        }
        .padding(.horizontal, Columns.rowInset)
        .contentShape(.rect)
        // A plain `.onTapGesture(count: 1)` next to a double-tap recogniser
        // waits out the system double-click interval before firing, which made
        // every selection click feel like it lagged. `simultaneousGesture`
        // fires the select immediately; a double-click then selects on the
        // first click and reveals on the second — exactly what the Finder does.
        .gesture(TapGesture(count: 2).onEnded(reveal))
        .simultaneousGesture(TapGesture().onEnded(select))
        .onHover { isHovered = $0 }
        .onDrag { NSItemProvider(contentsOf: entry.url) ?? NSItemProvider() }
        .contextMenu {
            Button(L("在访达中显示"), action: reveal)
            Button(L("快速查看"), action: quickLook)
            Button(L("拷贝路径"), action: copyPath)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("%@，%@，%@", entry.name, entry.kind.localizedName, sizeText))
        .accessibilityHint(L("选择后可查看详情；双击在访达中显示"))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

// MARK: - Placeholder and status

private struct ScanningPlaceholderView: View {
    let currentPath: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "ellipsis")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(Palette.brand)
                .symbolEffect(.variableColor.iterative)
                .accessibilityHidden(true)
            Text(L("正在查找大文件…"))
                .font(.headline)
            Text(currentPath)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 460)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

private struct StatusToast: View {
    let message: ActionMessage
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: message.symbol)
                .foregroundStyle(message.color)
            Text(message.text)
                .font(.callout)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            IconActionButton(symbol: "xmark", help: L("关闭提示"), action: dismiss)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .card()
        .padding(.horizontal, Metrics.gutter)
        .padding(.bottom, 14)
        .accessibilityElement(children: .combine)
    }
}
