import Foundation

// TGHub: the deleted and edited message history sees every stored message just before it is removed or overwritten.
// Every removal and every overwrite of a stored message reaches `MessageHistoryTable.processIndexOperations` as index
// operations, whatever path produced it (state sync, history fills, the engine, clears): the table reports the
// message as stored then, and the transaction hands the batch to the observer just before it commits. Nothing here
// changes what is written. Without an observer nothing is collected.

/// A stored message just before a transaction removed or overwrote it.
public struct TGHubMessageChange {
    public enum Kind {
        /// Removed from the store (deleted, cleared, dropped by a reset).
        case removed
        /// Overwritten by another version of the same id; the new version's text, attributes and media.
        case replaced(text: String, attributes: [MessageAttribute], media: [Media])
    }

    /// The message as it was stored before the change.
    public let message: Message
    public let kind: Kind
    /// Media the observer's `prepare` kept while the message was still stored: removals start deleting a message's
    /// files in the same transaction, before the observer sees the batch.
    public var keptMedia: [Media]?

    init(message: Message, kind: Kind) {
        self.message = message
        self.kind = kind
        self.keptMedia = nil
    }
}

extension MessageHistoryTable {
    /// Reports each stored message these operations remove or overwrite, before they are applied.
    /// A message removed and inserted again in the same operations (a re-store under a new timestamp) is not removed.
    func tghubObserve(_ operations: [MessageHistoryIndexOperation], _ f: (IntermediateMessage, InternalStoreMessage?) -> Void) {
        var reinserted = Set<MessageId>()
        for operation in operations {
            if case let .InsertMessage(message) = operation {
                reinserted.insert(message.id)
            }
        }
        for operation in operations {
            switch operation {
            case let .Remove(index):
                if !reinserted.contains(index.id), let message = self.getMessage(index) {
                    f(message, nil)
                }
            case let .Update(index, storeMessage):
                if index.id == storeMessage.id, let message = self.getMessage(index) {
                    f(message, storeMessage)
                }
            case let .InsertExistingMessage(storeMessage):
                if let message = self.getMessage(storeMessage.index) {
                    f(message, storeMessage)
                }
            case .InsertMessage, .UpdateTimestamp:
                break
            }
        }
    }
}

extension PostboxImpl {
    func tghubSetMessageChangeObserver(namespaces: Set<MessageId.Namespace>, mayBeEdit: (([MessageAttribute]) -> Bool)?, prepare: ((TGHubMessageChange) -> TGHubMessageChange)?, _ f: ((Transaction, [TGHubMessageChange]) -> Void)?) {
        self.tghubMessageChangePrepare = prepare
        self.tghubMessageChangeMayBeEdit = mayBeEdit
        self.tghubMessageChangeObserver = f
        self.tghubMessageChangeNamespaces = namespaces
        self.tghubPendingMessageChanges = []
        if f != nil {
            self.messageHistoryTable.tghubWillChange = { [weak self] previous, replacement in
                self?.tghubCollect(previous, replacement)
            }
        } else {
            self.messageHistoryTable.tghubWillChange = nil
        }
    }

    private func tghubCollect(_ previous: IntermediateMessage, _ replacement: InternalStoreMessage?) {
        guard !self.tghubIgnoresMessageChanges, self.tghubMessageChangeNamespaces.contains(previous.id.namespace) else {
            return
        }
        if let replacement {
            // Most overwrites only move views, reactions or flags: the same text and the same referenced media are not
            // an edit, and rendering each of them would cost every transaction. An edit of the formatting alone keeps
            // both, so an overwrite the observer's `mayBeEdit` takes for an edit (from the new attributes) is rendered
            // too. The observer compares the rest.
            if previous.text == replacement.text && previous.embeddedMediaData.length == 0 && previous.referencedMedia == replacement.media.compactMap({ $0.id }) && !(self.tghubMessageChangeMayBeEdit?(replacement.attributes) ?? false) {
                return
            }
            self.tghubAppend(TGHubMessageChange(message: self.renderIntermediateMessage(previous), kind: .replaced(text: replacement.text, attributes: replacement.attributes, media: replacement.media)))
        } else {
            self.tghubAppend(TGHubMessageChange(message: self.renderIntermediateMessage(previous), kind: .removed))
        }
    }

    private func tghubAppend(_ change: TGHubMessageChange) {
        if let prepare = self.tghubMessageChangePrepare {
            self.tghubPendingMessageChanges.append(prepare(change))
        } else {
            self.tghubPendingMessageChanges.append(change)
        }
    }

    /// Hands the collected changes to the observer inside the transaction, before it commits, so that what the
    /// observer stores commits with them. What the observer itself changes is handed over again, a few rounds at most.
    func tghubFlushMessageChanges(_ transaction: Transaction) {
        self.tghubIgnoresMessageChanges = false
        guard let f = self.tghubMessageChangeObserver else {
            return
        }
        var rounds = 0
        while !self.tghubPendingMessageChanges.isEmpty && rounds < 4 {
            let changes = self.tghubPendingMessageChanges
            self.tghubPendingMessageChanges = []
            f(transaction, changes)
            rounds += 1
        }
        self.tghubPendingMessageChanges = []
    }
}
