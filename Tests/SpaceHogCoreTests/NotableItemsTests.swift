import Foundation
import XCTest
@testable import SpaceHogCore

final class NotableItemsTests: XCTestCase {
    /// One verdict the classifier must reach: a concrete absolute path, the
    /// kind the scanner would report for it, and the expected category. `line`
    /// is captured where the row is written, so a failing row points at
    /// itself rather than at the shared runner.
    private struct Row {
        let path: String
        let kind: DiskItemKind
        let expected: NotableCategory?
        let line: UInt

        init(_ path: String, _ kind: DiskItemKind, is expected: NotableCategory?, line: UInt = #line) {
            self.path = path
            self.kind = kind
            self.expected = expected
            self.line = line
        }
    }

    private func assertRows(_ rows: [Row]) {
        for row in rows {
            XCTAssertEqual(
                NotableItemClassifier.category(forPath: row.path, kind: row.kind),
                row.expected,
                row.path,
                line: row.line
            )
        }
    }

    // MARK: - Xcode

    private static let xcodeRows = [
        Row("/Users/x/Library/Developer/Xcode/DerivedData", .folder, is: .xcodeDerivedData),
        Row("/Users/x/Library/Developer/Xcode/DerivedData/App-abcdefgh", .folder, is: .xcodeDerivedData),
        Row("/Users/x/Library/Developer/Xcode/DerivedData/App-abcdefgh/Build/Products/App.o", .file, is: .xcodeDerivedData),
        Row("/Users/x/Library/Developer/CoreSimulator", .folder, is: .xcodeSimulators),
        Row("/Users/x/Library/Developer/CoreSimulator/Devices/3C2A/data", .folder, is: .xcodeSimulators),
        Row("/Users/x/Library/Developer/Xcode/Archives/2026-08-01/App 2026-08-01.xcarchive", .folder, is: .xcodeArchives),
        // The rule wants the exact component run: a DerivedData folder sitting
        // anywhere else is the user's own business, not Xcode's.
        Row("/Users/x/DerivedData", .folder, is: nil),
        Row("/Users/x/Library/Xcode/DerivedData", .folder, is: nil),
        Row("/Users/x/Developer/CoreSimulator", .folder, is: nil),
    ]

    func testXcodeToolchainPathsClassify() {
        assertRows(Self.xcodeRows)
    }

    // MARK: - Dependency caches

    private static let dependencyRows = [
        Row("/Users/x/project/node_modules", .folder, is: .dependencyCache),
        Row("/Users/x/app/Pods", .folder, is: .dependencyCache),
        Row("/Users/x/.gradle", .folder, is: .dependencyCache),
        Row("/Users/x/.m2", .folder, is: .dependencyCache),
        Row("/Users/x/.cargo", .folder, is: .dependencyCache),
        Row("/Users/x/.npm", .folder, is: .dependencyCache),
        Row("/Users/x/Library/pnpm/.pnpm-store", .folder, is: .dependencyCache),
        Row("/Users/x/project/.yarn/cache", .folder, is: .dependencyCache),
        Row("/Users/x/project/.yarn/cache/lodash-npm-4.17.21.zip", .file, is: .dependencyCache),
        // Whole-component matching: this is the user's own folder, not npm's.
        Row("/Users/x/mynode_modulesbar", .folder, is: nil),
        // Folders only — a file named node_modules is just an odd file — and
        // only the cache folder itself, not the packages inside it.
        Row("/Users/x/project/node_modules", .file, is: nil),
        Row("/Users/x/project/node_modules/react", .folder, is: nil),
        Row("/Users/x/project/.yarn/releases", .folder, is: nil),
        // Case-sensitive, as macOS ships these names.
        Row("/Users/x/pods", .folder, is: nil),
    ]

    func testDependencyCachesMatchWholeFolderNamesOnly() {
        assertRows(Self.dependencyRows)
    }

    // MARK: - Docker and device backups

    private static let dockerAndBackupRows = [
        Row("/Users/x/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", .file, is: .dockerData),
        Row("/Users/x/Library/Containers/com.docker.docker", .folder, is: .dockerData),
        // Docker.raw moved elsewhere is still the VM disk that holds every
        // image and container.
        Row("/Users/x/Downloads/Docker.raw", .file, is: .dockerData),
        Row("/Users/x/Library/Containers/com.docker.helper", .folder, is: nil),
        Row("/Users/x/Downloads/Docker.raw", .folder, is: nil),
        Row("/Users/x/Library/Application Support/MobileSync/Backup", .folder, is: .iosBackup),
        Row("/Users/x/Library/Application Support/MobileSync/Backup/00008110-000A1D902212801E", .folder, is: .iosBackup),
        Row("/Users/x/MobileSync", .folder, is: nil),
        Row("/Users/x/Backup/MobileSync", .folder, is: nil),
    ]

    func testDockerDataAndDeviceBackupsClassify() {
        assertRows(Self.dockerAndBackupRows)
    }

    // MARK: - Caches

    private static let cacheRows = [
        Row("/Users/x/Library/Caches/com.apple.Safari", .folder, is: .browserCache),
        Row("/Users/x/Library/Caches/com.google.Chrome/Default/Cache", .folder, is: .browserCache),
        Row("/Users/x/Library/Caches/Firefox/Profiles/abcd.default", .folder, is: .browserCache),
        Row("/Users/x/Library/Caches/com.microsoft.edgemac", .folder, is: .browserCache),
        Row("/Users/x/Library/Caches/Arc", .folder, is: .browserCache),
        Row("/Users/x/Library/Caches/com.spotify.client", .folder, is: .appCache),
        Row("/Users/x/Library/Caches/JetBrains/IntelliJIdea2025.1", .folder, is: .appCache),
        Row("/Users/x/Library/Caches/pip/wheels/ab/cd/wheel.whl", .file, is: .appCache),
        // The browser rule reads only the component directly after Caches:
        // Chrome's bundle-id folder matches above, while the two-level
        // "Google/Chrome" layout falls through to the generic verdict.
        Row("/Users/x/Library/Caches/Google/Chrome", .folder, is: .appCache),
        // "Under" is strict — the Caches folder itself is nobody's app cache —
        // and the rule needs the full Library/Caches pair.
        Row("/Users/x/Library/Caches", .folder, is: nil),
        Row("/Users/x/Caches/com.apple.Safari", .folder, is: nil),
    ]

    func testCachesSplitIntoBrowserAndGenericApp() {
        assertRows(Self.cacheRows)
    }

    // MARK: - Logs

    private static let logRows = [
        Row("/Users/x/Library/Logs/DiagnosticReports", .folder, is: .logs),
        Row("/Users/x/Library/Logs/JetBrains/idea.log", .file, is: .logs),
        // A folder the user named "logs" is not the system's log directory;
        // the rule requires the Library/Logs pair.
        Row("/Users/x/logs", .folder, is: nil),
        Row("/Users/x/logs/big.log", .file, is: nil),
        Row("/Users/x/Logs/app.log", .file, is: nil),
    ]

    func testLogsRequireTheLibraryLogsPair() {
        assertRows(Self.logRows)
    }

    // MARK: - Installers

    private static let installerRows = [
        Row("/Users/x/Downloads/Slack-4.39.90.dmg", .file, is: .installer),
        Row("/Users/x/Downloads/GoogleChrome.pkg", .file, is: .installer),
        Row("/Users/x/Downloads/iPhone17,1_18.0_Restore.ipsw", .file, is: .installer),
        Row("/Users/x/Downloads/ubuntu-24.04-desktop-arm64.iso", .file, is: .installer),
        // Extensions compare lowercased.
        Row("/Users/x/Downloads/OLD-INSTALLER.DMG", .file, is: .installer),
        // Files only: a folder that merely ends in .dmg is not an image.
        Row("/Users/x/Downloads/backup.dmg", .folder, is: nil),
        Row("/Users/x/Downloads/dmg", .file, is: nil),
        Row("/Users/x/Downloads/notes.dmg.txt", .file, is: nil),
    ]

    func testInstallerImagesAreFilesOnly() {
        assertRows(Self.installerRows)
    }

    // MARK: - Virtual machine disks

    private static let virtualMachineRows = [
        Row("/Users/x/VMs/ubuntu-server.vmdk", .file, is: .virtualMachineDisk),
        Row("/Users/x/VMs/win95.vdi", .file, is: .virtualMachineDisk),
        Row("/Users/x/VMs/debian.qcow2", .file, is: .virtualMachineDisk),
        Row("/Users/x/VMs/legacy.hdd", .file, is: .virtualMachineDisk),
        // Parallels and UTM machines are bundle *folders*; unlike installers
        // this rule must accept both kinds.
        Row("/Users/x/Parallels/Windows 11.pvm", .folder, is: .virtualMachineDisk),
        Row("/Users/x/UTM/Windows.utm", .folder, is: .virtualMachineDisk),
        // No extension, no verdict — a leading dot is a hidden name, not an
        // extension.
        Row("/Users/x/VMs/hdd", .folder, is: nil),
        Row("/Users/x/VMs/.vmdk", .file, is: nil),
    ]

    func testVirtualMachineDisksMatchFilesAndBundleFolders() {
        assertRows(Self.virtualMachineRows)
    }

    // MARK: - Precedence

    private static let precedenceRows = [
        // browserCache is checked before appCache, so a browser's cache never
        // degrades to the generic verdict while its neighbours still do.
        Row("/Users/x/Library/Caches/com.apple.Safari/fsCachedData", .folder, is: .browserCache),
        Row("/Users/x/Library/Caches/com.example.app/fsCachedData", .folder, is: .appCache),
        // Component rules beat extension rules: a disk image parked inside
        // Safari's cache is still browser cache.
        Row("/Users/x/Library/Caches/com.apple.Safari/blob.dmg", .file, is: .browserCache),
        // Anything inside DerivedData is DerivedData, even a node_modules
        // checkout Xcode made itself.
        Row("/Users/x/Library/Developer/Xcode/DerivedData/App-abc/SourcePackages/checkouts/dep/node_modules", .folder, is: .xcodeDerivedData),
        // A log inside the simulator tree belongs to the simulator verdict.
        Row("/Users/x/Library/Developer/CoreSimulator/Devices/ABC/data/Library/Logs/system.log", .file, is: .xcodeSimulators),
    ]

    func testMoreSpecificRulesWin() {
        assertRows(Self.precedenceRows)
    }

    // MARK: - Entry-based API

    private static let allRows: [Row] = [
        xcodeRows, dependencyRows, dockerAndBackupRows, cacheRows,
        logRows, installerRows, virtualMachineRows, precedenceRows,
    ].flatMap { $0 }

    /// The entry overload is a thin veneer over the path one; running the
    /// whole table through both keeps it that way.
    func testEntryAndPathOverloadsAgreeOnEveryRow() {
        for row in Self.allRows {
            let subject = DiskEntry(
                url: URL(fileURLWithPath: row.path),
                allocatedSize: 1_000,
                kind: row.kind,
                modifiedAt: nil,
                isHidden: false
            )
            XCTAssertEqual(NotableItemClassifier.category(for: subject), row.expected, row.path, line: row.line)
        }
    }

    /// "Movies/../Library" collapses when `DiskEntry` standardises its URL, so
    /// the entry overload classifies the real location, not the detour.
    func testEntryOverloadSeesTheStandardizedPath() {
        let subject = DiskEntry(
            url: URL(fileURLWithPath: "/Users/x/Movies/../Library/Caches/com.apple.Safari/fsCachedData"),
            allocatedSize: 1_000,
            kind: .folder,
            modifiedAt: nil,
            isHidden: false
        )

        XCTAssertEqual(NotableItemClassifier.category(for: subject), .browserCache)
    }

    // MARK: - Coverage

    /// Guards the tables against rot: adding a category without teaching the
    /// tables about it fails here, not in a code review.
    func testEveryCategoryAppearsInTheTables() {
        XCTAssertEqual(Set(Self.allRows.compactMap(\.expected)), Set(NotableCategory.allCases))
    }

    /// Every category must ship both pieces of user-facing text: a chip label
    /// and a strictly longer inspector explanation.
    func testEveryCategoryShipsChipAndInspectorCopy() {
        // Pin the language so the assertions check the source strings rather
        // than whatever the test host's locale happens to resolve to.
        let previous = SpaceHogLanguage.override
        SpaceHogLanguage.override = "zh-Hans"
        defer { SpaceHogLanguage.override = previous }

        for category in NotableCategory.allCases {
            XCTAssertFalse(category.localizedName.isEmpty, String(describing: category))
            XCTAssertFalse(category.explanation.isEmpty, String(describing: category))
            XCTAssertGreaterThan(
                category.explanation.count,
                category.localizedName.count,
                String(describing: category)
            )
        }
    }
}
