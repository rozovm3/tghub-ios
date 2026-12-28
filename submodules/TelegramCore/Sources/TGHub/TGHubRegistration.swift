import Foundation
import Postbox
import SwiftSignalKit
import TGHubInterface

// TGHub: the month in which a person's account was created and the country of their phone number. Telegram sends both of
// strangers and later stops, so what has come once is kept, in the account's own encrypted database, on this device only.
// Nothing is asked for. Behaviour and texts: docs/spec/interface.md in the TGHub repository, "Дата создания аккаунта и
// город DC".

/// What Telegram has said of one person, each with the time it said so last; nil and 0: it never did.
public struct TGHubRegistration: Equatable {
    private static let day: Int32 = 24 * 60 * 60

    /// 202202 for February 2022.
    public private(set) var month: Int32?
    public private(set) var monthDate: Int32 = 0
    /// Two capital letters, "FT" for the anonymous numbers of Fragment.
    public private(set) var country: String?
    public private(set) var countryDate: Int32 = 0

    init() {
    }

    init(month: Int32?, monthDate: Int32, country: String?, countryDate: Int32) {
        self.month = month
        self.monthDate = month == nil ? 0 : monthDate
        self.country = country
        self.countryDate = country == nil ? 0 : countryDate
    }

    /// With what has come now. Nothing does not erase what was known, and the same again is noted once a day.
    func with(month: Int32?, country: String?, now: Int32) -> TGHubRegistration {
        var result = self
        if let month, month != self.month || now - self.monthDate >= TGHubRegistration.day {
            result.month = month
            result.monthDate = now
        }
        if let country, country != self.country || now - self.countryDate >= TGHubRegistration.day {
            result.country = country
            result.countryDate = now
        }
        return result
    }

    /// "02.2022" as Telegram sends it; anything else is nothing.
    static func month(_ text: String?) -> Int32? {
        guard let parts = text?.split(separator: ".", omittingEmptySubsequences: false), parts.count == 2, (1 ... 2).contains(parts[0].utf8.count), parts[1].utf8.count == 4, parts.allSatisfy({ $0.utf8.allSatisfy { (0x30 ... 0x39).contains($0) } }), let month = Int32(parts[0]), let year = Int32(parts[1]) else {
            return nil
        }
        return (1 ... 12).contains(month) ? year * 100 + month : nil
    }

    static func country(_ text: String?) -> String? {
        guard let text, text.utf8.count == 2, text.utf8.allSatisfy({ (0x41 ... 0x5a).contains($0 & 0xdf) }) else {
            return nil
        }
        return text.uppercased()
    }

    // MARK: - The row

    var row: Data {
        let letters = self.country.map { $0.utf8.reduce(Int32(0)) { $0 * 256 + Int32($1) } } ?? 0
        return tghubEncodeTimes([self.month ?? 0, self.monthDate, letters, self.countryDate])
    }

    /// What does not look right is not taken; nil: nothing is left.
    init?(row: Data) {
        guard let values = tghubDecodeTimes(row, count: 4) else {
            return nil
        }
        let month = (1 ... 999912).contains(values[0]) && (1 ... 12).contains(values[0] % 100) ? values[0] : nil
        let country = (1 ... 0xffff).contains(values[2]) ? TGHubRegistration.country(String(decoding: [UInt8(truncatingIfNeeded: values[2] >> 8), UInt8(truncatingIfNeeded: values[2])], as: UTF8.self)) : nil
        if month == nil && country == nil {
            return nil
        }
        self.init(month: month, monthDate: max(0, values[1]), country: country, countryDate: max(0, values[3]))
    }
}

/// What the stored settings of a person tell when others take their place: what is new in them, and of what was there
/// before what has never been noted. It may be just what goes.
func tghubRegistrationNews(from previous: PeerStatusSettings?, to updated: PeerStatusSettings?, known: TGHubRegistration) -> (month: Int32?, country: String?) {
    func news<T: Equatable>(_ previous: T?, _ updated: T?, _ known: T?) -> T? {
        if let updated, updated != previous || known == nil {
            return updated
        }
        return known == nil ? previous : nil
    }
    return (
        month: news(TGHubRegistration.month(previous?.registrationDate), TGHubRegistration.month(updated?.registrationDate), known.month),
        country: news(TGHubRegistration.country(previous?.phoneCountry), TGHubRegistration.country(updated?.phoneCountry), known.country)
    )
}

/// What the calendar in the profile says.
public struct TGHubRegistrationHint: Equatable {
    public let created: String
    public let country: String?
}

/// The registrations of one account. `known` may be read at any time.
public final class TGHubRegistrationContext: TGHubCachedDataObserver {
    private let postbox: Postbox
    private let network: Network
    private let accountPeerId: PeerId
    private let records = Atomic<[PeerId: TGHubRegistration]>(value: [:])

    init(postbox: Postbox, network: Network, accountPeerId: PeerId) {
        self.postbox = postbox
        self.network = network
        self.accountPeerId = accountPeerId
    }

    func start() {
        let records = self.records
        let _ = self.postbox.transaction({ transaction -> Void in
            guard let rows = transaction.tghubSyncRows else {
                return
            }
            var loaded: [PeerId: TGHubRegistration] = [:]
            for row in rows.rows(prefix: TGHubSyncRow.registration) {
                if let id = TGHubSyncRow.number(row.key), let record = TGHubRegistration(row: row.value) {
                    loaded[PeerId(id)] = record
                }
            }
            let found = loaded
            // What has been noted meanwhile is newer.
            let _ = records.modify { $0.merging(found, uniquingKeysWith: { current, _ in current }) }
        }).start()
        self.postbox.tghubSetCachedDataObserver(self)
    }

    // MARK: - Showing

    /// What the profile of this person has to tell; nil if Telegram has never told the month. `settings`: what it says now.
    public func hint(peer: EnginePeer, settings: PeerStatusSettings?, strings: TGHubStrings, countries: [Country]) -> TGHubRegistrationHint? {
        guard case let .user(user) = peer, tghubIsPersonWithTimes(user, accountPeerId: self.accountPeerId) else {
            return nil
        }
        let known = self.records.with { $0[user.id] } ?? TGHubRegistration()
        guard let month = TGHubRegistration.month(settings?.registrationDate) ?? known.month else {
            return nil
        }
        let name = [user.firstName, user.lastName].compactMap({ $0 }).first(where: { !$0.isEmpty }) ?? ""
        var country: String?
        let current = TGHubRegistration.country(settings?.phoneCountry)
        if let code = current ?? known.country {
            let entry = countries.first(where: { $0.id == code })
            country = strings.phoneCountry(code == "FT" ? nil : entry?.localizedName ?? entry?.name ?? code, date: current != nil ? 0 : known.countryDate)
        }
        return TGHubRegistrationHint(created: strings.accountCreated(name: tghubWithoutZalgo(name), month: month), country: country)
    }

    // MARK: - Keeping, on the Postbox's queue

    public func tghubCachedDataUpdated(_ transaction: Transaction, peerId: PeerId, from previous: CachedPeerData?, to updated: CachedPeerData) {
        guard peerId.namespace == Namespaces.Peer.CloudUser else {
            return
        }
        let before = (previous as? CachedUserData)?.peerStatusSettings
        let after = (updated as? CachedUserData)?.peerStatusSettings
        if before?.registrationDate == nil && before?.phoneCountry == nil && after?.registrationDate == nil && after?.phoneCountry == nil {
            return
        }
        let news = tghubRegistrationNews(from: before, to: after, known: self.records.with { $0[peerId] } ?? TGHubRegistration())
        self.note(transaction, peerId: peerId, month: news.month, country: news.country)
    }

    fileprivate func note(_ transaction: Transaction, peerId: PeerId, month: Int32?, country: String?) {
        if month == nil && country == nil {
            return
        }
        let known = self.records.with { $0[peerId] } ?? TGHubRegistration()
        let updated = known.with(month: month, country: country, now: self.network.getApproximateRemoteTimestamp())
        guard updated != known, let rows = transaction.tghubSyncRows, let user = transaction.getPeer(peerId) as? TelegramUser, tghubIsPersonWithTimes(user, accountPeerId: self.accountPeerId) else {
            return
        }
        if tghubChatExceptions(transaction.getPreferencesEntry(key: TGHubChatExceptionsKeys.account)).exception(peerId).save == .never {
            return
        }
        rows.set(TGHubSyncRow.key(TGHubSyncRow.registration, number: peerId.toInt64()), updated.row)
        let _ = self.records.modify { records in
            var records = records
            records[peerId] = updated
            return records
        }
    }

    /// Of these people, or of all. Also what Telegram's own settings of them still hold: they would bring it back though
    /// Telegram has not said it again.
    func clear(transaction: Transaction, peerIds: [PeerId]?) {
        guard let rows = transaction.tghubSyncRows else {
            return
        }
        let people = (peerIds ?? rows.rows(prefix: TGHubSyncRow.registration).compactMap({ TGHubSyncRow.number($0.key).map({ PeerId($0) }) })).filter({ $0.namespace == Namespaces.Peer.CloudUser })
        for peerId in people {
            guard let cachedData = transaction.getPeerCachedData(peerId: peerId) as? CachedUserData, var settings = cachedData.peerStatusSettings, settings.registrationDate != nil || settings.phoneCountry != nil else {
                continue
            }
            settings.registrationDate = nil
            settings.phoneCountry = nil
            transaction.updatePeerCachedData(peerIds: [peerId], update: { _, _ in
                return cachedData.withUpdatedPeerStatusSettings(settings)
            })
        }
        // After that: what goes there is noted once more.
        if let peerIds {
            for peerId in peerIds {
                rows.remove(TGHubSyncRow.key(TGHubSyncRow.registration, number: peerId.toInt64()))
            }
        } else {
            rows.removeAll(prefix: TGHubSyncRow.registration)
        }
        let _ = self.records.modify { records in
            guard let peerIds else {
                return [:]
            }
            return records.filter { !peerIds.contains($0.key) }
        }
    }
}

/// The settings of a person have come from Telegram, whether or not they say anything new.
func tghubNoteRegistration(transaction: Transaction, peerId: PeerId, settings: PeerStatusSettings) {
    guard peerId.namespace == Namespaces.Peer.CloudUser else {
        return
    }
    (transaction.tghubCachedDataObserver as? TGHubRegistrationContext)?.note(transaction, peerId: peerId, month: TGHubRegistration.month(settings.registrationDate), country: TGHubRegistration.country(settings.phoneCountry))
}

// MARK: - Texts

public extension TGHubStrings {
    /// Where a data center is. It is that of the photo, not of the person.
    func datacenterCity(_ id: Int) -> String? {
        switch id {
        case 1, 3:
            return self.pick("Майами", "Miami")
        case 2, 4:
            return self.pick("Амстердам", "Amsterdam")
        case 5:
            return self.pick("Сингапур", "Singapore")
        default:
            return nil
        }
    }

    var accountCreatedTitle: String { return self.pick("Когда создан аккаунт", "When the account was created") }

    /// `month`: 202202 for February 2022.
    func accountCreated(name: String, month: Int32) -> String {
        let index = max(0, min(11, Int(month % 100) - 1))
        let year = month / 100
        if self.isRussian {
            let months = ["январе", "феврале", "марте", "апреле", "мае", "июне", "июле", "августе", "сентябре", "октябре", "ноябре", "декабре"]
            return (name.isEmpty ? "Аккаунт создан в " : "\(name) создал(а) аккаунт в ") + "\(months[index]) \(year)"
        }
        let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        return "Account created \(months[index]) \(year)"
    }

    /// `name` nil: an anonymous number. `date` 0: Telegram says it now, otherwise when it said so last.
    func phoneCountry(_ name: String?, date: Int32, timeZone: TimeZone = .current) -> String {
        let text = name.map { self.pick("Страна номера: \($0)", "Phone number country: \($0)") } ?? self.pick("Анонимный номер", "Anonymous number")
        if date == 0 {
            return text
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: self.pick("ru_RU", "en_US_POSIX"))
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = self.pick("d MMM yyyy", "MMM d, yyyy")
        let day = formatter.string(from: Date(timeIntervalSince1970: Double(date)))
        return text + self.pick(" (по данным от \(day))", " (as of \(day))")
    }
}
