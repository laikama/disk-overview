import Darwin
import Foundation

public struct FileIdentity: Hashable, Sendable {
    public let deviceID: UInt64
    public let inode: UInt64

    public init(deviceID: UInt64, inode: UInt64) {
        self.deviceID = deviceID
        self.inode = inode
    }
}

public enum FileTreeSafety {
    /// Returns the current POSIX identity without following a leaf symlink.
    /// The scanner uses this to count hard links once and to reject stale
    /// entries when validating a result against the live filesystem.
    public static func identity(at url: URL) -> FileIdentity? {
        metadata(at: url)?.identity
    }

    /// Validates that a scanned entry still names the same non-symlink object
    /// beneath the same scan root. Disk Overview v1.1 is read-only; this check
    /// remains public because scanner clients can use it before handing a path
    /// to another application or presenting a stale-result warning.
    public static func isCurrentEntry(
        _ entry: DiskEntry,
        under rootURL: URL,
        rootIdentity: FileIdentity
    ) -> Bool {
        guard let entryIdentity = entry.fileIdentity else { return false }

        let root = rootURL.standardizedFileURL
        let target = entry.url.standardizedFileURL
        let rootComponents = root.pathComponents
        let targetComponents = target.pathComponents

        guard targetComponents.count > rootComponents.count,
              Array(targetComponents.prefix(rootComponents.count)) == rootComponents,
              let currentRoot = metadata(at: root),
              currentRoot.identity == rootIdentity,
              currentRoot.isDirectory,
              !currentRoot.isSymbolicLink else {
            return false
        }

        var currentURL = root
        let descendants = targetComponents.dropFirst(rootComponents.count)

        for (offset, component) in descendants.enumerated() {
            currentURL.appendPathComponent(component)
            guard let current = metadata(at: currentURL), !current.isSymbolicLink else {
                return false
            }

            let isTarget = offset == descendants.count - 1
            if isTarget {
                guard current.identity == entryIdentity else { return false }
                switch entry.kind {
                case .file where current.isDirectory:
                    return false
                case .folder where !current.isDirectory:
                    return false
                default:
                    break
                }
            } else if !current.isDirectory {
                return false
            }
        }

        return true
    }

    private static func metadata(at url: URL) -> FileMetadata? {
        var information = stat()
        let result: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return -1 }
            return lstat(path, &information)
        }
        guard result == 0 else { return nil }

        let fileType = information.st_mode & mode_t(S_IFMT)
        return FileMetadata(
            identity: FileIdentity(
                deviceID: UInt64(bitPattern: Int64(information.st_dev)),
                inode: UInt64(information.st_ino)
            ),
            isDirectory: fileType == mode_t(S_IFDIR),
            isSymbolicLink: fileType == mode_t(S_IFLNK)
        )
    }
}

private struct FileMetadata {
    let identity: FileIdentity
    let isDirectory: Bool
    let isSymbolicLink: Bool
}
