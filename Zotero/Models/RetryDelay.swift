//
//  RetryDelay.swift
//  Zotero
//
//  Created by Miltiadis Vasilakis on 14/5/25.
//  Copyright © 2025 Corporation for Digital Scholarship. All rights reserved.
//

import Foundation

enum RetryDelay {
    case constant(TimeInterval)
    case progressive(initial: TimeInterval = 2.5, multiplier: Double = 2, maxDelay: TimeInterval = 3600)

    func seconds(for attempt: Int) -> TimeInterval {
        switch self {
        case .constant(let time):
            return time

        case .progressive(let initial, let multiplier, let maxDelay):
            let delay = attempt == 1 ? initial : (initial * pow(multiplier, Double(attempt - 1)))
            return min(maxDelay, delay)
        }
    }

    static let maxAttemptsCount: Int = 10
}

extension RetryDelay {
    /// HTTP date formats as defined by RFC 9110, section 5.6.7. Recipients must accept all of them.
    private static let httpDateFormatters: [DateFormatter] = [
        "EEE, dd MMM yyyy HH:mm:ss zzz",    // IMF-fixdate: Sun, 06 Nov 1994 08:49:37 GMT
        "EEEE, dd-MMM-yy HH:mm:ss zzz",     // Obsolete RFC 850: Sunday, 06-Nov-94 08:49:37 GMT
        "EEE MMM d HH:mm:ss yyyy"           // Obsolete asctime: Sun Nov  6 08:49:37 1994
    ].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = format
        return formatter
    }

    /// Parses `Retry-After` header value, which is either a number of seconds or an HTTP date (RFC 9110, section 10.2.3).
    /// - parameter value: Header value.
    /// - parameter now: Date to which an HTTP date value is compared.
    /// - returns: Number of seconds to wait, `nil` if value is missing or invalid. Dates in the past return 0.
    static func retryAfterInterval(from value: String?, now: Date = Date()) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if let seconds = TimeInterval(value) {
            return seconds.isFinite && seconds >= 0 ? seconds : nil
        }
        // asctime pads single digit days with an extra space, normalize whitespace before parsing.
        let normalized = value.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        for formatter in httpDateFormatters {
            if let date = formatter.date(from: normalized) {
                return max(0, date.timeIntervalSince(now))
            }
        }
        return nil
    }

    /// Finds `Retry-After` header in response headers (case-insensitively) and parses its value.
    static func retryAfterInterval(fromHeaders headers: [AnyHashable: Any]?, now: Date = Date()) -> TimeInterval? {
        guard let header = headers?.first(where: { ($0.key as? String)?.caseInsensitiveCompare("Retry-After") == .orderedSame })?.value else { return nil }
        if let number = header as? NSNumber {
            return retryAfterInterval(from: number.stringValue, now: now)
        }
        return retryAfterInterval(from: header as? String, now: now)
    }
}
