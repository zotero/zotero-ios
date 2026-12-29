//
//  ItemDetailDataCreator.swift
//  Zotero
//
//  Created by Michal Rentka on 18/02/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation
import OrderedCollections

import CocoaLumberjackSwift
import RealmSwift

struct ItemDetailDataCreator {
    enum Kind {
        case new(itemType: String, child: Attachment?)
        case existing(item: RItem, ignoreChildren: Bool)
    }

    /// Creates `ItemDetailState.Data` for given type.
    /// - parameter type: Type of data. Either create new data or from existing item.
    /// - parameter schemaController: Schema controller.
    /// - parameter dateParser: Date parser.
    /// - parameter fileStorage: File storage.
    /// - parameter urlDetector: URL detector.
    /// - parameter doiDetector: DOI detector.
    /// - returns: Populated data for given type.
    static func createData(
        from type: Kind,
        library: Library,
        collections: Results<RCollection>,
        schemaController: SchemaController,
        dateParser: DateParser,
        fileStorage: FileStorage,
        urlDetector: UrlDetector,
        htmlAttributedStringConverter: HtmlAttributedStringConverter,
        doiDetector: (String) -> Bool
    ) throws -> (ItemDetailState.Data, [Attachment], [Note], [Tag]) {
        switch type {
        case .new(let itemType, let child):
            return try creationData(
                itemType: itemType,
                child: child,
                library: library,
                schemaController: schemaController,
                dateParser: dateParser,
                urlDetector: urlDetector,
                doiDetector: doiDetector
            )

        case .existing(let item, let ignoreChildren):
            return try itemData(
                item: item,
                collections: collections,
                library: library,
                ignoreChildren: ignoreChildren,
                schemaController: schemaController,
                dateParser: dateParser,
                fileStorage: fileStorage,
                urlDetector: urlDetector,
                htmlAttributedStringConverter: htmlAttributedStringConverter,
                doiDetector: doiDetector
            )
        }
    }

    /// Creates data for `ItemDetailState.DetailType.creator`. When creating new item, most data is empty. Only `itemType` is set to first value
    /// and appropriate (empty) fields are added for given type.
    /// - parameter schemaController: Schema controller for fetching item type and localization.
    /// - parameter dateParser: Date parser.
    /// - parameter urlDetector: URL detector.
    /// - parameter doiDetector: DOI detector.
    /// - returns: Data for item detail state.
    private static func creationData(
        itemType: String,
        child: Attachment?,
        library: Library,
        schemaController: SchemaController,
        dateParser: DateParser, urlDetector: UrlDetector,
        doiDetector: (String) -> Bool
    ) throws -> (ItemDetailState.Data, [Attachment], [Note], [Tag]) {
        guard let localizedType = schemaController.localized(itemType: itemType) else {
            DDLogError("ItemDetailDataCreator: schema not initialized - can't create localized type")
            throw ItemDetailError.cantCreateData
        }

        let (fields, hasAbstract) = try fieldData(for: itemType, schemaController: schemaController, dateParser: dateParser, urlDetector: urlDetector, doiDetector: doiDetector)
        let date = Date()
        let attachments: [Attachment] = child.flatMap({ [$0] }) ?? []
        let data = ItemDetailState.Data(
            title: "",
            type: itemType,
            localizedType: localizedType,
            creators: [:],
            fields: fields,
            abstract: (hasAbstract ? "" : nil),
            library: library,
            collections: nil,
            dateModified: date,
            dateAdded: date
        )

        return (data, attachments, [], [])
    }

    /// Creates data for `ItemDetailState.DetailType.preview`. When previewing an item, data needs to be fetched and formatted from given item.
    /// - parameter item: Item to preview.
    /// - parameter ignoreChildren: If `true` child items are not parsed
    /// - parameter schemaController: Schema controller for fetching item type/field data and localizations.
    /// - parameter dateParser: Date parser.
    /// - parameter fileStorage: File storage for checking availability of attachments.
    /// - parameter urlDetector: URL detector.
    /// - parameter doiDetector: DOI detector.
    /// - returns: Data for item detail state.
    private static func itemData(
        item: RItem,
        collections: Results<RCollection>,
        library: Library,
        ignoreChildren: Bool,
        schemaController: SchemaController,
        dateParser: DateParser,
        fileStorage: FileStorage,
        urlDetector: UrlDetector,
        htmlAttributedStringConverter: HtmlAttributedStringConverter,
        doiDetector: (String) -> Bool
    ) throws -> (ItemDetailState.Data, [Attachment], [Note], [Tag]) {
        guard let localizedType = schemaController.localized(itemType: item.rawType) else {
            throw ItemDetailError.typeNotSupported(item.rawType)
        }

        var abstract: String?
        var values: [String: String] = [:]

        for field in item.fields {
            switch field.key {
            case FieldKeys.Item.abstract:
                abstract = field.value

            default:
                values[field.key] = field.value
            }
        }

        let (fields, _) = try fieldData(for: item.rawType, schemaController: schemaController, dateParser: dateParser, urlDetector: urlDetector, doiDetector: doiDetector) { key, _ in
            return (nil, values[key])
        }

        var creators: OrderedDictionary<String, ItemDetailState.Creator> = [:]
        for creator in item.creators.sorted(byKeyPath: "orderId") {
            guard let localizedType = schemaController.localized(creator: creator.rawType) else { continue }

            let creator = ItemDetailState.Creator(
                uuid: creator.uuid,
                firstName: creator.firstName,
                lastName: creator.lastName,
                fullName: creator.name,
                type: creator.rawType,
                primary: schemaController.creatorIsPrimary(creator.rawType, itemType: item.rawType),
                localizedType: localizedType
            )
            creators[creator.id] = creator
        }

        let notes: [Note]

        if ignoreChildren {
            notes = []
        } else {
            notes = item.children.filter(.items(type: ItemTypes.note, notSyncState: .dirty, trash: false))
                .sorted(byKeyPath: "displayTitle")
                .compactMap(Note.init)
        }

        let attachments: [Attachment]
        if ignoreChildren {
            attachments = []
        } else if item.rawType == ItemTypes.attachment {
            let attachment = AttachmentCreator.attachment(for: item, fileStorage: fileStorage, urlDetector: urlDetector)
            attachments = attachment.flatMap { [$0] } ?? []
        } else {
            let mappedAttachments = item.children.filter(.items(type: ItemTypes.attachment, notSyncState: .dirty, trash: false))
                                                 .sorted(byKeyPath: "displayTitle")
                                                 .compactMap({ item -> Attachment? in
                                                     return AttachmentCreator.attachment(for: item,
                                                                                         fileStorage: fileStorage,
                                                                                         urlDetector: urlDetector)
                                                 })
            attachments = Array(mappedAttachments)
        }
        
        let collectionTree = CollectionTreeBuilder.collections(from: item, allCollections: collections)

        let tags = item.tags.sorted(byKeyPath: "tag.name").map(Tag.init)
        let data = ItemDetailState.Data(
            title: item.baseTitle,
            type: item.rawType,
            localizedType: localizedType,
            creators: creators,
            fields: fields,
            abstract: abstract,
            library: library,
            collections: collectionTree,
            dateModified: item.dateModified,
            dateAdded: item.dateAdded
        )
        return (data, attachments, Array(notes), Array(tags))
    }

    /// Creates field data for given item type with the option of setting values for given fields.
    /// - parameter itemType: Item type for which fields will be created.
    /// - parameter schemaController: Schema controller for checking field data.
    /// - parameter dateParser: Date parser.
    /// - parameter urlDetector: URL detector.
    /// - parameter doiDetector: DOI detector.
    /// - parameter getExistingData: Closure for getting available data for given field. It passes the field key and baseField and receives existing
    ///                              field name and value if available.
    /// - returns: Tuple with 2 values: orderered dictionary of fields by field key, `Bool` indicating whether this item type contains an abstract.
    static func fieldData(
        for itemType: String,
        schemaController: SchemaController,
        dateParser: DateParser,
        urlDetector: UrlDetector,
        doiDetector: (String) -> Bool,
        getExistingData: ((String, String?) -> (String?, String?))? = nil
    ) throws -> (OrderedDictionary<String, ItemDetailState.Field>, Bool) {
        guard let fieldSchemas = schemaController.fields(for: itemType) else {
            throw ItemDetailError.typeNotSupported(itemType)
        }

        var hasAbstract: Bool = false
        let titleKey = schemaController.titleKey(for: itemType)
        let isEditable = itemType != ItemTypes.attachment
        var fields: OrderedDictionary<String, ItemDetailState.Field> = [:]
        for schema in fieldSchemas {
            let key = schema.field
            // Remove title and abstract keys, those 2 are used separately in Data struct.
            if key == FieldKeys.Item.abstract {
                hasAbstract = true
                continue
            }

            if key == titleKey {
                continue
            }

            let baseField = schema.baseField
            let (existingName, existingValue) = (getExistingData?(key, baseField) ?? (nil, nil))

            let name = existingName ?? schemaController.localized(field: key) ?? ""
            let value = existingValue ?? ""
            let isTappable = ItemDetailDataCreator.isTappable(key: key, value: value, urlDetector: urlDetector, doiDetector: doiDetector)
            var additionalInfo: [ItemDetailState.Field.AdditionalInfoKey: String]?

            if key == FieldKeys.Item.accessDate {
                additionalInfo = accessDateAdditionalInfo(for: value)
            } else if ItemDetailState.Field.isDate(key: key, baseField: baseField), let order = dateParser.parse(string: value)?.orderWithSpaces {
                additionalInfo = [.dateOrder: order]
            }

            fields[key] = ItemDetailState.Field(
                key: key,
                baseField: baseField,
                name: name,
                value: value,
                isTitle: false,
                isEditable: isEditable,
                isTappable: isTappable,
                additionalInfo: additionalInfo
            )
        }

        return (fields, hasAbstract)
    }

    /// Returns ordered set of keys for fields that have non-empty values.
    static func nonEmptyFieldKeys(from fields: OrderedDictionary<String, ItemDetailState.Field>) -> OrderedSet<String> {
        return fields.filter({ !$0.value.value.isEmpty }).keys
    }

    /// Returns ordered set of keys for fields that are either editable or have non-empty values.
    static func editableOrNonEmptyFieldKeys(from fields: OrderedDictionary<String, ItemDetailState.Field>) -> OrderedSet<String> {
        return fields.filter({ $0.value.isEditable || !$0.value.value.isEmpty }).keys
    }

    /// Creates formatted values shown for given access date.
    /// - parameter value: Stored access date, either an ISO 8601 date with time, or just a date.
    /// - returns: Formatted values, `nil` if value is not a valid access date.
    static func accessDateAdditionalInfo(for value: String) -> [ItemDetailState.Field.AdditionalInfoKey: String]? {
        if let date = Formatter.iso8601.date(from: value) {
            return [.formattedDate: Formatter.dateAndTime.string(from: date), .formattedEditDate: Formatter.localSqlFormat.string(from: date)]
        }
        if let date = dateWithoutTime(from: value) {
            return [.formattedDate: Formatter.dateWithoutTime.string(from: date)]
        }
        return nil
    }

    /// Converts text entered by the user to an access date which can be stored. Accepts the same formats as the desktop app, and the format in which access date is shown.
    /// - parameter text: Text entered by the user. Time without a time zone is in the time zone of the user.
    /// - parameter dateParser: Date parser used when text is not in one of the known formats.
    /// - parameter displayFormatter: Formatter with which access date with time is shown.
    /// - returns: ISO 8601 date with time, or just a date if text has no time. Empty string if text is empty. `nil` if there is no valid date in text.
    static func accessDate(from text: String, dateParser: DateParser, displayFormatter: DateFormatter = Formatter.dateAndTime) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            return ""
        }
        if text.lowercased() == "now" {
            return Formatter.iso8601.string(from: Date())
        }
        if let date = dateFromSpecialValue(text) {
            return date
        }
        if dateWithoutTime(from: text) != nil {
            return text
        }
        if let date = dateWithTime(from: text) ?? displayedDateWithTime(from: text) {
            return Formatter.iso8601.string(from: date)
        }
        // Years with less than 4 digits are most likely incomplete.
        guard let components = dateParser.parse(string: text), components.year >= 1000, components.month > 0, components.day > 0 else { return nil }
        let value = String(format: "%04d-%02d-%02d", components.year, components.month, components.day)
        return dateWithoutTime(from: value) != nil ? value : nil

        func dateWithTime(from text: String) -> Date? {
            // The formatters accept years with less than 4 digits, so check the format first.
            // Known issue, rare and similar to the desktop app: ISO 8601 formatters move invalid days to the next month, e.g. "2026-02-30T10:30:45Z" becomes March 2.
            guard text.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}[ T][0-9]{1,2}:[0-9]{2}"#, options: .regularExpression) != nil else { return nil }
            if let date = Formatter.iso8601.date(from: text) ?? Formatter.iso8601WithFractionalSeconds.date(from: text) ?? Formatter.iso8601WithoutSeconds.date(from: text) {
                return date
            }
            let localText = text.replacingOccurrences(of: "T", with: " ")
            return Formatter.localSqlFormat.date(from: localText) ?? Formatter.localSqlFormat.date(from: localText + ":00")
        }

        /// Reads the format shown when the field is not edited, which can be copied and pasted back.
        func displayedDateWithTime(from text: String) -> Date? {
            guard let date = displayFormatter.date(from: text) else { return nil }
            let calendar = Calendar(identifier: .gregorian)
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            // A year with a single digit is not expanded, e.g. "1/2/3, 4:05:06 AM" is in year 3.
            guard let year = components.year, year >= 1000 else { return nil }
            if year <= 9999 {
                return date
            }
            // A year with 2 digits in the Buddhist calendar, used in Thai, gets a wrong century, e.g. 12026 instead of 2026, or 12099 instead of 1999. Use the latest year with the same last
            // 2 digits which is not in the future.
            let currentYear = calendar.component(.year, from: Date())
            components.year = currentYear - (currentYear - year % 100) % 100
            return calendar.date(from: components)
        }
    }

    private static func dateWithoutTime(from value: String) -> Date? {
        // The formatter accepts invalid days and moves them to the next month, so compare the result with the original value.
        guard let date = Formatter.dateWithDashes.date(from: value), Formatter.dateWithDashes.string(from: date) == value else { return nil }
        return date
    }

    /// Converts "yesterday", "today" and "tomorrow", in English or in given locale, to a date in the time zone of the user.
    /// - parameter text: Text entered by the user.
    /// - parameter locale: Locale of localized values.
    /// - returns: Date without time, `nil` if text is something else.
    static func dateFromSpecialValue(_ text: String, locale: Locale = .autoupdatingCurrent) -> String? {
        let text = normalized(text)
        guard !text.isEmpty, let dayOffset = englishDayOffset(for: text) ?? localizedDayOffset(for: text) else { return nil }
        return Calendar.current.date(byAdding: .day, value: dayOffset, to: Date()).map({ Formatter.localSqlDateFormat.string(from: $0) })

        func englishDayOffset(for text: String) -> Int? {
            switch text {
            case "yesterday":
                return -1

            case "today":
                return 0

            case "tomorrow":
                return 1

            default:
                return nil
            }
        }

        /// The desktop app uses its own translations, which differ in a few languages, e.g. "dziś" instead of "dzisiaj" in Polish.
        func localizedDayOffset(for text: String) -> Int? {
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.dateTimeStyle = .named
            return [-1, 0, 1].first(where: { normalized(formatter.localizedString(from: DateComponents(day: $0))) == text })
        }

        /// Localized values can contain a typographic apostrophe, e.g. "aujourd’hui" in French, while the user can enter a straight one.
        func normalized(_ text: String) -> String {
            return text
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: "[’ʼ]", with: "'", options: .regularExpression)
        }
    }

    /// Checks whether field is tappable based on its key and value.
    /// - parameter key: Key of field.
    /// - parameter value: Value of field.
    /// - parameter urlDetector: URL detector.
    /// - parameter doiDetector: DOIs detector.
    /// - returns: True if field is tappable, false otherwise.
    static func isTappable(key: String, value: String, urlDetector: UrlDetector, doiDetector: (String) -> Bool) -> Bool {
        switch key {
        case FieldKeys.Item.doi:
            return doiDetector(value)

        case FieldKeys.Item.Attachment.url:
            return urlDetector.isUrl(string: value)

        default:
            return false
        }
    }
}
