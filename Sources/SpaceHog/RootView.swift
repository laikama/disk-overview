import AppKit
import SpaceHogCore
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    private static let inspectorWidth: CGFloat = 280
    /// Below this the workspace cannot hold a readable table, so the inspector
    /// steps aside until the window is widened again.
    private static let inspectorMinimumDetailWidth: CGFloat = 860

    @Bindable var model: ScanViewModel
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
#if SNAPSHOT_DIAGNOSTICS
    @State private var didHandleLaunchArguments = false
#endif

    /// The window applies the stored language before building its tree: this
    /// view is recreated (via `.id` on the stored preference) whenever the
    /// choice changes, so the override is in place before any `L()` runs.
    /// In-memory work only — see `LanguageSetting.apply` for why nothing on
    /// this path may touch `UserDefaults`.
    init(model: ScanViewModel) {
        self.model = model
#if SNAPSHOT_DIAGNOSTICS
        if LaunchArguments.snapshotPath != nil {
            LanguageSetting.apply(LaunchArguments.language ?? .zhHans)
        } else {
            LanguageSetting.apply(Preferences.language)
        }
#else
        LanguageSetting.apply(Preferences.language)
#endif
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            ScanSidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 210, ideal: 232, max: 300)
        } detail: {
            // A hand-rolled detail panel instead of `.inspector`: presenting the
            // system inspector while scan results are on screen reliably threw
            // AppKit into an update-constraints loop and crashed the window.
            //
            // The one `GeometryReader` in the app, and deliberately here rather
            // than deeper: the result table has ~400 pt of fixed columns, so at
            // narrow widths the inspector has to yield and the metadata columns
            // have to drop, or the rows overflow the card and clip. (§7 forbids
            // a `GeometryReader` *inside a row*; this is the container.)
            GeometryReader { proxy in
                let showsInspector = model.showsInspector
                    && model.phase != .idle
                    && proxy.size.width >= Self.inspectorMinimumDetailWidth
                HStack(spacing: 0) {
                    ResultWorkspaceView(
                        model: model,
                        workspaceWidth: proxy.size.width - (showsInspector ? Self.inspectorWidth + 1 : 0)
                    )
                    if showsInspector {
                        Divider()
                        SelectionInspectorView(model: model)
                            .frame(width: Self.inspectorWidth)
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItem {
                Button {
                    model.isRequestingFolderChoice = true
                } label: {
                    Label(L("选择文件夹"), systemImage: "folder.badge.plus")
                }
                .help(L("选择要扫描的文件夹 (⌘O)"))
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.showsInspector.toggle()
                } label: {
                    Label(L("详情"), systemImage: "sidebar.right")
                }
                .disabled(model.phase == .idle)
                .help(L("显示或隐藏详情面板 (⌥⌘I)"))
            }
        }
        .fileImporter(
            isPresented: $model.isRequestingFolderChoice,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                if let folder = urls.first {
                    model.selectAndScan(folder)
                }
            case let .failure(error):
                model.reportFolderSelectionFailure(error)
            }
        }
        .fileDialogMessage(L("选择要盘点的大文件夹、用户目录或外接磁盘"))
        .fileDialogConfirmationLabel(L("开始扫描"))
        .task {
#if SNAPSHOT_DIAGNOSTICS
            guard !didHandleLaunchArguments else { return }
            didHandleLaunchArguments = true
            if let appearance = LaunchArguments.appearance {
                NSApplication.shared.appearance = NSAppearance(named: appearance)
            }
            if let size = LaunchArguments.windowSize,
               let window = NSApplication.shared.windows.first(where: { $0.isVisible }) {
                window.setContentSize(size)
            }
            model.prepareSnapshot(viewMode: LaunchArguments.viewMode)
            if let launchFolder = LaunchArguments.scanFolder {
                model.selectAndScan(launchFolder)
            }
            if let snapshotPath = LaunchArguments.snapshotPath {
                await runSnapshotCapture(to: snapshotPath)
            }
#endif
        }
    }

#if SNAPSHOT_DIAGNOSTICS
    // Debug harness: waits for any launch-argument scan to settle, renders the
    // window to a PNG, and exits. Lets UI changes be verified headlessly, with
    // no screen-recording permission and no human in the loop.
    @MainActor
    private func runSnapshotCapture(to path: String) async {
        func log(_ message: String) {
            FileHandle.standardError.write(Data("[snapshot] \(message)\n".utf8))
        }
        // `--snapshot-at <seconds>` captures at a fixed moment instead of
        // waiting for the scan: the only way to photograph a state that exists
        // *during* a scan (streaming rows, the progress bar) rather than after.
        if let delay = LaunchArguments.snapshotDelay {
            log("capturing at \(delay)s, mid-flight")
            try? await Task.sleep(for: .seconds(delay))
            captureWindow(to: path, log: log)
            SnapshotPreferenceIsolation.restoreAndExit()
        }

        log("waiting")
        try? await Task.sleep(for: .seconds(1.5))
        while model.isScanning {
            try? await Task.sleep(for: .milliseconds(200))
        }
        log("scan settled, phase=\(model.phase)")
        if model.selectedEntryID == nil, let first = model.visibleEntries.first {
            model.select(first)
        }
        // In duplicates mode the harness also runs the search, so the finished
        // group list — not just the intro screen — is verifiable headlessly.
        if model.viewMode == .duplicates, model.phase == .finished {
            log("finding duplicates")
            model.findDuplicates()
            while case .working = model.duplicateSearchPhase {
                try? await Task.sleep(for: .milliseconds(200))
            }
            log("duplicates settled: \(model.duplicateGroups.count) groups")
        }
        try? await Task.sleep(for: .seconds(1.5))
        captureWindow(to: path, log: log)
        SnapshotPreferenceIsolation.restoreAndExit()
    }

    @MainActor
    private func captureWindow(to path: String, log: (String) -> Void) {
        log("capturing")
        guard let window = NSApplication.shared.windows.first(where: { $0.isVisible }),
              let frameView = window.contentView?.superview else {
            log("no visible window")
            return
        }

        func capture(_ view: NSView, to filePath: String) {
            guard let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: representation)
            if let data = representation.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: filePath))
            }
        }
        capture(frameView, to: path)

        // The sidebar sits inside an NSGlassEffectView that offscreen captures
        // render as black; capture its hosting view separately.
        func findSidebarHost(_ view: NSView) -> NSView? {
            if String(describing: type(of: view)).contains("SidebarStyleContext") { return view }
            for sub in view.subviews {
                if let found = findSidebarHost(sub) { return found }
            }
            return nil
        }
        if let sidebar = findSidebarHost(frameView) {
            capture(sidebar, to: path + ".sidebar.png")
        }
    }
#endif
}

#if SNAPSHOT_DIAGNOSTICS
enum LaunchArguments {
    static var scanFolder: URL? {
        value(after: "--scan").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// `--snapshot-at 2.5`: capture that many seconds after launch instead of
    /// waiting for the scan to finish.
    static var snapshotDelay: Double? {
        value(after: "--snapshot-at").flatMap(Double.init).map { max(0, $0) }
    }

    static var snapshotPath: String? {
        value(after: "--snapshot")
    }

    /// `--view treemap` keeps documentation captures deterministic without
    /// writing the user's saved preference.
    static var viewMode: ResultViewMode? {
        value(after: "--view").flatMap(ResultViewMode.init(rawValue:))
    }

    static var language: AppLanguage? {
        switch value(after: "--language")?.lowercased() {
        case "zh-hans", "zh": .zhHans
        case "en", "english": .english
        default: nil
        }
    }

    /// `--window 900x600`, so responsive behaviour can be checked headlessly at
    /// a chosen size instead of only at the default one.
    static var windowSize: NSSize? {
        guard let raw = value(after: "--window") else { return nil }
        let parts = raw.split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return nil }
        return NSSize(width: parts[0], height: parts[1])
    }

    /// `--appearance dark`. Passing `-AppleInterfaceStyle Dark` on the command
    /// line does *not* move AppKit's effective appearance, so verifying the dark
    /// palette headlessly needs an explicit override.
    static var appearance: NSAppearance.Name? {
        switch value(after: "--appearance")?.lowercased() {
        case "dark": .darkAqua
        case "light": .aqua
        default: nil
        }
    }

    private static func value(after flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flagIndex = arguments.firstIndex(of: flag),
              arguments.indices.contains(flagIndex + 1) else {
            return nil
        }
        return arguments[flagIndex + 1]
    }
}
#endif
