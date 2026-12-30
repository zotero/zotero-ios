//
//  LibraryObjectIdentifierSpec.swift
//  ZoteroTests
//
//  Created by Michal Rentka on 30.12.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

@testable import Zotero

import Nimble
import Quick

final class LibraryObjectIdentifierSpec: QuickSpec {
    override class func spec() {
        describe("a library object identifier") {
            it("keeps a stable string format") {
                expect(LibraryObjectIdentifier(libraryId: .custom(.myLibrary), key: "ABCD2345").entityIdentifierString).to(equal("myLibrary:ABCD2345"))
                expect(LibraryObjectIdentifier(libraryId: .group(123), key: "ABCD2345").entityIdentifierString).to(equal("g:123:ABCD2345"))
            }

            it("is restored from its string") {
                for libraryId in [LibraryIdentifier.custom(.myLibrary), .group(123)] {
                    let identifier = LibraryObjectIdentifier(libraryId: libraryId, key: "ABCD2345")
                    expect(LibraryObjectIdentifier.entityIdentifier(for: identifier.entityIdentifierString)).to(equal(identifier))
                }
            }

            it("keeps separators in key") {
                for libraryId in [LibraryIdentifier.custom(.myLibrary), .group(123)] {
                    let identifier = LibraryObjectIdentifier(libraryId: libraryId, key: "topic: a:b")
                    expect(LibraryObjectIdentifier.entityIdentifier(for: identifier.entityIdentifierString)).to(equal(identifier))
                }
            }

            it("rejects malformed strings") {
                let malformed = ["", "ABCD2345", "myLibrary", "myLibrary:", "g:ABCD2345", "g::ABCD2345", "g:abc:ABCD2345", "g:0:ABCD2345", "g:123:", "x:ABCD2345"]
                for string in malformed {
                    expect(LibraryObjectIdentifier.entityIdentifier(for: string)).to(beNil(), description: string)
                }
            }
        }
    }
}
