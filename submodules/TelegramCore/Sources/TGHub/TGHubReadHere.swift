import Foundation
import Postbox
import SwiftSignalKit

// TGHub: "Read only for me" in the menus of chats and topics, while their reads are held back: the chat gets the mark of what
// was seen (TGHubHiddenRead.swift) as if it had been opened and scrolled to its end. Telegram is told nothing.

/// Up to which message a chat or topic is seen then: to the newest stored one (`top`), or to the newest one Telegram has told of
/// (`known`) if some in between may be missing here, or if nothing stored is after the read position (`read`): the count is of
/// messages that are not here then. Nil when nothing is known. Other devices are told of a mark at a stored message only, so
/// that one goes first.
func tghubReadHereId(top: Int32?, known: Int32, read: Int32, hasGap: (ClosedRange<Int32>) -> Bool) -> Int32? {
    let top = max(0, top ?? 0)
    // A channel the account is not a member of "knows" all there may be.
    if known > top && known < Int32.max - 1 && (top <= read || hasGap((top + 1) ... known)) {
        return known
    }
    return top > 0 ? top : nil
}

extension TGHubReadMarksContext {
    /// Not more topics than this, the newest first: each mark is counted whenever something changes, and the oldest marks go
    /// when there are too many (`TGHubReadMarks.maxCount`).
    private static let maxReadHereTopics = 200

    /// The marks for a chat (`threadId`: for one of its topics), and the message of a chat without topics up to which its
    /// notifications go.
    private func readHereMarks(transaction: Transaction, peer: Peer, threadId: Int64?) -> (marks: [(key: TGHubReadMarkKey, id: Int32)], last: MessageId?) {
        let peerId = peer.id
        if peerId.namespace == Namespaces.Peer.SecretChat {
            // Read by date.
            let end = MessageIndex.upperBound(peerId: peerId, namespace: Namespaces.Message.SecretIncoming)
            guard let last = transaction.tghubMessageBefore(end, threadId: nil, namespaces: [Namespaces.Message.SecretIncoming]) else {
                return ([], nil)
            }
            return ([(key: TGHubReadMarkKey(peerId: peerId, threadId: nil), id: last.timestamp)], last.id)
        }
        if let threadId {
            guard let id = self.readHereTopicId(transaction: transaction, peerId: peerId, threadId: threadId) else {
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
                    let edge = max(groupReadId, item.info.data.get(MessageHistoryThreadData.self)?.maxIncomingReadId ?? 0)
                    if !tghubThreadHasStoredUnread(transaction: transaction, peerId: peerId, threadId: item.threadId, after: edge) {
                        continue
                    }
                }
                if let id = self.readHereTopicId(transaction: transaction, peerId: peerId, threadId: item.threadId) {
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
        let top = transaction.getTopPeerMessageId(peerId: peerId, namespace: Namespaces.Message.Cloud)?.id
        guard let id = tghubReadHereId(top: top, known: known, read: read, hasGap: { range in
            return !transaction.getHoles(peerId: peerId, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, in: range).isEmpty
        }) else {
            return (marks, nil)
        }
        marks.append((key: TGHubReadMarkKey(peerId: peerId, threadId: nil), id: id))
        return (marks, isBotWithTopics ? nil : MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id))
    }

    private func readHereTopicId(transaction: Transaction, peerId: PeerId, threadId: Int64) -> Int32? {
        guard let data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) else {
            return nil
        }
        let top = transaction.getMessageHistoryThreadTopMessage(peerId: peerId, threadId: threadId, namespaces: Set([Namespaces.Message.Cloud]))
        return tghubReadHereId(top: top?.id.id, known: data.maxKnownMessageId, read: data.maxIncomingReadId, hasGap: { range in
            return !transaction.getHoles(peerId: peerId, threadId: threadId, namespace: Namespaces.Message.Cloud, space: .everywhere, in: range).isEmpty
        })
    }

    /// Marks chats (`threadId`: one of their topics) as seen up to the newest message known now, with the kept copies of deleted
    /// messages. Nothing where reads are not held back. The result: up to which messages the notifications of chats go.
    fileprivate func readHere(transaction: Transaction, _ chats: [(peerId: PeerId, threadId: Int64?)]) -> [MessageId] {
        var marks: [(key: TGHubReadMarkKey, id: Int32)] = []
        var lastIds: [MessageId] = []
        for (peerId, threadId) in chats {
            guard peerId != self.accountPeerId, tghubHoldsReads(transaction: transaction, peerId: peerId), let peer = transaction.getPeer(peerId) else {
                continue
            }
            let (chatMarks, lastId) = self.readHereMarks(transaction: transaction, peer: peer, threadId: threadId)
            marks.append(contentsOf: chatMarks)
            if let lastId {
                lastIds.append(lastId)
            }
            tghubMarkCopiesSeen(transaction: transaction, peerId: peerId, threadId: threadId)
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

    /// "Read only for me" of these chats.
    func tghubReadHere(peerIds: [PeerId]) -> Signal<Never, NoError> {
        let readMarks: TGHubReadMarksContext = self.tghubGhostMode.readMarks
        let stateManager: AccountStateManager = self.stateManager
        return self.postbox.transaction { transaction -> [MessageId] in
            return readMarks.readHere(transaction: transaction, peerIds.map { (peerId: $0, threadId: nil) })
        }
        |> afterNext { ids in
            // As with a read that was held back; the notifications of topics go by their marks.
            if !ids.isEmpty {
                stateManager.notifyAppliedIncomingReadMessages(ids)
            }
        }
        |> ignoreValues
    }

    /// "Read only for me" of these topics.
    func tghubReadHere(peerId: PeerId, threadIds: [Int64]) -> Signal<Never, NoError> {
        let readMarks: TGHubReadMarksContext = self.tghubGhostMode.readMarks
        return self.postbox.transaction { transaction -> Void in
            let _ = readMarks.readHere(transaction: transaction, threadIds.map { (peerId: peerId, threadId: $0) })
        }
        |> ignoreValues
    }
}
