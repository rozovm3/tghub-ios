import Foundation

// TGHub: which chats a transaction has changed messages or topics of, for what is seen in a group to be looked through again
// only then (docs/spec/ghost-mode.md in the TGHub repository). Nothing here changes what is written. Without an observer
// nothing is collected.

extension PostboxImpl {
    /// While the transaction commits. `messagePeerIds`: those with new, changed or removed messages, or a changed read state.
    func tghubReportTopicChanges(messagePeerIds: Dictionary<PeerId, [MessageHistoryOperation]>.Keys) {
        guard let observer = self.tghubTopicChangeObserver else {
            return
        }
        var peerIds = Set(messagePeerIds)
        for itemId in self.messageHistoryThreadIndexTable.updatedInfoItems.keys {
            peerIds.insert(itemId.peerId)
        }
        for itemId in self.messageHistoryThreadsTable.updatedIds {
            peerIds.insert(itemId.peerId)
        }
        if !peerIds.isEmpty {
            observer(peerIds)
        }
    }

    func tghubMessageOutline(_ id: MessageId) -> (threadId: Int64?, isIncoming: Bool)? {
        guard let index = self.messageHistoryIndexTable.getIndex(id), let message = self.messageHistoryTable.getMessage(index) else {
            return nil
        }
        return (threadId: message.threadId, isIncoming: !message.flags.intersection(.IsIncomingMask).isEmpty)
    }
}
