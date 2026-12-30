//
//  AppLanguage.swift
//  Zotero
//
//  Created by Michal Rentka on 09.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

/// Reads the per-app language override. iOS stores the "Preferred Language" picked in Settings > Apps > Zotero as `AppleLanguages`
/// in the app's own defaults domain. Changing it there terminates the app, so the value can't change while Zotero runs.
enum AppLanguage {
    /// Language explicitly chosen for Zotero, or `nil` when it follows the system. Only the app's own domain is read, because
    /// `UserDefaults.standard` would otherwise also return the global (system) `AppleLanguages`.
    static var override: String? {
        guard let identifier = Bundle.main.bundleIdentifier,
              let languages = UserDefaults.standard.persistentDomain(forName: identifier)?["AppleLanguages"] as? [String],
              let language = languages.first
        else { return nil }
        // Settings may store a full identifier (e.g. "de-CZ"); match it to a shipped localization.
        let available = Bundle.main.localizations.filter({ $0 != "Base" })
        return Bundle.preferredLocalizations(from: available, forPreferences: [language]).first ?? language
    }

    /// Name of the language in that language, e.g. "Deutsch".
    static func nativeName(for code: String) -> String {
        let locale = Locale(identifier: code)
        guard let name = locale.localizedString(forIdentifier: code), let first = name.first else { return code }
        return String(first).capitalized(with: locale) + name.dropFirst()
    }
}
