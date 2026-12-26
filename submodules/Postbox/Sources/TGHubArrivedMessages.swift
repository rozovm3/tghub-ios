import Foundation

// TGHub: which messages have just come, told in the transaction that stores them, for their photos and files to be
// downloaded at once (docs/spec/media-download.md in the TGHub repository). Nothing here changes what is written. Without
// an observer nothing is collected.

extension PostboxImpl {
    func tghubSetArrivedMessagesObserver(isWanted: ((StoreMessage, MessageId, AddMessagesLocation) -> Bool)?, _ f: ((Transaction, [MessageId]) -> Void)?) {
        self.tghubIsArrivedMessageWanted = isWanted
        self.tghubArrivedMessagesObserver = f
        self.tghubArrivedMessageIds = []
    }

    /// Before the messages are stored: one that is stored already is not new.
    func tghubCollectArrivedMessages(_ messages: [StoreMessage], location: AddMessagesLocation) {
        guard let isWanted = self.tghubIsArrivedMessageWanted else {
            return
        }
        for message in messages {
            guard case let .Id(id) = message.id, isWanted(message, id, location), !self.messageHistoryIndexTable.exists(id) else {
                continue
            }
            self.tghubArrivedMessageIds.append(id)
        }
    }

    /// Hands them over before the transaction commits.
    func tghubFlushArrivedMessages(_ transaction: Transaction) {
        if self.tghubArrivedMessageIds.isEmpty {
            return
        }
        let ids = self.tghubArrivedMessageIds
        self.tghubArrivedMessageIds = []
        self.tghubArrivedMessagesObserver?(transaction, ids)
    }
}
