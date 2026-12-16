//
//  Style.swift
//  Zotero
//
//  Created by Michal Rentka on 03.06.2021.
//  Copyright © 2021 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

import CocoaLumberjackSwift

struct Style: Identifiable {
    /// Identifiers of styles from the Zotero style repository start with this prefix. Styles can reference them with `https` too.
    private static let repositoryIdPrefix = "http://www.zotero.org/styles/"
    private static let secureRepositoryIdPrefix = "https://www.zotero.org/styles/"

    let identifier: String
    let title: String
    let updated: Date
    let href: URL
    let filename: String
    let supportsBibliography: Bool
    let isNoteStyle: Bool
    let dependencyId: String?
    let defaultLocale: String?
    /// Style was imported by user from a CSL file, or it's a parent of such style downloaded from outside of the Zotero style repository. Custom styles are local
    /// only and are not updated from the repository.
    let isCustom: Bool

    var id: String {
        return self.identifier
    }

    static func isRepositoryIdentifier(_ identifier: String) -> Bool {
        return identifier.hasPrefix(self.repositoryIdPrefix) || identifier.hasPrefix(self.secureRepositoryIdPrefix)
    }

    /// Repository identifiers are stored with `http`, but styles can reference them with `https` too. Returns all identifiers referencing the same style.
    static func equivalentIdentifiers(of identifier: String) -> [String] {
        if identifier.hasPrefix(self.repositoryIdPrefix) {
            return [identifier, self.secureRepositoryIdPrefix + identifier.dropFirst(self.repositoryIdPrefix.count)]
        }
        if identifier.hasPrefix(self.secureRepositoryIdPrefix) {
            return [self.repositoryIdPrefix + identifier.dropFirst(self.secureRepositoryIdPrefix.count), identifier]
        }
        return [identifier]
    }

    static func identifiersMatch(_ lhs: String, _ rhs: String) -> Bool {
        return self.equivalentIdentifiers(of: lhs).contains(rhs)
    }

    /// Whether a downloaded parent style with `identifier` can be used for `requestedIdentifier`. Renamed repository styles redirect to a style with a new
    /// identifier, so any repository style is accepted for a repository identifier.
    static func isAcceptedParent(identifier: String, for requestedIdentifier: String) -> Bool {
        return self.identifiersMatch(identifier, requestedIdentifier) || (self.isRepositoryIdentifier(identifier) && self.isRepositoryIdentifier(requestedIdentifier))
    }

    /// URL from which a style with given identifier can be downloaded. Repository styles are downloaded over `https`. Other styles need an `https` identifier,
    /// because App Transport Security doesn't allow `http` downloads.
    static func downloadUrl(for identifier: String) -> URL? {
        guard let identifier = self.equivalentIdentifiers(of: identifier).last, let url = URL(string: identifier), url.scheme == "https" else { return nil }
        return url
    }

    init(
        identifier: String,
        dependencyId: String?,
        title: String,
        updated: Date,
        href: URL,
        filename: String,
        supportsBibliography: Bool,
        isNoteStyle: Bool,
        defaultLocale: String?,
        isCustom: Bool = false
    ) {
        self.identifier = identifier
        self.title = title
        self.updated = updated
        self.href = href
        self.filename = filename
        self.supportsBibliography = supportsBibliography
        self.isNoteStyle = isNoteStyle
        self.dependencyId = dependencyId
        self.defaultLocale = defaultLocale
        self.isCustom = isCustom
    }

    init?(rStyle: RStyle) {
        guard let href = URL(string: rStyle.href) else {
            DDLogError("Style: RStyle has wrong href - \"\(rStyle.href)\"")
            return nil
        }
        self.identifier = rStyle.identifier
        self.title = rStyle.title
        self.updated = rStyle.updated
        self.href = href
        self.filename = rStyle.filename
        self.supportsBibliography = rStyle.supportsBibliography
        self.isNoteStyle = rStyle.isNoteStyle
        self.dependencyId = rStyle.dependency?.identifier
        self.defaultLocale = rStyle.defaultLocale.isEmpty ? nil : rStyle.defaultLocale
        self.isCustom = rStyle.isCustom
    }

    func copy(identifier: String? = nil, filename: String, isCustom: Bool) -> Style {
        return Style(
            identifier: identifier ?? self.identifier,
            dependencyId: self.dependencyId,
            title: self.title,
            updated: self.updated,
            href: self.href,
            filename: filename,
            supportsBibliography: self.supportsBibliography,
            isNoteStyle: self.isNoteStyle,
            defaultLocale: self.defaultLocale,
            isCustom: isCustom
        )
    }
}
