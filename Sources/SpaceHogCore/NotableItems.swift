import Foundation

/// A recognisable kind of disk hog — build caches, dependency folders, stray
/// installer images. The scanner answers *where* the bytes are; this layer
/// answers the question the user actually has in front of a 12 GB folder with
/// a cryptic name: what is this thing, and what does deleting it cost me?
public enum NotableCategory: String, CaseIterable, Sendable {
    case xcodeDerivedData
    case xcodeSimulators
    case xcodeArchives
    case dependencyCache   // node_modules, Pods, .gradle, .m2, .cargo, .pnpm-store …
    case dockerData
    case browserCache
    case appCache          // anything under a Library/Caches/
    case logs              // under a Library/Logs/
    case iosBackup         // MobileSync/Backup
    case installer         // .dmg/.pkg/.ipsw/.iso files
    case virtualMachineDisk // .vmdk/.vdi/.qcow2/.pvm/.utm …

    /// Short label for a row chip, e.g. "Xcode 构建缓存".
    public var localizedName: String {
        switch self {
        case .xcodeDerivedData: L("Xcode 构建缓存")
        case .xcodeSimulators: L("iOS 模拟器")
        case .xcodeArchives: L("Xcode 归档")
        case .dependencyCache: L("依赖缓存")
        case .dockerData: L("Docker 数据")
        case .browserCache: L("浏览器缓存")
        case .appCache: L("应用缓存")
        case .logs: L("日志")
        case .iosBackup: L("iOS 备份")
        case .installer: L("安装包")
        case .virtualMachineDisk: L("虚拟机磁盘")
        }
    }

    /// One or two sentences for the inspector: what this is, and what happens
    /// after deleting it (does it regenerate? at what cost?). Honest and
    /// specific — DerivedData regenerates but the next build is slower, an
    /// Xcode archive never comes back — because this text informs the user's
    /// next step after revealing the item in Finder.
    public var explanation: String {
        switch self {
        case .xcodeDerivedData:
            L("Xcode 的构建产物与索引缓存。删除后下次构建会自动重新生成，但那一次构建会明显变慢。")
        case .xcodeSimulators:
            L("iOS 模拟器的运行时与模拟器内的应用数据。删除后 Xcode 可以重新下载运行时，但模拟器里装过的应用和数据不会回来。")
        case .xcodeArchives:
            L("Xcode 归档的应用版本，用于上架分发和符号化崩溃日志。删除后无法重建，旧版本的崩溃日志可能再也无法符号化。")
        case .dependencyCache:
            L("包管理器（npm、CocoaPods、Gradle 等）下载的依赖缓存。删除后下次安装会重新联网下载，费时但无害。")
        case .dockerData:
            L("Docker 存放镜像、容器和卷的数据。删除会清空所有本地镜像和容器，之后需要重新拉取或构建。")
        case .browserCache:
            L("浏览器为加快网页加载保存的缓存。删除是安全的，浏览时会自动重建，最初打开网页会稍慢。")
        case .appCache:
            L("应用为加快启动和运行保存的缓存。删除通常是安全的，应用会按需重建，个别应用首次启动会变慢。")
        case .logs:
            L("应用和系统写下的日志，用于排查问题。删除不影响正常使用，只是丢掉历史排错线索。")
        case .iosBackup:
            L("通过访达（或 iTunes）保存的 iPhone/iPad 完整备份。删除后无法恢复，除非重新连接设备再备份一次。")
        case .installer:
            L("安装镜像或安装包，装好应用后通常就不再需要。删除后若要重装，需要重新下载。")
        case .virtualMachineDisk:
            L("虚拟机的磁盘映像，里面装着整个客户机系统和文件。删除等于删掉那台虚拟机，且无法重新生成。")
        }
    }
}

/// Pure path/string classification — no file I/O, no syscalls. The app calls
/// this on the main thread for every retained entry (≤5000 of them) each time
/// results refresh, so the whole routine is one split of the path followed by
/// whole-component comparisons; nothing touches the disk or the URL machinery.
///
/// Matching is on whole path components, never on raw substrings: a folder the
/// user happened to name "mynode_modulesbar" is theirs, not a dependency
/// cache, and ~/logs is not ~/Library/Logs. Components are compared
/// case-sensitively, exactly as macOS ships them.
public enum NotableItemClassifier {
    /// Convenience over `category(forPath:kind:)` that reuses the standardised
    /// path `DiskEntry.init` already paid for (`id` *is* that path), so
    /// classifying an entry does no URL work at all.
    public static func category(for entry: DiskEntry) -> NotableCategory? {
        category(forPath: entry.id, kind: entry.kind)
    }

    /// First matching rule wins, and the order is deliberately most-specific
    /// first: Safari's cache is a browser cache before it is "some app's
    /// cache", a disk image parked inside a cache is still cache, and a log
    /// file inside DerivedData reads as DerivedData.
    public static func category(forPath path: String, kind: DiskItemKind) -> NotableCategory? {
        let components = path.split(separator: "/")

        if containsRun(derivedDataRun, in: components) { return .xcodeDerivedData }
        if containsRun(coreSimulatorRun, in: components) { return .xcodeSimulators }
        if containsRun(archivesRun, in: components) { return .xcodeArchives }
        if kind == .folder, let name = components.last,
           dependencyFolderNames.contains(String(name)) {
            return .dependencyCache
        }
        if containsRun(yarnCacheRun, in: components) { return .dependencyCache }
        if containsRun(dockerContainerRun, in: components) { return .dockerData }
        if kind == .file, components.last == "Docker.raw" { return .dockerData }
        if containsRun(mobileSyncBackupRun, in: components) { return .iosBackup }
        if let occupant = component(after: cachesRun, in: components) {
            let lowered = occupant.lowercased()
            let isBrowser = browserCacheMarkers.contains { lowered.contains($0) }
            return isBrowser ? .browserCache : .appCache
        }
        if component(after: logsRun, in: components) != nil { return .logs }
        if let ext = lowercasedExtension(of: components) {
            if kind == .file, installerExtensions.contains(ext) { return .installer }
            if virtualMachineExtensions.contains(ext) { return .virtualMachineDisk }
        }
        return nil
    }

    // MARK: - Rule tables

    private static let derivedDataRun = ["Library", "Developer", "Xcode", "DerivedData"]
    private static let coreSimulatorRun = ["Library", "Developer", "CoreSimulator"]
    private static let archivesRun = ["Library", "Developer", "Xcode", "Archives"]
    private static let yarnCacheRun = [".yarn", "cache"]
    private static let dockerContainerRun = ["Containers", "com.docker.docker"]
    private static let mobileSyncBackupRun = ["MobileSync", "Backup"]
    private static let cachesRun = ["Library", "Caches"]
    private static let logsRun = ["Library", "Logs"]

    /// Folder names that are a package manager's cache wherever they sit.
    /// Folders only: a *file* named node_modules is just an oddly named file.
    private static let dependencyFolderNames: Set<String> = [
        "node_modules", "Pods", ".gradle", ".m2", ".cargo", ".npm", ".pnpm-store",
    ]

    /// Lowercased needles sought in the component directly after
    /// Library/Caches. "google.chrome" rather than "com.google.chrome" so
    /// helper bundles (com.google.Chrome.helper &c.) match too; likewise
    /// "com.microsoft.edge" catches com.microsoft.edgemac.
    private static let browserCacheMarkers = [
        "com.apple.safari", "google.chrome", "firefox", "com.microsoft.edge", "arc",
    ]

    private static let installerExtensions: Set<String> = ["dmg", "pkg", "ipsw", "iso"]
    /// Parallels (.pvm) and UTM (.utm) machines are bundle *folders*, so
    /// unlike the installer rule this one accepts both kinds.
    private static let virtualMachineExtensions: Set<String> = [
        "vmdk", "vdi", "qcow2", "hdd", "pvm", "utm",
    ]

    // MARK: - Component matching

    /// Index of the component just past the first occurrence of `run` as a
    /// consecutive sequence of whole components, or nil when the run never
    /// appears. May equal `components.count` when the run ends the path —
    /// which is how "the DerivedData folder itself" matches its own rule.
    private static func indexAfter(_ run: [String], in components: [Substring]) -> Int? {
        guard run.count <= components.count else { return nil }
        search: for start in 0...(components.count - run.count) {
            for (offset, piece) in run.enumerated() where components[start + offset] != piece {
                continue search
            }
            return start + run.count
        }
        return nil
    }

    private static func containsRun(_ run: [String], in components: [Substring]) -> Bool {
        indexAfter(run, in: components) != nil
    }

    /// The component directly after `run`, only when the path continues past
    /// it — the "strictly under" test that keeps ~/Library/Caches itself from
    /// classifying as somebody's app cache.
    private static func component(after run: [String], in components: [Substring]) -> Substring? {
        guard let index = indexAfter(run, in: components), index < components.count else { return nil }
        return components[index]
    }

    /// Hand-rolled so classification never bridges to NSString. Mirrors the
    /// one Foundation rule that matters here: a leading dot marks a hidden
    /// name, not an extension — ".gradle" has no extension, it matches by
    /// whole name above.
    private static func lowercasedExtension(of components: [Substring]) -> String? {
        guard let name = components.last,
              let dot = name.lastIndex(of: "."),
              dot != name.startIndex else {
            return nil
        }
        let ext = name[name.index(after: dot)...]
        guard !ext.isEmpty else { return nil }
        return ext.lowercased()
    }
}
