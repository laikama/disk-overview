import Foundation

/// The app-facing language override for this library's own strings.
///
/// `nil` follows the system. "zh-Hans" short-circuits to the key itself — the
/// keys *are* the Simplified Chinese source text — and any other code resolves
/// that language's `.lproj` inside this target's resource bundle. This is a
/// public library API, so a locked snapshot keeps the code and bundle coherent
/// even when a host changes language while another thread formats an error.
public enum SpaceHogLanguage {
    private struct State {
        var code: String?
        var bundle: Bundle?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()
    private static let localizationBundle = locateLocalizationBundle()

    public static var override: String? {
        get { lock.withLock { state.code } }
        set {
            let next = State(code: newValue, bundle: Self.bundle(for: newValue))
            lock.withLock { state = next }
        }
    }

    private static func bundle(for code: String?) -> Bundle? {
        guard let code, code != "zh-Hans",
              let path = localizationBundle.path(forResource: code, ofType: "lproj") else {
            return nil
        }
        return Bundle(path: path)
    }

    /// SwiftPM's generated `Bundle.module` accessor contains an absolute
    /// development build path. Resolve the same bundle relative to the running
    /// executable/app instead so release binaries contain no machine-specific
    /// workspace metadata while package clients still receive resources.
    private static func locateLocalizationBundle() -> Bundle {
        let bundleName = "SpaceHog_SpaceHogCore.bundle"
        let executableDirectory = Bundle.main.executableURL?.deletingLastPathComponent()
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent(bundleName),
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(bundleName),
            executableDirectory?.appendingPathComponent(bundleName)
        ].compactMap { $0 }

        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let bundle = Bundle(url: url) { return bundle }
        }
        return .main
    }

    fileprivate static func localizedString(forKey key: String) -> String {
        let snapshot = lock.withLock { state }
        if snapshot.code == "zh-Hans" { return key }
        return (snapshot.bundle ?? localizationBundle)
            .localizedString(forKey: key, value: key, table: nil)
    }
}

/// Scanner-side counterpart of the app's `L(_:)`. See
/// `Sources/SpaceHog/Localization.swift` for why the Chinese text is the key.
///
/// The core has its own resource bundle because it ships as a standalone
/// library: anything importing `SpaceHogCore` gets its localised error
/// descriptions without having to depend on the app target.
func L(_ key: String) -> String {
    SpaceHogLanguage.localizedString(forKey: key)
}

func L(_ key: String, _ arguments: any CVarArg...) -> String {
    String(
        format: L(key),
        locale: .current,
        arguments: arguments
    )
}
