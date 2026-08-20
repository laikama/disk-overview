import AppKit
import Foundation
import SwiftUI

// MARK: - Quick locations

struct QuickScanTarget: Identifiable, Hashable {
    let name: String
    let symbol: String
    let url: URL

    var id: String { url.path }

    /// A short, human-readable form of the path for card captions.
    var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if url.path == home { return "~" }
        if url.path.hasPrefix(home + "/") { return "~" + url.path.dropFirst(home.count) }
        return url.path
    }

    static let all: [QuickScanTarget] = {
        let fileManager = FileManager.default
        var targets: [QuickScanTarget] = [
            QuickScanTarget(
                name: L("主文件夹"),
                symbol: "house.fill",
                url: fileManager.homeDirectoryForCurrentUser
            )
        ]
        if let downloads = fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            targets.append(
                QuickScanTarget(name: L("下载"), symbol: "arrow.down.circle.fill", url: downloads)
            )
        }
        if let desktop = fileManager.urls(for: .desktopDirectory, in: .userDomainMask).first {
            targets.append(
                QuickScanTarget(name: L("桌面"), symbol: "macwindow", url: desktop)
            )
        }
        targets.append(
            QuickScanTarget(
                name: L("应用程序"),
                symbol: "square.grid.2x2.fill",
                url: URL(fileURLWithPath: "/Applications", isDirectory: true)
            )
        )
        targets.append(
            QuickScanTarget(
                name: L("整个磁盘"),
                symbol: "internaldrive.fill",
                url: URL(fileURLWithPath: "/", isDirectory: true)
            )
        )
        return targets
    }()
}

// MARK: - Phases and filters

enum ScanPhase: Equatable {
    case idle
    case scanning
    case finished
    case cancelled
    case failed
}

enum SizeThreshold: Int64, CaseIterable, Identifiable {
    case oneMegabyte = 1_000_000
    case tenMegabytes = 10_000_000
    case oneHundredMegabytes = 100_000_000
    case fiveHundredMegabytes = 500_000_000
    case oneGigabyte = 1_000_000_000
    case fiveGigabytes = 5_000_000_000

    var id: Int64 { rawValue }

    var label: String {
        switch self {
        case .oneMegabyte: L("1 MB 以上")
        case .tenMegabytes: L("10 MB 以上")
        case .oneHundredMegabytes: L("100 MB 以上")
        case .fiveHundredMegabytes: L("500 MB 以上")
        case .oneGigabyte: L("1 GB 以上")
        case .fiveGigabytes: L("5 GB 以上")
        }
    }
}

enum ItemKindFilter: String, CaseIterable, Identifiable {
    case all
    case files
    case folders
    /// Entries the classifier recognises as a well-known space sink (Xcode
    /// caches, node_modules, old installers…). Advisory only — the filter
    /// narrows the view, it never deletes.
    case notable

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: L("全部")
        case .files: L("文件")
        case .folders: L("文件夹")
        case .notable: L("建议关注")
        }
    }
}

enum ResultViewMode: String, CaseIterable, Identifiable {
    case list
    case treemap
    case duplicates

    var id: String { rawValue }

    var label: String {
        switch self {
        case .list: L("列表")
        case .treemap: L("树状图")
        case .duplicates: L("重复")
        }
    }

    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .treemap: "square.grid.2x2"
        case .duplicates: "doc.on.doc"
        }
    }
}

enum SortField: String, CaseIterable, Identifiable {
    case size
    case name
    case modified

    var id: String { rawValue }

    var label: String {
        switch self {
        case .size: L("占用")
        case .name: L("名称")
        case .modified: L("修改日期")
        }
    }

    /// What the column shows first when you click its header: biggest and
    /// newest are the interesting ends; names read naturally A→Z.
    var prefersDescending: Bool { self != .name }
}

// MARK: - Persisted preferences

/// Filter and layout choices survive relaunch. Everything here is a display
/// preference — nothing that affects what is scanned or what is deleted.
enum Preferences {
    // `UserDefaults` is documented as thread-safe but is not `Sendable`, so the
    // reference is marked unsafe rather than routed through an actor.
    private nonisolated(unsafe) static let defaults = UserDefaults.standard

    private enum Key {
        static let minimumSize = "filter.minimumSize"
        static let itemKind = "filter.itemKind"
        static let sortField = "sort.field"
        static let sortDescending = "sort.descending"
        static let showsInspector = "layout.showsInspector"
        static let viewMode = "layout.viewMode"
        static let language = "app.language"
    }

    /// Also read/written through `@AppStorage(languageKey)` so the scenes can
    /// observe it; the key must stay in step with `Key.language`.
    static let languageKey = "app.language"

    static var language: AppLanguage {
        get { AppLanguage(rawValue: defaults.string(forKey: Key.language) ?? "") ?? .system }
        set { defaults.set(newValue.rawValue, forKey: Key.language) }
    }

    static var minimumSize: SizeThreshold {
        get {
            // `integer(forKey:)` rather than casting `value(forKey:)`: the
            // stored number comes back as an NSNumber whose bridge to `Int64`
            // is not guaranteed, and a failed cast would silently reset the
            // user's filter on every launch.
            guard defaults.object(forKey: Key.minimumSize) != nil else { return .oneHundredMegabytes }
            return SizeThreshold(rawValue: Int64(defaults.integer(forKey: Key.minimumSize)))
                ?? .oneHundredMegabytes
        }
        set { defaults.set(Int(newValue.rawValue), forKey: Key.minimumSize) }
    }

    static var itemKind: ItemKindFilter {
        get { ItemKindFilter(rawValue: defaults.string(forKey: Key.itemKind) ?? "") ?? .all }
        set { defaults.set(newValue.rawValue, forKey: Key.itemKind) }
    }

    static var sortField: SortField {
        get { SortField(rawValue: defaults.string(forKey: Key.sortField) ?? "") ?? .size }
        set { defaults.set(newValue.rawValue, forKey: Key.sortField) }
    }

    static var sortDescending: Bool {
        get {
            guard defaults.object(forKey: Key.sortDescending) != nil else { return true }
            return defaults.bool(forKey: Key.sortDescending)
        }
        set { defaults.set(newValue, forKey: Key.sortDescending) }
    }

    static var viewMode: ResultViewMode {
        get { ResultViewMode(rawValue: defaults.string(forKey: Key.viewMode) ?? "") ?? .list }
        set { defaults.set(newValue.rawValue, forKey: Key.viewMode) }
    }

    static var showsInspector: Bool {
        get {
            guard defaults.object(forKey: Key.showsInspector) != nil else { return true }
            return defaults.bool(forKey: Key.showsInspector)
        }
        set { defaults.set(newValue, forKey: Key.showsInspector) }
    }
}

// MARK: - Full Disk Access

/// Without Full Disk Access, macOS hides large parts of the home folder from
/// the app — `~/Library/Containers`, Mail, Messages, most of `/Library` — and
/// the scan silently reports thousands of unreadable items instead of the
/// gigabytes actually sitting there. Detect it so the UI can say so.
enum FullDiskAccess {
    /// TCC's own database is readable only by processes holding Full Disk
    /// Access, which makes it the standard probe. Reading is not attempted —
    /// only the permission check — so this has no side effects.
    static var isGranted: Bool {
        let fileManager = FileManager.default
        return fileManager.isReadableFile(atPath: "/Library/Application Support/com.apple.TCC/TCC.db")
    }

    /// Locations whose contents are largely invisible without the permission.
    static func matters(for url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path == "/"
            || path == home
            || path.hasPrefix("/Library")
            || path.hasPrefix(home + "/Library")
    }

    static func openSystemSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        ) else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Status messages

struct ActionMessage: Identifiable, Equatable {
    enum Tone { case info, success, warning, failure }

    let id = UUID()
    let text: String
    let tone: Tone

    var symbol: String {
        switch tone {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .failure: "xmark.octagon.fill"
        }
    }

    var color: Color {
        switch tone {
        case .info: Palette.brand
        case .success: Palette.success
        case .warning: Palette.warning
        case .failure: Palette.danger
        }
    }
}
