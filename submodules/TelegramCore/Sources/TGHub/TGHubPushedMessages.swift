import Foundation
internal import TelegramApi
import Postbox
import SwiftSignalKit

// TGHub: a message deleted within seconds may never be stored: when updates before it are missing, the state sync leaves
// the pushed ones and asks the server for the difference, which no longer has the deleted message. What the server pushed
// is therefore remembered here for a few minutes, in memory only, until the message is stored; if it is deleted without
// having been stored, the deleted message history keeps it as any other. Nothing is requested, and nothing of Telegram's
// own (messages, chats, users, the state) is written.

/// How long a pushed message waits to be stored, in seconds.
private let tghubPushedLifetime: Double = 10 * 60
private let tghubPushedLimit = 500
/// How long after a pushed deletion a message still not stored is taken for lost: the state sync is done long before.
private let tghubPushedDeletionDelay: Double = 20

/// A message as the server's updates name it: in a channel by the channel and the id, elsewhere by the id alone.
private struct TGHubPushedMessageKey: Hashable {
    let channelId: PeerId?
    let id: Int32

    init(channelId: PeerId?, id: Int32) {
        self.channelId = channelId
        self.id = id
    }

    init?(_ id: MessageId) {
        guard id.namespace == Namespaces.Message.Cloud else {
            return nil
        }
        self.init(channelId: id.peerId.namespace == Namespaces.Peer.CloudChannel ? id.peerId : nil, id: id.id)
    }
}

/// The last few values, none older than `tghubPushedLifetime`.
private struct TGHubPushedRecents<Value> {
    private var values: [TGHubPushedMessageKey: Value] = [:]
    private var order: [(key: TGHubPushedMessageKey, time: Double)] = []

    subscript(key: TGHubPushedMessageKey) -> Value? {
        return self.values[key]
    }

    mutating func set(_ key: TGHubPushedMessageKey, _ value: Value) {
        let now = ProcessInfo.processInfo.systemUptime
        if self.values.updateValue(value, forKey: key) == nil {
            self.order.append((key: key, time: now))
        }
        var expired = 0
        while expired < self.order.count && (self.order.count - expired > tghubPushedLimit || self.order[expired].time < now - tghubPushedLifetime) {
            self.values.removeValue(forKey: self.order[expired].key)
            expired += 1
        }
        self.order.removeFirst(expired)
    }

    mutating func remove(_ key: TGHubPushedMessageKey) -> Value? {
        guard let value = self.values.removeValue(forKey: key) else {
            return nil
        }
        self.order.removeAll(where: { $0.key == key })
        return value
    }
}

/// Listens to the same pushed updates as the state sync, beside it.
final class TGHubPushedMessages: UpdateMessageService {
    private struct Pushed {
        let message: Api.Message
        let users: [Api.User]
        let chats: [Api.Chat]
    }

    private let lock = NSLock()
    private var pushed = TGHubPushedRecents<Pushed>()
    /// Deletions that came before their message, or of messages not remembered here.
    private var deleted = TGHubPushedRecents<Bool>()
    /// Deleted by the user here: never kept.
    private var deletedByMe = TGHubPushedRecents<Bool>()

    /// Whether anything is to be remembered now.
    var isWanted: (() -> Bool)?
    /// Called some time after deletions of remembered messages were pushed.
    var checkDeleted: (() -> Void)?
    private var toCheck = Set<TGHubPushedMessageKey>()

    // The state sync has its own; this one only remembers.
    override func networkSessionDidReset(valid: NetworkSessionResetValidRequests) {
    }

    override func putNext(_ groups: [UpdateGroup]) {
        guard self.isWanted?() ?? false else {
            return
        }
        var hasDeleted = false
        self.lock.lock()
        // One push may name the deletion before the message.
        for group in groups {
            for update in group.updates {
                switch update {
                case let .updateNewMessage(data):
                    hasDeleted = self.add(data.message, group: group) || hasDeleted
                case let .updateNewChannelMessage(data):
                    hasDeleted = self.add(data.message, group: group) || hasDeleted
                case let .updateEditMessage(data):
                    self.replace(data.message, group: group)
                case let .updateEditChannelMessage(data):
                    self.replace(data.message, group: group)
                default:
                    break
                }
            }
        }
        for group in groups {
            for update in group.updates {
                switch update {
                case let .updateDeleteMessages(data):
                    for id in data.messages {
                        hasDeleted = self.delete(TGHubPushedMessageKey(channelId: nil, id: id)) || hasDeleted
                    }
                case let .updateDeleteChannelMessages(data):
                    let channelId = PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(data.channelId))
                    for id in data.messages {
                        hasDeleted = self.delete(TGHubPushedMessageKey(channelId: channelId, id: id)) || hasDeleted
                    }
                default:
                    break
                }
            }
        }
        self.lock.unlock()
        if hasDeleted {
            Queue.concurrentDefaultQueue().after(tghubPushedDeletionDelay, { [weak self] in
                self?.checkDeleted?()
            })
        }
    }

    /// Whether the message is known to be deleted already.
    private func add(_ message: Api.Message, group: UpdateGroup) -> Bool {
        guard case .message = message, let key = message.id().flatMap({ TGHubPushedMessageKey($0) }), self.deletedByMe[key] == nil else {
            return false
        }
        self.pushed.set(key, Pushed(message: message, users: group.users, chats: group.chats))
        if self.deleted[key] != nil {
            self.toCheck.insert(key)
            return true
        }
        return false
    }

    private func replace(_ message: Api.Message, group: UpdateGroup) {
        guard case .message = message, let key = message.id().flatMap({ TGHubPushedMessageKey($0) }), self.pushed[key] != nil else {
            return
        }
        self.pushed.set(key, Pushed(message: message, users: group.users, chats: group.chats))
    }

    private func delete(_ key: TGHubPushedMessageKey) -> Bool {
        self.deleted.set(key, true)
        if self.pushed[key] != nil {
            self.toCheck.insert(key)
            return true
        }
        return false
    }

    /// The message is being stored: from now on its deletion is seen in the store.
    func noteStored(_ id: MessageId) {
        guard let key = TGHubPushedMessageKey(id) else {
            return
        }
        self.lock.lock()
        let _ = self.pushed.remove(key)
        self.toCheck.remove(key)
        self.lock.unlock()
    }

    /// These are about to be deleted from the store: those never stored are reported.
    func willDelete(transaction: Transaction, ids: [MessageId], globalIds: [Int32]) {
        let keys = ids.compactMap { TGHubPushedMessageKey($0) } + globalIds.map { TGHubPushedMessageKey(channelId: nil, id: $0) }
        let isMine = transaction.tghubIsIgnoringMessageChanges
        self.lock.lock()
        var found: [Pushed] = []
        for key in keys {
            if isMine {
                self.deletedByMe.set(key, true)
            }
            self.toCheck.remove(key)
            if let pushed = self.pushed.remove(key), !isMine {
                found.append(pushed)
            }
        }
        self.lock.unlock()
        self.report(found, transaction: transaction)
    }

    /// Reports the messages whose deletion was pushed and that were not stored since.
    func reportDeleted(transaction: Transaction) {
        self.lock.lock()
        let keys = self.toCheck
        self.toCheck.removeAll()
        let found = keys.compactMap { self.pushed.remove($0) }
        self.lock.unlock()
        self.report(found, transaction: transaction)
    }

    private func report(_ found: [Pushed], transaction: Transaction) {
        for pushed in found {
            if let message = self.message(pushed, transaction: transaction) {
                transaction.tghubReportRemoved(message)
            }
        }
    }

    /// The message as the store would have given it; nil when it is stored after all, or its chat is not known here.
    private func message(_ pushed: Pushed, transaction: Transaction) -> Message? {
        guard let peerId = pushed.message.peerId, let peer = transaction.getPeer(peerId) else {
            return nil
        }
        guard let message = StoreMessage(apiMessage: pushed.message, accountPeerId: self.peerId, peerIsForum: peer.isForumOrMonoForum), case let .Id(id) = message.id, !transaction.messageExists(id: id) else {
            return nil
        }
        // The stored peers where there are any; the pushed ones serve only to name the author.
        var peers = AccumulatedPeers(chats: pushed.chats, users: pushed.users)
        var peerIds: [PeerId] = [peerId]
        peerIds.append(contentsOf: [message.authorId, message.forwardInfo?.authorId, message.forwardInfo?.sourceId].compactMap { $0 })
        for media in message.media {
            peerIds.append(contentsOf: media.peerIds)
        }
        for peerId in peerIds {
            if let peer = transaction.getPeer(peerId) {
                peers.peers[peerId] = peer
            }
        }
        return locallyRenderedMessage(message: message, peers: peers)
    }
}
