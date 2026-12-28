import Foundation
import TelegramCore
import TelegramPresentationData
import TextFormat
import TGHubInterface

// TGHub: how the saved read and last seen times are written (docs/spec/read-date-last-seen.md in the TGHub repository).
// "≈" and "no earlier than" say that the time is not exact; intervals never have seconds.

public struct TGHubTimesFormat {
    private enum Day: Equatable {
        case today
        case yesterday
        case date(String)
    }

    private let strings: PresentationStrings
    private let dateTimeFormat: PresentationDateTimeFormat
    private let texts: TGHubStrings
    private let calendar = Calendar.current
    private let now = Date()

    public init(strings: PresentationStrings, dateTimeFormat: PresentationDateTimeFormat) {
        self.strings = strings
        self.dateTimeFormat = dateTimeFormat
        self.texts = TGHubStrings(languageCode: strings.baseLanguageCode)
    }

    /// For a chat's title, the longest first; the caller takes the first that fits.
    public func shortLastSeen(_ date: Int32) -> [String] {
        switch self.day(date) {
        case .today:
            return self.about([self.time(date)])
        case .yesterday:
            return self.about([self.texts.dayAt(self.texts.yesterday, time: self.time(date)), self.texts.yesterday])
        case let .date(day):
            return self.about([day])
        }
    }

    private func about(_ moments: [String]) -> [String] {
        return moments.flatMap { [self.texts.seenAbout($0), "≈ \($0)"] }
    }

    /// For the profile, the longest first, and the first of them is what VoiceOver says of the short one.
    public func fullLastSeen(_ date: Int32) -> [String] {
        let time = self.time(date)
        let moment: String
        var day: String?
        switch self.day(date) {
        case .today:
            moment = time
        case .yesterday:
            moment = self.texts.dayAt(self.texts.yesterday, time: time)
        case let .date(value):
            moment = self.texts.dayAt(value, time: time)
            day = value
        }
        var result = [self.texts.seenNotBefore(moment), self.texts.notBefore(moment)]
        if let day {
            result.append(self.texts.notBefore(day))
        }
        return result
    }

    /// When something of TGHub Sync was: "today at 14:05", "Dec 26, 23:18".
    public func syncMoment(_ date: Int32) -> String {
        if self.day(date) == .today {
            return self.texts.syncToday(self.time(date))
        }
        return "\(self.dateText(date)), \(self.time(date))"
    }

    /// When a message sent at `timestamp` was read.
    public func read(_ record: TGHubReadTime, sentAt timestamp: Int32) -> String {
        switch record.moment(sentAt: timestamp) {
        case let .exact(date):
            return self.read(date, withSeconds: tghubShowsSeconds(ofEventAt: date))
        case let .minute(date):
            return self.read(date, withSeconds: false)
        case let .between(from, to):
            let fromTime = self.time(from)
            let toTime = self.time(to)
            guard self.calendar.isDate(self.date(from), inSameDayAs: self.date(to)) else {
                let toDay = self.day(to) == .today ? "" : "\(self.dateText(to)), "
                return self.texts.readBetween("\(self.dateText(from)), \(fromTime)", "\(toDay)\(toTime)")
            }
            switch self.day(to) {
            case .today:
                return self.texts.readBetween(fromTime, toTime)
            case .yesterday:
                return self.texts.readYesterdayBetween(fromTime, toTime)
            case let .date(day):
                return self.texts.readOn(day, between: fromTime, toTime)
            }
        }
    }

    private func read(_ date: Int32, withSeconds: Bool) -> String {
        let time = self.time(date, withSeconds: withSeconds)
        switch self.day(date) {
        case .today:
            return self.texts.readAt(time)
        case .yesterday:
            return self.texts.readYesterdayAt(time)
        case let .date(day):
            return self.texts.readOn(day, at: time)
        }
    }

    // MARK: - Parts

    private func date(_ timestamp: Int32) -> Date {
        return Date(timeIntervalSince1970: Double(timestamp))
    }

    private func day(_ timestamp: Int32) -> Day {
        let date = self.date(timestamp)
        // A clock behind the server's, near midnight.
        if date >= self.now || self.calendar.isDate(date, inSameDayAs: self.now) {
            return .today
        }
        if let yesterday = self.calendar.date(byAdding: .day, value: -1, to: self.now), self.calendar.isDate(date, inSameDayAs: yesterday) {
            return .yesterday
        }
        return .date(self.dateText(timestamp))
    }

    /// "Dec 5", with the year if it is another one.
    private func dateText(_ timestamp: Int32) -> String {
        let date = self.date(timestamp)
        let formatter = DateFormatter()
        // In the language of the texts around it.
        formatter.locale = self.texts.isRussian || self.strings.baseLanguageCode.lowercased().hasPrefix("en") ? localeWithStrings(self.strings) : usEnglishLocale
        formatter.setLocalizedDateFormatFromTemplate(self.calendar.isDate(date, equalTo: self.now, toGranularity: .year) ? "dMMM" : "dMMMy")
        return formatter.string(from: date)
    }

    private func time(_ timestamp: Int32, withSeconds: Bool = false) -> String {
        return stringForMessageTimestamp(timestamp: timestamp, dateTimeFormat: self.dateTimeFormat, withSeconds: withSeconds)
    }
}
