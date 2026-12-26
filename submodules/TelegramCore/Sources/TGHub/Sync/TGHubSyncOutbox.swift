import Foundation
import Postbox
import SwiftSignalKit

// TGHub Sync: what the hooks in saving, deleting, clearing and the settings pass on. Each writes to the outbox in the
// transaction it is called in, and does nothing unless this device is connected.

/// These kept copies were made, or something was learnt of them.
func tghubSyncSavedCopies(transaction: Transaction, ids: [MessageId]) {
    guard !ids.isEmpty, let accountPeerId = tghubSyncActiveAccount(transaction) else {
        return
    }
    var items: [TGHubSyncOutboxItem] = []
    for peerId in Set(ids.map(\.peerId)) where tghubSyncShares(peerId, accountPeerId: accountPeerId) {
        items.append(contentsOf: tghubSyncCopyItems(ids.filter { $0.peerId == peerId }))
    }
    tghubSyncEnqueue(items, transaction: transaction)
}

/// `ids` of kept copies in one chat.
func tghubSyncCopyItems(_ ids: [MessageId]) -> [TGHubSyncOutboxItem] {
    var result: [TGHubSyncOutboxItem] = []
    for start in stride(from: 0, to: ids.count, by: 50) {
        let part = ids[start ..< min(start + 50, ids.count)]
        guard let first = part.first else {
            continue
        }
        var item = TGHubSyncOutboxItem(kind: .copies)
        item.peerId = first.peerId.toInt64()
        item.ids = part.map(\.id)
        result.append(item)
    }
    return result
}

/// A previous version of this message was saved.
func tghubSyncSavedVersions(transaction: Transaction, id: MessageId) {
    guard id.namespace == Namespaces.Message.Cloud, let accountPeerId = tghubSyncActiveAccount(transaction), tghubSyncShares(id.peerId, accountPeerId: accountPeerId) else {
        return
    }
    tghubSyncEnqueue([tghubSyncVersionItem(id)], transaction: transaction)
}

func tghubSyncVersionItem(_ id: MessageId) -> TGHubSyncOutboxItem {
    var item = TGHubSyncOutboxItem(kind: .versions)
    item.peerId = id.peerId.toInt64()
    item.ids = [id.id]
    return item
}

// MARK: - Erasing

/// The commands that erase these messages everywhere. `until` also covers what other devices saved by then.
func tghubSyncEraseItems(peer: TGHubSyncPeer, ids: [TGHubSyncMessageId], until: UInt32?) -> [TGHubSyncOutboxItem] {
    let sorted = Array(Set(ids)).sorted()
    var result: [TGHubSyncOutboxItem] = []
    for start in stride(from: 0, to: sorted.count, by: TGHubSyncEraseMessages.maxCount) {
        let part = Array(sorted[start ..< min(start + TGHubSyncEraseMessages.maxCount, sorted.count)])
        result.append(.command(.record(TGHubSyncMerged(.eraseMessages(TGHubSyncEraseMessages(peer: peer, ids: part, until: nil))))))
    }
    if let until {
        result.append(.command(.record(TGHubSyncMerged(.eraseMessages(TGHubSyncEraseMessages(peer: peer, ids: [], until: until))))))
    }
    return result
}

func tghubSyncEraseVersionItems(peer: TGHubSyncPeer, keys: [TGHubSyncVersionKey], until: UInt32?) -> [TGHubSyncOutboxItem] {
    let sorted = Array(Set(keys)).sorted(by: TGHubSyncVersionKey.precedes)
    var result: [TGHubSyncOutboxItem] = []
    for start in stride(from: 0, to: sorted.count, by: TGHubSyncEraseVersions.maxCount) {
        let part = Array(sorted[start ..< min(start + TGHubSyncEraseVersions.maxCount, sorted.count)])
        result.append(.command(.record(TGHubSyncMerged(.eraseVersions(TGHubSyncEraseVersions(peer: peer, keys: part, until: nil))))))
    }
    if let until {
        result.append(.command(.record(TGHubSyncMerged(.eraseVersions(TGHubSyncEraseVersions(peer: peer, keys: [], until: until))))))
    }
    return result
}

private func tghubSyncEraseDeleted(_ messages: [MessageId: Int32], transaction: Transaction, accountPeerId: PeerId) {
    var items: [TGHubSyncOutboxItem] = []
    for peerId in Set(messages.keys.map(\.peerId)) {
        guard tghubSyncShares(peerId, accountPeerId: accountPeerId), let peer = tghubSyncPeer(peerId) else {
            continue
        }
        var ids: [TGHubSyncMessageId] = []
        for (id, timestamp) in messages where id.peerId == peerId {
            // "Keep for me" made a copy a moment before: other devices keep theirs as well.
            if transaction.getMessage(tghubCopyId(id))?.tghubDeleted?.keptByMe ?? false {
                continue
            }
            if let key = tghubSyncMessageKey(id: id, timestamp: timestamp, accountPeerId: accountPeerId) {
                ids.append(TGHubSyncMessageId(date: key.date, id: key.id))
            }
        }
        items.append(contentsOf: tghubSyncEraseItems(peer: peer, ids: ids, until: nil))
    }
    tghubSyncEnqueue(items, transaction: transaction)
}

/// Before the user's own deletion of these messages: other devices keep no copies of them.
func tghubSyncWillDelete(transaction: Transaction, ids: [MessageId]) {
    guard let accountPeerId = tghubSyncActiveAccount(transaction) else {
        return
    }
    var messages: [MessageId: Int32] = [:]
    for id in ids {
        if id.namespace == Namespaces.Message.Cloud {
            if let message = transaction.getMessage(id) {
                messages[id] = message.timestamp
            }
        } else if id.namespace == Namespaces.Message.TGHubDeleted {
            // A kept copy chosen in the chat goes on this device only, and does not come back from another one.
            if let message = transaction.getMessage(id), let key = tghubSyncMessageKey(id: message.tghubOriginalId, timestamp: message.timestamp, accountPeerId: accountPeerId) {
                transaction.tghubSyncRows?.set(TGHubSyncRow.key(TGHubSyncRow.hidden, TGHubSyncTarget.copy(key)), TGHubSyncHiddenTarget.all)
            }
        }
    }
    tghubSyncEraseDeleted(messages, transaction: transaction, accountPeerId: accountPeerId)
}

/// The same for every message of a chat that fits: a topic, a range of dates, all of one author.
func tghubSyncWillDelete(transaction: Transaction, peerId: PeerId, where fits: (Message) -> Bool) {
    guard let accountPeerId = tghubSyncActiveAccount(transaction), tghubSyncShares(peerId, accountPeerId: accountPeerId) else {
        return
    }
    var messages: [MessageId: Int32] = [:]
    transaction.withAllMessages(peerId: peerId, namespace: Namespaces.Message.Cloud, { message in
        if fits(message) {
            messages[message.id] = message.timestamp
        }
        return true
    })
    tghubSyncEraseDeleted(messages, transaction: transaction, accountPeerId: accountPeerId)
}

/// Before the user clears or leaves a whole chat: other devices do not take the messages that vanish for deleted ones.
/// What was saved before stays.
func tghubSyncWillClear(transaction: Transaction, peerId: PeerId) {
    guard let accountPeerId = tghubSyncActiveAccount(transaction), tghubSyncShares(peerId, accountPeerId: accountPeerId), let peer = tghubSyncPeer(peerId) else {
        return
    }
    let now = tghubSyncNow()
    var last = TGHubSyncMessageId(date: now, id: UInt32(Int32.max))
    if let topId = transaction.getTopPeerMessageId(peerId: peerId, namespace: Namespaces.Message.Cloud), let top = transaction.getMessage(topId), topId.id > 0, top.timestamp > 0 {
        last = TGHubSyncMessageId(date: UInt32(top.timestamp), id: UInt32(topId.id))
    }
    tghubSyncEnqueue([.command(.record(TGHubSyncMerged(.ownClear(TGHubSyncOwnClear(peer: peer, last: last, at: now)))))], transaction: transaction)
}

// MARK: - Settings

private func tghubSyncSetItem(_ key: TGHubSyncSettingKey, _ value: UInt32) -> TGHubSyncOutboxItem {
    return .command(.set(TGHubSyncSetting(key: key, value: .number(value))))
}

/// The user changed what is saved.
func tghubSyncSavingSettingsChanged(transaction: Transaction, from previous: TGHubMessageHistorySettings, to settings: TGHubMessageHistorySettings) {
    if previous == settings || tghubSyncActiveAccount(transaction) == nil {
        return
    }
    var items: [TGHubSyncOutboxItem] = []
    var acceptsMore = false
    let old = previous.tghubSyncValues
    for (item, value) in settings.tghubSyncValues where item.isKnownToCore {
        guard let oldValue = old.first(where: { $0.item == item })?.value, oldValue != value else {
            continue
        }
        items.append(tghubSyncSetItem(.saving(item), value))
        switch item {
        case .keepPrivate, .keepGroups, .keepChannels:
            acceptsMore = acceptsMore || value == 0 || (oldValue != 0 && value > oldValue)
        case .mediaSkipPrivate, .mediaSkipPrivateGroups, .mediaSkipPublicGroups, .mediaSkipPrivateChannels, .mediaSkipPublicChannels:
            acceptsMore = acceptsMore || (oldValue & ~value) != 0
        default:
            acceptsMore = acceptsMore || value > oldValue
        }
    }
    if acceptsMore {
        // Records this device did not take come again.
        items.append(.command(.show(nil)))
    }
    tghubSyncEnqueue(items, transaction: transaction)
}

/// The user changed Ghost Mode (TGHubSyncGhost.swift).
func tghubSyncGhostSettingsChanged(transaction: Transaction, from previous: TGHubGhostModeSettings, to settings: TGHubGhostModeSettings, turnsOff scope: TGHubGhostModeScope, repeatsOn: Bool) {
    guard tghubSyncActiveAccount(transaction) != nil, let rows = transaction.tghubSyncRows else {
        return
    }
    let values = tghubSyncGhostValues(from: previous, to: settings, turnsOff: scope, repeatsOn: repeatsOn)
    for option in TGHubGhostModeOption.allCases {
        // What the user has just decided here counts more than what waited.
        if previous.value(option) != settings.value(option) || values.contains(where: { $0.item == option.tghubSyncItem }) {
            rows.remove(tghubSyncGhostOffRow(option.tghubSyncItem))
        }
    }
    tghubSyncEnqueue(values.map { tghubSyncSetItem(.ghost($0.item), $0.value) }, transaction: transaction)
}

/// The user changed a chat's exception.
func tghubSyncExceptionChanged(transaction: Transaction, peerId: PeerId, from previous: TGHubChatException, to exception: TGHubChatException) {
    guard previous != exception, let accountPeerId = tghubSyncActiveAccount(transaction), tghubSyncShares(peerId, accountPeerId: accountPeerId), let peer = tghubSyncPeer(peerId) else {
        return
    }
    var items: [TGHubSyncOutboxItem] = []
    if previous.save != exception.save {
        items.append(tghubSyncSetItem(.exception(peer, .save), UInt32(exception.save.rawValue)))
        if exception.save != .never {
            items.append(.command(.show(nil)))
        }
    }
    if exception.read.tghubSyncPrivacy > previous.read.tghubSyncPrivacy {
        items.append(tghubSyncSetItem(.exception(peer, .read), UInt32(exception.read.rawValue)))
    }
    if exception.typing.tghubSyncPrivacy > previous.typing.tghubSyncPrivacy {
        items.append(tghubSyncSetItem(.exception(peer, .typing), UInt32(exception.typing.rawValue)))
    }
    tghubSyncEnqueue(items, transaction: transaction)
}

/// Which media are not saved, as chosen here while the core could not be told: once, after what other devices have chosen
/// has been read. That everything is saved is what the others assume anyway.
func tghubSyncSkippedMediaItems(_ settings: TGHubMessageHistorySettings) -> [TGHubSyncOutboxItem] {
    return settings.tghubSyncValues.filter({ $0.item.isSkippedMedia && $0.value != 0 }).map { tghubSyncSetItem(.saving($0.item), $0.value) }
}

/// Everything a new space begins with: once, when it is made.
func tghubSyncInitialSettings(transaction: Transaction, accountPeerId: PeerId) -> [TGHubSyncOutboxItem] {
    var items: [TGHubSyncOutboxItem] = []
    let saving = transaction.getPreferencesEntry(key: TGHubMessageHistoryKeys.account)?.get(TGHubMessageHistorySettings.self) ?? .default
    for (item, value) in saving.tghubSyncValues where item.isKnownToCore {
        items.append(tghubSyncSetItem(.saving(item), value))
    }
    let ghost = transaction.getPreferencesEntry(key: TGHubGhostModeKeys.account)?.get(TGHubGhostModeSettings.self) ?? .default
    for (item, value) in ghost.tghubSyncValues where item.privacy(value) > 0 {
        items.append(tghubSyncSetItem(.ghost(item), value))
    }
    for (peerId, exception) in tghubChatExceptions(transaction.getPreferencesEntry(key: TGHubChatExceptionsKeys.account)).peers {
        guard tghubSyncShares(peerId, accountPeerId: accountPeerId), let peer = tghubSyncPeer(peerId) else {
            continue
        }
        if exception.save != .default {
            items.append(tghubSyncSetItem(.exception(peer, .save), UInt32(exception.save.rawValue)))
        }
        if exception.read == .never {
            items.append(tghubSyncSetItem(.exception(peer, .read), UInt32(exception.read.rawValue)))
        }
        if exception.typing == .never {
            items.append(tghubSyncSetItem(.exception(peer, .typing), UInt32(exception.typing.rawValue)))
        }
    }
    return items
}

// MARK: - Time

/// Telegram's clock less this device's, in seconds: the hooks have a transaction and no network at hand. Each host sets
/// it whenever it talks to the engine.
let tghubSyncClockOffset = Atomic<Double>(value: 0.0)

/// Now by Telegram's clock.
func tghubSyncNow() -> UInt32 {
    return UInt32(clamping: Int64(Date().timeIntervalSince1970 + tghubSyncClockOffset.with({ $0 })))
}
