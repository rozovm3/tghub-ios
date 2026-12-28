import Foundation

// TGHub: what a transaction tells of when people were there: which messages it stores, how far my messages were read and
// which stories came (docs/spec/read-date-last-seen.md in the TGHub repository). Nothing here changes what is written.
// Without an observer nothing is looked at.

/// A message as it is being stored.
public struct TGHubStoredMessage {
    public let id: MessageId
    public let timestamp: Int32
    public let flags: StoreMessageFlags
    public let forwardInfo: StoreMessageForwardInfo?
    public let authorId: PeerId?
    public let attributes: [MessageAttribute]
    public let media: [Media]

    public init(id: MessageId, timestamp: Int32, flags: StoreMessageFlags, forwardInfo: StoreMessageForwardInfo?, authorId: PeerId?, attributes: [MessageAttribute], media: [Media]) {
        self.id = id
        self.timestamp = timestamp
        self.flags = flags
        self.forwardInfo = forwardInfo
        self.authorId = authorId
        self.attributes = attributes
        self.media = media
    }

    init(_ message: InternalStoreMessage) {
        self.init(id: message.id, timestamp: message.timestamp, flags: message.flags, forwardInfo: message.forwardInfo, authorId: message.authorId, attributes: message.attributes, media: message.media)
    }
}

/// Everything is called on the Postbox's queue inside a transaction, which only `tghubTimesFlush` may use.
public protocol TGHubTimesObserver: AnyObject {
    /// Messages handed over to be stored, those that are stored already too.
    func tghubTimesReceived(_ messages: [StoreMessage], location: AddMessagesLocation)
    /// A new message, or another version of a stored one.
    func tghubTimesStoring(_ message: TGHubStoredMessage)
    /// My messages up to `messageId` are read. `before`: up to where they were until now; nil: not known.
    func tghubTimesRead(_ messageId: MessageId, before: MessageId.Id?)
    func tghubTimesStories(peerId: PeerId, items: [StoryItemsTableEntry])
    /// The transaction is about to commit.
    func tghubTimesFlush(_ transaction: Transaction)
}

extension PostboxImpl {
    func tghubSetTimesObserver(_ observer: TGHubTimesObserver?) {
        self.tghubTimesObserver = observer
        if let observer {
            self.messageHistoryTable.tghubWillStore = { [weak observer] message in
                observer?.tghubTimesStoring(TGHubStoredMessage(message))
            }
        } else {
            self.messageHistoryTable.tghubWillStore = nil
        }
    }

    /// Before the read mark moves.
    func tghubNoteOutgoingRead(_ messageId: MessageId) {
        guard let observer = self.tghubTimesObserver else {
            return
        }
        var before: MessageId.Id?
        if let combined = self.readStateTable.getCombinedState(messageId.peerId) {
            for (namespace, state) in combined.states where namespace == messageId.namespace {
                if case let .idBased(_, maxOutgoingReadId, _, _, _) = state {
                    before = maxOutgoingReadId
                }
            }
        }
        observer.tghubTimesRead(messageId, before: before)
    }
}

extension MessageHistoryTable {
    /// Reports each message these operations store.
    func tghubReportStored(_ operations: [MessageHistoryIndexOperation], _ f: (InternalStoreMessage) -> Void) {
        for operation in operations {
            switch operation {
            case let .InsertMessage(message), let .InsertExistingMessage(message), let .Update(_, message):
                f(message)
            case .Remove, .UpdateTimestamp:
                break
            }
        }
    }
}
