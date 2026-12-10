//
//  RetryDelaySpec.swift
//  ZoteroTests
//
//  Created by Michal Rentka on 30/11/26.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

@testable import Zotero

import Foundation

import Nimble
import Quick

final class RetryDelaySpec: QuickSpec {
    override class func spec() {
        describe("Retry-After parsing") {
            // Sun, 06 Nov 1994 08:48:37 GMT, one minute before the dates below.
            let now = Date(timeIntervalSince1970: 784111717)

            it("parses delay in seconds") {
                expect(RetryDelay.retryAfterInterval(from: "120", now: now)).to(equal(120))
                expect(RetryDelay.retryAfterInterval(from: " 3 ", now: now)).to(equal(3))
                expect(RetryDelay.retryAfterInterval(from: "0", now: now)).to(equal(0))
            }

            it("parses all HTTP date formats") {
                expect(RetryDelay.retryAfterInterval(from: "Sun, 06 Nov 1994 08:49:37 GMT", now: now)).to(equal(60))
                expect(RetryDelay.retryAfterInterval(from: "Sunday, 06-Nov-94 08:49:37 GMT", now: now)).to(equal(60))
                expect(RetryDelay.retryAfterInterval(from: "Sun Nov  6 08:49:37 1994", now: now)).to(equal(60))
            }

            it("returns zero for dates in the past") {
                expect(RetryDelay.retryAfterInterval(from: "Sat, 05 Nov 1994 08:49:37 GMT", now: now)).to(equal(0))
            }

            it("rejects missing and invalid values") {
                expect(RetryDelay.retryAfterInterval(from: nil, now: now)).to(beNil())
                expect(RetryDelay.retryAfterInterval(from: "", now: now)).to(beNil())
                expect(RetryDelay.retryAfterInterval(from: "-5", now: now)).to(beNil())
                expect(RetryDelay.retryAfterInterval(from: "invalid", now: now)).to(beNil())
                expect(RetryDelay.retryAfterInterval(from: "inf", now: now)).to(beNil())
            }

            it("finds header case-insensitively and accepts numeric header values") {
                expect(RetryDelay.retryAfterInterval(fromHeaders: ["retry-after": "7"], now: now)).to(equal(7))
                expect(RetryDelay.retryAfterInterval(fromHeaders: ["Retry-After": 4], now: now)).to(equal(4))
                expect(RetryDelay.retryAfterInterval(fromHeaders: ["Retry-After": 2.5], now: now)).to(equal(2.5))
                expect(RetryDelay.retryAfterInterval(fromHeaders: ["Retry-After": "Sun, 06 Nov 1994 08:49:37 GMT"], now: now)).to(equal(60))
                expect(RetryDelay.retryAfterInterval(fromHeaders: ["Other": "1"], now: now)).to(beNil())
                expect(RetryDelay.retryAfterInterval(fromHeaders: nil, now: now)).to(beNil())
            }
        }
    }
}
