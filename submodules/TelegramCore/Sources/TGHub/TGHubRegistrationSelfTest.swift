#if DEBUG

import Foundation
import Postbox

// TGHub: the check of the month of registration and the country of the number in a debug build (TGHubRegistration.swift).

/// What does not agree, by name. Empty: all is well.
func tghubRegistrationSelfTest() -> [String] {
    var test = TGHubRegistrationSelfTest()
    test.checkParsed()
    test.checkKept()
    test.checkRow()
    test.checkNews()
    test.checkTexts()
    return test.failures
}

private struct TGHubRegistrationSelfTest {
    private(set) var failures: [String] = []

    /// December 27, 2026.
    private let now: Int32 = 1_798_329_600
    private let day: Int32 = 24 * 60 * 60

    private mutating func check(_ name: String, _ value: Bool) {
        if !value {
            self.failures.append("registration: \(name)")
        }
    }

    mutating func checkParsed() {
        self.check("months", TGHubRegistration.month("02.2022") == 202202 && TGHubRegistration.month("2.2022") == 202202 && TGHubRegistration.month("12.2013") == 201312)
        for wrong in ["", ".", "00.2022", "13.2022", "02.22", "02.20222", "002.2022", "+2.2022", "02.-022", "02 2022", "2022.02", "02.2022."] {
            self.check("no month: \(wrong)", TGHubRegistration.month(wrong) == nil)
        }
        self.check("countries", TGHubRegistration.country("sg") == "SG" && TGHubRegistration.country("FT") == "FT")
        for wrong in ["", "S", "SGP", "S1", "<b", "Рф", "Я", "ß"] {
            self.check("no country: \(wrong)", TGHubRegistration.country(wrong) == nil)
        }
    }

    mutating func checkKept() {
        var record = TGHubRegistration()
        self.check("nothing", record.with(month: nil, country: nil, now: self.now) == record)
        record = record.with(month: 202202, country: nil, now: self.now).with(month: nil, country: "SG", now: self.now + 5)
        let known = TGHubRegistration(month: 202202, monthDate: self.now, country: "SG", countryDate: self.now + 5)
        self.check("each with its own time", record == known)
        self.check("nothing erases nothing", record.with(month: nil, country: nil, now: self.now + 9 * self.day) == known)
        self.check("the same again", record.with(month: 202202, country: "SG", now: self.now + self.day - 1) == known)
        self.check("once a day", record.with(month: 202202, country: "SG", now: self.now + self.day) == TGHubRegistration(month: 202202, monthDate: self.now + self.day, country: "SG", countryDate: self.now + 5))
        self.check("another at once", record.with(month: 202203, country: "FT", now: self.now + 6) == TGHubRegistration(month: 202203, monthDate: self.now + 6, country: "FT", countryDate: self.now + 6))
    }

    mutating func checkRow() {
        let both = TGHubRegistration(month: 202202, monthDate: self.now, country: "SG", countryDate: self.now + 5)
        let country = TGHubRegistration(month: nil, monthDate: 0, country: "FT", countryDate: self.now)
        self.check("read again", TGHubRegistration(row: both.row) == both && TGHubRegistration(row: country.row) == country)
        self.check("too short", TGHubRegistration(row: both.row.prefix(15)) == nil && TGHubRegistration(row: Data()) == nil)
        self.check("a month that is none", TGHubRegistration(row: TGHubRegistration(month: 202213, monthDate: self.now, country: "SG", countryDate: self.now).row) == TGHubRegistration(month: nil, monthDate: 0, country: "SG", countryDate: self.now))
        self.check("times that are none", TGHubRegistration(row: tghubEncodeTimes([202202, Int32.min, 0x5347, -1])) == TGHubRegistration(month: 202202, monthDate: 0, country: "SG", countryDate: 0))
        self.check("nothing right", TGHubRegistration(row: tghubEncodeTimes([202200, 1, 0x3131, 1])) == nil && TGHubRegistration(row: tghubEncodeTimes([1_000_001, 1, 0, 0])) == nil)
    }

    mutating func checkNews() {
        func settings(_ month: String?, _ country: String?) -> PeerStatusSettings {
            var result = PeerStatusSettings()
            result.registrationDate = month
            result.phoneCountry = country
            return result
        }
        func news(_ previous: PeerStatusSettings?, _ updated: PeerStatusSettings?, _ known: TGHubRegistration) -> [String?] {
            let result = tghubRegistrationNews(from: previous, to: updated, known: known)
            return [result.month.map { "\($0)" }, result.country]
        }
        let none = TGHubRegistration()
        let known = TGHubRegistration(month: 202202, monthDate: self.now, country: "SG", countryDate: self.now)
        let full = settings("02.2022", "SG")
        self.check("comes", news(nil, full, none) == ["202202", "SG"])
        self.check("was there before TGHub noted it", news(full, full, none) == ["202202", "SG"] && news(full, settings(nil, nil), none) == ["202202", "SG"] && news(full, nil, none) == ["202202", "SG"])
        self.check("is only carried along", news(full, full, known) == [nil, nil])
        self.check("goes", news(full, settings(nil, nil), known) == [nil, nil])
        self.check("another", news(full, settings("02.2022", "FT"), known) == [nil, "FT"])
    }

    mutating func checkTexts() {
        let ru = TGHubStrings(isRussian: true)
        let en = TGHubStrings(isRussian: false)
        self.check("cities", ru.datacenterCity(1) == "Майами" && en.datacenterCity(3) == "Miami" && ru.datacenterCity(2) == "Амстердам" && en.datacenterCity(4) == "Amsterdam" && ru.datacenterCity(5) == "Сингапур" && ru.datacenterCity(0) == nil && ru.datacenterCity(6) == nil)
        self.check("created", ru.accountCreated(name: "Имя", month: 202202) == "Имя создал(а) аккаунт в феврале 2022" && ru.accountCreated(name: "", month: 202212) == "Аккаунт создан в декабре 2022" && en.accountCreated(name: "Name", month: 202201) == "Account created January 2022")
        let utc = TimeZone(secondsFromGMT: 0) ?? .current
        self.check("country", ru.phoneCountry("Франция", date: 0) == "Страна номера: Франция" && en.phoneCountry(nil, date: 0) == "Anonymous number")
        self.check("country, as of", ru.phoneCountry("Франция", date: self.now, timeZone: utc) == "Страна номера: Франция (по данным от 27 дек. 2026)" && en.phoneCountry("France", date: self.now, timeZone: utc) == "Phone number country: France (as of Dec 27, 2026)")
    }
}

#endif
