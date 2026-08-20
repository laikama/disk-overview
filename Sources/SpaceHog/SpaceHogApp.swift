import AppKit
import SwiftUI
#if SNAPSHOT_DIAGNOSTICS
import Darwin
#endif

@main
struct SpaceHogApp: App {
    @State private var model = ScanViewModel()
    /// Observed here so a language change re-evaluates the scene; the `.id`
    /// below then rebuilds the whole view tree, which is what makes the switch
    /// take effect immediately instead of after a relaunch.
    @AppStorage(Preferences.languageKey) private var languageSetting = AppLanguage.system.rawValue

    init() {
#if SNAPSHOT_DIAGNOSTICS
        SnapshotPreferenceIsolation.beginIfNeeded()
#endif
        LanguageSetting.apply(Preferences.language)
    }

    var body: some Scene {
        WindowGroup("Disk Overview") {
            MainWindowContent(model: model, languageSetting: languageSetting)
        }
        .defaultSize(width: 1_240, height: 820)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
        }
    }
}

#if SNAPSHOT_DIAGNOSTICS
/// Documentation captures run the real Debug app, so AppKit would normally
/// persist the temporary window and split-view geometry under the user's app
/// domain. Preserve that domain before any scene is created, restore it after
/// the PNG is written, then exit without another AppKit teardown pass that
/// could save the capture geometry again.
@MainActor
enum SnapshotPreferenceIsolation {
    private static var didBegin = false
    private static var domainName: String?
    private static var savedDomain: [String: Any]?

    static func beginIfNeeded() {
        guard SnapshotDiagnostics.isActive, !didBegin else { return }
        let identifier = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        didBegin = true
        domainName = identifier
        savedDomain = UserDefaults.standard.persistentDomain(forName: identifier)
    }

    static func restoreAndExit(status: Int32 = 0) -> Never {
        if didBegin, let domainName {
            if let savedDomain {
                UserDefaults.standard.setPersistentDomain(savedDomain, forName: domainName)
            } else {
                UserDefaults.standard.removePersistentDomain(forName: domainName)
            }
            UserDefaults.standard.synchronize()
        }
        Darwin._exit(status)
    }
}
#endif

/// Owns the lifetime of the window independently from the localized view tree.
/// Changing languages deliberately recreates `RootView`, but must not be
/// mistaken for closing the window and cancelling active work.
private struct MainWindowContent: View {
    let model: ScanViewModel
    let languageSetting: String

    var body: some View {
        RootView(model: model)
            .id(languageSetting)
            .frame(minWidth: 900, minHeight: 600)
            .tint(Palette.brand)
            .onDisappear {
                model.shutDown()
            }
    }
}

/// The ⌘, settings window. One pane, one decision: which language the app
/// speaks. macOS's own per-app language override only works for identified,
/// installed bundles, so a user on an English system who wants the app in
/// Chinese (or the reverse) needs the choice here.
private struct SettingsView: View {
    @AppStorage(Preferences.languageKey) private var languageSetting = AppLanguage.system.rawValue

    var body: some View {
        Form {
            Picker(L("语言"), selection: $languageSetting) {
                Text(L("跟随系统")).tag(AppLanguage.system.rawValue)
                // Each choice is written in its own language, per convention —
                // a reader hunting for theirs should not need the current one.
                Text("简体中文").tag(AppLanguage.zhHans.rawValue)
                Text("English").tag(AppLanguage.english.rawValue)
            }
            .pickerStyle(.inline)

            Text(L("语言更改立即生效。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 340)
        .onChange(of: languageSetting) {
            // A real user action — the only place the choice touches
            // UserDefaults beyond @AppStorage itself. The main window then
            // rebuilds (its `.id` observes the same key) and `RootView.init`
            // applies the override before anything renders.
            LanguageSetting.apply(Preferences.language)
            LanguageSetting.persistProcessLanguage(Preferences.language)
        }
    }
}

/// Every action the app can perform is reachable from the menu bar, which is
/// also what gives it a discoverable keyboard shortcut and what makes the app
/// usable without a mouse.
struct AppCommands: Commands {
    @Bindable var model: ScanViewModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(L("选择文件夹…")) {
                model.isRequestingFolderChoice = true
            }
            .keyboardShortcut("o", modifiers: .command)
        }

        CommandGroup(after: .newItem) {
            Divider()
            Button(L("重新扫描")) {
                model.beginScan()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(model.selectedFolder == nil || model.isScanning)

            Button(L("停止扫描")) {
                model.cancelScan()
            }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(!model.isScanning)
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button(L("全选")) {
                // ⌘A while typing must select the text under the cursor, not
                // the rows underneath the field.
                if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                    editor.selectAll(nil)
                } else {
                    model.selectAllVisible()
                }
            }
            .keyboardShortcut("a", modifiers: .command)
            .disabled(model.visibleEntries.isEmpty)

            Button(L("取消选择")) {
                model.clearSelection()
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .disabled(model.selectedEntryIDs.isEmpty)

            Divider()
            Button(L("在结果中搜索")) {
                model.focusSearchField()
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(model.phase == .idle)

            Divider()
            Button(L("在访达中显示")) {
                model.revealSelected()
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(model.selectedEntry == nil)

            Button(L("快速查看")) {
                model.toggleQuickLook()
            }
            .keyboardShortcut("y", modifiers: .command)
            .disabled(model.selectedEntry == nil)

            Button(L("拷贝路径")) {
                guard let entry = model.selectedEntry else { return }
                model.copyPath(entry)
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(model.selectedEntry == nil)

        }

        CommandGroup(after: .sidebar) {
            Divider()
            ForEach(Array(zip(ResultViewMode.allCases, ["1", "2", "3"])), id: \.0.id) { mode, key in
                Button {
                    model.viewMode = mode
                } label: {
                    if model.viewMode == mode {
                        Label(mode.label, systemImage: "checkmark")
                    } else {
                        Text(mode.label)
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character(key)), modifiers: .command)
                .disabled(model.phase == .idle)
            }

            Divider()
            Button(model.showsInspector ? L("隐藏详情面板") : L("显示详情面板")) {
                model.showsInspector.toggle()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(model.phase == .idle)

            Menu(L("排序方式")) {
                ForEach(SortField.allCases) { field in
                    Button {
                        model.toggleSort(field)
                    } label: {
                        if model.sortOrder.field == field {
                            Label(field.label, systemImage: model.sortOrder.descending ? "chevron.down" : "chevron.up")
                        } else {
                            Text(field.label)
                        }
                    }
                }
            }
            .disabled(model.phase == .idle)
        }

        // The stock Help item opens a help book that does not exist and shows
        // an error sheet. Removing it is better than shipping a dead menu.
        CommandGroup(replacing: .help) {}
    }
}
