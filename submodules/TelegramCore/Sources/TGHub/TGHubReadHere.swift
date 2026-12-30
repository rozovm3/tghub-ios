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
    private func readHereEdge(transaction: Transaction, peer: Peer, threadId: Int64?) -> Int32 {
        let peerId = peer.id
        // Kept copies nobody has seen may be of later messages than those that are left.
        var edge = tghubStoredUnseenCopies(transaction: transaction).copies.filter({ $0.peerId == peerId }).map({ $0.position }).max() ?? 0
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
        var edges: [TGHubReadHereTarget] = []
        for (peerId, threadId) in chats {
            guard peerId != self.accountPeerId, tghubHoldsReads(transaction: transaction, peerId: peerId), let peer = transaction.getPeer(peerId) else {
                continue
            }
            edges.append(TGHubReadHereTarget(peerId: peerId, threadId: threadId, edge: self.readHereEdge(transaction: transaction, peer: peer, threadId: threadId)))
        }
        return edges
    }

    /// The marks for a chat (`threadId`: for one of its topics), and the message of a chat without topics up to which its
    /// notifications go.
    private func readHereMarks(transaction: Transaction, peer: Peer, threadId: Int64?, edge: Int32) -> (marks: [(key: TGHubReadMarkKey, id: Int32)], last: MessageId?) {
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
            let stored = tghubStoredReadMarks(transaction: transaction)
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
        if readsByTopic {
            // Its own mark means nothing.
            return (marks, nil)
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
        return (marks, isBotWithTopics ? nil : MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id))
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
    /// more). The result: up to which messages the notifications of chats go.
    fileprivate func readHere(transaction: Transaction, _ targets: [TGHubReadHereTarget]) -> [MessageId] {
        var marks: [(key: TGHubReadMarkKey, id: Int32)] = []
        var lastIds: [MessageId] = []
        for target in targets {
            guard target.peerId != self.accountPeerId, tghubHoldsReads(transaction: transaction, peerId: target.peerId), let peer = transaction.getPeer(target.peerId) else {
                continue
            }
            let (chatMarks, lastId) = self.readHereMarks(transaction: transaction, peer: peer, threadId: target.threadId, edge: target.edge)
            marks.append(contentsOf: chatMarks)
            if let lastId {
                lastIds.append(lastId)
            }
            tghubMarkCopiesSeen(transaction: transaction, peerId: target.peerId, threadId: target.threadId, shown: .upTo(target.edge))
        }
        tghubRecordReadMarks(transaction: transaction, marks)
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

    /// "Read only for me" of these chats and topics.
    func tghubReadHere(_ targets: [TGHubReadHereTarget]) -> Signal<Never, NoError> {
        let readMarks: TGHubReadMarksContext = self.tghubGhostMode.readMarks
        let stateManager: AccountStateManager = self.stateManager
        return self.postbox.transaction { transaction -> [MessageId] in
            return readMarks.readHere(transaction: transaction, targets)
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
