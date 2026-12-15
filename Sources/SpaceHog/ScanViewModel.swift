import Accessibility
import AppKit
import Foundation
import Observation
import SpaceHogCore
import SwiftUI

/// Which column the result list is ordered by, and in which direction.
struct SortOrder: Equatable {
    var field: SortField
    var descending: Bool

    static let `default` = SortOrder(field: Preferences.sortField, descending: Preferences.sortDescending)
}

@Observable
@MainActor
final class ScanViewModel {

    // MARK: Scan state

    private(set) var phase: ScanPhase = .idle
    private(set) var selectedFolder: URL?
    private(set) var entries: [DiskEntry] = []
    private(set) var progress: ScanProgress = .zero
    private(set) var report: ScanReport?
    private(set) var errorMessage: String?
    private(set) var hasFullDiskAccess = FullDiskAccess.isGranted
    /// Read when the scan starts rather than only from the finished report, so
    /// the disk tile is populated for the whole scan instead of appearing at
    /// the very end.
    private(set) var volume: VolumeSnapshot?
    // MARK: Derived view state
    //
    // These are stored, not computed. Every one of them used to be a computed
    // property read from inside the result list's `ForEach`, which turned an
    // O(n) scan into O(n²) across a 5,000-row list. They are now recalculated
    // exactly once per data change.

    private(set) var visibleEntries: [DiskEntry] = []
    private(set) var largestVisibleSize: Int64 = 1
    /// The biggest item currently shown. Not the same as `visibleEntries.first`
    /// once the user sorts by name or date.
    private(set) var largestVisibleEntry: DiskEntry?
    private(set) var selectedEntry: DiskEntry?

    /// The selection with anything nested inside another selected item removed,
    /// biggest first. Stored, not computed: the selection bar, the inspector and
    /// the multi-selection inspector reads it several times per render pass, and
    /// deriving it involves an ancestor walk per selected row. It is refreshed
    /// exactly once per selection or visibility change.
    ///
    /// A folder's allocated size already contains its descendants, so nesting
    /// is folded out before the inspector totals the selection.
    private(set) var effectiveSelection: [DiskEntry] = []
    private(set) var selectedTotalBytes: Int64 = 0

    /// Bumped every time `entries` is replaced. Views that cache expensive
    /// derivations of the tree (the treemap layout) key their cache on it.
    private(set) var entriesVersion = 0

    /// Non-nil while the Quick Look panel is up; bound by the result list.
    var quickLookURL: URL?

    // MARK: Duplicates

    enum DuplicateSearchPhase: Equatable {
        case idle
        case working(DuplicateScanProgress?)
        case finished
    }

    /// Content-identical groups among the retained files, biggest waste first.
    /// Found on demand, not during the scan — hashing is the one cost that
    /// cannot be hidden, so the user chooses when to pay it.
    private(set) var duplicateGroups: [DuplicateGroup] = []
    private(set) var duplicateSearchPhase: DuplicateSearchPhase = .idle
    @ObservationIgnored private var duplicateTask: Task<Void, Never>?
    @ObservationIgnored private var duplicateSearchID: UUID?

    /// Path → classification, memoised. Classification is pure string work but
    /// the row chips ask for it on every render; the answer for a path never
    /// changes within a session.
    @ObservationIgnored private var notableCache: [String: NotableCategory?] = [:]

    func notableCategory(for entry: DiskEntry) -> NotableCategory? {
        if let cached = notableCache[entry.id] { return cached }
        let category = NotableItemClassifier.category(for: entry)
        notableCache[entry.id] = category
        return category
    }

    // MARK: Filters

    var searchText = "" {
        didSet {
            guard searchText != oldValue else { return }
            refreshVisibleEntries()
        }
    }

    var minimumSize: SizeThreshold = Preferences.minimumSize {
        didSet {
            guard minimumSize != oldValue else { return }
            if !SnapshotDiagnostics.isActive { Preferences.minimumSize = minimumSize }
            refreshVisibleEntries()
        }
    }

    var itemKindFilter: ItemKindFilter = Preferences.itemKind {
        didSet {
            guard itemKindFilter != oldValue else { return }
            if !SnapshotDiagnostics.isActive { Preferences.itemKind = itemKindFilter }
            refreshVisibleEntries()
        }
    }

    var sortOrder: SortOrder = .default {
        didSet {
            guard sortOrder != oldValue else { return }
            if !SnapshotDiagnostics.isActive {
                Preferences.sortField = sortOrder.field
                Preferences.sortDescending = sortOrder.descending
            }
            sortedEntriesAreStale = true
            refreshVisibleEntries()
        }
    }

    // MARK: Selection and layout

    /// The whole selection. `selectedEntryID` is the *primary* row — the one
    /// clicked last, which drives the inspector and the ⇧-arrow anchor.
    private(set) var selectedEntryIDs: Set<DiskEntry.ID> = []
    @ObservationIgnored private var selectionAnchorID: DiskEntry.ID?

    var selectedEntryID: DiskEntry.ID? {
        didSet {
            guard selectedEntryID != oldValue else { return }
            if let selectedEntryID, selectedEntryIDs.isEmpty {
                selectedEntryIDs = [selectedEntryID]
            }
            resolveSelection()
        }
    }

    var showsInspector: Bool = Preferences.showsInspector {
        didSet {
            if !SnapshotDiagnostics.isActive { Preferences.showsInspector = showsInspector }
        }
    }

    var viewMode: ResultViewMode = Preferences.viewMode {
        didSet {
            guard viewMode != oldValue else { return }
            if !SnapshotDiagnostics.isActive { Preferences.viewMode = viewMode }
        }
    }

    var isRequestingFolderChoice = false
    var isFullDiskAccessNoticeDismissed = false

    /// Bumped by the ⌘F menu command. The search field lives deep inside the
    /// view tree, so the menu raises a token and the field watches it rather
    /// than the two trying to share a `FocusState` across that distance.
    private(set) var searchFocusToken = 0

    func focusSearchField() {
        searchFocusToken &+= 1
    }

    // MARK: Transient status

    private(set) var actionMessage: ActionMessage?

    // MARK: Private

    @ObservationIgnored private let scanner = DirectoryScanner()
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var messageDismissTask: Task<Void, Never>?
    @ObservationIgnored private var activeScanID: UUID?
    /// Lowercased "name + parent path" per entry, built only once a search is
    /// actually typed. Matching against these beats `localizedCaseInsensitiveContains`
    /// on every keystroke by an order of magnitude.
    @ObservationIgnored private var searchKeys: [String] = []
    @ObservationIgnored private var searchKeysAreStale = true
    /// `entries` in the user's chosen order. Filtering preserves relative
    /// order, so the sort only has to run when the data or the order changes —
    /// not on every keystroke, which is what made the name sort re-run a full
    /// ICU collation of 5,000 strings per character typed.
    @ObservationIgnored private var sortedEntries: [DiskEntry] = []
    @ObservationIgnored private var sortedEntriesAreStale = true
    /// Built on demand: reconstructing the hierarchy costs a pass over every
    /// retained entry, and the list view never needs it.
    @ObservationIgnored private var cachedSpaceTree: SpaceNode?

    /// The retained entries rebuilt into a browsable hierarchy for the treemap.
    var spaceTree: SpaceNode {
        if let cachedSpaceTree { return cachedSpaceTree }
        // A finished scan carries the complete hierarchy: browse that, so every
        // folder opens. While scanning, fall back to the retained top-N.
        if let report, let tree = report.tree {
            let node = SpaceNode(tree: tree, rootURL: report.rootURL)
            cachedSpaceTree = node
            return node
        }
        let root = selectedFolder ?? URL(fileURLWithPath: "/")
        let tree = SpaceTree.build(
            rootURL: root,
            rootAllocatedBytes: report?.rootAllocatedBytes ?? progress.discoveredAllocatedBytes,
            entries: entries
        )
        cachedSpaceTree = tree
        return tree
    }

    // MARK: - Derived text

    var isScanning: Bool { phase == .scanning }

    var phaseLabel: String {
        switch phase {
        case .idle: L("等待扫描")
        case .scanning: L("正在盘点")
        case .finished: L("扫描完成")
        case .cancelled: L("已取消")
        case .failed: L("扫描失败")
        }
    }

    var locationTitle: String {
        guard let selectedFolder else { return L("空间盘点") }
        if selectedFolder.path == "/" { return L("整个磁盘") }
        return selectedFolder.lastPathComponent.nonEmpty ?? selectedFolder.path
    }

    /// Shown under the page title.
    var locationSubtitle: String {
        guard let selectedFolder else { return L("选择一个位置开始盘点") }
        var text = selectedFolder.path
        if isScanning {
            text += L(" · 结果边扫边更新")
        } else if let report {
            text += L(" · 用时 %@", Self.durationText(report.duration))
        } else if phase == .cancelled {
            text += L(" · 扫描已取消，显示已找到的结果")
        }
        return text
    }

    var matchCountText: String {
        if visibleEntries.count == entries.count { return LN("%ld 项", visibleEntries.count) }
        // The denominator here is always > 1 (a filtered subset of a larger
        // list), so this branch never needs a singular variant.
        return L("%@ / %@ 项", visibleEntries.count.formatted(), entries.count.formatted())
    }

    /// The banner only appears where the missing permission actually costs the
    /// user results, so it does not nag people scanning their Downloads folder.
    var showsFullDiskAccessNotice: Bool {
        guard !hasFullDiskAccess, !isFullDiskAccessNoticeDismissed else { return false }
        guard let selectedFolder else { return false }
        return FullDiskAccess.matters(for: selectedFolder) || progress.inaccessibleItemCount > 100
    }

    private static func durationText(_ duration: TimeInterval) -> String {
        if duration < 1 { return L("不到 1 秒") }
        if duration < 60 { return String(format: L("%.1f 秒"), duration) }
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        return L("%@ 分 %@ 秒", minutes.formatted(), seconds.formatted())
    }

    // MARK: - Scanning

    func selectAndScan(_ url: URL) {
        // Symlinks are resolved here and nowhere else. The scanner refuses a
        // symlinked root (it must never follow links while walking), so a
        // folder the user picked through an alias would otherwise fail with
        // "无法读取所选文件夹". Resolving at the point of selection also keeps
        // `selectedFolder` identical to the path the scanner reports.
        selectedFolder = url.resolvingSymlinksInPath().standardizedFileURL
        beginScan()
    }

    func beginScan() {
        guard let selectedFolder else { return }
        scanTask?.cancel()
        let scanID = UUID()
        activeScanID = scanID
        phase = .scanning
        setEntries([])
        selectedEntryID = nil
        progress = .zero
        if let previousReport = report, previousReport.tree != nil {
            // A full scan tree can be millions of nodes, and freeing them on the
            // main thread is a visible hitch. Hand the last owning reference to
            // a background task that outlives the views' caches of the old tree
            // (they move to the new, empty one on the next render).
            Task.detached(priority: .background) {
                try? await Task.sleep(for: .seconds(2))
                withExtendedLifetime(previousReport) {}
            }
        }
        report = nil
        errorMessage = nil
        actionMessage = nil
        isFullDiskAccessNoticeDismissed = false
        quickLookURL = nil
        // Re-checked per scan: the user may have granted the permission since
        // launch, and the banner should disappear without a relaunch.
        hasFullDiskAccess = FullDiskAccess.isGranted
        volume = Self.displayVolume(Self.loadVolume(for: selectedFolder))

        scanTask = Task { [weak self] in
            guard let self else { return }
            let scopedAccess = selectedFolder.startAccessingSecurityScopedResource()
            defer {
                if scopedAccess {
                    selectedFolder.stopAccessingSecurityScopedResource()
                }
            }

            do {
                // Ship the correctness-first sequential walk. The optional
                // parallel worker remains available to scanner experiments,
                // but cross-subtree hard links need complete ancestor and
                // top-K reconciliation before the app can safely opt in.
                let options = ScanOptions()
                for try await event in scanner.events(for: selectedFolder, options: options) {
                    try Task.checkCancellation()
                    guard activeScanID == scanID else { return }
                    switch event {
                    case let .progress(newProgress):
                        if progress != newProgress {
                            progress = newProgress
                        }
                    case let .preview(previewEntries):
                        setEntries(previewEntries)
                    case let .finished(newReport):
                        report = newReport
                        progress = newReport.progress
                        volume = Self.displayVolume(newReport.volume)
                        phase = .finished
                        activeScanID = nil
                        setEntries(newReport.entries)
                    }
                }
            } catch is CancellationError {
                if activeScanID == scanID {
                    activeScanID = nil
                    phase = .cancelled
                }
            } catch {
                if activeScanID == scanID {
                    activeScanID = nil
                    phase = .failed
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    func cancelScan() {
        guard isScanning else { return }
        activeScanID = nil
        phase = .cancelled
        scanTask?.cancel()
        scanTask = nil
    }

    func reportFolderSelectionFailure(_ error: any Error) {
        // A failed folder picker must not tear down a scan that is still
        // running behind the sheet — surface it as a message instead.
        guard !isScanning else {
            post(L("未能打开所选文件夹：%@", error.localizedDescription), tone: .failure)
            return
        }
        errorMessage = error.localizedDescription
        phase = .failed
    }

    private static func loadVolume(for url: URL) -> VolumeSnapshot? {
        guard let attributes = try? FileManager.default.attributesOfFileSystem(forPath: url.path) else {
            return nil
        }
        return VolumeSnapshot(
            totalBytes: (attributes[.systemSize] as? NSNumber)?.int64Value,
            availableBytes: (attributes[.systemFreeSize] as? NSNumber)?.int64Value
        )
    }

    /// Snapshot files are routinely checked into public documentation. Showing
    /// the host Mac's real disk capacity there leaks machine metadata even
    /// when every filename and path is synthetic, so the snapshot harness uses
    /// a stable fictional 1 TB volume. Normal app launches always show the
    /// actual selected volume.
    private static func displayVolume(_ actual: VolumeSnapshot?) -> VolumeSnapshot? {
        guard SnapshotDiagnostics.isActive else { return actual }
        return VolumeSnapshot(
            totalBytes: 1_000_000_000_000,
            availableBytes: 256_000_000_000
        )
    }

    func clearFilters() {
        searchText = ""
        minimumSize = .oneMegabyte
        itemKindFilter = .all
    }

    /// Documentation captures are deterministic and must not mutate the
    /// developer's own saved filters or layout preferences.
    func prepareSnapshot(viewMode: ResultViewMode?) {
        guard SnapshotDiagnostics.isActive else { return }
        searchText = ""
        minimumSize = .oneMegabyte
        itemKindFilter = .all
        sortOrder = SortOrder(field: .size, descending: true)
        showsInspector = true
        if let viewMode { self.viewMode = viewMode }
    }

    // MARK: - Sorting

    /// Clicking a column header sorts by it; clicking the active column flips
    /// the direction, the way every Mac list view behaves.
    func toggleSort(_ field: SortField) {
        if sortOrder.field == field {
            sortOrder.descending.toggle()
        } else {
            sortOrder = SortOrder(field: field, descending: field.prefersDescending)
        }
    }

    // MARK: - Selection

    /// Replaces the selection with a single row — a plain click.
    func select(_ entry: DiskEntry) {
        selectedEntryIDs = [entry.id]
        selectionAnchorID = entry.id
        defer { selectionDidChange() }
        guard selectedEntryID != entry.id else { return }
        // Assigning the id fires `resolveSelection`, which would scan `entries`
        // for something the caller is already holding. Set the entry first and
        // let the resolver's own guard find nothing to do.
        selectedEntry = entry
        selectedEntryID = entry.id
    }

    /// ⌘-click: add or remove one row without disturbing the rest.
    func toggleSelection(_ entry: DiskEntry) {
        if selectedEntryIDs.contains(entry.id) {
            selectedEntryIDs.remove(entry.id)
            if selectedEntryID == entry.id {
                selectedEntryID = selectedEntryIDs.first
            }
        } else {
            selectedEntryIDs.insert(entry.id)
            selectedEntry = entry
            selectedEntryID = entry.id
        }
        selectionAnchorID = entry.id
        selectionDidChange()
    }

    /// ⇧-click: select everything between the anchor and this row.
    func extendSelection(to entry: DiskEntry) {
        guard let anchorID = selectionAnchorID ?? selectedEntryID,
              let anchorIndex = visibleEntries.firstIndex(where: { $0.id == anchorID }),
              let targetIndex = visibleEntries.firstIndex(where: { $0.id == entry.id }) else {
            select(entry)
            return
        }
        let range = min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)
        selectedEntryIDs = Set(visibleEntries[range].map(\.id))
        selectedEntry = entry
        selectedEntryID = entry.id
        selectionDidChange()
    }

    func selectAllVisible() {
        guard !visibleEntries.isEmpty else { return }
        selectedEntryIDs = Set(visibleEntries.map(\.id))
        if selectedEntryID == nil || !selectedEntryIDs.contains(selectedEntryID!) {
            select(visibleEntries[0])
            selectedEntryIDs = Set(visibleEntries.map(\.id))
        }
        selectionDidChange()
    }

    func clearSelection() {
        selectedEntryIDs = []
        selectionAnchorID = nil
        selectedEntryID = nil
        selectionDidChange()
    }

    /// Recomputes the derived selection state. Every mutation of
    /// `selectedEntryIDs` and every change to `visibleEntries` funnels through
    /// here, so the derived values are refreshed exactly once per change.
    private func selectionDidChange() {
        refreshEffectiveSelection()
        // Quick Look follows the primary selection while the panel is open,
        // the way it does in the Finder.
        if quickLookURL != nil {
            quickLookURL = selectedEntry?.url
        }
    }

    private func refreshEffectiveSelection() {
        guard !selectedEntryIDs.isEmpty else {
            if !effectiveSelection.isEmpty { effectiveSelection = [] }
            selectedTotalBytes = 0
            return
        }
        let selected = visibleEntries.filter { selectedEntryIDs.contains($0.id) }
        // An ancestor's path is always strictly shorter than its descendants',
        // so walking shortest-first guarantees ancestors are decided before
        // anything nested inside them. Each entry then climbs its own parent
        // chain against the kept set — O(depth) hash lookups per entry instead
        // of the O(k) prefix scan per pair this used to be.
        var kept: [DiskEntry] = []
        var keptIDs = Set<String>()
        keptIDs.reserveCapacity(selected.count)
        for entry in selected.sorted(by: { $0.id.count < $1.id.count }) {
            var ancestor = (entry.id as NSString).deletingLastPathComponent
            var isNested = false
            while ancestor.count > 1 {
                if keptIDs.contains(ancestor) {
                    isNested = true
                    break
                }
                ancestor = (ancestor as NSString).deletingLastPathComponent
            }
            if !isNested {
                kept.append(entry)
                keptIDs.insert(entry.id)
            }
        }
        kept.sort { $0.allocatedSize > $1.allocatedSize }
        effectiveSelection = kept
        selectedTotalBytes = kept.reduce(into: Int64(0)) { $0 += $1.allocatedSize }
    }

    /// Moves the selection within the *visible* list, which is what the arrow
    /// keys should follow. Returns the entry now selected so the caller can
    /// scroll it into view. With `extending`, ⇧-arrow grows the range instead
    /// of replacing it.
    @discardableResult
    func moveSelection(by offset: Int, extending: Bool = false) -> DiskEntry? {
        guard !visibleEntries.isEmpty else { return nil }
        let target: Int
        if let currentID = selectedEntryID,
           let index = visibleEntries.firstIndex(where: { $0.id == currentID }) {
            target = min(max(index + offset, 0), visibleEntries.count - 1)
        } else {
            target = offset >= 0 ? 0 : visibleEntries.count - 1
        }
        let entry = visibleEntries[target]
        if extending {
            extendSelection(to: entry)
        } else {
            select(entry)
        }
        return entry
    }

    @discardableResult
    func selectEdge(last: Bool) -> DiskEntry? {
        guard let entry = last ? visibleEntries.last : visibleEntries.first else { return nil }
        select(entry)
        return entry
    }

    /// Always re-resolves against the current `entries`. An earlier version
    /// short-circuited when the cached entry's id matched, which meant that
    /// after `entries` was replaced — every preview tick, and again when the
    /// capped final report drops a mid-sized item — the inspector kept showing
    /// an entry the model no longer held and the inspector showed stale data.
    private func resolveSelection() {
        guard let selectedEntryID else {
            selectedEntry = nil
            return
        }
        selectedEntry = entries.first { $0.id == selectedEntryID }
    }

    // MARK: - Item actions

    func reveal(_ entry: DiskEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([entry.url])
    }

    func copyPath(_ entry: DiskEntry) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(entry.url.path, forType: .string)
        post(L("已拷贝路径：%@", entry.name), tone: .success)
    }

    func revealSelected() {
        guard let selectedEntry else { return }
        reveal(selectedEntry)
    }

    // MARK: - Quick Look

    /// Space (or ⌘Y) toggles the preview panel for the primary selection.
    func toggleQuickLook() {
        if quickLookURL != nil {
            quickLookURL = nil
        } else {
            quickLookURL = selectedEntry?.url
        }
    }

    func quickLook(_ entry: DiskEntry) {
        select(entry)
        quickLookURL = entry.url
    }

    // MARK: - Duplicates

    /// Hashes the retained files to find byte-identical copies. On demand and
    /// cancellable; progress is throttled by the finder (~every 32 MiB).
    func findDuplicates() {
        guard duplicateTask == nil, !isScanning else { return }
        let searchID = UUID()
        duplicateSearchID = searchID
        duplicateSearchPhase = .working(nil)
        duplicateGroups = []
        let files = entries.filter { $0.kind == .file }

        duplicateTask = Task { [weak self] in
            do {
                // The progress closure needs its own capture list: reusing the
                // outer task's `weak self` from a nested @Sendable closure is a
                // capture of mutable storage, which Swift 6 rejects.
                let groups = try await DuplicateFinder.findDuplicates(in: files) { [weak self] progress in
                    guard let self else { return }
                    Task { @MainActor in
                        guard self.duplicateSearchID == searchID,
                              case .working = self.duplicateSearchPhase else { return }
                        self.duplicateSearchPhase = .working(progress)
                    }
                }
                guard let self, !Task.isCancelled else { return }
                guard self.duplicateSearchID == searchID else { return }
                self.duplicateGroups = groups
                self.duplicateSearchPhase = .finished
                self.duplicateTask = nil
                self.duplicateSearchID = nil
            } catch {
                guard let self else { return }
                guard self.duplicateSearchID == searchID else { return }
                self.duplicateSearchPhase = .idle
                self.duplicateTask = nil
                self.duplicateSearchID = nil
            }
        }
    }

    func cancelDuplicateSearch() {
        duplicateTask?.cancel()
        duplicateTask = nil
        duplicateSearchID = nil
        duplicateSearchPhase = .idle
    }

    // MARK: - Status messages

    @discardableResult
    func post(_ text: String, tone: ActionMessage.Tone) -> UUID {
        let message = ActionMessage(text: text, tone: tone)
        actionMessage = message
        // The toast auto-dismisses, so a VoiceOver user would otherwise get no
        // confirmation at all that their keyboard action did anything.
        AccessibilityNotification.Announcement(text).post()
        messageDismissTask?.cancel()
        messageDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(7))
            guard !Task.isCancelled, let self, actionMessage?.id == message.id else { return }
            actionMessage = nil
        }
        return message.id
    }

    func dismissActionMessage() {
        messageDismissTask?.cancel()
        actionMessage = nil
    }

    /// Called when the window goes away: without this the detached scan worker
    /// keeps walking the disk after there is nobody left to show it to.
    func shutDown() {
        scanTask?.cancel()
        scanTask = nil
        duplicateTask?.cancel()
        duplicateTask = nil
        duplicateSearchID = nil
        duplicateSearchPhase = .idle
        messageDismissTask?.cancel()
        activeScanID = nil
        // Leaving the phase at .scanning would reopen the window showing a
        // progress bar for a scan that is never coming back.
        if phase == .scanning { phase = .cancelled }
    }

    // MARK: - The single place `entries` changes

    private func setEntries(_ newEntries: [DiskEntry]) {
        entries = newEntries
        entriesVersion &+= 1
        cachedSpaceTree = nil
        // Duplicate groups were computed against the previous entries.
        duplicateTask?.cancel()
        duplicateTask = nil
        duplicateSearchID = nil
        duplicateGroups = []
        duplicateSearchPhase = .idle
        if !selectedEntryIDs.isEmpty {
            let surviving = Set(newEntries.map(\.id))
            selectedEntryIDs.formIntersection(surviving)
        }
        sortedEntriesAreStale = true
        searchKeysAreStale = true
        refreshVisibleEntries()
        resolveSelection()
    }

    private func rebuildSortedEntriesIfNeeded() {
        guard sortedEntriesAreStale else { return }
        switch sortOrder.field {
        case .size where sortOrder.descending:
            // The scanner already hands entries over largest-first.
            sortedEntries = entries
        case .size:
            sortedEntries = entries.reversed()
        case .name:
            sortedEntries = entries.sorted { lhs, rhs in
                let comparison = lhs.name.localizedStandardCompare(rhs.name)
                return sortOrder.descending ? comparison == .orderedDescending : comparison == .orderedAscending
            }
        case .modified:
            sortedEntries = entries.sorted { lhs, rhs in
                let lhsDate = lhs.modifiedAt ?? .distantPast
                let rhsDate = rhs.modifiedAt ?? .distantPast
                return sortOrder.descending ? lhsDate > rhsDate : lhsDate < rhsDate
            }
        }
        sortedEntriesAreStale = false
        // The keys are indexed in step with `sortedEntries`, so reordering
        // invalidates them just as replacing the data does.
        searchKeysAreStale = true
    }

    private func rebuildSearchKeysIfNeeded() {
        guard searchKeysAreStale else { return }
        searchKeys = sortedEntries.map { entry in
            var key = entry.name.lowercased()
            key.append("\u{1}")
            key.append(entry.parentPath.lowercased())
            return key
        }
        searchKeysAreStale = false
    }

    private func refreshVisibleEntries() {
        rebuildSortedEntriesIfNeeded()

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let minimum = minimumSize.rawValue
        if !query.isEmpty { rebuildSearchKeysIfNeeded() }

        // Stopping at the first undersized entry is only valid while the list
        // is actually ordered by size, largest first.
        let isOrderedBySizeDescending = sortOrder.field == .size && sortOrder.descending

        var filtered: [DiskEntry] = []
        filtered.reserveCapacity(min(sortedEntries.count, 1_024))
        var largest: DiskEntry?

        for index in sortedEntries.indices {
            let entry = sortedEntries[index]
            if entry.allocatedSize < minimum {
                if isOrderedBySizeDescending { break }
                continue
            }

            switch itemKindFilter {
            case .files where entry.kind != .file: continue
            case .folders where entry.kind != .folder: continue
            case .notable where notableCategory(for: entry) == nil: continue
            default: break
            }

            if !query.isEmpty, !searchKeys[index].contains(query) { continue }
            if entry.allocatedSize > (largest?.allocatedSize ?? -1) { largest = entry }
            filtered.append(entry)
        }

        largestVisibleEntry = largest
        largestVisibleSize = max(largest?.allocatedSize ?? 1, 1)
        visibleEntries = filtered

        // A row a filter just hid cannot stay selected: the selection bar would
        // claim rows the list does not show or total hidden content.
        if !selectedEntryIDs.isEmpty {
            let visibleIDs = Set(filtered.map(\.id))
            let pruned = selectedEntryIDs.filter { visibleIDs.contains($0) }
            if pruned.count != selectedEntryIDs.count {
                selectedEntryIDs = pruned
                if let primary = selectedEntryID, !pruned.contains(primary) {
                    selectedEntryID = filtered.first { pruned.contains($0.id) }?.id
                }
            }
        }
        selectionDidChange()
    }
}
