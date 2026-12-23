import Foundation
import SwiftSignalKit

// TGHub: the parts of "Time with seconds" and "Exact numbers" that need no strings.

/// The seconds to show with a time, or nil. Only what has happened has seconds: a time to come (scheduled messages,
/// "until" dates) stays as official. A minute is allowed for a clock that runs behind the server's.
public func tghubSeconds(_ seconds: Int32, ofEventAt timestamp: Int32) -> Int32? {
    return tghubShowsSeconds(ofEventAt: timestamp) ? seconds : nil
}

/// Whether the time of an event is shown with seconds.
public func tghubShowsSeconds(ofEventAt timestamp: Int32) -> Bool {
    guard TGHubInterface.current.timeWithSeconds else {
        return false
    }
    return Int64(timestamp) <= Int64(Date().timeIntervalSince1970) + 60
}

private let numberLanguage = Atomic<(code: String, separator: String)>(value: ("en", ","))

/// The app's language, for the separator between groups of digits. Set when the app's strings are made.
public func tghubSetNumberLanguage(_ languageCode: String) {
    if numberLanguage.with({ $0.code == languageCode }) {
        return
    }
    let separator = Locale(identifier: languageCode).groupingSeparator ?? ""
    let _ = numberLanguage.swap((languageCode, separator))
}

/// The separator between groups of digits in the app's language.
public func tghubGroupingSeparator() -> String {
    return numberLanguage.with { $0.separator }
}

/// The whole number, its digits in groups: "1 234 567".
public func tghubExactNumber(_ count: Int64) -> String {
    let digits = String(count.magnitude)
    let separator = tghubGroupingSeparator()
    var result = ""
    for (index, digit) in digits.enumerated() {
        if index != 0 && (digits.count - index) % 3 == 0 {
            result.append(separator)
        }
        result.append(digit)
    }
    return count < 0 ? "-\(result)" : result
}
