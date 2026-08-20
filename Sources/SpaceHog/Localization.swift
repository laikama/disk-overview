import Foundation
import SpaceHogCore

/// The user's language choice in 设置. `system` follows macOS; the explicit
/// choices exist because someone running an English system may still want the
/// app in Chinese (or the reverse), and macOS's per-app language setting only
/// applies to installed, identified app bundles.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zhHans = "zh-Hans"
    case english = "en"

    var id: String { rawValue }
}

/// Applies a language choice to both localisation layers. Idempotent, main
/// thread only. The main window rebuilds itself (via `.id`) when the stored
/// preference changes, so a switch takes effect immediately — no relaunch.
enum LanguageSetting {
    nonisolated(unsafe) private(set) static var current: AppLanguage = .system
    nonisolated(unsafe) fileprivate static var englishBundle: Bundle?
    fileprivate static let localizationBundle = appLocalizationBundle()

    /// In-memory only, and idempotent. This runs inside view construction
    /// (`RootView.init`), so it must never touch `UserDefaults`: writing —
    /// even a same-value write or a no-op remove — posts a defaults-change
    /// notification, SwiftUI re-evaluates the scene, and the app spins at
    /// 100 % CPU in an update storm. That hang shipped once; it must not again.
    static func apply(_ language: AppLanguage) {
        guard language != current || !didApply else { return }
        didApply = true
        current = language
        SpaceHogLanguage.override = language == .system ? nil : language.rawValue
        englishBundle = language == .english
            ? localizationBundle.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:))
            : nil
    }

    nonisolated(unsafe) private static var didApply = false

    /// Finds SwiftPM's resource bundle by its runtime-relative name instead of
    /// using `Bundle.module`. SwiftPM's generated accessor embeds the absolute
    /// build directory as a development fallback, which would otherwise leak a
    /// developer or CI workspace path into the distributed Mach-O.
    private static func appLocalizationBundle() -> Bundle {
        let bundleName = "SpaceHog_SpaceHog.bundle"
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

    /// The one deliberate `UserDefaults` side effect, called only from the
    /// settings pane's `onChange` — a real user action, never a render pass.
    /// `AppleLanguages` makes the *process* follow the choice at the next
    /// launch, so date and number formatting (which read `Locale.current`)
    /// catch up with the strings.
    static func persistProcessLanguage(_ language: AppLanguage) {
        if language == .system {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages")
        }
    }
}

/// Looks up a user-facing string.
///
/// The development language is Simplified Chinese and the **key is the Chinese
/// text itself**, so the source stays readable and a missing translation
/// degrades to the original wording instead of to a bare identifier like
/// `sidebar.section.locations`. Only translation tables need to exist —
/// `zh-Hans` is deliberately empty, which is also what makes the in-app
/// language switch trivial: choosing Chinese just returns the key.
///
///     Text(L("扫描位置"))
///     model.post(L("已拷贝路径：%@", entry.name), tone: .success)
///
/// Interpolation goes through positional format specifiers rather than Swift
/// string interpolation, because word order differs between languages and a
/// translator has to be able to move the arguments around.
func L(_ key: String) -> String {
    switch LanguageSetting.current {
    case .zhHans:
        return key
    case .english:
        return LanguageSetting.englishBundle?.localizedString(forKey: key, value: key, table: nil) ?? key
    case .system:
        return LanguageSetting.localizationBundle.localizedString(forKey: key, value: key, table: nil)
    }
}

func L(_ key: String, _ arguments: any CVarArg...) -> String {
    String(
        format: L(key),
        locale: .current,
        arguments: arguments
    )
}

/// Looks up a user-facing string whose one interpolated value is a count.
///
/// Chinese does not mark plurals, so the key (which is the Chinese source
/// text, with `%ld` for the number) reads naturally on its own and needs no
/// entry in any table. Languages that do mark plurals provide the key in their
/// `Localizable.stringsdict`, where `one`/`other` variants keep "1 item" from
/// rendering as "1 items". `localizedStringWithFormat` both resolves those
/// variants and formats the number with the locale's grouping separators.
/// Pointing a `Bundle` straight at an `.lproj` resolves its stringsdict too —
/// verified empirically before the language override relied on it.
func LN(_ key: String, _ count: Int) -> String {
    String.localizedStringWithFormat(L(key), count)
}
