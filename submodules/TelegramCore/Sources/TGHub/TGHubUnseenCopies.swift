import Foundation
import Postbox
import SwiftSignalKit

// TGHub message history v1.1, "Unread deleted messages": a message deleted before the user saw it counts as unread until
// its kept copy has been seen.
//
// Telegram does not count such a message any more, so the counts shown are Telegram's own with these copies added
// (TGHubHiddenRead.swift). Local only: nothing is sent, and no read state is touched. What is not in the list is seen.
// Behaviour: docs/spec/message-history.md in the TGHub repository.

public enum TGHubUnseenCopiesKeys {
    // "TGH" 09. Local only: preferences are never synchronized.
    public static let account: ValueBoxKey = {
        let key = ValueBoxKey(length: 4)
        key.setInt32(0, value: 0x5447_4809)
        return key
    }()
}

/// A kept copy of a deleted message that has not been on the screen yet.
struct TGHubUnseenCopy: Hashable {
    let peerId: PeerId
    /// The topic or thread as the message has it.
    let threadId: Int64?
    /// The copy's id, which is the message's.
    let id: Int32
    let timestamp: Int32

    var copyId: MessageId {
        return MessageId(peerId: self.peerId, namespace: Namespaces.Message.TGHubDeleted, id: self.id)
    }

    /// The message itself, where Telegram still has it.
    var messageId: MessageId {
        return MessageId(peerId: self.peerId, namespace: self.peerId.namespace == Namespaces.Peer.SecretChat ? Namespaces.Message.SecretIncoming : Namespaces.Message.Cloud, id: self.id)
    }

    var index: MessageIndex {
        return MessageIndex(id: self.copyId, timestamp: self.timestamp)
    }

    /// Where it lies for a read mark: a secret chat is read by date, any other by message id.
    var position: Int32 {
        return self.peerId.namespace == Namespaces.Peer.SecretChat ? self.timestamp : self.id
    }
}

/// What a chat or topic that is open tells of its kept copies.
public enum TGHubShownCopies {
    /// The rows of these are on the screen, or have been since the chat was opened.
    case rows(Set<MessageId>)
    /// The user has come to the end of the chat, and so past every message in it: the copies its list has (`loaded`), and
    /// those before `first`, the oldest message the list has. `first` is nil where nothing is before it. Any other copy has
    /// just been saved, and its row is still to come.
    case end(loaded: Set<MessageId>, first: MessageIndex?)
    /// "Read only for me": those up to a `position`.
    case upTo(Int32)

    func contains(_ copy: TGHubUnseenCopy) -> Bool {
        switch self {
        case let .rows(ids):
            return ids.contains(copy.copyId)
        case let .end(loaded, first):
            if let first, copy.index < first {
                return true
            }
            return loaded.contains(copy.copyId)
        case let .upTo(position):
            return copy.position <= position
        }
    }
}

/// The copies among these, all of one chat or topic, that count as seen now. A read mark takes with it all that is before
/// it, so one that is shown waits for those before it that have not been. `counted`: those of them that count as unread.
func tghubSeenCopies(_ copies: [TGHubUnseenCopy], counted: [TGHubUnseenCopy], shown: TGHubShownCopies) -> [TGHubUnseenCopy] {
    let firstNotShown = counted.filter({ !shown.contains($0) }).map({ $0.position }).min()
    return copies.filter { copy in
        if let firstNotShown, copy.position >= firstNotShown {
            return false
        }
        return shown.contains(copy)
    }
}

/// The copies not seen yet, in the order they came.
public struct TGHubUnseenCopies: Codable, Equatable {
    /// More than this and the oldest count as seen.
    static let maxCount = 2000

    private(set) var copies: [TGHubUnseenCopy]

    init(_ copies: [TGHubUnseenCopy] = []) {
        self.copies = copies
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        let peerIds: [Int64] = (try? container.decodeIfPresent([Int64].self, forKey: "p")) ?? []
        let threadIds: [Int64] = (try? container.decodeIfPresent([Int64].self, forKey: "t")) ?? []
        let ids: [Int32] = (try? container.decodeIfPresent([Int32].self, forKey: "i")) ?? []
        let timestamps: [Int32] = (try? container.decodeIfPresent([Int32].self, forKey: "d")) ?? []
        var copies: [TGHubUnseenCopy] = []
        if peerIds.count == threadIds.count && peerIds.count == ids.count && peerIds.count == timestamps.count {
            for i in 0 ..< peerIds.count {
                copies.append(TGHubUnseenCopy(peerId: PeerId(peerIds[i]), threadId: threadIds[i] == 0 ? nil : threadIds[i], id: ids[i], timestamp: timestamps[i]))
            }
        }
        self.copies = copies
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encode(self.copies.map { $0.peerId.toInt64() }, forKey: "p")
        try container.encode(self.copies.map { $0.threadId ?? 0 }, forKey: "t")
        try container.encode(self.copies.map { $0.id }, forKey: "i")
        try container.encode(self.copies.map { $0.timestamp }, forKey: "d")
    }

    public var isEmpty: Bool {
        return self.copies.isEmpty
    }

    mutating func add(_ added: [TGHubUnseenCopy]) {
        var known = Set(self.copies.map { $0.copyId })
        for copy in added {
            if known.insert(copy.copyId).inserted {
                self.copies.append(copy)
            }
        }
        if self.copies.count > TGHubUnseenCopies.maxCount {
            self.copies.removeFirst(self.copies.count - TGHubUnseenCopies.maxCount)
        }
    }

    mutating func remove(_ ids: Set<MessageId>) {
        self.copies.removeAll(where: { ids.contains($0.copyId) })
    }
}

func tghubStoredReadMarks(transaction: Transaction) -> TGHubReadMarks {
    return transaction.getPreferencesEntry(key: TGHubReadMarksKeys.account)?.get(TGHubReadMarks.self) ?? TGHubReadMarks()
}

func tghubStoredUnseenCopies(transaction: Transaction) -> TGHubUnseenCopies {
    return transaction.getPreferencesEntry(key: TGHubUnseenCopiesKeys.account)?.get(TGHubUnseenCopies.self) ?? TGHubUnseenCopies()
}

private func tghubStoreUnseenCopies(_ copies: TGHubUnseenCopies, transaction: Transaction) {
    transaction.setPreferencesEntry(key: TGHubUnseenCopiesKeys.account, value: copies.isEmpty ? nil : PreferencesEntry(copies))
}

/// What a message of the chat is read with: its topic where the chat reads by topic, else the whole chat. The thread of
/// a comment means nothing: its message is one of the group's. Nil for a message of no topic among topics: the row counts
/// topics, so its copy counts as seen.
func tghubReadKey(transaction: Transaction, peer: Peer, threadId: Int64?) -> TGHubReadMarkKey? {
    if tghubIsBotWithTopics(peer) {
        return threadId.map { TGHubReadMarkKey(peerId: peer.id, threadId: $0) }
    }
    if !tghubReadsByTopic(transaction: transaction, peer: peer) {
        return TGHubReadMarkKey(peerId: peer.id, threadId: nil)
    }
    if let threadId {
        return TGHubReadMarkKey(peerId: peer.id, threadId: threadId)
    }
    if let channel = peer as? TelegramChannel, channel.isForum {
        // "General".
        return TGHubReadMarkKey(peerId: peer.id, threadId: 1)
    }
    return nil
}

/// Up to where a chat or topic is read for Telegram: a message id, in a secret chat a date. Nil where Telegram has nothing
/// of it here: then nothing in it is unseen.
func tghubReadEdge(transaction: Transaction, key: TGHubReadMarkKey) -> Int32? {
    if let threadId = key.threadId {
        return transaction.getMessageHistoryThreadInfo(peerId: key.peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self)?.maxIncomingReadId
    }
    guard let combinedState = transaction.getCombinedPeerReadState(key.peerId) else {
        return nil
    }
    for (namespace, state) in combinedState.states {
        switch state {
        case let .idBased(maxIncomingReadId, _, _, _, _):
            if namespace == Namespaces.Message.Cloud {
                return maxIncomingReadId
            }
        case let .indexBased(maxIncomingReadIndex, _, _, _):
            if namespace == Namespaces.Message.SecretIncoming {
                return maxIncomingReadIndex.timestamp
            }
        }
    }
    return nil
}

/// The copies among these that count as unread now, by what they are read with, oldest first. Not counted: a chat that is
/// not in the chat list, a channel the user is not a member of, and a message Telegram still has here (another device has
/// told of its deletion first), which it counts itself.
func tghubCountedCopies(transaction: Transaction, copies: [TGHubUnseenCopy], marks: TGHubReadMarks) -> [TGHubReadMarkKey: [TGHubUnseenCopy]] {
    var result: [TGHubReadMarkKey: [TGHubUnseenCopy]] = [:]
    for (peerId, copies) in Dictionary(grouping: copies, by: { $0.peerId }) {
        guard let peer = transaction.getPeer(peerId), peerKeepsReadState(peer), transaction.getPeerChatListIndex(peerId) != nil else {
            continue
        }
        let topicMarks = tghubMarksWithTopics(transaction: transaction, marks: marks, peerId: peerId)
        var borders: [TGHubReadMarkKey: Int32] = [:]
        for copy in copies {
            guard let key = tghubReadKey(transaction: transaction, peer: peer, threadId: copy.threadId) else {
                continue
            }
            let border: Int32
            if let known = borders[key] {
                border = known
            } else {
                if let edge = tghubReadEdge(transaction: transaction, key: key) {
                    border = max(edge, topicMarks.marks[key] ?? 0)
                } else {
                    border = Int32.max
                }
                borders[key] = border
            }
            if copy.position > border && transaction.messageExists(id: copy.copyId) && !transaction.messageExists(id: copy.messageId) {
                result[key, default: []].append(copy)
            }
        }
    }
    return result.mapValues { copies in
        return copies.sorted(by: { $0.index < $1.index })
    }
}

/// Takes out of the list what has been seen since or is gone. What is taken out does not come back when a read state is
/// ever set back.
func tghubDropSeenCopies(transaction: Transaction) {
    var stored = tghubStoredUnseenCopies(transaction: transaction)
    if stored.isEmpty {
        return
    }
    let marks = tghubStoredReadMarks(transaction: transaction)
    var dropped = Set<MessageId>()
    var borders: [TGHubReadMarkKey: Int32] = [:]
    for (peerId, copies) in Dictionary(grouping: stored.copies, by: { $0.peerId }) {
        let peer = transaction.getPeer(peerId)
        let topicMarks = tghubMarksWithTopics(transaction: transaction, marks: marks, peerId: peerId)
        for copy in copies {
            if !transaction.messageExists(id: copy.copyId) {
                dropped.insert(copy.copyId)
                continue
            }
            guard let peer else {
                continue
            }
            guard let key = tghubReadKey(transaction: transaction, peer: peer, threadId: copy.threadId) else {
                // Counted no more, and nothing the user looks at would take it out.
                dropped.insert(copy.copyId)
                continue
            }
            let border: Int32
            if let known = borders[key] {
                border = known
            } else {
                border = max(tghubReadEdge(transaction: transaction, key: key) ?? 0, topicMarks.marks[key] ?? 0)
                borders[key] = border
            }
            if copy.position <= border {
                dropped.insert(copy.copyId)
            }
        }
    }
    if dropped.isEmpty {
        return
    }
    stored.remove(dropped)
    tghubStoreUnseenCopies(stored, transaction: transaction)
}

/// Copies that are not in their chat any more.
func tghubForgetUnseenCopies(transaction: Transaction, ids: [MessageId]) {
    var stored = tghubStoredUnseenCopies(transaction: transaction)
    let count = stored.copies.count
    if count == 0 {
        return
    }
    stored.remove(Set(ids))
    if stored.copies.count != count {
        tghubStoreUnseenCopies(stored, transaction: transaction)
    }
}

/// Another device has seen the chat or topic up to `position`. The read mark stays: live messages go by it as well.
func tghubForgetUnseenCopies(transaction: Transaction, key: TGHubReadMarkKey, upTo position: Int32) {
    let stored = tghubStoredUnseenCopies(transaction: transaction)
    guard stored.copies.contains(where: { $0.peerId == key.peerId }), let peer = transaction.getPeer(key.peerId) else {
        return
    }
    let seen = stored.copies.filter { copy in
        return copy.peerId == key.peerId && copy.position <= position && tghubReadKey(transaction: transaction, peer: peer, threadId: copy.threadId) == key
    }
    tghubForgetUnseenCopies(transaction: transaction, ids: seen.map { $0.copyId })
}

/// The copies of a chat or of one of its topics have been seen (with `shown`: those that `tghubSeenCopies` tells), or the
/// user has cleared the chat. The read mark goes with them, so that Sync tells the other devices and nothing older counts
/// later. Whether any of them counted as unread. The comments of a post are a part of their group: `threadId` of one
/// reaches nothing.
@discardableResult
func tghubMarkCopiesSeen(transaction: Transaction, peerId: PeerId, threadId: Int64?, shown: TGHubShownCopies? = nil, keepsOtherMarks: Bool = false) -> Bool {
    var stored = tghubStoredUnseenCopies(transaction: transaction)
    if !stored.copies.contains(where: { $0.peerId == peerId }) {
        return false
    }
    let peer = transaction.getPeer(peerId)
    var keyed: [TGHubReadMarkKey: [TGHubUnseenCopy]] = [:]
    // Counted nowhere (`tghubReadKey`).
    var others: [TGHubUnseenCopy] = []
    for copy in stored.copies {
        if copy.peerId != peerId {
            continue
        }
        let key = peer.flatMap { tghubReadKey(transaction: transaction, peer: $0, threadId: copy.threadId) }
        if let threadId, key?.threadId != threadId {
            continue
        }
        if let key {
            keyed[key, default: []].append(copy)
        } else {
            others.append(copy)
        }
    }
    let counted = tghubCountedCopies(transaction: transaction, copies: keyed.values.flatMap { $0 }, marks: tghubStoredReadMarks(transaction: transaction))
    if let shown {
        others = others.filter { shown.contains($0) }
        for (key, copies) in keyed {
            keyed[key] = tghubSeenCopies(copies, counted: counted[key] ?? [], shown: shown)
        }
    }
    var seen = Set(others.map { $0.copyId })
    var last: [TGHubReadMarkKey: Int32] = [:]
    for (key, copies) in keyed {
        for copy in copies {
            seen.insert(copy.copyId)
            last[key] = max(last[key] ?? 0, copy.position)
        }
    }
    if seen.isEmpty {
        return false
    }
    stored.remove(seen)
    tghubStoreUnseenCopies(stored, transaction: transaction)
    for (key, position) in last {
        if let edge = tghubReadEdge(transaction: transaction, key: key), edge < position {
            tghubRecordReadMarks(transaction: transaction, [(key: key, id: position)], keepsOthers: keepsOtherMarks)
        }
    }
    return counted.values.contains(where: { copies in
        return copies.contains(where: { seen.contains($0.copyId) })
    })
}

/// Whether a chat that shows as unread is in a chat list group (within a folder).
func tghubIsListed(transaction: Transaction, peer: Peer, groupId: PeerGroupId, filterPredicate: ChatListFilterPredicate?) -> Bool {
    if transaction.getPeerChatListIndex(peer.id)?.0 != groupId {
        return false
    }
    guard let filterPredicate, !filterPredicate.pinnedPeerIds.contains(peer.id) else {
        return true
    }
    // A secret chat has the settings of its user.
    let settingsPeerId = peer.notificationSettingsPeerId ?? peer.id
    let isRemovedFromTotalUnreadCount = resolvedIsRemovedFromTotalUnreadCount(globalSettings: transaction.getGlobalNotificationSettings(), peer: peer, peerSettings: transaction.getPeerNotificationSettings(id: settingsPeerId))
    return filterPredicate.includes(peer: peer, groupId: groupId, isRemovedFromTotalUnreadCount: isRemovedFromTotalUnreadCount, isUnread: true, isContact: transaction.isPeerContact(peerId: settingsPeerId), messageCounterResult: nil)
}

/// `tghubMarkCopiesSeen` for every chat of a chat list group (within a folder): "Read all".
func tghubMarkAllCopiesSeen(transaction: Transaction, groupId: PeerGroupId, filterPredicate: ChatListFilterPredicate?) {
    for peerId in Set(tghubStoredUnseenCopies(transaction: transaction).copies.map { $0.peerId }) {
        guard let peer = transaction.getPeer(peerId), tghubIsListed(transaction: transaction, peer: peer, groupId: groupId, filterPredicate: filterPredicate) else {
            continue
        }
        tghubMarkCopiesSeen(transaction: transaction, peerId: peerId, threadId: nil)
    }
}

/// Copies just saved, or just learnt to be of deleted messages: those of incoming messages that nobody has seen count from
/// now on, also in a chat that is open: their rows are still to come into its list. `seenElsewhere`: up to where another
/// device has seen it.
func tghubAddUnseenCopies(transaction: Transaction, copyIds: [MessageId], seenElsewhere: (TGHubReadMarkKey) -> Int32?) {
    var added: [TGHubUnseenCopy] = []
    let marks = tghubStoredReadMarks(transaction: transaction)
    var topicMarks: [PeerId: TGHubReadMarks] = [:]
    for copyId in copyIds {
        guard let message = transaction.getMessage(copyId), message.flags.contains(.Incoming), let facts = message.tghubDeleted, facts.isDeleted, !facts.keptByMe else {
            continue
        }
        guard let peer = transaction.getPeer(copyId.peerId), peerKeepsReadState(peer) else {
            continue
        }
        guard let key = tghubReadKey(transaction: transaction, peer: peer, threadId: message.threadId), let edge = tghubReadEdge(transaction: transaction, key: key) else {
            continue
        }
        let copy = TGHubUnseenCopy(peerId: copyId.peerId, threadId: message.threadId, id: copyId.id, timestamp: message.timestamp)
        let peerMarks = topicMarks[copy.peerId] ?? tghubMarksWithTopics(transaction: transaction, marks: marks, peerId: copy.peerId)
        topicMarks[copy.peerId] = peerMarks
        if copy.position <= max(edge, peerMarks.marks[key] ?? 0, seenElsewhere(key) ?? 0) {
            continue
        }
        added.append(copy)
    }
    if added.isEmpty {
        return
    }
    var stored = tghubStoredUnseenCopies(transaction: transaction)
    stored.add(added)
    tghubStoreUnseenCopies(stored, transaction: transaction)
}
