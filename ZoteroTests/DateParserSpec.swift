//
//  DateParserSpec.swift
//  ZoteroTests
//
//  Created by Michal Rentka on 28/05/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

@testable import Zotero

import Nimble
import Quick

final class DateParserSpec: QuickSpec {
    override class func spec() {
        describe("a date parser") {
            let parser = DateParser()
            
            it("returns nil for empty string") {
                expect(parser.parse(string: "")).to(beNil())
            }
            
            it("returns nil for blank string") {
                expect(parser.parse(string: " ")).to(beNil())
            }
            
            it("should parse string with just number <= 12 as month") {
                let date = parser.parse(string: "1")
                expect(date?.day).to(equal(0))
                expect(date?.month).to(equal(1))
                expect(date?.year).to(equal(0))
                expect(date?.order).to(equal("m"))
            }
            
            it("should parse string with just number > 12 and <= 31 as day") {
                let date = parser.parse(string: "30")
                expect(date?.day).to(equal(30))
                expect(date?.month).to(equal(0))
                expect(date?.year).to(equal(0))
                expect(date?.order).to(equal("d"))
            }
            
            it("should parse string with just number > 100 as year") {
                let date = parser.parse(string: "2020")
                expect(date?.day).to(equal(0))
                expect(date?.month).to(equal(0))
                expect(date?.year).to(equal(2020))
                expect(date?.order).to(equal("y"))
            }
            
            it("should parse three- and four-digit dates with leading zeros") {
                expect(parser.parse(string: "001")?.year).to(equal(1))
                expect(parser.parse(string: "0001")?.year).to(equal(1))
                expect(parser.parse(string: "012")?.year).to(equal(12))
                expect(parser.parse(string: "0012")?.year).to(equal(12))
                expect(parser.parse(string: "0123")?.year).to(equal(123))
            }
            
            it("should parse two-digit year greater than current year as previous century") {
                expect(parser.parse(string: "1/1/99")?.year).to(equal(1999))
            }
            
            it("should parse two-digit year less than or equal to current year as current century") {
                expect(parser.parse(string: "1/1/01")?.year).to(equal(2001))
                expect(parser.parse(string: "1/1/11")?.year).to(equal(2011))
            }
            
            it("should parse one-digit month and four-digit year") {
                let date = parser.parse(string: "8/2020")
                expect(date?.day).to(equal(0))
                expect(date?.month).to(equal(8))
                expect(date?.year).to(equal(2020))
                expect(date?.order).to(equal("my"))
            }
            
            it("should parse two-digit month with leading zero and four-digit year") {
                let date = parser.parse(string: "08/2020")
                expect(date?.day).to(equal(0))
                expect(date?.month).to(equal(8))
                expect(date?.year).to(equal(2020))
                expect(date?.order).to(equal("my"))
            }
            
            it("should parse month written as word") {
                let date = parser.parse(string: "January 2020")
                expect(date?.day).to(equal(0))
                expect(date?.month).to(equal(1))
                expect(date?.year).to(equal(2020))
                expect(date?.order).to(equal("my"))
            }
            
            it("should parse day with suffix") {
                let date = parser.parse(string: "20th January 2020")
                expect(date?.day).to(equal(20))
                expect(date?.month).to(equal(1))
                expect(date?.year).to(equal(2020))
                expect(date?.order).to(equal("dmy"))
            }
        }

        describe("a special date value") {
            it("should be converted to local date") {
                let calendar = Calendar(identifier: .gregorian)
                for (text, dayOffset) in [("yesterday", -1), ("today", 0), (" Tomorrow ", 1)] {
                    let components = calendar.dateComponents([.year, .month, .day], from: calendar.date(byAdding: .day, value: dayOffset, to: Date())!)
                    let expected = String(format: "%04d-%02d-%02d", components.year!, components.month!, components.day!)
                    expect(ItemDetailDataCreator.dateFromSpecialValue(text)).to(equal(expected))
                }
            }

            it("should be recognized in language of the user and in English") {
                let german = Locale(identifier: "de_DE")
                let french = Locale(identifier: "fr_FR")
                for (text, locale, english) in [
                    ("gestern", german, "yesterday"),
                    ("Heute", german, "today"),
                    ("morgen", german, "tomorrow"),
                    ("today", german, "today"),
                    ("aujourd'hui", french, "today"),
                    ("aujourd’hui", french, "today")
                ] {
                    let value = ItemDetailDataCreator.dateFromSpecialValue(text, locale: locale)
                    expect(value).toNot(beNil())
                    expect(value).to(equal(ItemDetailDataCreator.dateFromSpecialValue(english)))
                }
                expect(ItemDetailDataCreator.dateFromSpecialValue("heute", locale: french)).to(beNil())
            }

            it("should ignore other text") {
                for text in ["", "toda", "today or later", "2026", "now"] {
                    expect(ItemDetailDataCreator.dateFromSpecialValue(text)).to(beNil())
                }
            }
        }

        describe("an access date") {
            let parser = DateParser()

            func accessDate(_ text: String) -> String? {
                return ItemDetailDataCreator.accessDate(from: text, dateParser: parser)
            }

            it("should keep date without time") {
                expect(accessDate("2026-12-24")).to(equal("2026-12-24"))
                expect(accessDate(" 2026-12-24 ")).to(equal("2026-12-24"))
            }

            it("should convert other date formats to date without time") {
                expect(accessDate("24 December 2026")).to(equal("2026-12-24"))
            }

            it("should keep ISO 8601 date with time") {
                expect(accessDate("2026-12-24T10:30:45Z")).to(equal("2026-12-24T10:30:45Z"))
                expect(accessDate("2026-12-24T10:30:45+02:00")).to(equal("2026-12-24T08:30:45Z"))
            }

            it("should keep time of ISO 8601 date without seconds") {
                expect(accessDate("2026-12-24T10:30Z")).to(equal("2026-12-24T10:30:00Z"))
                expect(accessDate("2026-12-24T10:30+02:00")).to(equal("2026-12-24T08:30:00Z"))
            }

            it("should keep time of date in the displayed format") {
                let value = "2026-12-24T10:30:45Z"
                let displayedValue = ItemDetailDataCreator.accessDateAdditionalInfo(for: value)![.formattedDate]!
                expect(accessDate(displayedValue)).to(equal(value))
            }

            it("should keep date and time in the displayed format with a year in the Buddhist calendar") {
                let locale = Locale(identifier: "th_TH")
                let formatter = DateFormatter()
                formatter.locale = locale
                formatter.calendar = locale.calendar
                formatter.dateStyle = .short
                formatter.timeStyle = .medium

                for value in ["2026-12-24T10:30:45Z", "2024-02-29T10:30:45Z", "1999-07-11T10:30:45Z"] {
                    let displayedValue = formatter.string(from: Formatter.iso8601.date(from: value)!)
                    expect(ItemDetailDataCreator.accessDate(from: displayedValue, dateParser: parser, displayFormatter: formatter)).to(equal(value))
                }
            }

            it("should read time without time zone as local") {
                let calendar = Calendar(identifier: .gregorian)
                let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 10, minute: 30))!
                let expected = Formatter.iso8601.string(from: date)
                expect(accessDate("2026-12-24 10:30:00")).to(equal(expected))
                expect(accessDate("2026-12-24 10:30")).to(equal(expected))
                expect(accessDate("2026-12-24T10:30:00")).to(equal(expected))
            }

            it("should accept hours with a single digit") {
                let calendar = Calendar(identifier: .gregorian)
                let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 2, minute: 30))!
                let expected = Formatter.iso8601.string(from: date)
                expect(accessDate("2026-12-24 2:30:00")).to(equal(expected))
                expect(accessDate("2026-12-24 2:30")).to(equal(expected))
            }

            it("should convert today to local date") {
                let components = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date())
                expect(accessDate("Today")).to(equal(String(format: "%04d-%02d-%02d", components.year!, components.month!, components.day!)))
            }

            it("should allow empty value") {
                expect(accessDate("")).to(equal(""))
            }

            it("should reject incomplete and invalid dates") {
                for text in ["2", "2026", "2026-02-30", "026-12-24 10:30:45", "hello"] {
                    expect(accessDate(text)).to(beNil())
                }
            }

            it("should show the same date and time which was entered") {
                let value = accessDate("2026-12-24 10:30:45")!
                expect(ItemDetailDataCreator.accessDateAdditionalInfo(for: value)?[.formattedEditDate]).to(equal("2026-12-24 10:30:45"))
            }
        }
    }
}
