//
//  AppLanguage.swift
//  Zotero
//
//  Created by Michal Rentka on 09.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

/// Reads and writes the per-app language override. iOS stores the "Preferred Language" picked in Settings > Apps > Zotero as `AppleLanguages`
/// in the app's own defaults domain, so writing the same key here keeps the in-app picker and the Settings app in sync.
/// The bundle resolves its localization at launch, so a change takes effect only after Zotero is restarted.
enum AppLanguage {
    private static let key = "AppleLanguages"

    /// Override at the time this process first asked, used to tell whether a restart is pending. The override can only change while the app runs
    /// through this screen (changing it in the Settings app terminates the app), so the first read reflects the launch value.
    static let overrideAtLaunch: String? = override

    /// Localizations Zotero ships, sorted by their native name.
    static let available: [String] = {
        return Bundle.main.localizations
            .filter({ $0 != "Base" })
            .sorted(by: { nativeName(for: $0).localizedStandardCompare(nativeName(for: $1)) == .orderedAscending })
    }()

    /// Language explicitly chosen for Zotero, or `nil` when it follows the system. Only the app's own domain is read, because
    /// `UserDefaults.standard` would otherwise also return the global (system) `AppleLanguages`.
    static var override: String? {
        get {
            guard let identifier = Bundle.main.bundleIdentifier,
                  let languages = UserDefaults.standard.persistentDomain(forName: identifier)?[key] as? [String],
                  let language = languages.first
            else { return nil }
            // Settings may store a full identifier (e.g. "de-CZ"); match it to a shipped localization.
            return Bundle.preferredLocalizations(from: available, forPreferences: [language]).first ?? language
        }

        set {
            if let newValue {
                UserDefaults.standard.set([newValue], forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }

    /// Languages from Language & Region settings, without Zotero's own override.
    static var deviceLanguages: [String] {
        return CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? Locale.preferredLanguages
    }

    /// iOS 17+ always shows the language option in Zotero's page in the Settings app (`UIPrefersShowingLanguageSettings` in Info.plist).
    /// iOS 16 ignores the key and shows it only when the device has more than one language.
    static var isSystemPickerAvailable: Bool {
        // TODO: - Delete when iOS 16 support is dropped, together with the in-app picker (`LanguageSettingsView`, `showLanguageSettings`,
        // `setLanguage`, the restart handling and their strings), and always open the Settings app.
        if #available(iOS 17, *) {
            return true
        }
        return deviceLanguages.count > 1
    }

    static var isRestartPending: Bool {
        return override != overrideAtLaunch
    }

    /// Name of the language in that language, e.g. "Deutsch".
    static func nativeName(for code: String) -> String {
        let locale = Locale(identifier: code)
        guard let name = locale.localizedString(forIdentifier: code), let first = name.first else { return code }
        return String(first).capitalized(with: locale) + name.dropFirst()
    }

    /// Name of the language in the language Zotero currently runs in, e.g. "German".
    static func localizedName(for code: String) -> String {
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return locale.localizedString(forIdentifier: code) ?? code
    }
}
