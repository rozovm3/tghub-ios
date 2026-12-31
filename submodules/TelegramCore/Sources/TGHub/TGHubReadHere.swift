import Foundation
import Postbox
import SwiftSignalKit

// TGHub: "Read only for me" in the menus of chats and topics, while their reads are held back: the chat gets the mark of what
// was seen (TGHubHiddenRead.swift) as if it had been opened and scrolled to its end. Telegram is told nothing.

/// A chat, or one of its topics, "Read only for me" is offered for.
public struct TGHubReadHereTarget: Hashable {
    public let peerId: PeerId
    public let threadId: Int64?
    /// The newest message known when it was offered: its id, in a secret chat its date. What comes later, even before the mark is
    /// written, stays unread.
    let edge: Int32
}

/// Up to which message a chat or topic is seen then, not after `edge`: to the newest stored one (`top`), or to the newest one
/// Telegram has told of (`known`) if some in between may be missing here, or if nothing stored is after the read position
/// (`read`): the count is of messages that are not here then. Nil when nothing is known.
func tghubReadHereId(top: Int32?, known: Int32, read: Int32, edge: Int32, hasGap: (ClosedRange<Int32>) -> Bool) -> Int32? {
    let top = max(0, top ?? 0)
    // A channel the account is not a member of "knows" all there may be.
    let known = known < Int32.max - 1 ? min(known, edge) : 0
    if known > top && (top <= read || hasGap((top + 1) ... known)) {
        return known
    }
    return top > 0 ? top : nil
}

extension TGHubReadMarksContext {
    /// Not more topics than this, the newest first: each mark is counted whenever something changes, and the oldest marks go
    /// when there are too many (`TGHubReadMarks.maxCount`).
    private static let maxReadHereTopics = 200

    /// The newest message known now of a chat, whatever its topic (`TGHubReadHereTarget.edge`).
    /// `newestCopy`: the newest of its kept copies nobody has seen, which may be of a later message than those that are left.
    private func readHereEdge(transaction: Transaction, peer: Peer, threadId: Int64?, newestCopy: Int32) -> Int32 {
        let peerId = peer.id
        var edge = newestCopy
        if peerId.namespace == Namespaces.Peer.SecretChat {
            let end = MessageIndex.upperBound(peerId: peerId, namespace: Namespaces.Message.SecretIncoming)
            return max(edge, transaction.tghubMessageBefore(end, threadId: nil, namespaces: [Namespaces.Message.SecretIncoming])?.timestamp ?? 0)
        }
        // Not one of mine that is still being sent, or was not: these are in a namespace of their own.
        edge = max(edge, transaction.getTopPeerMessageId(peerId: peerId, namespace: Namespaces.Message.Cloud)?.id ?? 0)
        var known: [Int32] = []
        for (namespace, state) in transaction.getPeerReadStates(peerId) ?? [] {
            if namespace == Namespaces.Message.Cloud, case let .idBased(_, _, maxKnownId, _, _) = state {
                known.append(maxKnownId)
            }
        }
        if let threadId {
            if let data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) {
                known.append(data.maxKnownMessageId)
            }
        } else if tghubReadsByTopic(transaction: transaction, peer: peer) || tghubIsBotWithTopics(peer) {
            for item in transaction.getMessageHistoryThreadIndex(peerId: peerId, limit: TGHubReadMarksContext.maxReadHereTopics) {
                if let data = item.info.data.get(MessageHistoryThreadData.self) {
                    known.append(data.maxKnownMessageId)
                }
            }
        }
        return max(edge, known.filter({ $0 < Int32.max - 1 }).max() ?? 0)
    }

    /// Of these chats (`threadId`: one of their topics) those whose reads are held back, with the newest message known now.
    fileprivate func readHereTargets(transaction: Transaction, _ chats: [(peerId: PeerId, threadId: Int64?)]) -> [TGHubReadHereTarget] {
        let holdsReads = tghubHoldsReads(transaction: transaction)
        var newestCopies: [PeerId: Int32] = [:]
        for copy in tghubStoredUnseenCopies(transaction: transaction).copies {
            newestCopies[copy.peerId] = max(newestCopies[copy.peerId] ?? 0, copy.position)
        }
        var edges: [TGHubReadHereTarget] = []
        for (peerId, threadId) in chats {
            guard peerId != self.accountPeerId, holdsReads(peerId), let peer = transaction.getPeer(peerId) else {
                continue
            }
            edges.append(TGHubReadHereTarget(peerId: peerId, threadId: threadId, edge: self.readHereEdge(transaction: transaction, peer: peer, threadId: threadId, newestCopy: newestCopies[peerId] ?? 0)))
        }
        return edges
    }

    /// All chats of these lists "Read only for me" is offered for, not only those whose rows are loaded, the one with the
    /// newest message first. `onlyFirst`: none but the first that is found.
    fileprivate func readAllHereTargets(transaction: Transaction, lists: [(groupId: PeerGroupId, filterPredicate: ChatListFilterPredicate?)], onlyFirst: Bool) -> [TGHubReadHereTarget] {
        // No chat's reads are held back.
        if tghubCurrentHeldReadMarks(transaction: transaction) == nil {
            return []
        }
        let holdsReads = tghubHoldsReads(transaction: transaction)
        let hiddenRead = self.currentHiddenRead
        var found: [PeerId: MessageIndex] = [:]
        for (groupId, filterPredicate) in lists {
            for peerId in transaction.chatListGetAllPeerIds(groupId: groupId) {
                if peerId == self.accountPeerId || found[peerId] != nil || !holdsReads(peerId) {
                    continue
                }
                guard let peer = transaction.getPeer(peerId), self.showsUnread(transaction: transaction, peer: peer, hiddenRead: hiddenRead), tghubIsListed(transaction: transaction, peer: peer, groupId: groupId, filterPredicate: filterPredicate), let index = transaction.getPeerChatListIndex(peerId)?.1 else {
                    continue
                }
                if onlyFirst {
                    return self.readHereTargets(transaction: transaction, [(peerId: peerId, threadId: nil)])
                }
                found[peerId] = index.messageIndex
            }
        }
        let peerIds: [PeerId] = found.sorted(by: { $0.value > $1.value }).map { $0.key }
        return self.readHereTargets(transaction: transaction, peerIds.map { (peerId: $0, threadId: nil) })
    }

    /// The marks for a chat (`threadId`: for one of its topics), and the message of a chat without topics up to which its
    /// notifications go.
    private func readHereMarks(transaction: Transaction, peer: Peer, threadId: Int64?, edge: Int32, stored: TGHubReadMarks) -> (marks: [(key: TGHubReadMarkKey, id: Int32)], last: MessageId?) {
        let peerId = peer.id
        if peerId.namespace == Namespaces.Peer.SecretChat {
            // Read by date.
            let end = MessageIndex.upperBound(peerId: peerId, timestamp: edge, namespace: Namespaces.Message.SecretIncoming)
            guard let last = transaction.tghubMessageBefore(end, threadId: nil, namespaces: [Namespaces.Message.SecretIncoming]) else {
                return ([], nil)
            }
            return ([(key: TGHubReadMarkKey(peerId: peerId, threadId: nil), id: last.timestamp)], last.id)
        }
        if let threadId {
            guard let id = self.readHereTopicId(transaction: transaction, peerId: peerId, threadId: threadId, edge: edge) else {
                return ([], nil)
            }
            return ([(key: TGHubReadMarkKey(peerId: peerId, threadId: threadId), id: id)], nil)
        }
        let readsByTopic = tghubReadsByTopic(transaction: transaction, peer: peer)
        let isBotWithTopics = tghubIsBotWithTopics(peer)
        var marks: [(key: TGHubReadMarkKey, id: Int32)] = []
        if readsByTopic || isBotWithTopics {
            let groupReadId = tghubReadEdge(transaction: transaction, key: TGHubReadMarkKey(peerId: peerId, threadId: nil)) ?? 0
            for item in transaction.getMessageHistoryThreadIndex(peerId: peerId, limit: TGHubReadMarksContext.maxReadHereTopics) {
                let key = TGHubReadMarkKey(peerId: peerId, threadId: item.threadId)
                // Telegram's count may lack messages of one with a mark, and of one that was never read.
                if item.info.summary.totalUnreadCount <= 0 && stored.marks[key] == nil {
                    let readId = max(groupReadId, item.info.data.get(MessageHistoryThreadData.self)?.maxIncomingReadId ?? 0)
                    if !tghubThreadHasStoredUnread(transaction: transaction, peerId: peerId, threadId: item.threadId, after: readId) {
                        continue
                    }
                }
                if let id = self.readHereTopicId(transaction: transaction, peerId: peerId, threadId: item.threadId, edge: edge) {
                    marks.append((key: key, id: id))
                }
            }
            // The oldest first: they are the first to go when there are too many.
            marks.reverse()
        }
        var read: Int32 = 0
        var known: Int32 = 0
        for (namespace, state) in transaction.getPeerReadStates(peerId) ?? [] {
            if namespace == Namespaces.Message.Cloud, case let .idBased(maxIncomingReadId, _, maxKnownId, _, _) = state {
                read = maxIncomingReadId
                known = maxKnownId
            }
        }
        let top = tghubLastStoredMessage(transaction: transaction, peerId: peerId, threadId: nil, upTo: edge)?.id.id
        guard let id = tghubReadHereId(top: top, known: known, read: read, edge: edge, hasGap: { range in
            return !transaction.getHoles(peerId: peerId, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, in: range).isEmpty
        }) else {
            return (marks, nil)
        }
        marks.append((key: TGHubReadMarkKey(peerId: peerId, threadId: nil), id: id))
        return (marks, readsByTopic || isBotWithTopics ? nil : MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id))
    }

    private func readHereTopicId(transaction: Transaction, peerId: PeerId, threadId: Int64, edge: Int32) -> Int32? {
        guard let data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) else {
            return nil
        }
        let top = tghubLastStoredMessage(transaction: transaction, peerId: peerId, threadId: threadId, upTo: edge)?.id.id
        return tghubReadHereId(top: top, known: data.maxKnownMessageId, read: data.maxIncomingReadId, edge: edge, hasGap: { range in
            return !transaction.getHoles(peerId: peerId, threadId: threadId, namespace: Namespaces.Message.Cloud, space: .everywhere, in: range).isEmpty
        })
    }

    /// Marks them as seen up to their edge, with the kept copies of deleted messages. Nothing where reads are not held back (any
    /// more). `keepsOtherMarks`: where there is no room for all their marks, those that were there stay, and the last of these
    /// chats are left as they are. The result: up to which messages the notifications of chats go.
    fileprivate func readHere(transaction: Transaction, _ targets: [TGHubReadHereTarget], keepsOtherMarks: Bool) -> [MessageId] {
        let holdsReads = tghubHoldsReads(transaction: transaction)
        let stored = tghubStoredReadMarks(transaction: transaction)
        var marks: [(key: TGHubReadMarkKey, id: Int32)] = []
        var chats: [(target: TGHubReadHereTarget, keys: [TGHubReadMarkKey], lastId: MessageId?)] = []
        // The last ones first: the first marks are those that go when there are too many.
        for target in targets.reversed() {
            guard target.peerId != self.accountPeerId, holdsReads(target.peerId), let peer = transaction.getPeer(target.peerId) else {
                continue
            }
            let (chatMarks, lastId) = self.readHereMarks(transaction: transaction, peer: peer, threadId: target.threadId, edge: target.edge, stored: stored)
            marks.append(contentsOf: chatMarks)
            chats.append((target: target, keys: chatMarks.map { $0.key }, lastId: lastId))
        }
        let dropped = tghubRecordReadMarks(transaction: transaction, marks, keepsOthers: keepsOtherMarks)
        let copyPeerIds = Set(tghubStoredUnseenCopies(transaction: transaction).copies.map { $0.peerId })
        var lastIds: [MessageId] = []
        for (target, keys, lastId) in chats {
            if !dropped.isEmpty && keys.contains(where: { dropped.contains($0) }) {
                continue
            }
            if let lastId {
                lastIds.append(lastId)
            }
            if copyPeerIds.contains(target.peerId) {
                tghubMarkCopiesSeen(transaction: transaction, peerId: target.peerId, threadId: target.threadId, shown: .upTo(target.edge), keepsOtherMarks: keepsOtherMarks)
            }
        }
        return lastIds
    }
}

public extension Account {
    /// Whether "Read only for me" is offered for a chat: its reads are held back, and its row shows unread messages (topics). Not
    /// for one marked as unread by hand: that mark is Telegram's, and what is unread shows beside it.
    func tghubCanReadHere(peerId: PeerId, readCounters: EnginePeerReadCounters) -> Bool {
        guard peerId != self.peerId, self.tghubGhostMode.hidesAutomaticRead(peerId: peerId) else {
            return false
        }
        let shown = self.tghubGhostMode.readMarks.currentHiddenRead.readCounters(peerId: peerId, readCounters)
        return shown.count > 0 && !shown.markedUnread
    }

    /// The same for a topic, or a user's chat in a channel's direct messages.
    func tghubCanReadHere(peerId: PeerId, threadId: Int64, data: MessageHistoryThreadData) -> Bool {
        guard peerId != self.peerId, !data.isMarkedUnread, self.tghubGhostMode.hidesAutomaticRead(peerId: peerId) else {
            return false
        }
        return self.tghubGhostMode.readMarks.currentHiddenRead.unreadCount(peerId: peerId, threadId: threadId, count: data.incomingUnreadCount) > 0
    }

    /// Whether "Mark as Read" of a chat or topic, where it is offered, is called "Mark as read for everyone": its reads are held
    /// back, and Telegram has it as unread (`isUnread`), or it has unread messages that Telegram's count lacks. Not where only
    /// unseen copies of deleted messages are left: nobody is told of those.
    func tghubReadsForEveryone(peerId: PeerId, threadId: Int64?, isUnread: Bool) -> Bool {
        guard peerId != self.peerId, self.tghubGhostMode.hidesAutomaticRead(peerId: peerId) else {
            return false
        }
        return isUnread || !self.tghubGhostMode.readMarks.currentHiddenRead.isUnreadOnlyByCopies(peerId: peerId, threadId: threadId)
    }

    /// What "Read only for me" of these chats would mark, as of now. To be asked for when it is offered, and passed on at the tap.
    func tghubReadHereTargets(peerIds: [PeerId]) -> Signal<[TGHubReadHereTarget], NoError> {
        return self.tghubReadHereTargets(peerIds.map { (peerId: $0, threadId: nil) })
    }

    /// The same of topics.
    func tghubReadHereTargets(peerId: PeerId, threadIds: [Int64]) -> Signal<[TGHubReadHereTarget], NoError> {
        return self.tghubReadHereTargets(threadIds.map { (peerId: peerId, threadId: $0) })
    }

    private func tghubReadHereTargets(_ chats: [(peerId: PeerId, threadId: Int64?)]) -> Signal<[TGHubReadHereTarget], NoError> {
        let chats = chats.filter { self.tghubGhostMode.hidesAutomaticRead(peerId: $0.peerId) }
        if chats.isEmpty {
            return .single([])
        }
        let readMarks: TGHubReadMarksContext = self.tghubGhostMode.readMarks
        return self.postbox.transaction { transaction -> [TGHubReadHereTarget] in
            return readMarks.readHereTargets(transaction: transaction, chats)
        }
    }

    /// The same of whole lists: "Read All only for me" (`markAllChatsAsReadInteractively`). Empty when there is nothing to offer.
    /// `onlyFirst`: to know whether there is.
    func tghubReadAllHereTargets(items: [(groupId: EngineChatList.Group, filterPredicate: ChatListFilterPredicate?)], onlyFirst: Bool = false) -> Signal<[TGHubReadHereTarget], NoError> {
        let readMarks: TGHubReadMarksContext = self.tghubGhostMode.readMarks
        return self.postbox.transaction { transaction -> [TGHubReadHereTarget] in
            return readMarks.readAllHereTargets(transaction: transaction, lists: items.map { (groupId: $0.groupId._asGroup(), filterPredicate: $0.filterPredicate) }, onlyFirst: onlyFirst)
        }
    }

    /// "Read only for me" of these chats and topics. `keepsOtherMarks`: of a whole list, whose marks are not to push out others.
    func tghubReadHere(_ targets: [TGHubReadHereTarget], keepsOtherMarks: Bool = false) -> Signal<Never, NoError> {
        let readMarks: TGHubReadMarksContext = self.tghubGhostMode.readMarks
        let stateManager: AccountStateManager = self.stateManager
        return self.postbox.transaction { transaction -> [MessageId] in
            return readMarks.readHere(transaction: transaction, targets, keepsOtherMarks: keepsOtherMarks)
        }
        |> afterNext { ids in
            // As with a read that was held back; the notifications of topics go by their marks.
            if !ids.isEmpty {
                stateManager.notifyAppliedIncomingReadMessages(ids)
            }
        }
        |> ignoreValues
    }
}
