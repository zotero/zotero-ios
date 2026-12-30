//
//  FieldKeys.swift
//  Zotero
//
//  Created by Michal Rentka on 15/04/2019.
//  Copyright © 2019 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

 import CocoaLumberjackSwift

struct FieldKeys {
    struct Collection {
        static let knownDataKeys: [String] = ["key", "version", "name", "parentCollection", "relations", "deleted"]
    }

    struct Item {
        static let title = "title"
        static let abstract = "abstractNote"
        static let note = "note"
        static let date = "date"
        static let reporter = "reporter"
        static let court = "court"
        static let publisher = "publisher"
        static let publicationTitle = "publicationTitle"
        static let doi = "DOI"
        static let url = "url"
        static let accessDate = "accessDate"
        static let filingDate = "filingDate"
        static let originalDate = "originalDate"
        static let extra = "extra"
        static let language = "language"
        static let pages = "pages"
        static let volume = "volume"
        static let issue = "issue"
        static let issn = "issn"
        static let bookTitle = "bookTitle"

        struct Attachment {
            static let linkMode = "linkMode"
            static let contentType = "contentType"
            static let md5 = "md5"
            static let mtime = "mtime"
            static let title = "title"
            static let filename = "filename"
            static let url = "url"
            static let charset = "charset"
            static let path = "path"

            static var knownKeys: Set<String> {
                return [Attachment.title, Attachment.contentType, Attachment.md5, Attachment.mtime, Attachment.filename, Attachment.linkMode, Attachment.charset, Attachment.path, Attachment.url]
            }

            static var fieldKeys: [String] {
                return [Item.title, Attachment.filename, Attachment.contentType, Attachment.linkMode, Attachment.md5, Attachment.mtime, Attachment.url, Item.accessDate]
            }
        }

        struct Annotation {
            struct Position {
                static let pageIndex = "pageIndex"
                static let rects = "rects"
                /// Rects on the page following `pageIndex`, for highlights and underlines which span a page break.
                static let nextPageRects = "nextPageRects"
                static let paths = "paths"
                static let lineWidth = "width"
                static let rotation = "rotation"
                static let fontSize = "fontSize"
                static let htmlEpubType = "type"
                static let htmlEpubValue = "value"
            }

            static let type = "annotationType"
            static let text = "annotationText"
            static let comment = "annotationComment"
            static let color = "annotationColor"
            static let pageLabel = "annotationPageLabel"
            static let sortIndex = "annotationSortIndex"
            static let position = "annotationPosition"
            static let authorName = "annotationAuthorName"

            static var knownKeys: Set<String> {
                return [Annotation.color, Annotation.comment, Annotation.pageLabel, Annotation.position, Annotation.text, Annotation.type, Annotation.sortIndex, Annotation.authorName]
            }

            static func mandatoryApiFields(for type: AnnotationType) -> [KeyBaseKeyPair] {
                let fields: [KeyBaseKeyPair] = [
                    KeyBaseKeyPair(key: Annotation.type, baseKey: nil),
                    KeyBaseKeyPair(key: Annotation.comment, baseKey: nil),
                    KeyBaseKeyPair(key: Annotation.color, baseKey: nil),
                    KeyBaseKeyPair(key: Annotation.sortIndex, baseKey: nil)
                    ]

                switch type {
                case .highlight, .underline:
                    return fields + [KeyBaseKeyPair(key: Annotation.text, baseKey: nil)]

                case .ink, .note, .image, .freeText:
                    return fields
                }
            }

            static func extraPDFFields(for type: AnnotationType) -> [KeyBaseKeyPair] {
                switch type {
                case .highlight, .underline:
                    return [
                        KeyBaseKeyPair(key: Annotation.pageLabel, baseKey: nil),
                        KeyBaseKeyPair(key: Annotation.Position.pageIndex, baseKey: Annotation.position)
                    ]

                case .ink:
                    return [
                        KeyBaseKeyPair(key: Annotation.pageLabel, baseKey: nil),
                        KeyBaseKeyPair(key: Annotation.Position.pageIndex, baseKey: Annotation.position),
                        KeyBaseKeyPair(key: Annotation.Position.lineWidth, baseKey: Annotation.position)
                    ]

                case .note, .image:
                    return [
                        KeyBaseKeyPair(key: Annotation.pageLabel, baseKey: nil),
                        KeyBaseKeyPair(key: Annotation.Position.pageIndex, baseKey: Annotation.position)
                    ]

                case .freeText:
                    return [
                        KeyBaseKeyPair(key: Annotation.pageLabel, baseKey: nil),
                        KeyBaseKeyPair(key: Annotation.Position.pageIndex, baseKey: Annotation.position),
                        KeyBaseKeyPair(key: Annotation.Position.fontSize, baseKey: Annotation.position),
                        KeyBaseKeyPair(key: Annotation.Position.rotation, baseKey: Annotation.position)
                    ]
                }
            }

            static func extraHtmlEpubFields(for type: AnnotationType) -> [KeyBaseKeyPair] {
                switch type {
                case .highlight, .underline, .note:
                    return [KeyBaseKeyPair(key: Annotation.pageLabel, baseKey: nil)]

                case .ink, .image, .freeText:
                    return []
                }
            }
        }

        static func clean(doi: String) -> String {
            guard !doi.isEmpty else { return "" }

            do {
                let regex = try NSRegularExpression(pattern: #"10(?:\.[0-9]{4,})?\/[^\s]*[^\s\.,]"#)
                if let match = regex.firstMatch(in: doi, range: NSRange(doi.startIndex..., in: doi)),
                   let range = Range(match.range, in: doi) {
                    return String(doi[range])
                }
                return ""
            } catch let error {
                DDLogError("FieldKeys: can't clean DOI - \(error)")
                return ""
            }
        }

        static func isDoi(_ value: String) -> Bool {
            return !clean(doi: value).isEmpty
        }

        static let knownNonFieldKeys: [String] = ["creators", "itemType", "version", "key", "tags", "deleted", "collections", "relations", "dateAdded", "dateModified", "parentItem", "inPublications", "lastRead"]
    }

    struct Search {
        static let knownDataKeys: [String] = ["key", "version", "name", "conditions", "deleted"]
    }
}
