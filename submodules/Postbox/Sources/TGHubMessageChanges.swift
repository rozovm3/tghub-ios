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
    /// The same for a message that has its media in an attribute: the attribute with what was kept.
    public var keptAttribute: MessageAttribute?

    init(message: Message, kind: Kind) {
        self.message = message
        self.kind = kind
        self.keptMedia = nil
        self.keptAttribute = nil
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
    func tghubSetMessageChangeObserver(namespaces: Set<MessageId.Namespace>, mayBeEdit: ((_ previous: () -> [MessageAttribute], _ attributes: [MessageAttribute]) -> Bool)?, prepare: ((TGHubMessageChange) -> TGHubMessageChange)?, _ f: ((Transaction, [TGHubMessageChange]) -> Void)?) {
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
            // both, so an overwrite the observer's `mayBeEdit` takes for an edit (from the attributes, the stored ones
            // read only when it asks for them) is rendered too. The observer compares the rest.
            if previous.text == replacement.text && previous.embeddedMediaData.length == 0 && previous.referencedMedia == replacement.media.compactMap({ $0.id }) && !(self.tghubMessageChangeMayBeEdit?({ MessageHistoryTable.renderMessageAttributes(previous) }, replacement.attributes) ?? false) {
                return
            }
            self.tghubAppend(TGHubMessageChange(message: self.renderIntermediateMessage(previous), kind: .replaced(text: replacement.text, attributes: replacement.attributes, media: replacement.media)))
        } else {
            self.tghubAppend(TGHubMessageChange(message: self.renderIntermediateMessage(previous), kind: .removed))
        }
    }

    /// A removed message that was never stored (TGHubUnstoredDeletions.swift).
    func tghubReportRemoved(_ message: Message) {
        guard self.tghubMessageChangeObserver != nil, !self.tghubIgnoresMessageChanges, self.tghubMessageChangeNamespaces.contains(message.id.namespace) else {
            return
        }
        self.tghubAppend(TGHubMessageChange(message: message, kind: .removed))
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

// TGHub: a chat whose last message was deleted keeps showing the kept copy in the chat list (its text and time) until a
// newer message comes. Only the row's message and place: the read state, the counters and the state sync go on with the
// real messages, which never include the copies' namespace.

/// `Namespaces.Message.TGHubDeleted` of TelegramCore: the kept copies of deleted messages.
let tghubKeptMessagesNamespace: MessageId.Namespace = 0x5447

/// What stands for it in the keys of the chat list's table, which have one byte for a namespace. Upstream's are 0...10, and
/// 126 and 127 in bounds.
private let tghubKeptMessagesKeyValue: Int8 = 0x54

func tghubChatListKeyValue(_ namespace: MessageId.Namespace) -> Int8 {
    return namespace == tghubKeptMessagesNamespace ? tghubKeptMessagesKeyValue : Int8(namespace)
}

func tghubChatListNamespace(fromKeyValue value: Int8) -> MessageId.Namespace {
    return value == tghubKeptMessagesKeyValue ? tghubKeptMessagesNamespace : Int32(value)
}

/// The namespace of a message the storage box notes for a file. It keeps one byte, 255 for all above: of those only the kept
/// copies are there (upstream's are 0...10). So files noted before this are found too.
public func tghubStoredMessageNamespace(_ value: UInt8) -> MessageId.Namespace {
    return value == UInt8.max ? tghubKeptMessagesNamespace : Int32(value)
}

/// The namespace a message is ordered by within its second (`MessageIndex.<`): of a kept copy, that of the messages the
/// server gives their ids (in a secret chat, 3, of the received ones). Without this it would come after all others of the
/// second, or, as a history view parts them at its anchor by their ids alone, in another place with each anchor. The copies
/// of one chat stay in the order of their table, by date and id.
func tghubOrderNamespace(_ namespace: MessageId.Namespace, peerId: PeerId) -> MessageId.Namespace {
    if namespace != tghubKeptMessagesNamespace {
        return namespace
    }
    return peerId.namespace._internalGetInt32Value() == 3 ? 2 : 0
}

/// The order of the keys of the chat list's table, which goes by the namespace as it is.
func tghubIsChatListKey(_ lhs: MessageIndex, before rhs: MessageIndex) -> Bool {
    if lhs.timestamp != rhs.timestamp {
        return lhs.timestamp < rhs.timestamp
    }
    if lhs.id.namespace != rhs.id.namespace {
        let lhsValue = lhs.id.namespace == tghubKeptMessagesNamespace ? Int32(tghubKeptMessagesKeyValue) : lhs.id.namespace
        let rhsValue = rhs.id.namespace == tghubKeptMessagesNamespace ? Int32(tghubKeptMessagesKeyValue) : rhs.id.namespace
        return lhsValue < rhsValue
    }
    if lhs.id.id != rhs.id.id {
        return lhs.id.id < rhs.id.id
    }
    return lhs.id.peerId.toInt64() < rhs.id.peerId.toInt64()
}

/// Up to where the user's own "Clear history" or "Delete chat" took the kept copies out of the chat list.
private struct TGHubKeptMessagesFloors: Codable {
    /// Stands for the whole chat in place of a thread id.
    private static let wholeChat = Int64.min

    /// Thread id, timestamp, message id; one after another.
    private var values: [Int64]

    init(chat: MessageIndex?, threads: [Int64: MessageIndex]) {
        self.values = []
        if let chat {
            self.append(TGHubKeptMessagesFloors.wholeChat, chat)
        }
        for (threadId, index) in threads {
            self.append(threadId, index)
        }
    }

    private mutating func append(_ threadId: Int64, _ index: MessageIndex) {
        self.values.append(threadId)
        self.values.append(Int64(index.timestamp))
        self.values.append(Int64(index.id.id))
    }

    func read(peerId: PeerId) -> (chat: MessageIndex?, threads: [Int64: MessageIndex]) {
        var chat: MessageIndex?
        var threads: [Int64: MessageIndex] = [:]
        var i = 0
        while i + 2 < self.values.count {
            let index = MessageIndex(id: MessageId(peerId: peerId, namespace: tghubKeptMessagesNamespace, id: Int32(truncatingIfNeeded: self.values[i + 2])), timestamp: Int32(truncatingIfNeeded: self.values[i + 1]))
            if self.values[i] == TGHubKeptMessagesFloors.wholeChat {
                chat = index
            } else {
                threads[self.values[i]] = index
            }
            i += 3
        }
        return (chat, threads)
    }
}

/// Whether a kept copy is newer than the chat's (or topic's) last real message. Of one second, the server's ids tell.
private func tghubIsKeptCopy(_ copy: MessageIndex, newerThan topIndex: MessageIndex?) -> Bool {
    guard let topIndex else {
        return true
    }
    if copy.timestamp != topIndex.timestamp {
        return copy.timestamp > topIndex.timestamp
    }
    return topIndex.id.namespace == 0 && copy.id.id > topIndex.id.id
}

extension PostboxImpl {
    private func tghubKeptFloors(peerId: PeerId) -> (chat: MessageIndex?, threads: [Int64: MessageIndex]) {
        return self.retrieveItemCacheEntry(id: tghubKeptFloorsEntryId(peerId: peerId))?.get(TGHubKeptMessagesFloors.self)?.read(peerId: peerId) ?? (chat: nil, threads: [:])
    }

    /// The kept copy the chat's row shows in place of `topIndex`, the last real message; nil: the row shows that one.
    func tghubKeptChatListIndex(peerId: PeerId, topIndex: MessageIndex?) -> MessageIndex? {
        guard let newest = self.messageHistoryTable.tghubTopIndices(peerId: peerId, namespace: tghubKeptMessagesNamespace, limit: 1).first, tghubIsKeptCopy(newest, newerThan: topIndex) else {
            return nil
        }
        let floors = self.tghubKeptFloors(peerId: peerId)
        if floors.threads.isEmpty {
            if let chat = floors.chat, newest <= chat {
                return nil
            }
            return newest
        }
        for index in self.messageHistoryTable.tghubTopIndices(peerId: peerId, namespace: tghubKeptMessagesNamespace, limit: 100) {
            if !tghubIsKeptCopy(index, newerThan: topIndex) {
                return nil
            }
            if let chat = floors.chat, index <= chat {
                return nil
            }
            if let threadId = self.messageHistoryTable.getMessage(index)?.threadId, let thread = floors.threads[threadId], index <= thread {
                continue
            }
            return index
        }
        return nil
    }

    /// The same for a forum topic's row.
    func tghubKeptThreadIndex(peerId: PeerId, threadId: Int64, topIndex: MessageIndex) -> MessageIndex? {
        // Channels only (2, as in `ChatListTable.replay`): Saved Messages' chats stay as in Telegram.
        guard peerId.namespace._internalGetInt32Value() == 2, let newest = self.messageHistoryThreadsTable.getTop(peerId: peerId, threadId: threadId, namespaces: Set([tghubKeptMessagesNamespace])), tghubIsKeptCopy(newest, newerThan: topIndex) else {
            return nil
        }
        let floors = self.tghubKeptFloors(peerId: peerId)
        if let chat = floors.chat, newest <= chat {
            return nil
        }
        if let thread = floors.threads[threadId], newest <= thread {
            return nil
        }
        return newest
    }

    /// What hides the copies there are now from the row of the chat, or of one of its topics; nil: there are none.
    func tghubKeptFloorsHidingAll(peerId: PeerId, threadId: Int64?) -> (id: ItemCacheEntryId, entry: CodableEntry)? {
        var floors = self.tghubKeptFloors(peerId: peerId)
        if let threadId {
            guard let top = self.messageHistoryThreadsTable.getTop(peerId: peerId, threadId: threadId, namespaces: Set([tghubKeptMessagesNamespace])) else {
                return nil
            }
            floors.threads[threadId] = top
        } else {
            guard let top = self.messageHistoryTable.tghubTopIndices(peerId: peerId, namespace: tghubKeptMessagesNamespace, limit: 1).first else {
                return nil
            }
            floors = (chat: top, threads: [:])
        }
        guard let entry = CodableEntry(TGHubKeptMessagesFloors(chat: floors.chat, threads: floors.threads)) else {
            return nil
        }
        return (tghubKeptFloorsEntryId(peerId: peerId), entry)
    }
}

private func tghubKeptFloorsEntryId(peerId: PeerId) -> ItemCacheEntryId {
    let key = ValueBoxKey(length: 8)
    key.setInt64(0, value: peerId.toInt64())
    // Apart from TelegramCore's collections (up to 64), the application's (from 64) and the few at 100-102.
    return ItemCacheEntryId(collectionId: 120, key: key)
}

extension PostboxTransaction {
    /// Whether kept copies of the peer's messages came or went, which its topics' rows may show.
    func tghubChangesKeptMessages(peerId: PeerId) -> Bool {
        guard let operations = self.currentOperationsByPeerId[peerId] else {
            return false
        }
        return operations.contains(where: { operation in
            switch operation {
            case let .InsertMessage(message):
                return message.id.namespace == tghubKeptMessagesNamespace
            case let .Remove(indices):
                return indices.contains(where: { $0.0.id.namespace == tghubKeptMessagesNamespace })
            default:
                return false
            }
        })
    }
}
