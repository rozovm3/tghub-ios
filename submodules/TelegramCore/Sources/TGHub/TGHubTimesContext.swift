import Foundation
import Postbox
import SwiftSignalKit
import TGHubInterface

// TGHub: how "Save Read Time" and "Save Last Seen" collect and keep the times (docs/spec/read-date-last-seen.md in the
// TGHub repository; the rules are in TGHubTimes.swift). Only from what Telegram sends to this device anyway: nothing is
// asked for. One last record of each kind per person, in the account's own encrypted database, not in TGHub Sync. The
// switches are common for all accounts; while both are off, nothing is looked at.

/// What was collected in one transaction.
private struct TGHubTimesBatch {
    struct Read {
        let before: Int32?
        var maxId: Int32
    }

    struct Source: Hashable {
        let peerId: PeerId
        let chatId: PeerId?
    }

    var reads: [PeerId: Read] = [:]
    /// When the client itself takes a person for active: the date of a live packet or of a message.
    var activities: [PeerId: Int32] = [:]
    /// The newest message of each author.
    var received: [PeerId: Int32] = [:]
    /// The newest message that came in order, and with it everything before it.
    var newestInOrder: Int32 = 0
    var signs: [Source: TGHubSeenSign] = [:]
    /// People whose time Telegram shows.
    var shown = Set<PeerId>()
    var isEmpty = true
}

public final class TGHubTimesContext: TGHubTimesObserver {
    /// An update this many seconds old at most came when it happened, as Telegram itself judges it.
    private static let fresh: Int32 = 30
    /// "Online" names a time ahead, up to five minutes after the client last said so.
    private static let onlineAhead: Int32 = 5 * 60
    /// "Typing" is told up to a minute late.
    private static let typingLate: Int32 = 60

    private struct Records {
        var reads: [PeerId: TGHubReadTime] = [:]
        var seen: [PeerId: TGHubSeenTime] = [:]
    }

    private let postbox: Postbox
    private let network: Network
    private let accountPeerId: PeerId
    private let chatExceptions: TGHubChatExceptionsContext

    private let records = Atomic<Records>(value: Records())
    private let revisionPromise = ValuePromise<Int32>(0, ignoreRepeated: true)

    // On the Postbox's queue only.
    private var revision: Int32 = 0
    private var batch = TGHubTimesBatch()
    /// The last moment up to which everything had come; 0: not known. On the disk to the minute: after a restart an
    /// interval may be a little wider, never too narrow.
    private var contact: Int32 = 0
    private var storedContact: Int32 = 0

    private let isUpdating = Atomic<Bool>(value: true)
    private let typingMinutes = Atomic<[PeerId: Int32]>(value: [:])
    private let settingsDisposable = MetaDisposable()
    private let updatingDisposable = MetaDisposable()
    private let contactDisposable = MetaDisposable()
    private let activitiesDisposable = MetaDisposable()

    private var serverTime: Int32 {
        return self.network.getApproximateRemoteTimestamp()
    }

    init(postbox: Postbox, network: Network, accountPeerId: PeerId, chatExceptions: TGHubChatExceptionsContext) {
        self.postbox = postbox
        self.network = network
        self.accountPeerId = accountPeerId
        self.chatExceptions = chatExceptions
        let _ = postbox.transaction({ [weak self] transaction -> Void in
            self?.load(transaction)
        }).start()
    }

    deinit {
        self.settingsDisposable.dispose()
        self.updatingDisposable.dispose()
        self.contactDisposable.dispose()
        self.activitiesDisposable.dispose()
    }

    /// `isUpdating`: whether what was missed is being fetched.
    func start(isUpdating: Signal<Bool, NoError>, activities: Signal<[PeerActivitySpace: [(PeerId, PeerInputActivity)]], NoError>) {
        self.settingsDisposable.set((TGHubTimesContext.switches()
        |> distinctUntilChanged).start(next: { [weak self] switches in
            guard let self else {
                return
            }
            self.postbox.tghubSetTimesObserver(switches != 0 ? self : nil)
            if switches != 0 && !self.isUpdating.with({ $0 }) {
                self.confirmContact()
            }
        }))
        self.updatingDisposable.set(isUpdating.start(next: { [weak self] value in
            guard let self else {
                return
            }
            let _ = self.isUpdating.swap(value)
            if value {
                self.contactDisposable.set(nil)
            } else {
                self.confirmContact()
            }
        }))
        self.activitiesDisposable.set(activities.start(next: { [weak self] activities in
            self?.noteTyping(activities)
        }))
    }

    /// 1: read times, 2: last seen.
    private static func switches() -> Signal<Int32, NoError> {
        return TGHubInterface.settings()
        |> map { settings -> Int32 in
            return (settings.saveReadDates ? 1 : 0) | (settings.saveLastSeen ? 2 : 0)
        }
    }

    // MARK: - Showing

    /// When this message of mine was read, as far as it is known here.
    public func readTime(messageId: MessageId) -> TGHubReadTime? {
        guard TGHubInterface.current.saveReadDates, messageId.namespace == Namespaces.Message.Cloud, let record = self.records.with({ $0.reads[messageId.peerId] }), record.contains(messageId.id) else {
            return nil
        }
        return record
    }

    /// The last moment the person was certainly there, if it is to be shown in place of Telegram's own status.
    public func lastSeen(peer: TelegramUser, presence: TelegramUserPresence?) -> TGHubSeenTime? {
        guard TGHubInterface.current.saveLastSeen, let record = self.records.with({ $0.seen[peer.id] }), tghubIsPersonWithTimes(peer, accountPeerId: self.accountPeerId), tghubShowsSeen(date: record.date, presence: presence, now: self.serverTime) else {
            return nil
        }
        return record
    }

    /// Whether Telegram gives no time only because the user hides their own.
    public func isHiddenByMe(_ presence: TelegramUserPresence?) -> Bool {
        guard TGHubInterface.current.saveLastSeen else {
            return false
        }
        switch presence?.status {
        case let .recently(isHidden), let .lastWeek(isHidden), let .lastMonth(isHidden):
            return isHidden
        default:
            return false
        }
    }

    /// A new value with every change of what is shown.
    public func changes() -> Signal<Int64, NoError> {
        return combineLatest(self.revisionPromise.get(), TGHubTimesContext.switches())
        |> map { revision, switches -> Int64 in
            return Int64(revision) * 4 + Int64(switches)
        }
        |> distinctUntilChanged
    }

    /// Whether there is anything to clear, also while the switches are off.
    public func hasRecords() -> Signal<Bool, NoError> {
        let records = self.records
        return self.revisionPromise.get()
        |> map { _ -> Bool in
            return records.with { !$0.reads.isEmpty || !$0.seen.isEmpty }
        }
        |> distinctUntilChanged
    }

    // MARK: - Clearing

    public func clear() -> Signal<Never, NoError> {
        return self.postbox.transaction { transaction -> Void in
            self.remove(transaction, where: { _, _ in true })
        }
        |> ignoreValues
    }

    /// The records of these people, or of all.
    func clear(transaction: Transaction, peerIds: [PeerId]?) {
        let peerIds = peerIds.map { Set($0) }
        self.remove(transaction, where: { peerId, _ in peerIds?.contains(peerId) ?? true })
    }

    /// What is older goes, as the saved messages of private chats do.
    func applyRetention(transaction: Transaction, limit: Int32) {
        self.remove(transaction, where: { _, date in date < limit })
    }

    private func remove(_ transaction: Transaction, where f: (PeerId, Int32) -> Bool) {
        guard let rows = transaction.tghubSyncRows else {
            return
        }
        let records = self.records.with { $0 }
        var updated = records
        for (peerId, record) in records.reads where f(peerId, record.date) {
            updated.reads.removeValue(forKey: peerId)
            rows.remove(TGHubSyncRow.key(TGHubSyncRow.readTime, number: peerId.toInt64()))
        }
        for (peerId, record) in records.seen where f(peerId, record.date) {
            updated.seen.removeValue(forKey: peerId)
            rows.remove(TGHubSyncRow.key(TGHubSyncRow.seenTime, number: peerId.toInt64()))
        }
        if updated.reads.count != records.reads.count || updated.seen.count != records.seen.count {
            self.changed(updated)
        }
    }

    // MARK: - Collecting, on the Postbox's queue

    public func tghubTimesReceived(_ messages: [StoreMessage], location: AddMessagesLocation) {
        for message in messages {
            guard let authorId = message.authorId, case let .Id(id) = message.id, id.namespace == Namespaces.Message.Cloud else {
                continue
            }
            if authorId.namespace == Namespaces.Peer.CloudUser, message.timestamp > self.batch.received[authorId] ?? 0 {
                self.batch.received[authorId] = message.timestamp
            }
            // Channels and supergroups count their updates apart from the account's.
            if location == .InOrder, id.peerId.namespace == Namespaces.Peer.CloudUser || id.peerId.namespace == Namespaces.Peer.CloudGroup {
                self.batch.newestInOrder = max(self.batch.newestInOrder, message.timestamp)
            }
            self.batch.isEmpty = false
        }
    }

    public func tghubTimesStoring(_ message: TGHubStoredMessage) {
        guard TGHubInterface.current.saveLastSeen else {
            return
        }
        for sign in tghubSeenSigns(message, accountPeerId: self.accountPeerId) {
            self.note(sign)
        }
    }

    public func tghubTimesRead(_ messageId: MessageId, before: MessageId.Id?) {
        guard messageId.peerId.namespace == Namespaces.Peer.CloudUser, messageId.namespace == Namespaces.Message.Cloud else {
            return
        }
        if let read = self.batch.reads[messageId.peerId] {
            self.batch.reads[messageId.peerId]?.maxId = max(read.maxId, messageId.id)
        } else {
            self.batch.reads[messageId.peerId] = TGHubTimesBatch.Read(before: before, maxId: messageId.id)
        }
        self.batch.isEmpty = false
    }

    public func tghubTimesStories(peerId: PeerId, items: [StoryItemsTableEntry]) {
        guard TGHubInterface.current.saveLastSeen, peerId.namespace == Namespaces.Peer.CloudUser, peerId != self.accountPeerId, let last = items.max(by: { $0.id < $1.id }), let story = last.value.get(Stories.StoredItem.self) else {
            return
        }
        self.note(TGHubSeenSign(peerId: peerId, date: story.timestamp, reason: .story, chatId: nil))
    }

    fileprivate func note(_ sign: TGHubSeenSign) {
        if sign.date <= 0 || sign.peerId == self.accountPeerId || sign.peerId.namespace != Namespaces.Peer.CloudUser {
            return
        }
        if let current = self.records.with({ $0.seen[sign.peerId] }), !current.isReplaced(by: sign.date) {
            return
        }
        // By chat: a sign from one that is not saved must not hide an earlier one from another.
        let source = TGHubTimesBatch.Source(peerId: sign.peerId, chatId: sign.chatId)
        if let other = self.batch.signs[source], other.date >= sign.date {
            return
        }
        self.batch.signs[source] = sign
        self.batch.isEmpty = false
    }

    fileprivate func noteActivities(_ activities: [PeerId: Int32]) {
        for (peerId, date) in activities where peerId.namespace == Namespaces.Peer.CloudUser {
            self.batch.activities[peerId] = max(self.batch.activities[peerId] ?? 0, date)
            self.batch.isEmpty = false
        }
    }

    /// Before the statuses are replaced.
    fileprivate func notePresences(_ transaction: Transaction, _ presences: [PeerId: PeerPresence]) {
        guard TGHubInterface.current.saveLastSeen else {
            return
        }
        let seen = self.records.with { $0.seen }
        for (peerId, presence) in presences {
            guard peerId != self.accountPeerId, let presence = presence as? TelegramUserPresence else {
                continue
            }
            if !tghubHidesTime(presence) {
                if seen[peerId] != nil {
                    self.batch.shown.insert(peerId)
                    self.batch.isEmpty = false
                }
            } else if let previous = transaction.getPeerPresence(peerId: peerId) as? TelegramUserPresence, case let .present(until) = previous.status {
                // The last time Telegram named before it was hidden. It may be that of "online".
                let now = self.serverTime
                if until <= now + 2 * TGHubTimesContext.onlineAhead {
                    self.note(TGHubSeenSign(peerId: peerId, date: min(until, now) - TGHubTimesContext.onlineAhead, reason: .online, chatId: nil))
                }
            }
        }
    }

    private func noteTyping(_ activities: [PeerActivitySpace: [(PeerId, PeerInputActivity)]]) {
        guard TGHubInterface.current.saveLastSeen else {
            return
        }
        let date = self.serverTime - TGHubTimesContext.typingLate
        var signs: [TGHubSeenSign] = []
        for (space, list) in activities {
            if case .voiceChat = space.category {
                continue
            }
            for (peerId, activity) in list where peerId.namespace == Namespaces.Peer.CloudUser && peerId != self.accountPeerId {
                let reason: TGHubSeenReason
                switch activity {
                case .typingText:
                    reason = .typing
                case .recordingVoice, .recordingInstantVideo:
                    reason = .recording
                default:
                    // An upload goes on by itself.
                    continue
                }
                var isNew = false
                let _ = self.typingMinutes.modify { minutes in
                    var minutes = minutes
                    if minutes[peerId] != date / 60 {
                        minutes[peerId] = date / 60
                        isNew = true
                    }
                    return minutes
                }
                if isNew {
                    signs.append(TGHubSeenSign(peerId: peerId, date: date, reason: reason, chatId: space.peerId))
                }
            }
        }
        if signs.isEmpty {
            return
        }
        let noted = signs
        let _ = self.postbox.transaction({ [weak self] _ -> Void in
            for sign in noted {
                self?.note(sign)
            }
        }).start()
    }

    /// Once nothing more has to be fetched, everything up to the date of the stored state has come. A gap found right after
    /// that starts the fetching again, and then it does not count.
    private func confirmContact() {
        guard TGHubInterface.current.saveReadDates else {
            return
        }
        let postbox = self.postbox
        self.contactDisposable.set((postbox.transaction { transaction -> Int32 in
            return (transaction.getState() as? AuthorizedAccountState)?.state?.date ?? 0
        }
        |> mapToSignal { date -> Signal<Int32, NoError> in
            return .single(date)
            |> delay(5.0, queue: Queue.concurrentDefaultQueue())
        }
        |> mapToSignal { [weak self] date -> Signal<Void, NoError> in
            return postbox.transaction { transaction -> Void in
                guard let self, let rows = transaction.tghubSyncRows else {
                    return
                }
                self.moveContact(date, rows: rows)
            }
        }).start())
    }

    private func moveContact(_ date: Int32, rows: TGHubSyncRows) {
        if date <= self.contact || date > self.serverTime + TGHubTimesContext.fresh {
            return
        }
        self.contact = date
        if date - self.storedContact >= 60 {
            self.storedContact = date
            rows.set(TGHubSyncRow.timesContact, tghubEncodeTimes([date]))
        }
    }

    // MARK: - Keeping

    private func load(_ transaction: Transaction) {
        guard let rows = transaction.tghubSyncRows else {
            return
        }
        var records = Records()
        for row in rows.rows(prefix: TGHubSyncRow.readTime) {
            if let id = TGHubSyncRow.number(row.key), let values = tghubDecodeTimes(row.value, count: 4) {
                records.reads[PeerId(id)] = TGHubReadTime(minId: values[0], maxId: values[1], after: values[2], date: values[3])
            }
        }
        for row in rows.rows(prefix: TGHubSyncRow.seenTime) {
            if let id = TGHubSyncRow.number(row.key), let values = tghubDecodeTimes(row.value, count: 2) {
                records.seen[PeerId(id)] = TGHubSeenTime(date: values[0], reason: TGHubSeenReason(rawValue: values[1]))
            }
        }
        if let value = rows.get(TGHubSyncRow.timesContact), let values = tghubDecodeTimes(value, count: 1) {
            self.contact = values[0]
            self.storedContact = values[0]
        }
        if !records.reads.isEmpty || !records.seen.isEmpty {
            self.changed(records)
        }
    }

    private func changed(_ records: Records) {
        let _ = self.records.swap(records)
        self.revision += 1
        self.revisionPromise.set(self.revision)
    }

    public func tghubTimesFlush(_ transaction: Transaction) {
        if self.batch.isEmpty {
            return
        }
        let batch = self.batch
        self.batch = TGHubTimesBatch()
        guard let rows = transaction.tghubSyncRows else {
            return
        }
        let settings = TGHubInterface.current
        let now = self.serverTime
        var signs = batch.signs
        var records = self.records.with { $0 }
        var isChanged = false

        if !batch.reads.isEmpty {
            let isUpdating = self.isUpdating.with { $0 }
            var exactContact: Int32 = 0
            for (peerId, read) in batch.reads {
                var packetDate: Int32?
                // The client itself takes the reader for active at the date of the packet, if it came live, and at that of
                // a message. After a reset a chat that is not in the list may have an old mark.
                if !isUpdating, let date = batch.activities[peerId], abs(now - date) < TGHubTimesContext.fresh, (batch.received[peerId] ?? 0) < date {
                    packetDate = date
                    exactContact = max(exactContact, date)
                    if settings.saveLastSeen {
                        let source = TGHubTimesBatch.Source(peerId: peerId, chatId: peerId)
                        if signs[source].map({ $0.date < date }) ?? true {
                            signs[source] = TGHubSeenSign(peerId: peerId, date: date, reason: .read, chatId: peerId)
                        }
                    }
                }
                guard settings.saveReadDates, let record = TGHubReadTime.read(maxId: read.maxId, before: transaction.getPeerChatListIndex(peerId) != nil ? read.before : nil, packetDate: packetDate, contact: self.contact, now: now), records.reads[peerId]?.isReplaced(by: record) ?? true, self.isPerson(peerId, transaction) else {
                    continue
                }
                records.reads[peerId] = record
                rows.set(TGHubSyncRow.key(TGHubSyncRow.readTime, number: peerId.toInt64()), tghubEncodeTimes([record.minId, record.maxId, record.after, record.date]))
                isChanged = true
            }
            if settings.saveReadDates {
                self.moveContact(exactContact, rows: rows)
            }
        }
        if settings.saveReadDates {
            // After the reads: these came with it, and may be older.
            self.moveContact(batch.newestInOrder, rows: rows)
        }

        for peerId in batch.shown {
            if records.seen[peerId] != nil, !tghubHidesTime(transaction.getPeerPresence(peerId: peerId) as? TelegramUserPresence) {
                records.seen.removeValue(forKey: peerId)
                rows.remove(TGHubSyncRow.key(TGHubSyncRow.seenTime, number: peerId.toInt64()))
                isChanged = true
            }
        }
        if settings.saveLastSeen {
            for sign in signs.values.sorted(by: { $0.date > $1.date }) {
                if sign.date > now + TGHubTimesContext.fresh || !(records.seen[sign.peerId]?.isReplaced(by: sign.date) ?? true) {
                    continue
                }
                guard tghubHidesTime(transaction.getPeerPresence(peerId: sign.peerId) as? TelegramUserPresence), self.hasChat(sign, transaction), self.isSaved(sign.chatId, transaction), self.isPerson(sign.peerId, transaction) else {
                    continue
                }
                records.seen[sign.peerId] = TGHubSeenTime(date: sign.date, reason: sign.reason)
                rows.set(TGHubSyncRow.key(TGHubSyncRow.seenTime, number: sign.peerId.toInt64()), tghubEncodeTimes([sign.date, sign.reason.rawValue]))
                isChanged = true
            }
        }
        if isChanged {
            self.changed(records)
        }
    }

    /// Whether something may be kept of them.
    private func isPerson(_ peerId: PeerId, _ transaction: Transaction) -> Bool {
        guard self.chatExceptions.current.exception(peerId).save != .never, let user = transaction.getPeer(peerId) as? TelegramUser else {
            return false
        }
        return tghubIsPersonWithTimes(user, accountPeerId: self.accountPeerId)
    }

    /// Not from a chat with "Don't save", nor from a channel, which others may write in for the person.
    private func isSaved(_ chatId: PeerId?, _ transaction: Transaction) -> Bool {
        guard let chatId else {
            return true
        }
        if self.chatExceptions.current.exception(chatId).save == .never {
            return false
        }
        if let channel = transaction.getPeer(chatId) as? TelegramChannel, case .broadcast = channel.info {
            return false
        }
        return true
    }

    /// Of the many strangers in groups nothing is kept.
    private func hasChat(_ sign: TGHubSeenSign, _ transaction: Transaction) -> Bool {
        if sign.chatId == sign.peerId || sign.chatId?.namespace == Namespaces.Peer.SecretChat || transaction.getPeerChatListIndex(sign.peerId) != nil {
            return true
        }
        return transaction.getAssociatedPeerIds(sign.peerId).contains(where: { $0.namespace == Namespaces.Peer.SecretChat && transaction.getPeerChatListIndex($0) != nil })
    }
}

// MARK: - Hooks in upstream's code

/// Before the statuses of these people are replaced (`updatePeerPresences`).
func tghubNotePresences(transaction: Transaction, presences: [PeerId: PeerPresence]) {
    (transaction.tghubTimesObserver as? TGHubTimesContext)?.notePresences(transaction, presences)
}

/// The people the client takes for active (`updatePeerPresenceLastActivities`).
func tghubNoteActivities(transaction: Transaction, activities: [PeerId: Int32]) {
    (transaction.tghubTimesObserver as? TGHubTimesContext)?.noteActivities(activities)
}

/// From a list with dates that Telegram has loaded for the screen.
func tghubNoteSeen(transaction: Transaction, peerId: PeerId, date: Int32, reason: TGHubSeenReason, chatId: PeerId? = nil) {
    guard TGHubInterface.current.saveLastSeen else {
        return
    }
    (transaction.tghubTimesObserver as? TGHubTimesContext)?.note(TGHubSeenSign(peerId: peerId, date: date, reason: reason, chatId: chatId))
}

// MARK: - Rows

func tghubEncodeTimes(_ values: [Int32]) -> Data {
    var result = Data()
    for value in values {
        let bits = UInt32(bitPattern: value)
        for shift in stride(from: UInt32(24), through: 0, by: -8) {
            result.append(UInt8(truncatingIfNeeded: bits >> shift))
        }
    }
    return result
}

/// nil unless there are at least `count` values.
func tghubDecodeTimes(_ data: Data, count: Int) -> [Int32]? {
    let bytes = [UInt8](data)
    if bytes.count < count * 4 {
        return nil
    }
    return (0 ..< count).map { index -> Int32 in
        var bits: UInt32 = 0
        for byte in bytes[(index * 4) ..< (index * 4 + 4)] {
            bits = (bits << 8) | UInt32(byte)
        }
        return Int32(bitPattern: bits)
    }
}
